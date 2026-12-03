// Golden path - C++ / cpp-httplib, deep contract v2 (B268). Runnable, ephemeral, extendable; scaffold FROM it:
// scripts/new-service.sh cpp/httplib <your-service>.
//
// The process: startup refuses a bad configuration (C6); the store opens before serving; SIGTERM drains (C8). SIGTERM is
// blocked in every thread (the server's threads inherit the mask) and taken here with sigwait, so no handler runs in a
// signal context; then: not ready, stop, close the store. Server::stop() drains: it closes the listening socket, and its
// thread pool joins each worker after the request it is serving (measured: the drain test holds without any wait of
// ours, and fails when the store closes first).
#include <signal.h>

#include <iostream>
#include <thread>

#include "golden.hpp"

namespace {
int refuse(const std::string &reason) {
  std::cerr << golden::dump(golden::json{{"event", "startup_refused"}, {"error", reason}}) << std::endl;
  return 1;
}
}  // namespace

int main() {
  golden::Runtime rt;
  try {
    rt.settings = golden::settings_from_env();
    rt.store = golden::store_from_env();
  } catch (const golden::ConfigError &e) {
    return refuse(e.what());
  }
  const char *test_routes = std::getenv("GOLDEN_TEST_ROUTES");
  rt.test_routes = test_routes != nullptr && std::string(test_routes) == "1";

  sigset_t stop;
  sigemptyset(&stop);
  sigaddset(&stop, SIGTERM);
  sigaddset(&stop, SIGINT);
  pthread_sigmask(SIG_BLOCK, &stop, nullptr);
  signal(SIGPIPE, SIG_IGN);

  rt.open();
  httplib::Server server;
  golden::install(server, rt);
  if (!server.bind_to_port("0.0.0.0", rt.settings.port)) return refuse("cpp-httplib could not listen on PORT");
  std::thread serving([&server] { server.listen_after_bind(); });
  server.wait_until_ready();
  rt.log(golden::dump(golden::json{{"event", "started"}, {"service", golden::service_name}}));

  int signal_number = 0;
  sigwait(&stop, &signal_number);
  rt.draining();
  server.stop();
  serving.join();
  rt.close();
  rt.log(R"({"event":"store_closed"})");
  return 0;
}
