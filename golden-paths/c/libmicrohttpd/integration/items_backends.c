/* The integration tier's TAP program (B268), run by scripts/ci/golden-integration.sh c against a real Postgres: the
 * migration lock, a store that survives a reopen, eight replicas opening at once, and the service's own handler on
 * Postgres. Exit 0 only when every check held. */
#include <libpq-fe.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"
#include "http_client.h"
#include "pgstore.h"

static int number, failed;

static void ok(int cond, const char *name, const char *fmt, ...) {
  printf("%s %d - %s\n", cond ? "ok" : "not ok", ++number, name);
  if (!cond) {
    failed++;
    va_list ap;
    va_start(ap, fmt);
    printf("# ");
    vprintf(fmt, ap);
    printf("\n");
    va_end(ap);
  }
  fflush(stdout);
}

static const char *database;

static golden_store *store_of(const char *url, char *err, size_t errlen) {
  setenv("GOLDEN_DATABASE_URL", url, 1);
  return golden_store_from_env(err, errlen);
}

/* ── eight replicas at once ───────────────────────────────────────────────────────────────────────────────────── */
static char race_url[1024];
static pthread_mutex_t errors_lock = PTHREAD_MUTEX_INITIALIZER;
static gbuf errors;

static void *opener(void *arg) {
  (void)arg;
  char err[GOLDEN_ERR] = "";
  golden_store *s = pgstore_new(race_url);
  if (s->open(s, err, sizeof err) != 0) {
    pthread_mutex_lock(&errors_lock);
    gbuf_add(&errors, err);
    gbuf_add(&errors, "; ");
    pthread_mutex_unlock(&errors_lock);
  }
  s->destroy(s);
  return NULL;
}

static int admin(PGconn *conn, const char *sql, char *err, size_t errlen) {
  PGresult *r = PQexec(conn, sql);
  int good = r && PQresultStatus(r) == PGRES_COMMAND_OK;
  if (!good) snprintf(err, errlen, "%s: %s", sql, r ? PQresultErrorMessage(r) : PQerrorMessage(conn));
  PQclear(r);
  return good ? 0 : -1;
}

static void quiet(void *ctx, const char *line) {
  (void)ctx;
  (void)line;
}

/* One call to the service on a NEW runtime over a NEW Postgres store. */
static int through_the_service(const char *method, const char *path, const char *body, http_result *r, char *err,
                               size_t errlen) {
  golden_settings settings = {.greeting = "hello, weyland"};
  golden_store *store = store_of(database, err, errlen);
  if (store == NULL) return -1;
  golden_runtime rt;
  golden_runtime_init(&rt, &settings, store);
  rt.log = quiet;
  if (golden_runtime_open(&rt, err, errlen) != 0) return -1;
  unsigned short port = 0;
  struct MHD_Daemon *d = golden_serve(&rt, 0, &port);
  int rc = d ? http_call(port, method, path, NULL, body, r) : -1;
  if (d) golden_drain_and_stop(&rt, d);
  golden_runtime_close(&rt);
  store->destroy(store);
  golden_runtime_destroy(&rt);
  if (rc != 0) snprintf(err, errlen, "no HTTP answer");
  return rc;
}

int main(void) {
  database = getenv("GOLDEN_DATABASE_URL");
  if (database == NULL || *database == '\0') {
    printf("Bail out! integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is never "
           "'passed')\n");
    return 1;
  }
  database = strdup(database);
  golden_register_postgres_store(pgstore_new);
  char err[GOLDEN_ERR] = "";

  /* the shared decimal form, parsed at run time (a comparison of two literals would be decided by the compiler) */
  volatile const char *shared = "113728257549678";
  ok(strtoll((const char *)shared, NULL, 10) == PGSTORE_MIGRATION_LOCK,
     "the migration takes the same advisory lock as every other ecosystem", "%lld", PGSTORE_MIGRATION_LOCK);

  {
    char *tags[] = {"x"};
    golden_item made = {0}, got = {0};
    golden_store *a = store_of(database, err, sizeof err), *b = NULL;
    int good = a && a->open(a, err, sizeof err) == 0 && a->create(a, "pg-item", tags, 1, &made, err, sizeof err) == 0 &&
               (b = store_of(database, err, sizeof err)) != NULL && b->open(b, err, sizeof err) == 0 &&
               b->get(b, made.id, &got, err, sizeof err) == 1 && got.id == made.id &&
               strcmp(got.name, "pg-item") == 0 && got.ntags == 1 && strcmp(got.tags[0], "x") == 0;
    ok(good, "Postgres stores items across a reopen", "%s", err);
    golden_item_free(&made);
    golden_item_free(&got);
    if (a) a->destroy(a);
    if (b) b->destroy(b);
  }

  /* Replicas open the store at the same moment: proven on a database of its own (the race starts from no table),
   * eight opens at once, each on its own connection and thread. CREATE TABLE IF NOT EXISTS alone fails one opener
   * (23505 / 42P07); the advisory lock serialises them. */
  {
    PGconn *conn = PQconnectdb(database);
    gbuf_init(&errors);
    const char *slash = strrchr(database, '/');
    snprintf(race_url, sizeof race_url, "%.*sgolden_race_c", (int)(slash - database + 1), database);
    /* a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first */
    int good = PQstatus(conn) == CONNECTION_OK && admin(conn, "SET client_min_messages TO warning", err, sizeof err) == 0 &&
               admin(conn, "DROP DATABASE IF EXISTS golden_race_c WITH (FORCE)", err, sizeof err) == 0 &&
               admin(conn, "CREATE DATABASE golden_race_c", err, sizeof err) == 0;
    if (good) {
      pthread_t threads[8];
      for (int i = 0; i < 8; i++) pthread_create(&threads[i], NULL, opener, NULL);
      for (int i = 0; i < 8; i++) pthread_join(threads[i], NULL);
      good = errors.len == 0 && admin(conn, "DROP DATABASE IF EXISTS golden_race_c WITH (FORCE)", err, sizeof err) == 0;
    } else if (PQstatus(conn) != CONNECTION_OK) {
      snprintf(err, sizeof err, "connect: %s", PQerrorMessage(conn));
    }
    ok(good, "concurrent opens migrate the table once", "%s%s", errors.data, err);
    gbuf_free(&errors);
    PQfinish(conn);
  }

  /* This path's own handler on Postgres: an item created through it is read back through a NEW runtime on a NEW store,
   * so the handler is on the database, not on memory. */
  {
    http_result made = {0}, got = {0};
    char path[64] = "";
    int good = through_the_service("POST", "/items", "{\"name\":\"api-postgres\",\"tags\":[\"it\"]}", &made, err,
                                   sizeof err) == 0 &&
               made.status == 201;
    if (good) {
      const char *id = strstr(made.body, "\"id\":");
      snprintf(path, sizeof path, "/items/%ld", id ? atol(id + 5) : 0L);
      good = through_the_service("GET", path, NULL, &got, err, sizeof err) == 0 && got.status == 200 &&
             strcmp(got.body, made.body) == 0 && strstr(got.body, "\"name\":\"api-postgres\"") != NULL;
    }
    ok(good, "the handler on Postgres", "created %s, read back %s %s", made.body ? made.body : "",
       got.body ? got.body : "", err);
    if (made.headers) http_result_free(&made);
    if (got.headers) http_result_free(&got);
  }

  printf("1..%d\n", number);
  return failed ? 1 : 0;
}
