// The ItemStore on Postgres (libpqxx), the long tail's integration tier: Postgres only, by design (B268). Registered
// with golden::register_postgres_store (items_backends.cpp); the image's build never contains it. libpqxx throws on a
// failed statement, so a failure is an exception, never a silent success.
#pragma once

#include <memory>
#include <mutex>
#include <pqxx/pqxx>

#include "golden.hpp"

namespace pgstore {

// The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden").
inline constexpr long long migration_lock = 0x676F6C64656ELL;

class PgStore : public golden::ItemStore {
 public:
  explicit PgStore(std::string url) : url_(std::move(url)) {}
  void open() override;
  void close() override;
  golden::Item create(const std::string &name, const std::vector<std::string> &tags) override;
  std::optional<golden::Item> get(long id) override;
  std::vector<golden::Item> list(long limit, long offset) override;

 private:
  std::string url_;
  std::unique_ptr<pqxx::connection> conn_;
  std::mutex lock_;  // one connection, used by one pool thread at a time (a libpqxx connection is not thread-safe)
};

}  // namespace pgstore
