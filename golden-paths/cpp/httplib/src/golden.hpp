// Golden path - C++ / cpp-httplib, deep contract v2 (B268). Everything but main(): the settings (C6), the ItemStore
// (C7), the HTTP rules (C2, C3, C4), the metrics (C5), and the runtime the server is built with (C1 and the middleware,
// on cpp-httplib's own hooks). JSON is nlohmann/json; ordered_json keeps keys in the order every ecosystem writes them.
#pragma once

#include <httplib.h>

#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

namespace golden {

inline constexpr const char *service_name = "golden-cpp-httplib";
using json = nlohmann::ordered_json;

// ── C6: configuration, read and validated once at startup ─────────────────────────────────────────────────────────
inline constexpr const char *default_greeting = "hello, weyland";
inline constexpr const char *empty_greeting = "GOLDEN_GREETING must not be empty";
inline constexpr const char *bad_port = "PORT must be an integer between 1 and 65535";

struct ConfigError : std::runtime_error {
  using std::runtime_error::runtime_error;
};

struct Settings {
  std::string greeting;
  int port = 8080;
};

Settings settings_from_env();  // throws ConfigError with the reason

// ── C7: the ItemStore, an interface; memory is the default ────────────────────────────────────────────────────────
struct Item {
  long id = 0;
  std::string name;
  std::vector<std::string> tags;
  bool operator==(const Item &) const = default;
};

class ItemStore {
 public:
  virtual ~ItemStore() = default;
  virtual void open() = 0;
  virtual void close() = 0;
  virtual Item create(const std::string &name, const std::vector<std::string> &tags) = 0;
  virtual std::optional<Item> get(long id) = 0;
  virtual std::vector<Item> list(long limit, long offset) = 0;
};

class MemoryStore : public ItemStore {
 public:
  void open() override;
  void close() override;
  Item create(const std::string &name, const std::vector<std::string> &tags) override;
  std::optional<Item> get(long id) override;
  std::vector<Item> list(long limit, long offset) override;
  bool closed() const;

 private:
  mutable std::mutex lock_;  // cpp-httplib serves requests on a thread pool
  std::vector<Item> items_;
  bool closed_ = false;
};

// The Postgres store lives in integration/ (this code + libpqxx), which registers it; the image's build never carries
// one, and a configured GOLDEN_DATABASE_URL is then a startup failure, never a silent fallback to memory.
inline constexpr const char *without_backends = "GOLDEN_DATABASE_URL is set but this build has no Postgres store";
using PostgresFactory = std::function<std::unique_ptr<ItemStore>(const std::string &url)>;
void register_postgres_store(PostgresFactory make);
std::string missing_backends();
std::unique_ptr<ItemStore> store_from_env();  // throws ConfigError

// ── C2, C3, C4: the HTTP rules ─────────────────────────────────────────────────────────────────────────────────────
struct ApiError : std::exception {
  int status;
  std::string code, message;
  std::vector<std::pair<std::string, std::string>> fields;
  ApiError(int s, std::string c, std::string m, std::vector<std::pair<std::string, std::string>> f = {})
      : status(s), code(std::move(c)), message(std::move(m)), fields(std::move(f)) {}
  const char *what() const noexcept override { return message.c_str(); }
};

ApiError invalid(std::vector<std::pair<std::string, std::string>> fields);  // the 422 validation_failed
ApiError not_found(const std::string &message);
ApiError not_ready();
ApiError internal();

std::string dump(const json &value);  // compact; invalid UTF-8 replaced rather than thrown
std::string envelope(const ApiError &e, const std::string &request_id);
std::string request_id(const std::string &sent);  // the one sent, or a new 32-hex one
std::string access_line(const std::string &method, const std::string &path, int status, const std::string &request_id,
                        double ms);
long int_param(const std::optional<std::string> &raw, const std::string &name, long fallback, long low, long high);
long item_id(const std::string &raw);
struct ItemBody {
  std::string name;
  std::vector<std::string> tags;
};
ItemBody item_body(const std::string &raw);  // throws the 422 naming every failing field
std::size_t char_length(const std::string &s);  // UTF-8 characters, not bytes
json item_json(const Item &item);

// ── C5: the metrics ────────────────────────────────────────────────────────────────────────────────────────────────
class Metrics {
 public:
  void hit_hello();
  void observe(const std::string &route, int status, double seconds);
  std::string render() const;

 private:
  struct Histogram {
    std::vector<long> buckets = std::vector<long>(11, 0);
    double sum = 0;
    long count = 0;
  };
  mutable std::mutex lock_;
  long hello_ = 0;
  std::map<std::string, std::map<int, long>> requests_;
  std::map<std::string, Histogram> latency_;
};

// ── the runtime (C7) and the server (C1, C3, C4, C5) ───────────────────────────────────────────────────────────────
using Log = std::function<void(const std::string &line)>;
void stdout_log(const std::string &line);  // one line to stdout, serialised

struct Runtime {
  Settings settings;
  std::unique_ptr<ItemStore> store;
  Metrics metrics;
  Log log = stdout_log;
  bool test_routes = false;  // GOLDEN_TEST_ROUTES=1: /boom and /slow, for the tests
  std::atomic<bool> ready{false};

  void open();      // C8: the store opens, then ready
  void draining();  // C8: /ready answers 503
  void close();
};

// Configures server with the routes and the middleware around them, serving rt.
void install(httplib::Server &server, Runtime &rt);

}  // namespace golden
