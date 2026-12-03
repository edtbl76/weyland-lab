// The integration tier's TAP program (B268), run by scripts/ci/golden-integration.sh cpp against a real Postgres: the
// migration lock, a store that survives a reopen, eight replicas opening at once, and the service's own server on
// Postgres. Exit 0 only when every check held.
#include <cstdlib>
#include <future>
#include <iostream>
#include <mutex>
#include <thread>

#include "golden.hpp"
#include "pgstore.hpp"

namespace {

int number = 0, failed = 0;

void ok(bool cond, const std::string &name, const std::string &detail = "") {
  std::cout << (cond ? "ok " : "not ok ") << ++number << " - " << name << std::endl;
  if (!cond) {
    failed++;
    if (!detail.empty()) std::cout << "# " << detail << std::endl;
  }
}

std::string database;

std::unique_ptr<golden::ItemStore> store_of(const std::string &url) {
  setenv("GOLDEN_DATABASE_URL", url.c_str(), 1);
  return golden::store_from_env();
}

// One call to the service on a NEW runtime over a NEW Postgres store.
httplib::Result through_the_service(const std::function<httplib::Result(httplib::Client &)> &call) {
  golden::Runtime rt;
  rt.settings.greeting = "hello, weyland";
  rt.store = store_of(database);
  rt.log = [](const std::string &) {};
  rt.open();
  httplib::Server server;
  golden::install(server, rt);
  int port = server.bind_to_any_port("127.0.0.1");
  std::thread serving([&server] { server.listen_after_bind(); });
  server.wait_until_ready();
  httplib::Client client("127.0.0.1", port);
  auto result = call(client);
  server.stop();
  serving.join();
  rt.close();
  return result;
}

}  // namespace

int main() {
  const char *url = std::getenv("GOLDEN_DATABASE_URL");
  if (url == nullptr || *url == '\0') {
    std::cout << "Bail out! integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is "
                 "never 'passed')"
              << std::endl;
    return 1;
  }
  database = url;
  golden::register_postgres_store([](const std::string &u) { return std::make_unique<pgstore::PgStore>(u); });

  // the shared decimal form, parsed at run time (a comparison of two literals would be decided by the compiler)
  std::string shared = "113728257549678";
  ok(std::stoll(shared) == pgstore::migration_lock, "the migration takes the same advisory lock as every other ecosystem");

  try {
    auto a = store_of(database), b = store_of(database);
    a->open();
    auto made = a->create("pg-item", {"x"});
    b->open();
    auto got = b->get(made.id);
    a->close();
    b->close();
    ok(got && *got == made, "Postgres stores items across a reopen", got ? got->name : "not found");
  } catch (const std::exception &e) {
    ok(false, "Postgres stores items across a reopen", e.what());
  }

  // Replicas open the store at the same moment: proven on a database of its own (the race starts from no table),
  // eight opens at once, each on its own connection and thread. CREATE TABLE IF NOT EXISTS alone fails one opener
  // (23505 / 42P07); the advisory lock serialises them.
  try {
    pqxx::connection admin(database);
    auto run = [&admin](const char *sql) {
      pqxx::nontransaction tx(admin);  // CREATE DATABASE cannot run inside a transaction
      tx.exec(sql);
    };
    run("SET client_min_messages TO warning");
    // a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    run("DROP DATABASE IF EXISTS golden_race_cpp WITH (FORCE)");
    run("CREATE DATABASE golden_race_cpp");
    std::string race = database.substr(0, database.rfind('/') + 1) + "golden_race_cpp";
    std::vector<std::future<std::string>> openers;
    for (int i = 0; i < 8; i++)
      openers.push_back(std::async(std::launch::async, [race]() -> std::string {
        try {
          pgstore::PgStore s(race);
          s.open();
          s.close();
          return "";
        } catch (const std::exception &e) {
          return e.what();
        }
      }));
    std::string errors;
    for (auto &o : openers) {
      auto e = o.get();
      if (!e.empty()) errors += e + "; ";
    }
    run("DROP DATABASE IF EXISTS golden_race_cpp WITH (FORCE)");
    ok(errors.empty(), "concurrent opens migrate the table once", errors);
  } catch (const std::exception &e) {
    ok(false, "concurrent opens migrate the table once", e.what());
  }

  // This path's own server on Postgres: an item created through it is read back through a NEW runtime on a NEW store,
  // so the handler is on the database, not on memory.
  try {
    auto made = through_the_service([](httplib::Client &c) {
      return c.Post("/items", R"({"name":"api-postgres","tags":["it"]})", "application/json");
    });
    std::string id = made ? std::to_string(golden::json::parse(made->body).at("id").get<long>()) : "0";
    auto got = through_the_service([&id](httplib::Client &c) { return c.Get("/items/" + id); });
    ok(made && got && made->status == 201 && got->status == 200 && got->body == made->body &&
           got->body.find(R"("name":"api-postgres")") != std::string::npos,
       "the handler on Postgres",
       "created " + (made ? made->body : std::string("nothing")) + ", read back " + (got ? got->body : std::string("nothing")));
  } catch (const std::exception &e) {
    ok(false, "the handler on Postgres", e.what());
  }

  std::cout << "1.." << number << std::endl;
  return failed ? 1 : 0;
}
