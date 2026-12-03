#include "pgstore.hpp"

#include <algorithm>
#include <iterator>

namespace pgstore {

namespace {

constexpr const char *items_table =
    "CREATE TABLE IF NOT EXISTS items ("
    " id BIGSERIAL PRIMARY KEY,"
    " name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),"
    " tags TEXT[] NOT NULL DEFAULT '{}')";
// every row as id, name and the tags as a JSON array (a text[] literal would need its own parsing)
constexpr const char *columns = "id, name, array_to_json(tags)::text";

template <typename Row>  // pqxx::row, or the row_ref libpqxx 8 yields when indexing or iterating a result
golden::Item to_item(const Row &r) {
  return {r[0].template as<long>(), r[1].template as<std::string>(),
          golden::json::parse(r[2].template as<std::string>()).template get<std::vector<std::string>>()};
}

}  // namespace

// Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
// one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07).
void PgStore::open() {
  std::lock_guard<std::mutex> g(lock_);
  conn_ = std::make_unique<pqxx::connection>(url_);
  pqxx::work tx(*conn_);
  tx.exec("SET LOCAL client_min_messages TO warning");
  tx.exec("SELECT pg_advisory_xact_lock($1)", pqxx::params{migration_lock});
  tx.exec(items_table);
  tx.commit();
}

void PgStore::close() {
  std::lock_guard<std::mutex> g(lock_);
  if (conn_) conn_->close();
  conn_.reset();
}

golden::Item PgStore::create(const std::string &name, const std::vector<std::string> &tags) {
  std::lock_guard<std::mutex> g(lock_);
  pqxx::work tx(*conn_);
  auto row = tx.exec(std::string("INSERT INTO items (name, tags) VALUES ($1, ARRAY(SELECT json_array_elements_text($2::json)))"
                                 " RETURNING ") + columns,
                     pqxx::params{name, golden::dump(tags)})
                 .one_row();
  tx.commit();
  return to_item(row);
}

std::optional<golden::Item> PgStore::get(long id) {
  std::lock_guard<std::mutex> g(lock_);
  pqxx::read_transaction tx(*conn_);
  auto rows = tx.exec(std::string("SELECT ") + columns + " FROM items WHERE id = $1", pqxx::params{id});
  if (rows.empty()) return std::nullopt;
  return to_item(rows[0]);
}

std::vector<golden::Item> PgStore::list(long limit, long offset) {
  std::lock_guard<std::mutex> g(lock_);
  pqxx::read_transaction tx(*conn_);
  auto rows = tx.exec(std::string("SELECT ") + columns + " FROM items ORDER BY id LIMIT $1 OFFSET $2",
                      pqxx::params{limit, offset});
  std::vector<golden::Item> items;
  std::transform(rows.begin(), rows.end(), std::back_inserter(items), [](const auto &r) { return to_item(r); });
  return items;
}

}  // namespace pgstore
