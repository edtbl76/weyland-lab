/* Golden path - C / libmicrohttpd, deep contract v2 (B268). Everything but main(): the settings (C6), the ItemStore
 * (C7), the HTTP rules (C2, C3, C4), the metrics (C5), the runtime and the handler (C1), and the libmicrohttpd glue that
 * serves it. golden_handle() is free of libmicrohttpd, so the tests call it directly as well as over HTTP. */
#ifndef GOLDEN_H
#define GOLDEN_H

#include <pthread.h>
#include <stddef.h>

#define GOLDEN_SERVICE_NAME "golden-c-libmicrohttpd"
#define GOLDEN_ERR 256

/* ── a growable string ─────────────────────────────────────────────────────────────────────────────────────────── */
typedef struct {
  char *data;
  size_t len, cap;
} gbuf;

void gbuf_init(gbuf *b);
void gbuf_addn(gbuf *b, const char *s, size_t n);
void gbuf_add(gbuf *b, const char *s);
void gbuf_printf(gbuf *b, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
void gbuf_free(gbuf *b);

/* ── C6: configuration, read and validated once at startup ─────────────────────────────────────────────────────── */
#define GOLDEN_DEFAULT_GREETING "hello, weyland"
#define GOLDEN_EMPTY_GREETING "GOLDEN_GREETING must not be empty"
#define GOLDEN_BAD_PORT "PORT must be an integer between 1 and 65535"

typedef struct {
  char greeting[1024];
  unsigned short port;
} golden_settings;

/* 0, or -1 with the reason in err (the server prints it and exits 1). */
int golden_settings_from_env(golden_settings *out, char *err, size_t errlen);

/* ── C7: the ItemStore, an interface; memory is the default ───────────────────────────────────────────────────── */
typedef struct {
  long id;
  char *name;
  char **tags;
  size_t ntags;
} golden_item;

void golden_item_free(golden_item *item);
void golden_items_free(golden_item *items, size_t n);

/* Every operation returns 0 (get: 1 found, 0 not found), or -1 with the reason in err. */
typedef struct golden_store golden_store;
struct golden_store {
  int (*open)(golden_store *s, char *err, size_t errlen);
  void (*close)(golden_store *s);
  int (*create)(golden_store *s, const char *name, char *const *tags, size_t ntags, golden_item *out, char *err,
                size_t errlen);
  int (*get)(golden_store *s, long id, golden_item *out, char *err, size_t errlen);
  int (*list)(golden_store *s, long limit, long offset, golden_item **out, size_t *n, char *err, size_t errlen);
  void (*destroy)(golden_store *s);
};

golden_store *golden_memory_store_new(void);
int golden_memory_store_is_closed(golden_store *s);

/* The Postgres store lives in integration/ (this code + libpq), which registers it; the image's build never carries
 * one, and a configured GOLDEN_DATABASE_URL is then a startup failure, never a silent fallback to memory. */
#define GOLDEN_WITHOUT_BACKENDS "GOLDEN_DATABASE_URL is set but this build has no Postgres store"
typedef golden_store *(*golden_postgres_factory)(const char *url);
void golden_register_postgres_store(golden_postgres_factory make);
const char *golden_missing_backends(void);
/* The store GOLDEN_DATABASE_URL asks for, or NULL with the reason in err. */
golden_store *golden_store_from_env(char *err, size_t errlen);

/* ── C2, C3, C4: the HTTP rules ────────────────────────────────────────────────────────────────────────────────── */
#define GOLDEN_MAX_FIELDS 4
typedef struct {
  char field[32];
  char message[96];
} golden_field;

typedef struct {
  int status; /* 0: no problem */
  char code[32];
  char message[256];
  golden_field fields[GOLDEN_MAX_FIELDS];
  int nfields;
} golden_problem;

void golden_add_field(golden_problem *p, const char *field, const char *message); /* the 422 validation_failed */
void golden_set_problem(golden_problem *p, int status, const char *code, const char *message);

void golden_json_string(gbuf *b, const char *s); /* s as a JSON string literal: ", \ and controls escaped */
void golden_envelope(gbuf *b, const golden_problem *p, const char *request_id);
char *golden_request_id(const char *sent); /* the one sent, or a new 32-hex one; the caller frees it */
void golden_access_line(gbuf *b, const char *method, const char *path, int status, const char *request_id, double ms);
/* raw NULL: absent, the fallback; else an integer in [low, high] or a 422 naming it */
long golden_int_param(const char *raw, const char *name, long fallback, long low, long high, golden_problem *p);
long golden_item_id(const char *raw, golden_problem *p); /* a positive integer or a 422 naming it */
/* 0 with *name and *tags set (the caller frees them), or -1 with the failing fields in p */
int golden_item_body(const char *raw, size_t len, char **name, char ***tags, size_t *ntags, golden_problem *p);
size_t golden_char_length(const char *s); /* UTF-8 characters, not bytes */
void golden_item_json(gbuf *b, const golden_item *item);

/* ── C5: the metrics ───────────────────────────────────────────────────────────────────────────────────────────── */
typedef struct golden_metrics golden_metrics;
golden_metrics *golden_metrics_new(void);
void golden_metrics_free(golden_metrics *m);
void golden_metrics_hit_hello(golden_metrics *m);
void golden_metrics_observe(golden_metrics *m, const char *route, int status, double seconds);
void golden_metrics_render(golden_metrics *m, gbuf *out);

/* ── the runtime (C7) and the handler (C1) ─────────────────────────────────────────────────────────────────────── */
typedef void (*golden_log_fn)(void *ctx, const char *line);
void golden_stdout_log(void *ctx, const char *line); /* one line to stdout, serialised */

typedef struct {
  golden_settings settings;
  golden_store *store;
  golden_metrics *metrics;
  golden_log_fn log;
  void *log_ctx;
  int test_routes; /* GOLDEN_TEST_ROUTES=1: /boom and /slow, for the tests */
  pthread_mutex_t lock;
  int ready, in_flight;
} golden_runtime;

void golden_runtime_init(golden_runtime *rt, const golden_settings *settings, golden_store *store);
void golden_runtime_destroy(golden_runtime *rt);
int golden_runtime_open(golden_runtime *rt, char *err, size_t errlen); /* C8: the store opens, then ready */
void golden_runtime_draining(golden_runtime *rt);                       /* C8: /ready answers 503 */
void golden_runtime_close(golden_runtime *rt);
int golden_runtime_is_ready(golden_runtime *rt);
int golden_runtime_in_flight(golden_runtime *rt);

typedef struct {
  int status;
  const char *content_type;
  gbuf body;
  char *request_id;
} golden_response;

typedef const char *(*golden_query_fn)(void *ctx, const char *name); /* NULL when absent */

/* One request through the routes (C1) and the middleware around them (C3, C4, C5). */
void golden_handle(golden_runtime *rt, const char *method, const char *path, golden_query_fn query, void *query_ctx,
                   const char *sent_request_id, const char *body, size_t body_len, golden_response *out);
void golden_response_free(golden_response *r);

/* ── libmicrohttpd ─────────────────────────────────────────────────────────────────────────────────────────────── */
struct MHD_Daemon;
/* Serves rt on port (0: any free one, written to *bound), one thread per connection; NULL when it cannot start. */
struct MHD_Daemon *golden_serve(golden_runtime *rt, unsigned short port, unsigned short *bound);
/* C8: stop accepting, wait until no request is in flight, then stop the daemon. */
void golden_drain_and_stop(golden_runtime *rt, struct MHD_Daemon *daemon);

#endif
