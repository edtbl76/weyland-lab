// The runtime (C7) and the server (C1, with C3, C4, C5 on cpp-httplib's own hooks): the pre-routing handler starts the
// request (its id, its clock), each route records its template, the exception handler answers an
// ApiError as the envelope (anything else as a 500), the error handler answers an unmatched route, and the logger ends
// the request (the access line, the metrics). One request runs on one pool thread, so its state is thread-local. B268.
#include <algorithm>
#include <chrono>
#include <iterator>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <thread>

#include "golden.hpp"

namespace golden {

namespace {

using Clock = std::chrono::steady_clock;
using httplib::Request;
using httplib::Response;
using httplib::Server;

std::mutex out_lock;

struct Current {  // the request this pool thread is serving
  Clock::time_point start;
  std::string request_id;
  std::string route;
  bool started = false;  // false for a request cpp-httplib rejected before routing
};
thread_local Current current;

void send(Response &res, int status, const json &body) {
  res.status = status;
  res.set_content(dump(body), "application/json");
}

void answer(Response &res, const ApiError &e) {
  res.status = e.status;
  res.set_content(envelope(e, current.request_id), "application/json");
}

}  // namespace

void stdout_log(const std::string &line) {
  std::lock_guard<std::mutex> g(out_lock);
  std::cout << line << std::endl;
}

void Runtime::open() {
  store->open();
  ready = true;
}

void Runtime::draining() { ready = false; }

void Runtime::close() {
  ready = false;
  store->close();
}

void install(Server &server, Runtime &rt) {
  // a route handler that records its template ("/items/{id}": the label every ecosystem uses)
  auto route = [](const char *tmpl, std::function<void(const Request &, Response &)> fn) {
    return [tmpl, fn](const Request &req, Response &res) {
      current.route = tmpl;
      fn(req, res);
    };
  };
  auto param = [](const Request &req, const char *name) -> std::optional<std::string> {
    if (!req.has_param(name)) return std::nullopt;
    return req.get_param_value(name);
  };

  // C1: the routes
  server.Get("/health", route("/health", [](const Request &, Response &res) { send(res, 200, {{"status", "ok"}}); }));
  server.Get("/ready", route("/ready", [&rt](const Request &, Response &res) {
               if (!rt.ready) throw not_ready();
               send(res, 200, {{"status", "ready"}});
             }));
  server.Get("/hello", route("/hello", [&rt](const Request &, Response &res) {
               rt.metrics.hit_hello();
               send(res, 200, {{"service", service_name}, {"message", rt.settings.greeting}});
             }));
  server.Get("/metrics", route("/metrics", [&rt](const Request &, Response &res) {
               res.set_content(rt.metrics.render(), "text/plain; version=0.0.4; charset=utf-8");
             }));
  server.Get("/items", route("/items", [&rt, param](const Request &req, Response &res) {
               std::vector<std::pair<std::string, std::string>> fields;
               long limit = 20, offset = 0;
               try {  // both parameters are checked, so a request with two bad ones names both
                 limit = int_param(param(req, "limit"), "limit", 20, 1, 100);
               } catch (const ApiError &e) {
                 fields.insert(fields.end(), e.fields.begin(), e.fields.end());
               }
               try {
                 offset = int_param(param(req, "offset"), "offset", 0, 0, 2147483647L);
               } catch (const ApiError &e) {
                 fields.insert(fields.end(), e.fields.begin(), e.fields.end());
               }
               if (!fields.empty()) throw invalid(fields);
               auto listed = rt.store->list(limit, offset);
               json items = json::array();
               std::transform(listed.begin(), listed.end(), std::back_inserter(items), item_json);
               send(res, 200, {{"items", items}, {"limit", limit}, {"offset", offset}});
             }));
  server.Post("/items", route("/items", [&rt](const Request &req, Response &res) {
                auto body = item_body(req.body);
                send(res, 201, item_json(rt.store->create(body.name, body.tags)));
              }));
  server.Get(R"(/items/([^/]+))", route("/items/{id}", [&rt](const Request &req, Response &res) {
               long id = item_id(req.matches[1]);
               auto found = rt.store->get(id);
               if (!found) throw not_found("item " + std::to_string(id) + " not found");
               send(res, 200, item_json(*found));
             }));
  // the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled exception and an in-flight request
  server.Get("/boom", route("/boom", [&rt](const Request &, Response &) {
               if (!rt.test_routes) throw not_found("no route for GET /boom");
               throw std::runtime_error("secret detail");
             }));
  server.Get("/slow", route("/slow", [&rt](const Request &, Response &res) {
               if (!rt.test_routes) throw not_found("no route for GET /slow");
               std::string gate = std::getenv("GOLDEN_SLOW_GATE") ? std::getenv("GOLDEN_SLOW_GATE") : ".";
               std::FILE *f = std::fopen((gate + "/entered").c_str(), "w");
               if (f) std::fclose(f);
               while (!std::filesystem::exists(gate + "/release")) std::this_thread::sleep_for(std::chrono::milliseconds(50));
               send(res, 200, {{"done", true}});
             }));

  // C4: the request starts
  server.set_pre_routing_handler([](const Request &req, Response &res) {
    current = Current{Clock::now(), request_id(req.get_header_value("X-Request-ID")), "unmatched", true};
    res.set_header("X-Request-ID", current.request_id);
    return Server::HandlerResponse::Unhandled;
  });
  // C3: a route's failure is the envelope: an ApiError as itself, anything else a 500 whose detail goes to the log
  server.set_exception_handler([&rt](const Request &, Response &res, std::exception_ptr thrown) {
    try {
      std::rethrow_exception(thrown);
    } catch (const ApiError &e) {
      answer(res, e);
    } catch (const std::exception &e) {
      rt.log(dump(json{{"event", "unhandled_error"}, {"request_id", current.request_id}, {"error", e.what()}}));
      answer(res, internal());
    } catch (...) {
      rt.log(dump(json{{"event", "unhandled_error"}, {"request_id", current.request_id}, {"error", "unknown"}}));
      answer(res, internal());
    }
  });
  // C3: no route matched (cpp-httplib calls this for every status from 400; a response with a body is already ours)
  server.set_error_handler([](const Request &req, Response &res) {
    if (!res.body.empty()) return Server::HandlerResponse::Unhandled;
    answer(res, not_found("no route for " + req.method + " " + req.path));
    return Server::HandlerResponse::Handled;
  });
  // C4 + C5: the request ends
  server.set_logger([&rt](const Request &req, const Response &res) {
    if (!current.started) return;
    double seconds = std::chrono::duration<double>(Clock::now() - current.start).count();
    rt.metrics.observe(current.route, res.status, seconds);
    rt.log(access_line(req.method, req.path, res.status, current.request_id, seconds * 1000.0));
    current.started = false;
  });
}

}  // namespace golden
