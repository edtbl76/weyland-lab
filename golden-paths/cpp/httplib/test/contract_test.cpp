// Deep contract v2 (B268), C9: in-process over cpp-httplib on a free port with this suite's own Runtime, driven by
// httplib::Client (cpp-httplib's own client), and the built server as a process (C6's refusal, C8's signal and drain).
#include <doctest/doctest.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>

#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <future>
#include <sstream>
#include <thread>

#include "golden.hpp"

#ifndef GOLDEN_SERVER_PATH
#error "GOLDEN_SERVER_PATH (the built server) is set by CMakeLists.txt"
#endif

namespace {

using namespace std::chrono_literals;

bool contains(const std::string &haystack, const std::string &needle) {
  return haystack.find(needle) != std::string::npos;
}

// ── in-process: one server for the suite ─────────────────────────────────────────────────────────────────────────
struct Captured {
  std::mutex lock;
  std::string text;
  void add(const std::string &line) {
    std::lock_guard<std::mutex> g(lock);
    text += line + "\n";
  }
  bool has(const std::string &needle) {
    std::lock_guard<std::mutex> g(lock);
    return contains(text, needle);
  }
};

struct InProcess {
  Captured captured;
  golden::Runtime rt;
  golden::MemoryStore *store = nullptr;
  httplib::Server server;
  std::thread serving;
  int port = 0;

  InProcess() {
    rt.settings.greeting = "hi from the tests";
    auto memory = std::make_unique<golden::MemoryStore>();
    store = memory.get();
    rt.store = std::move(memory);
    rt.log = [this](const std::string &line) { captured.add(line); };
    rt.test_routes = true;
    rt.open();
    golden::install(server, rt);
    port = server.bind_to_any_port("127.0.0.1");
    serving = std::thread([this] { server.listen_after_bind(); });
    server.wait_until_ready();
  }
  ~InProcess() {
    server.stop();
    serving.join();
    rt.close();
  }
  httplib::Client client() const { return httplib::Client("127.0.0.1", port); }
};

InProcess &app() {
  static InProcess instance;
  return instance;
}

httplib::Result get(const std::string &path, const std::string &rid = "") {
  auto c = app().client();
  httplib::Headers h;
  if (!rid.empty()) h.emplace("X-Request-ID", rid);
  return c.Get(path, h);
}

httplib::Result post(const std::string &path, const std::string &body) {
  auto c = app().client();
  return c.Post(path, body, "application/json");
}

void expect(const httplib::Result &r, int status, const std::string &needle) {
  REQUIRE(r);
  CHECK_MESSAGE(r->status == status, r->body);
  CHECK_MESSAGE(contains(r->body, needle), r->body, " lacks ", needle);
}

long id_of(const std::string &body) { return golden::json::parse(body).at("id").get<long>(); }

}  // namespace

TEST_SUITE("contract") {
  TEST_CASE("C1 the minimal contract's routes") {
    expect(get("/health"), 200, R"({"status":"ok"})");
    expect(get("/ready"), 200, R"({"status":"ready"})");
    expect(get("/hello"), 200, R"({"service":"golden-cpp-httplib","message":"hi from the tests"})");
    auto m = get("/metrics");
    expect(m, 200, "golden_hello_requests_total");
    CHECK(contains(m->get_header_value("Content-Type"), "text/plain"));
  }

  TEST_CASE("C1 create, get, list") {
    auto made = post("/items", R"({"name":"widget/one","tags":["a","b"]})");
    expect(made, 201, R"("name":"widget/one","tags":["a","b"])");
    auto id = std::to_string(id_of(made->body));
    expect(get("/items/" + id), 200, R"({"id":)" + id + R"(,"name":"widget/one")");
    expect(get("/items?limit=100&offset=0"), 200, R"("name":"widget/one")");
    expect(get("/items"), 200, R"("limit":20,"offset":0})");
    expect(get("/items?offset=100000"), 200, R"({"items":[],"limit":20,"offset":100000})");
  }

  TEST_CASE("C2 the body's rules") {
    std::string wide;
    for (int i = 0; i < 64; i++) wide += "\xc3\xa9";  // 64 two-byte characters: valid
    expect(post("/items", R"({"name":")" + std::string(65, 'x') + R"(","tags":["1","2","3","4","5","6"]})"), 422,
           R"("fields":[{"field":"name","message":"must be a string of 1-64 characters"},)"
           R"({"field":"tags","message":"must be a list of at most 5 strings"}])");
    expect(post("/items", R"({"name":"","tags":[1]})"), 422, R"("field":"tags")");
    expect(post("/items", R"({"name":5})"), 422, R"("field":"name")");
    expect(post("/items", R"({"name":)"), 422, R"("field":"body","message":"malformed JSON")");
    expect(post("/items", "[1]"), 422, R"("field":"body","message":"must be a JSON object")");
    expect(post("/items", R"({"name":")" + wide + R"("})"), 201, R"("tags":[])");
    expect(post("/items", R"({"name":"n","tags":null})"), 201, R"("tags":[])");
  }

  TEST_CASE("C2 the query and id rules") {
    expect(get("/items?limit=0"), 422, R"("field":"limit","message":"must be between 1 and 100")");
    expect(get("/items?limit=101"), 422, R"("field":"limit")");
    expect(get("/items?limit=abc"), 422, R"("field":"limit","message":"must be an integer")");
    expect(get("/items?offset=-1"), 422, R"("field":"offset","message":"must be between 0 and 2147483647")");
    expect(get("/items/abc"), 422, R"("field":"id","message":"must be a positive integer")");
    expect(get("/items/0"), 422, R"("field":"id")");
  }

  TEST_CASE("C3 one error envelope") {
    expect(get("/items/999999", "rid-404"), 404,
           R"({"error":{"code":"not_found","message":"item 999999 not found","request_id":"rid-404"}})");
    expect(get("/nope"), 404, R"("code":"not_found","message":"no route for GET /nope")");
    expect(post("/health", "x"), 404, "no route for POST /health");
    auto boom = get("/boom", "rid-500");
    expect(boom, 500, R"({"error":{"code":"internal","message":"internal error","request_id":"rid-500"}})");
    CHECK_FALSE(contains(boom->body, "secret"));
    CHECK(app().captured.has(R"("event":"unhandled_error","request_id":"rid-500")"));
    CHECK(app().captured.has("secret detail"));
  }

  TEST_CASE("C4 request id and access log") {
    CHECK(get("/health", "abc-123")->get_header_value("X-Request-ID") == "abc-123");
    auto generated = get("/health")->get_header_value("X-Request-ID");
    CHECK_MESSAGE(generated.size() == 32, generated);
    CHECK(generated.find_first_not_of("0123456789abcdef") == std::string::npos);
    CHECK(app().captured.has(R"({"method":"GET","path":"/health","status":200,"request_id":"abc-123","duration_ms":)"));
  }

  TEST_CASE("C5 metrics by route template") {
    get("/items/424242");
    get("/nope");
    auto body = get("/metrics")->body;
    CHECK_MESSAGE(contains(body, R"(http_requests_total{route="/items/{id}",status="404"})"), body);
    CHECK(contains(body, R"(http_requests_total{route="unmatched",status="404"})"));
    CHECK(contains(body, R"(http_request_duration_seconds_bucket{route="/items/{id}",le="+Inf"})"));
    CHECK(contains(body, R"(http_request_duration_seconds_count{route="/items/{id}"})"));
  }

  TEST_CASE("C6 configuration refusals") {
    auto refusal = [](auto check) -> std::string {
      try {
        check();
      } catch (const golden::ConfigError &e) {
        return e.what();
      }
      return "";
    };
    unsetenv("GOLDEN_GREETING");
    unsetenv("PORT");
    CHECK(golden::settings_from_env().greeting == "hello, weyland");
    CHECK(golden::settings_from_env().port == 8080);
    setenv("GOLDEN_GREETING", "  ", 1);
    CHECK(refusal([] { golden::settings_from_env(); }) == "GOLDEN_GREETING must not be empty");
    unsetenv("GOLDEN_GREETING");
    setenv("PORT", "99999", 1);
    CHECK(refusal([] { golden::settings_from_env(); }) == "PORT must be an integer between 1 and 65535");
    unsetenv("PORT");
    setenv("GOLDEN_DATABASE_URL", "postgresql://db/golden", 1);
    CHECK(refusal([] { golden::store_from_env(); }) ==
          "GOLDEN_DATABASE_URL is set but this build has no Postgres store (missing: postgres)");
    unsetenv("GOLDEN_DATABASE_URL");
    CHECK(dynamic_cast<golden::MemoryStore *>(golden::store_from_env().get()) != nullptr);
  }

  TEST_CASE("C7 the injected store") {
    post("/items", R"({"name":"straight to the store"})");
    bool found = false;
    for (const auto &i : app().store->list(100, 0)) found = found || i.name == "straight to the store";
    CHECK(found);
  }

  TEST_CASE("C8 readiness") {
    app().rt.draining();
    expect(get("/ready", "rid-503"), 503,
           R"({"error":{"code":"not_ready","message":"the service is starting","request_id":"rid-503"}})");
    app().rt.ready = true;
    expect(get("/ready"), 200, "ready");
  }

  TEST_CASE("JSON strings and characters") {
    CHECK(golden::dump(golden::json("a\"b\\c/d\n\t\x01")) == R"("a\"b\\c/d\n\t\u0001")");
    CHECK(golden::char_length("h\xc3\xa9") == 2);
  }
}

// ── the server as a process ──────────────────────────────────────────────────────────────────────────────────────
namespace {

const std::string work = "/tmp/golden-cpp-process-tests";

std::string slurp(const std::string &path) {
  std::ifstream f(path);
  std::stringstream s;
  s << f.rdbuf();
  return s.str();
}

// A port nobody holds: bind 0, read it back, close. (Not httplib::Server::bind_to_any_port: it also listens, and stop()
// closes nothing on a server that never ran, so the probe kept listening and, under SO_REUSEPORT, took half the
// connections meant for the server under test, which it never accepted.)
int free_port() {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t len = sizeof a;
  bind(fd, reinterpret_cast<sockaddr *>(&a), sizeof a);
  getsockname(fd, reinterpret_cast<sockaddr *>(&a), &len);
  ::close(fd);
  return ntohs(a.sin_port);
}

pid_t spawn(const std::string &log, const std::vector<std::string> &settings) {
  pid_t pid = fork();
  if (pid == 0) {
    for (const auto &s : settings) putenv(strdup(s.c_str()));
    int fd = open(log.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    dup2(fd, 1);
    dup2(fd, 2);
    execl(GOLDEN_SERVER_PATH, GOLDEN_SERVER_PATH, nullptr);
    _exit(127);
  }
  return pid;
}

int exit_code(pid_t pid) {  // 30 s at most: a hung server is a failure, never a hung suite
  int status = 0;
  for (int i = 0; i < 300; i++) {
    if (waitpid(pid, &status, WNOHANG) == pid) return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    std::this_thread::sleep_for(100ms);
  }
  kill(pid, SIGKILL);
  waitpid(pid, &status, 0);
  return -2;
}

bool wait_for(const std::function<bool()> &condition) {
  for (int i = 0; i < 200; i++) {
    if (condition()) return true;
    std::this_thread::sleep_for(50ms);
  }
  return false;
}

void fresh_work() {
  std::filesystem::remove_all(work);
  std::filesystem::create_directories(work + "/gate");
}

}  // namespace

TEST_SUITE("process") {
  TEST_CASE("C6 startup refuses bad configuration") {
    fresh_work();
    CHECK(exit_code(spawn(work + "/refusal.log", {"GOLDEN_GREETING="})) == 1);
    CHECK_MESSAGE(contains(slurp(work + "/refusal.log"),
                           R"({"event":"startup_refused","error":"GOLDEN_GREETING must not be empty"})"),
                  slurp(work + "/refusal.log"));
    CHECK(exit_code(spawn(work + "/refusal.log", {"GOLDEN_DATABASE_URL=postgresql://db/golden"})) == 1);
    CHECK_MESSAGE(contains(slurp(work + "/refusal.log"), "(missing: postgres)"), slurp(work + "/refusal.log"));
  }

  TEST_CASE("C8 SIGTERM stops it and closes the store") {
    fresh_work();
    int port = free_port();
    auto log = work + "/stop.log";
    pid_t pid = spawn(log, {"PORT=" + std::to_string(port)});
    REQUIRE(wait_for([&] { return contains(slurp(log), R"("event":"started")"); }));
    auto r = httplib::Client("127.0.0.1", port).Get("/health");
    CHECK((r && contains(r->body, "ok")));
    kill(pid, SIGTERM);
    CHECK_MESSAGE(exit_code(pid) == 0, slurp(log));
    CHECK_MESSAGE(contains(slurp(log), R"({"event":"store_closed"})"), slurp(log));
  }

  TEST_CASE("C8 SIGTERM drains a request in flight") {
    fresh_work();
    int port = free_port();
    auto log = work + "/drain.log";
    pid_t pid = spawn(log, {"PORT=" + std::to_string(port), "GOLDEN_TEST_ROUTES=1", "GOLDEN_SLOW_GATE=" + work + "/gate"});
    REQUIRE(wait_for([&] { return contains(slurp(log), R"("event":"started")"); }));
    auto slow = std::async(std::launch::async, [port] {
      httplib::Client c("127.0.0.1", port);
      c.set_read_timeout(30, 0);
      return c.Get("/slow");
    });
    CHECK(wait_for([] { return std::filesystem::exists(work + "/gate/entered"); }));
    kill(pid, SIGTERM);
    std::this_thread::sleep_for(500ms);
    CHECK_MESSAGE(!contains(slurp(log), "store_closed"), slurp(log));
    std::ofstream(work + "/gate/release").close();
    auto r = slow.get();
    CHECK_MESSAGE((r && r->status == 200 && contains(r->body, R"({"done":true})")),
                  (r ? r->body : httplib::to_string(r.error())));
    CHECK_MESSAGE(exit_code(pid) == 0, slurp(log));
    auto text = slurp(log);
    auto at_slow = text.find(R"("path":"/slow")"), at_closed = text.find("store_closed");
    CHECK_MESSAGE((at_slow != std::string::npos && at_closed != std::string::npos && at_closed > at_slow), text);
  }
}
