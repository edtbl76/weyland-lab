// C7: the in-memory ItemStore (the default) and the registry the integration tier adds Postgres to.
#include <cstdlib>

#include "golden.hpp"

namespace golden {

void MemoryStore::open() {
  std::lock_guard<std::mutex> g(lock_);
  closed_ = false;
}

void MemoryStore::close() {
  std::lock_guard<std::mutex> g(lock_);
  closed_ = true;
}

Item MemoryStore::create(const std::string &name, const std::vector<std::string> &tags) {
  std::lock_guard<std::mutex> g(lock_);
  items_.push_back(Item{static_cast<long>(items_.size()) + 1, name, tags});
  return items_.back();
}

std::optional<Item> MemoryStore::get(long id) {
  std::lock_guard<std::mutex> g(lock_);
  if (id < 1 || static_cast<std::size_t>(id) > items_.size()) return std::nullopt;
  return items_[static_cast<std::size_t>(id) - 1];
}

std::vector<Item> MemoryStore::list(long limit, long offset) {
  std::lock_guard<std::mutex> g(lock_);
  auto from = std::min(static_cast<std::size_t>(offset), items_.size());
  auto to = std::min(from + static_cast<std::size_t>(limit), items_.size());
  return {items_.begin() + static_cast<long>(from), items_.begin() + static_cast<long>(to)};
}

bool MemoryStore::closed() const {
  std::lock_guard<std::mutex> g(lock_);
  return closed_;
}

namespace {
PostgresFactory &postgres() {
  static PostgresFactory factory;
  return factory;
}
}  // namespace

void register_postgres_store(PostgresFactory make) { postgres() = std::move(make); }

std::string missing_backends() { return postgres() ? "" : "postgres"; }

std::unique_ptr<ItemStore> store_from_env() {
  const char *url = std::getenv("GOLDEN_DATABASE_URL");
  if (url == nullptr || *url == '\0') return std::make_unique<MemoryStore>();
  if (!postgres()) throw ConfigError(std::string(without_backends) + " (missing: " + missing_backends() + ")");
  return postgres()(url);
}

}  // namespace golden
