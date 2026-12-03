/* The runtime (C7), the handler (C1, with C3, C4, C5 around every route) and the libmicrohttpd glue (C8's in-flight
 * count and drain). B268. */
#include <microhttpd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "golden.h"

#define JSON "application/json"
#define METRICS "text/plain; version=0.0.4; charset=utf-8"
#define MAX_BODY (1 << 20)

static pthread_mutex_t out_lock = PTHREAD_MUTEX_INITIALIZER;

void golden_stdout_log(void *ctx, const char *line) {
  (void)ctx;
  pthread_mutex_lock(&out_lock);
  fputs(line, stdout);
  fputc('\n', stdout);
  fflush(stdout);
  pthread_mutex_unlock(&out_lock);
}

void golden_runtime_init(golden_runtime *rt, const golden_settings *settings, golden_store *store) {
  memset(rt, 0, sizeof *rt);
  rt->settings = *settings;
  rt->store = store;
  rt->metrics = golden_metrics_new();
  rt->log = golden_stdout_log;
  pthread_mutex_init(&rt->lock, NULL);
}

void golden_runtime_destroy(golden_runtime *rt) {
  golden_metrics_free(rt->metrics);
  pthread_mutex_destroy(&rt->lock);
}

static void set_ready(golden_runtime *rt, int ready) {
  pthread_mutex_lock(&rt->lock);
  rt->ready = ready;
  pthread_mutex_unlock(&rt->lock);
}

int golden_runtime_open(golden_runtime *rt, char *err, size_t errlen) {
  if (rt->store->open(rt->store, err, errlen) != 0) return -1;
  set_ready(rt, 1);
  return 0;
}

void golden_runtime_draining(golden_runtime *rt) { set_ready(rt, 0); }

void golden_runtime_close(golden_runtime *rt) {
  set_ready(rt, 0);
  rt->store->close(rt->store);
}

int golden_runtime_is_ready(golden_runtime *rt) {
  pthread_mutex_lock(&rt->lock);
  int ready = rt->ready;
  pthread_mutex_unlock(&rt->lock);
  return ready;
}

int golden_runtime_in_flight(golden_runtime *rt) {
  pthread_mutex_lock(&rt->lock);
  int n = rt->in_flight;
  pthread_mutex_unlock(&rt->lock);
  return n;
}

static void in_flight(golden_runtime *rt, int delta) {
  pthread_mutex_lock(&rt->lock);
  rt->in_flight += delta;
  pthread_mutex_unlock(&rt->lock);
}

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static void touch(const char *path) {
  FILE *f = fopen(path, "w");
  if (f) fclose(f);
}

/* C1: the route table. Answers into out (status + body), or fills p, or returns -1 with an internal error in err.
 * *route becomes the template the request matched ("unmatched" when none did). */
static int route_request(golden_runtime *rt, const char *method, const char *path, golden_query_fn query, void *qctx,
                         const char *body, size_t body_len, golden_response *out, const char **route,
                         golden_problem *p, char *err, size_t errlen) {
  int get = strcmp(method, "GET") == 0, post = strcmp(method, "POST") == 0;
  out->status = 200;
  if (get && strcmp(path, "/health") == 0) {
    *route = "/health";
    gbuf_add(&out->body, "{\"status\":\"ok\"}");
  } else if (get && strcmp(path, "/ready") == 0) {
    *route = "/ready";
    if (golden_runtime_is_ready(rt)) gbuf_add(&out->body, "{\"status\":\"ready\"}");
    else golden_set_problem(p, 503, "not_ready", "the service is starting");
  } else if (get && strcmp(path, "/hello") == 0) {
    *route = "/hello";
    golden_metrics_hit_hello(rt->metrics);
    gbuf_add(&out->body, "{\"service\":\"" GOLDEN_SERVICE_NAME "\",\"message\":");
    golden_json_string(&out->body, rt->settings.greeting);
    gbuf_add(&out->body, "}");
  } else if (get && strcmp(path, "/metrics") == 0) {
    *route = "/metrics";
    out->content_type = METRICS;
    golden_metrics_render(rt->metrics, &out->body);
  } else if ((get || post) && strcmp(path, "/items") == 0) {
    *route = "/items";
    if (get) {
      long limit = golden_int_param(query(qctx, "limit"), "limit", 20, 1, 100, p);
      long offset = golden_int_param(query(qctx, "offset"), "offset", 0, 0, 2147483647L, p);
      if (p->status) return 0;
      golden_item *items = NULL;
      size_t n = 0;
      if (rt->store->list(rt->store, limit, offset, &items, &n, err, errlen) != 0) return -1;
      gbuf_add(&out->body, "{\"items\":[");
      for (size_t i = 0; i < n; i++) {
        if (i) gbuf_add(&out->body, ",");
        golden_item_json(&out->body, &items[i]);
      }
      gbuf_printf(&out->body, "],\"limit\":%ld,\"offset\":%ld}", limit, offset);
      golden_items_free(items, n);
    } else {
      char *name, **tags;
      size_t ntags;
      if (golden_item_body(body ? body : "", body_len, &name, &tags, &ntags, p) != 0) return 0;
      golden_item made = {0};
      int rc = rt->store->create(rt->store, name, tags, ntags, &made, err, errlen);
      for (size_t i = 0; i < ntags; i++) free(tags[i]);
      free(tags);
      free(name);
      if (rc != 0) return -1;
      out->status = 201;
      golden_item_json(&out->body, &made);
      golden_item_free(&made);
    }
  } else if (get && strncmp(path, "/items/", 7) == 0 && path[7] != '\0' && strchr(path + 7, '/') == NULL) {
    *route = "/items/{id}";
    long id = golden_item_id(path + 7, p);
    if (p->status) return 0;
    golden_item found = {0};
    int rc = rt->store->get(rt->store, id, &found, err, errlen);
    if (rc < 0) return -1;
    if (rc == 0) {
      char message[64];
      snprintf(message, sizeof message, "item %ld not found", id);
      golden_set_problem(p, 404, "not_found", message);
      return 0;
    }
    golden_item_json(&out->body, &found);
    golden_item_free(&found);
  } else if (get && strcmp(path, "/boom") == 0 && rt->test_routes) { /* the tests' routes (GOLDEN_TEST_ROUTES=1) */
    *route = "/boom";
    snprintf(err, errlen, "secret detail");
    return -1;
  } else if (get && strcmp(path, "/slow") == 0 && rt->test_routes) {
    *route = "/slow";
    const char *gate = getenv("GOLDEN_SLOW_GATE");
    char entered[512], release[512];
    snprintf(entered, sizeof entered, "%s/entered", gate ? gate : ".");
    snprintf(release, sizeof release, "%s/release", gate ? gate : ".");
    touch(entered);
    while (access(release, F_OK) != 0) usleep(50000);
    gbuf_add(&out->body, "{\"done\":true}");
  } else {
    char message[256];
    snprintf(message, sizeof message, "no route for %s %s", method, path);
    golden_set_problem(p, 404, "not_found", message);
  }
  return 0;
}

void golden_handle(golden_runtime *rt, const char *method, const char *path, golden_query_fn query, void *query_ctx,
                   const char *sent_request_id, const char *body, size_t body_len, golden_response *out) {
  double start = now();
  memset(out, 0, sizeof *out);
  gbuf_init(&out->body);
  out->content_type = JSON;
  out->request_id = golden_request_id(sent_request_id);
  const char *route = "unmatched";
  golden_problem p = {0};
  char err[GOLDEN_ERR] = "";
  if (route_request(rt, method, path, query, query_ctx, body, body_len, out, &route, &p, err, sizeof err) != 0) {
    gbuf line;
    gbuf_init(&line);
    gbuf_add(&line, "{\"event\":\"unhandled_error\",\"request_id\":");
    golden_json_string(&line, out->request_id);
    gbuf_add(&line, ",\"error\":");
    golden_json_string(&line, err);
    gbuf_add(&line, "}");
    rt->log(rt->log_ctx, line.data);
    gbuf_free(&line);
    golden_set_problem(&p, 500, "internal", "internal error");
  }
  if (p.status) {
    out->status = p.status;
    out->content_type = JSON;
    out->body.len = 0;
    out->body.data[0] = '\0';
    golden_envelope(&out->body, &p, out->request_id);
  }
  double took = now() - start;
  golden_metrics_observe(rt->metrics, route, out->status, took);
  gbuf line;
  gbuf_init(&line);
  golden_access_line(&line, method, path, out->status, out->request_id, took * 1000.0);
  rt->log(rt->log_ctx, line.data);
  gbuf_free(&line);
}

void golden_response_free(golden_response *r) {
  gbuf_free(&r->body);
  free(r->request_id);
  r->request_id = NULL;
}

/* ── libmicrohttpd ─────────────────────────────────────────────────────────────────────────────────────────────── */
typedef struct {
  gbuf body;
} request_state;

static const char *query_arg(void *ctx, const char *name) {
  return MHD_lookup_connection_value((struct MHD_Connection *)ctx, MHD_GET_ARGUMENT_KIND, name);
}

static enum MHD_Result on_request(void *cls, struct MHD_Connection *conn, const char *url, const char *method,
                                  const char *version, const char *upload, size_t *upload_size, void **req_cls) {
  (void)version;
  golden_runtime *rt = cls;
  request_state *r = *req_cls;
  if (r == NULL) { /* the headers are in: the request is in flight until on_completed */
    r = calloc(1, sizeof *r);
    if (r == NULL) return MHD_NO;
    gbuf_init(&r->body);
    *req_cls = r;
    in_flight(rt, 1);
    return MHD_YES;
  }
  if (*upload_size) { /* a body arrives in pieces; past MAX_BODY it is cut, and fails as malformed JSON */
    if (r->body.len + *upload_size <= MAX_BODY) gbuf_addn(&r->body, upload, *upload_size);
    *upload_size = 0;
    return MHD_YES;
  }
  golden_response resp;
  golden_handle(rt, method, url, query_arg, conn, MHD_lookup_connection_value(conn, MHD_HEADER_KIND, "X-Request-ID"),
                r->body.data, r->body.len, &resp);
  struct MHD_Response *m = MHD_create_response_from_buffer(resp.body.len, resp.body.data, MHD_RESPMEM_MUST_COPY);
  MHD_add_response_header(m, "Content-Type", resp.content_type);
  MHD_add_response_header(m, "X-Request-ID", resp.request_id);
  enum MHD_Result ret = MHD_queue_response(conn, (unsigned int)resp.status, m);
  MHD_destroy_response(m);
  golden_response_free(&resp);
  return ret;
}

static void on_completed(void *cls, struct MHD_Connection *conn, void **req_cls,
                         enum MHD_RequestTerminationCode toe) {
  (void)conn;
  (void)toe;
  request_state *r = *req_cls;
  if (r == NULL) return;
  gbuf_free(&r->body);
  free(r);
  *req_cls = NULL;
  in_flight((golden_runtime *)cls, -1);
}

struct MHD_Daemon *golden_serve(golden_runtime *rt, unsigned short port, unsigned short *bound) {
  /* one thread per connection, so a slow request holds only its own; ITC, so the daemon can be quiesced */
  struct MHD_Daemon *d = MHD_start_daemon(MHD_USE_THREAD_PER_CONNECTION | MHD_USE_INTERNAL_POLLING_THREAD | MHD_USE_ITC,
                                          port, NULL, NULL, on_request, rt, MHD_OPTION_NOTIFY_COMPLETED, on_completed,
                                          rt, MHD_OPTION_END);
  if (d != NULL && bound != NULL) {
    const union MHD_DaemonInfo *info = MHD_get_daemon_info(d, MHD_DAEMON_INFO_BIND_PORT);
    *bound = info ? info->port : 0;
  }
  return d;
}

void golden_drain_and_stop(golden_runtime *rt, struct MHD_Daemon *daemon) {
  MHD_socket listening = MHD_quiesce_daemon(daemon); /* no new connections */
  if (listening != MHD_INVALID_SOCKET) close(listening);
  while (golden_runtime_in_flight(rt) > 0) usleep(50000);
  MHD_stop_daemon(daemon);
}
