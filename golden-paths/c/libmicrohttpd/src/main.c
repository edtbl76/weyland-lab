/* Golden path - C / libmicrohttpd, deep contract v2 (B268). Runnable, ephemeral, extendable; scaffold FROM it:
 * scripts/new-service.sh c/libmicrohttpd <your-service>.
 *
 * The process: startup refuses a bad configuration (C6); the store opens before serving; SIGTERM drains (C8). SIGTERM is
 * blocked in every thread (the daemon's threads inherit the mask) and taken here with sigwait, so no handler runs in a
 * signal context; then: not ready, stop accepting, wait until no request is in flight, stop, close the store. */
#include <microhttpd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"

static int refuse(const char *reason) {
  gbuf line;
  gbuf_init(&line);
  gbuf_add(&line, "{\"event\":\"startup_refused\",\"error\":");
  golden_json_string(&line, reason);
  gbuf_add(&line, "}\n");
  fputs(line.data, stderr);
  gbuf_free(&line);
  return 1;
}

int main(void) {
  golden_settings settings;
  char err[GOLDEN_ERR];
  if (golden_settings_from_env(&settings, err, sizeof err) != 0) return refuse(err);
  golden_store *store = golden_store_from_env(err, sizeof err);
  if (store == NULL) return refuse(err);

  sigset_t stop;
  sigemptyset(&stop);
  sigaddset(&stop, SIGTERM);
  sigaddset(&stop, SIGINT);
  pthread_sigmask(SIG_BLOCK, &stop, NULL);
  signal(SIGPIPE, SIG_IGN);

  golden_runtime rt;
  golden_runtime_init(&rt, &settings, store);
  const char *test_routes = getenv("GOLDEN_TEST_ROUTES");
  rt.test_routes = test_routes != NULL && strcmp(test_routes, "1") == 0;
  if (golden_runtime_open(&rt, err, sizeof err) != 0) return refuse(err);
  struct MHD_Daemon *daemon = golden_serve(&rt, settings.port, NULL);
  if (daemon == NULL) return refuse("libmicrohttpd could not listen on PORT");
  rt.log(rt.log_ctx, "{\"event\":\"started\",\"service\":\"" GOLDEN_SERVICE_NAME "\"}");

  int signal_number;
  sigwait(&stop, &signal_number);
  golden_runtime_draining(&rt);
  golden_drain_and_stop(&rt, daemon);
  golden_runtime_close(&rt);
  rt.log(rt.log_ctx, "{\"event\":\"store_closed\"}");
  store->destroy(store);
  golden_runtime_destroy(&rt);
  return 0;
}
