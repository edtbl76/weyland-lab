/* Deep contract v2 (B268), C9: in-process over libmicrohttpd on a free port with this suite's own runtime, driven by a
 * raw-socket client (test/http_client.c), and the built server as a process (C6's refusal, C8's signal and drain).
 * One check per rule; every failure is printed with what was seen. `--selfcheck` adds the deliberate failure. */
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>

#include "golden.h"
#include "http_client.h"

#ifndef GOLDEN_SERVER_PATH
#error "GOLDEN_SERVER_PATH (the built server) is set by CMakeLists.txt"
#endif

static int checks, failures;

static void check(int ok, const char *fmt, ...) {
  checks++;
  if (ok) return;
  failures++;
  va_list ap;
  va_start(ap, fmt);
  printf("FAIL: ");
  vprintf(fmt, ap);
  printf("\n");
  va_end(ap);
}

static int contains(const char *haystack, const char *needle) { return haystack && strstr(haystack, needle) != NULL; }

/* ── the captured log ─────────────────────────────────────────────────────────────────────────────────────────── */
static pthread_mutex_t log_lock = PTHREAD_MUTEX_INITIALIZER;
static gbuf captured;

static void capture(void *ctx, const char *line) {
  (void)ctx;
  pthread_mutex_lock(&log_lock);
  gbuf_add(&captured, line);
  gbuf_add(&captured, "\n");
  pthread_mutex_unlock(&log_lock);
}

static int logged(const char *needle) {
  pthread_mutex_lock(&log_lock);
  int found = contains(captured.data, needle);
  pthread_mutex_unlock(&log_lock);
  return found;
}

/* ── in-process ───────────────────────────────────────────────────────────────────────────────────────────────── */
static golden_runtime rt;
static unsigned short port;

static void call(const char *method, const char *path, const char *headers, const char *body, http_result *r) {
  if (http_call(port, method, path, headers, body, r) != 0) {
    check(0, "%s %s: no HTTP answer", method, path);
    r->status = 0;
    r->headers = strdup("");
    r->body = strdup("");
  }
}

static void expect(const char *what, const char *method, const char *path, const char *body, int status,
                   const char *needle) {
  http_result r;
  call(method, path, NULL, body, &r);
  check(r.status == status, "%s: status %d, wanted %d; body %s", what, r.status, status, r.body);
  check(contains(r.body, needle), "%s: body %s lacks %s", what, r.body, needle);
  http_result_free(&r);
}

static long id_of(const char *json) {
  const char *at = strstr(json, "\"id\":");
  return at ? atol(at + 5) : 0;
}

static void test_minimal_routes(void) { /* C1 + the minimal contract */
  expect("GET /health", "GET", "/health", NULL, 200, "{\"status\":\"ok\"}");
  expect("GET /ready", "GET", "/ready", NULL, 200, "{\"status\":\"ready\"}");
  expect("GET /hello", "GET", "/hello", NULL, 200,
         "{\"service\":\"" GOLDEN_SERVICE_NAME "\",\"message\":\"hi from the tests\"}");
  http_result r;
  call("GET", "/metrics", NULL, NULL, &r);
  char ct[128];
  check(r.status == 200 && contains(r.body, "golden_hello_requests_total 1"), "GET /metrics: %s", r.body);
  check(contains(http_header(&r, "Content-Type", ct, sizeof ct), "text/plain"), "metrics is text/plain: %s", ct);
  http_result_free(&r);
}

static void test_create_get_list(void) { /* C1 */
  http_result made;
  call("POST", "/items", NULL, "{\"name\":\"widget/one\",\"tags\":[\"a\",\"b\"]}", &made);
  check(made.status == 201 && contains(made.body, "\"name\":\"widget/one\",\"tags\":[\"a\",\"b\"]"), "POST /items: %d %s",
        made.status, made.body);
  char path[64], needle[64];
  snprintf(path, sizeof path, "/items/%ld", id_of(made.body));
  snprintf(needle, sizeof needle, "\"id\":%ld,\"name\":\"widget/one\"", id_of(made.body));
  expect("GET /items/{id}", "GET", path, NULL, 200, needle);
  expect("GET /items", "GET", "/items?limit=100&offset=0", NULL, 200, "\"name\":\"widget/one\"");
  expect("GET /items defaults", "GET", "/items", NULL, 200, "\"limit\":20,\"offset\":0}");
  expect("past the end", "GET", "/items?offset=100000", NULL, 200, "{\"items\":[],\"limit\":20,\"offset\":100000}");
  http_result_free(&made);
}

static void test_body_validation(void) { /* C2 */
  char body[512], wide[160];
  memset(wide, 0, sizeof wide);
  for (int i = 0; i < 64; i++) memcpy(wide + 2 * i, "\xc3\xa9", 2); /* 64 two-byte characters: valid */
  snprintf(body, sizeof body, "{\"name\":\"%s\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}",
           "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" /* 65 */);
  expect("both fields named", "POST", "/items", body, 422,
         "\"fields\":[{\"field\":\"name\",\"message\":\"must be a string of 1-64 characters\"},"
         "{\"field\":\"tags\",\"message\":\"must be a list of at most 5 strings\"}]");
  expect("a non-string tag", "POST", "/items", "{\"name\":\"\",\"tags\":[1]}", 422, "\"field\":\"tags\"");
  expect("a non-string name", "POST", "/items", "{\"name\":5}", 422, "\"field\":\"name\"");
  expect("malformed JSON", "POST", "/items", "{\"name\":", 422, "\"field\":\"body\",\"message\":\"malformed JSON\"");
  expect("not an object", "POST", "/items", "[1]", 422, "\"field\":\"body\",\"message\":\"must be a JSON object\"");
  snprintf(body, sizeof body, "{\"name\":\"%s\"}", wide);
  expect("64 two-byte characters, no tags", "POST", "/items", body, 201, "\"tags\":[]");
  expect("null tags are no tags", "POST", "/items", "{\"name\":\"n\",\"tags\":null}", 201, "\"tags\":[]");
}

static void test_query_and_id_validation(void) { /* C2 */
  expect("limit 0", "GET", "/items?limit=0", NULL, 422, "\"field\":\"limit\",\"message\":\"must be between 1 and 100\"");
  expect("limit 101", "GET", "/items?limit=101", NULL, 422, "\"field\":\"limit\"");
  expect("limit abc", "GET", "/items?limit=abc", NULL, 422, "\"field\":\"limit\",\"message\":\"must be an integer\"");
  expect("offset -1", "GET", "/items?offset=-1", NULL, 422,
         "\"field\":\"offset\",\"message\":\"must be between 0 and 2147483647\"");
  expect("id abc", "GET", "/items/abc", NULL, 422, "\"field\":\"id\",\"message\":\"must be a positive integer\"");
  expect("id 0", "GET", "/items/0", NULL, 422, "\"field\":\"id\"");
}

static void test_error_envelope(void) { /* C3 */
  http_result r;
  call("GET", "/items/999999", "X-Request-ID: rid-404\r\n", NULL, &r);
  check(r.status == 404 && contains(r.body, "{\"error\":{\"code\":\"not_found\",\"message\":\"item 999999 not found\","
                                            "\"request_id\":\"rid-404\"}}"),
        "unknown id: %d %s", r.status, r.body);
  http_result_free(&r);
  expect("unknown route", "GET", "/nope", NULL, 404, "\"code\":\"not_found\",\"message\":\"no route for GET /nope\"");
  expect("wrong method", "POST", "/health", "x", 404, "no route for POST /health");
  call("GET", "/boom", "X-Request-ID: rid-500\r\n", NULL, &r);
  check(r.status == 500 && contains(r.body, "{\"error\":{\"code\":\"internal\",\"message\":\"internal error\","
                                            "\"request_id\":\"rid-500\"}}"),
        "boom: %d %s", r.status, r.body);
  check(!contains(r.body, "secret"), "the 500 body hides the detail: %s", r.body);
  http_result_free(&r);
  check(logged("\"event\":\"unhandled_error\",\"request_id\":\"rid-500\""), "the 500 is logged");
  check(logged("secret detail"), "the log keeps the detail");
}

static void test_request_id_and_access_log(void) { /* C4 */
  http_result r;
  char v[128];
  call("GET", "/health", "X-Request-ID: abc-123\r\n", NULL, &r);
  check(strcmp(http_header(&r, "X-Request-ID", v, sizeof v), "abc-123") == 0, "a sent id is echoed: %s", v);
  http_result_free(&r);
  call("GET", "/health", NULL, NULL, &r);
  http_header(&r, "X-Request-ID", v, sizeof v);
  int hex = strlen(v) == 32;
  for (const char *c = v; *c; c++) hex = hex && ((*c >= '0' && *c <= '9') || (*c >= 'a' && *c <= 'f'));
  check(hex, "a missing id is generated as 32 hex: %s", v);
  http_result_free(&r);
  check(logged("{\"method\":\"GET\",\"path\":\"/health\",\"status\":200,\"request_id\":\"abc-123\",\"duration_ms\":"),
        "one access line, in the shared order");
}

static void test_route_metrics(void) { /* C5 */
  http_result r;
  call("GET", "/items/424242", NULL, NULL, &r);
  http_result_free(&r);
  call("GET", "/metrics", NULL, NULL, &r);
  check(contains(r.body, "http_requests_total{route=\"/items/{id}\",status=\"404\"}"),
        "a 404 counts under the route template: %s", r.body);
  check(contains(r.body, "http_requests_total{route=\"unmatched\",status=\"404\"}"), "unmatched routes");
  check(contains(r.body, "http_request_duration_seconds_bucket{route=\"/items/{id}\",le=\"+Inf\"}"),
        "a latency histogram per route");
  check(contains(r.body, "http_request_duration_seconds_count{route=\"/items/{id}\"}"), "histogram count");
  http_result_free(&r);
}

static void test_config_refusals(void) { /* C6 */
  golden_settings s;
  char err[GOLDEN_ERR] = "";
  unsetenv("GOLDEN_GREETING");
  unsetenv("PORT");
  check(golden_settings_from_env(&s, err, sizeof err) == 0 && strcmp(s.greeting, "hello, weyland") == 0 &&
            s.port == 8080,
        "the defaults: %s %u", s.greeting, s.port);
  setenv("GOLDEN_GREETING", "  ", 1);
  check(golden_settings_from_env(&s, err, sizeof err) == -1 && strcmp(err, GOLDEN_EMPTY_GREETING) == 0,
        "a blank greeting is refused: %s", err);
  unsetenv("GOLDEN_GREETING");
  setenv("PORT", "99999", 1);
  check(golden_settings_from_env(&s, err, sizeof err) == -1 && strcmp(err, GOLDEN_BAD_PORT) == 0,
        "a bad port is refused: %s", err);
  unsetenv("PORT");
  setenv("GOLDEN_DATABASE_URL", "postgresql://db/golden", 1);
  golden_store *st = golden_store_from_env(err, sizeof err);
  check(st == NULL && strcmp(err, GOLDEN_WITHOUT_BACKENDS " (missing: postgres)") == 0,
        "a configured backend this build lacks is refused: %s", err);
  unsetenv("GOLDEN_DATABASE_URL");
  st = golden_store_from_env(err, sizeof err);
  check(st != NULL, "memory is the default");
  if (st) st->destroy(st);
}

static void test_injected_store(void) { /* C7 */
  http_result r;
  call("POST", "/items", NULL, "{\"name\":\"straight to the store\"}", &r);
  http_result_free(&r);
  golden_item *items = NULL;
  size_t n = 0;
  char err[GOLDEN_ERR];
  int found = 0;
  if (rt.store->list(rt.store, 100, 0, &items, &n, err, sizeof err) == 0)
    for (size_t i = 0; i < n; i++) found = found || strcmp(items[i].name, "straight to the store") == 0;
  golden_items_free(items, n);
  check(found, "the handler writes to the store it was built with");
}

static void test_ready_follows_lifecycle(void) { /* C8 readiness (the signal and the drain: the process tests) */
  golden_runtime_draining(&rt);
  http_result r;
  call("GET", "/ready", "X-Request-ID: rid-503\r\n", NULL, &r);
  check(r.status == 503 && contains(r.body, "{\"error\":{\"code\":\"not_ready\",\"message\":\"the service is starting\","
                                            "\"request_id\":\"rid-503\"}}"),
        "draining: %d %s", r.status, r.body);
  http_result_free(&r);
  pthread_mutex_lock(&rt.lock);
  rt.ready = 1;
  pthread_mutex_unlock(&rt.lock);
  expect("ready again", "GET", "/ready", NULL, 200, "ready");
}

static void test_json_strings(void) {
  gbuf b;
  gbuf_init(&b);
  golden_json_string(&b, "a\"b\\c/d\n\t\x01");
  check(strcmp(b.data, "\"a\\\"b\\\\c/d\\n\\t\\u0001\"") == 0, "escapes: %s", b.data);
  gbuf_free(&b);
  check(golden_char_length("h\xc3\xa9") == 2, "UTF-8 characters");
}

/* ── the server as a process ──────────────────────────────────────────────────────────────────────────────────── */
#define WORK "/tmp/golden-c-process-tests"

static char *slurp(const char *path) {
  FILE *f = fopen(path, "r");
  gbuf b;
  gbuf_init(&b);
  if (f) {
    char chunk[1024];
    size_t n;
    while ((n = fread(chunk, 1, sizeof chunk, f)) > 0) gbuf_addn(&b, chunk, n);
    fclose(f);
  }
  return b.data;
}

static unsigned short free_port(void) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in a = {.sin_family = AF_INET};
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t len = sizeof a;
  bind(fd, (struct sockaddr *)&a, sizeof a);
  getsockname(fd, (struct sockaddr *)&a, &len);
  close(fd);
  return ntohs(a.sin_port);
}

/* Starts the server with "NAME=value" settings, its output in log; returns its pid. */
static pid_t spawn(const char *log, char *const settings[]) {
  pid_t pid = fork();
  if (pid == 0) {
    for (int i = 0; settings && settings[i]; i++) putenv(settings[i]);
    int fd = open(log, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    dup2(fd, 1);
    dup2(fd, 2);
    execl(GOLDEN_SERVER_PATH, GOLDEN_SERVER_PATH, (char *)NULL);
    _exit(127);
  }
  return pid;
}

static int exit_code(pid_t pid) {
  int status = 0;
  for (int i = 0; i < 300; i++) { /* 30 s at most: a hung server is a failure, never a hung suite */
    if (waitpid(pid, &status, WNOHANG) == pid) return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    usleep(100000);
  }
  kill(pid, SIGKILL);
  waitpid(pid, &status, 0);
  return -2;
}

static int wait_for(const char *path, const char *needle) {
  for (int i = 0; i < 200; i++) {
    char *text = slurp(path);
    int found = needle ? contains(text, needle) : access(path, F_OK) == 0;
    free(text);
    if (found) return 1;
    usleep(50000);
  }
  return 0;
}

static void test_refuses_bad_configuration(void) { /* C6 */
  char *empty[] = {"GOLDEN_GREETING=", NULL};
  int code = exit_code(spawn(WORK "/refusal.log", empty));
  char *log = slurp(WORK "/refusal.log");
  check(code == 1, "an empty greeting exits 1: %d %s", code, log);
  check(contains(log, "{\"event\":\"startup_refused\",\"error\":\"GOLDEN_GREETING must not be empty\"}"),
        "and says why: %s", log);
  free(log);
  char *db[] = {"GOLDEN_DATABASE_URL=postgresql://db/golden", NULL};
  code = exit_code(spawn(WORK "/refusal.log", db));
  log = slurp(WORK "/refusal.log");
  check(code == 1 && contains(log, "(missing: postgres)"), "a backend this build lacks exits 1 and names it: %d %s",
        code, log);
  free(log);
}

static void test_stops_on_sigterm(void) { /* C8 */
  char port_setting[32];
  unsigned short p = free_port();
  snprintf(port_setting, sizeof port_setting, "PORT=%u", p);
  char *settings[] = {port_setting, NULL};
  pid_t pid = spawn(WORK "/stop.log", settings);
  check(wait_for(WORK "/stop.log", "\"event\":\"started\""), "it starts");
  http_result r;
  check(http_call(p, "GET", "/health", NULL, NULL, &r) == 0 && contains(r.body, "ok"), "it serves");
  http_result_free(&r);
  kill(pid, SIGTERM);
  int code = exit_code(pid);
  char *log = slurp(WORK "/stop.log");
  check(code == 0, "SIGTERM exits 0: %d %s", code, log);
  check(contains(log, "{\"event\":\"store_closed\"}"), "the store closes: %s", log);
  free(log);
}

struct slow_call {
  unsigned short port;
  http_result result;
  int rc;
};

static void *slow_call(void *arg) {
  struct slow_call *c = arg;
  c->rc = http_call(c->port, "GET", "/slow", NULL, NULL, &c->result);
  return NULL;
}

static void test_drains_in_flight(void) { /* C8: a request in flight when SIGTERM arrives completes first */
  char port_setting[32];
  struct slow_call c = {.port = free_port()};
  snprintf(port_setting, sizeof port_setting, "PORT=%u", c.port);
  mkdir(WORK "/gate", 0755);
  char *settings[] = {port_setting, "GOLDEN_TEST_ROUTES=1", "GOLDEN_SLOW_GATE=" WORK "/gate", NULL};
  pid_t pid = spawn(WORK "/drain.log", settings);
  check(wait_for(WORK "/drain.log", "\"event\":\"started\""), "it starts");
  pthread_t t;
  pthread_create(&t, NULL, slow_call, &c);
  check(wait_for(WORK "/gate/entered", NULL), "the slow request is in flight");
  kill(pid, SIGTERM);
  usleep(500000);
  char *log = slurp(WORK "/drain.log");
  check(!contains(log, "store_closed"), "the store stays open while a request is in flight: %s", log);
  free(log);
  fclose(fopen(WORK "/gate/release", "w"));
  pthread_join(t, NULL);
  check(c.rc == 0 && c.result.status == 200 && contains(c.result.body, "{\"done\":true}"),
        "the in-flight request completes: rc %d, %d %s", c.rc, c.result.status, c.result.body ? c.result.body : "");
  if (c.rc == 0) http_result_free(&c.result);
  int code = exit_code(pid);
  log = slurp(WORK "/drain.log");
  check(code == 0, "then exits 0: %d %s", code, log);
  const char *slow = strstr(log, "\"path\":\"/slow\"");
  const char *closed = strstr(log, "store_closed");
  check(slow && closed && closed > slow, "the store closes after the request is answered: %s", log);
  free(log);
}

int main(int argc, char **argv) {
  int selfcheck = argc > 1 && strcmp(argv[1], "--selfcheck") == 0;
  signal(SIGPIPE, SIG_IGN);
  gbuf_init(&captured);
  golden_settings settings = {.greeting = "hi from the tests", .port = 0};
  golden_runtime_init(&rt, &settings, golden_memory_store_new());
  rt.log = capture;
  rt.test_routes = 1;
  char err[GOLDEN_ERR];
  if (golden_runtime_open(&rt, err, sizeof err) != 0) {
    printf("FAIL: the store does not open: %s\n", err);
    return 1;
  }
  struct MHD_Daemon *d = golden_serve(&rt, 0, &port);
  if (d == NULL) {
    printf("FAIL: libmicrohttpd does not start\n");
    return 1;
  }
  test_minimal_routes();
  test_create_get_list();
  test_body_validation();
  test_query_and_id_validation();
  test_error_envelope();
  test_request_id_and_access_log();
  test_route_metrics();
  test_config_refusals();
  test_injected_store();
  test_ready_follows_lifecycle();
  test_json_strings();
  golden_drain_and_stop(&rt, d);
  golden_runtime_close(&rt);
  rt.store->destroy(rt.store);
  golden_runtime_destroy(&rt);

  if (system("rm -rf " WORK) != 0) printf("note: could not clear " WORK "\n");
  mkdir(WORK, 0755);
  test_refuses_bad_configuration();
  test_stops_on_sigterm();
  test_drains_in_flight();

  if (selfcheck) /* the deliberate failure: proves the lane propagates one */
    check(0, "selfcheck: the golden-path c lane must surface this failure (exit non-zero)");
  printf("%s: %d checks, %d failed\n", failures ? "FAILED" : "OK", checks, failures);
  return failures ? 1 : 0;
}
