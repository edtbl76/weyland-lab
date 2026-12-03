// C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (the format is a few
// lines). Locked: cpp-httplib's pool threads all record into it.
#include <array>
#include <cstdio>
#include <sstream>

#include "golden.hpp"

namespace golden {

namespace {
constexpr std::array<double, 11> bounds = {0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0};
constexpr std::array<const char *, 11> labels = {"0.005", "0.01", "0.025", "0.05", "0.1", "0.25",
                                                 "0.5",   "1.0",  "2.5",   "5.0",  "10.0"};
}  // namespace

void Metrics::hit_hello() {
  std::lock_guard<std::mutex> g(lock_);
  hello_++;
}

void Metrics::observe(const std::string &route, int status, double seconds) {
  std::lock_guard<std::mutex> g(lock_);
  requests_[route][status]++;
  auto &h = latency_[route];
  for (std::size_t i = 0; i < bounds.size(); i++)
    if (seconds <= bounds[i]) h.buckets[i]++;
  h.sum += seconds;
  h.count++;
}

std::string Metrics::render() const {
  std::lock_guard<std::mutex> g(lock_);
  std::ostringstream out;
  out << "# HELP golden_hello_requests_total Calls to the demo /hello endpoint\n"
         "# TYPE golden_hello_requests_total counter\n"
      << "golden_hello_requests_total " << hello_ << "\n"
      << "# HELP http_requests_total HTTP requests by route template and status\n"
         "# TYPE http_requests_total counter\n";
  for (const auto &[route, by_status] : requests_)  // std::map: routes, then statuses, in order
    for (const auto &[status, count] : by_status)
      out << "http_requests_total{route=\"" << route << "\",status=\"" << status << "\"} " << count << "\n";
  out << "# HELP http_request_duration_seconds HTTP request latency by route template\n"
         "# TYPE http_request_duration_seconds histogram\n";
  for (const auto &[route, h] : latency_) {
    for (std::size_t i = 0; i < bounds.size(); i++)
      out << "http_request_duration_seconds_bucket{route=\"" << route << "\",le=\"" << labels[i] << "\"} "
          << h.buckets[i] << "\n";
    char sum[32];
    std::snprintf(sum, sizeof sum, "%.6f", h.sum);
    out << "http_request_duration_seconds_bucket{route=\"" << route << "\",le=\"+Inf\"} " << h.count << "\n"
        << "http_request_duration_seconds_sum{route=\"" << route << "\"} " << sum << "\n"
        << "http_request_duration_seconds_count{route=\"" << route << "\"} " << h.count << "\n";
  }
  return out.str();
}

}  // namespace golden
