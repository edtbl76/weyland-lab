// The HTTP-side rules: the error envelope (C3), the request id and the access-log line (C4), the query, id and body
// rules (C2). A rule that fails throws an ApiError; the server's exception handler answers it as the envelope.
#include <algorithm>
#include <cstdio>
#include <fstream>

#include "golden.hpp"

namespace golden {

ApiError invalid(std::vector<std::pair<std::string, std::string>> fields) {
  return ApiError(422, "validation_failed", "the request is invalid", std::move(fields));
}
ApiError not_found(const std::string &message) { return ApiError(404, "not_found", message); }
ApiError not_ready() { return ApiError(503, "not_ready", "the service is starting"); }
ApiError internal() { return ApiError(500, "internal", "internal error"); }

std::string dump(const json &value) { return value.dump(-1, ' ', false, json::error_handler_t::replace); }

std::string envelope(const ApiError &e, const std::string &request_id) {
  json error = {{"code", e.code}, {"message", e.message}, {"request_id", request_id}};
  if (!e.fields.empty()) {
    json fields = json::array();
    for (const auto &[field, message] : e.fields) fields.push_back({{"field", field}, {"message", message}});
    error["fields"] = fields;
  }
  return dump(json{{"error", error}});
}

std::string request_id(const std::string &sent) {
  if (!sent.empty()) return sent;
  unsigned char bytes[16];
  std::ifstream urandom("/dev/urandom", std::ios::binary);
  if (!urandom.read(reinterpret_cast<char *>(bytes), sizeof bytes)) std::abort();  // never a fixed id
  char hex[33];
  for (int i = 0; i < 16; i++) std::snprintf(hex + 2 * i, 3, "%02x", bytes[i]);
  return hex;
}

std::string access_line(const std::string &method, const std::string &path, int status, const std::string &request_id,
                        double ms) {
  char duration[32];
  std::snprintf(duration, sizeof duration, "%.3f", ms);
  return "{\"method\":" + dump(method) + ",\"path\":" + dump(path) + ",\"status\":" + std::to_string(status) +
         ",\"request_id\":" + dump(request_id) + ",\"duration_ms\":" + duration + "}";
}

namespace {
bool all_digits(const std::string &s) {
  return !s.empty() && s.find_first_not_of("0123456789") == std::string::npos;
}
}  // namespace

long int_param(const std::optional<std::string> &raw, const std::string &name, long fallback, long low, long high) {
  if (!raw) return fallback;
  std::string digits = !raw->empty() && (*raw)[0] == '-' ? raw->substr(1) : *raw;
  if (!all_digits(digits) || digits.size() > 9) throw invalid({{name, "must be an integer"}});
  long value = std::stol(*raw);
  if (value < low || value > high)
    throw invalid({{name, "must be between " + std::to_string(low) + " and " + std::to_string(high)}});
  return value;
}

long item_id(const std::string &raw) {
  long id = all_digits(raw) && raw.size() <= 9 ? std::stol(raw) : 0;
  if (id < 1) throw invalid({{"id", "must be a positive integer"}});
  return id;
}

std::size_t char_length(const std::string &s) {
  // every byte but a continuation byte starts a character
  return static_cast<std::size_t>(std::count_if(s.begin(), s.end(), [](unsigned char c) { return (c & 0xC0) != 0x80; }));
}

ItemBody item_body(const std::string &raw) {
  json doc = json::parse(raw, nullptr, false);
  if (doc.is_discarded()) throw invalid({{"body", "malformed JSON"}});
  if (!doc.is_object()) throw invalid({{"body", "must be a JSON object"}});
  std::vector<std::pair<std::string, std::string>> fields;
  auto name = doc.find("name");
  bool name_good = name != doc.end() && name->is_string() && char_length(name->get<std::string>()) >= 1 &&
                   char_length(name->get<std::string>()) <= 64;
  auto tags = doc.find("tags");
  bool tags_good = tags == doc.end() || tags->is_null() ||
                   (tags->is_array() && tags->size() <= 5 &&
                    std::all_of(tags->begin(), tags->end(), [](const json &t) { return t.is_string(); }));
  if (!name_good) fields.push_back({"name", "must be a string of 1-64 characters"});
  if (!tags_good) fields.push_back({"tags", "must be a list of at most 5 strings"});
  if (!fields.empty()) throw invalid(fields);
  ItemBody body{name->get<std::string>(), {}};
  if (tags != doc.end() && tags->is_array())
    for (const auto &t : *tags) body.tags.push_back(t.get<std::string>());
  return body;
}

json item_json(const Item &item) { return {{"id", item.id}, {"name", item.name}, {"tags", item.tags}}; }

}  // namespace golden
