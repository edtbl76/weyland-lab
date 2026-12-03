/* One connection per store, used by one thread at a time (libmicrohttpd serves each connection on its own thread, and
 * a libpq connection is not thread-safe). Every result's status is checked: a failure is an error, never a pass. */
#include "pgstore.h"

#include <cjson/cJSON.h>
#include <libpq-fe.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ITEMS_TABLE                                                       \
  "CREATE TABLE IF NOT EXISTS items ("                                    \
  " id BIGSERIAL PRIMARY KEY,"                                            \
  " name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),"       \
  " tags TEXT[] NOT NULL DEFAULT '{}')"
/* every row as id, name and the tags as a JSON array (a text[] literal would need its own parsing) */
#define COLUMNS "id, name, array_to_json(tags)::text"

typedef struct {
  golden_store base;
  char *url;
  PGconn *conn;
  pthread_mutex_t lock;
} pg_store;

/* the result when it has the wanted status, else NULL with the reason in err (and the result cleared) */
static PGresult *checked(PGconn *conn, PGresult *r, ExecStatusType want, const char *what, char *err, size_t errlen) {
  if (r != NULL && PQresultStatus(r) == want) return r;
  snprintf(err, errlen, "%s: %s", what, r ? PQresultErrorMessage(r) : PQerrorMessage(conn));
  PQclear(r);
  return NULL;
}

static int run(PGconn *conn, const char *sql, char *err, size_t errlen) {
  PGresult *r = checked(conn, PQexec(conn, sql), PGRES_COMMAND_OK, sql, err, errlen);
  if (r == NULL) return -1;
  PQclear(r);
  return 0;
}

static int to_item(PGresult *r, int row, golden_item *out, char *err, size_t errlen) {
  memset(out, 0, sizeof *out);
  out->id = strtol(PQgetvalue(r, row, 0), NULL, 10);
  out->name = strdup(PQgetvalue(r, row, 1));
  cJSON *tags = cJSON_Parse(PQgetvalue(r, row, 2));
  if (!cJSON_IsArray(tags)) {
    snprintf(err, errlen, "tags are not a JSON array: %s", PQgetvalue(r, row, 2));
    cJSON_Delete(tags);
    golden_item_free(out);
    return -1;
  }
  out->ntags = (size_t)cJSON_GetArraySize(tags);
  out->tags = calloc(out->ntags ? out->ntags : 1, sizeof *out->tags);
  size_t i = 0;
  const cJSON *t = NULL;
  cJSON_ArrayForEach(t, tags) { out->tags[i++] = strdup(cJSON_IsString(t) ? t->valuestring : ""); }
  cJSON_Delete(tags);
  return 0;
}

/* Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
 * one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). */
static int pg_open(golden_store *s, char *err, size_t errlen) {
  pg_store *p = (pg_store *)s;
  p->conn = PQconnectdb(p->url);
  if (PQstatus(p->conn) != CONNECTION_OK) {
    snprintf(err, errlen, "connect: %s", PQerrorMessage(p->conn));
    PQfinish(p->conn);
    p->conn = NULL;
    return -1;
  }
  char lock[96];
  snprintf(lock, sizeof lock, "SELECT pg_advisory_xact_lock(%lld)", PGSTORE_MIGRATION_LOCK);
  PGresult *r;
  if (run(p->conn, "BEGIN", err, errlen) != 0 ||
      run(p->conn, "SET LOCAL client_min_messages TO warning", err, errlen) != 0 ||
      (r = checked(p->conn, PQexec(p->conn, lock), PGRES_TUPLES_OK, "the migration lock", err, errlen)) == NULL) {
    PQclear(PQexec(p->conn, "ROLLBACK"));
    return -1;
  }
  PQclear(r);
  if (run(p->conn, ITEMS_TABLE, err, errlen) != 0 || run(p->conn, "COMMIT", err, errlen) != 0) {
    PQclear(PQexec(p->conn, "ROLLBACK"));
    return -1;
  }
  return 0;
}

static void pg_close(golden_store *s) {
  pg_store *p = (pg_store *)s;
  if (p->conn) PQfinish(p->conn);
  p->conn = NULL;
}

static int pg_create(golden_store *s, const char *name, char *const *tags, size_t ntags, golden_item *out, char *err,
                     size_t errlen) {
  pg_store *p = (pg_store *)s;
  cJSON *arr = cJSON_CreateArray();
  for (size_t i = 0; i < ntags; i++) cJSON_AddItemToArray(arr, cJSON_CreateString(tags[i]));
  char *json = cJSON_PrintUnformatted(arr);
  cJSON_Delete(arr);
  const char *params[2] = {name, json};
  pthread_mutex_lock(&p->lock);
  PGresult *r = checked(p->conn,
                        PQexecParams(p->conn,
                                     "INSERT INTO items (name, tags) VALUES ($1, ARRAY(SELECT "
                                     "json_array_elements_text($2::json))) RETURNING " COLUMNS,
                                     2, NULL, params, NULL, NULL, 0),
                        PGRES_TUPLES_OK, "INSERT INTO items", err, errlen);
  pthread_mutex_unlock(&p->lock);
  free(json);
  if (r == NULL) return -1;
  int rc = PQntuples(r) == 1 ? to_item(r, 0, out, err, errlen) : (snprintf(err, errlen, "INSERT returned no row"), -1);
  PQclear(r);
  return rc;
}

static int pg_get(golden_store *s, long id, golden_item *out, char *err, size_t errlen) {
  pg_store *p = (pg_store *)s;
  char idtext[32];
  snprintf(idtext, sizeof idtext, "%ld", id);
  const char *params[1] = {idtext};
  pthread_mutex_lock(&p->lock);
  PGresult *r = checked(p->conn,
                        PQexecParams(p->conn, "SELECT " COLUMNS " FROM items WHERE id = $1", 1, NULL, params, NULL,
                                     NULL, 0),
                        PGRES_TUPLES_OK, "SELECT an item", err, errlen);
  pthread_mutex_unlock(&p->lock);
  if (r == NULL) return -1;
  int rc = PQntuples(r) == 0 ? 0 : (to_item(r, 0, out, err, errlen) == 0 ? 1 : -1);
  PQclear(r);
  return rc;
}

static int pg_list(golden_store *s, long limit, long offset, golden_item **out, size_t *n, char *err, size_t errlen) {
  pg_store *p = (pg_store *)s;
  char lim[32], off[32];
  snprintf(lim, sizeof lim, "%ld", limit);
  snprintf(off, sizeof off, "%ld", offset);
  const char *params[2] = {lim, off};
  pthread_mutex_lock(&p->lock);
  PGresult *r = checked(p->conn,
                        PQexecParams(p->conn, "SELECT " COLUMNS " FROM items ORDER BY id LIMIT $1 OFFSET $2", 2, NULL,
                                     params, NULL, NULL, 0),
                        PGRES_TUPLES_OK, "SELECT items", err, errlen);
  pthread_mutex_unlock(&p->lock);
  if (r == NULL) return -1;
  *n = (size_t)PQntuples(r);
  *out = calloc(*n ? *n : 1, sizeof **out);
  for (size_t i = 0; i < *n; i++)
    if (to_item(r, (int)i, &(*out)[i], err, errlen) != 0) {
      golden_items_free(*out, i);
      *out = NULL;
      *n = 0;
      PQclear(r);
      return -1;
    }
  PQclear(r);
  return 0;
}

static void pg_destroy(golden_store *s) {
  pg_store *p = (pg_store *)s;
  pg_close(s);
  pthread_mutex_destroy(&p->lock);
  free(p->url);
  free(p);
}

golden_store *pgstore_new(const char *url) {
  pg_store *p = calloc(1, sizeof *p);
  if (p == NULL) abort();
  p->base = (golden_store){pg_open, pg_close, pg_create, pg_get, pg_list, pg_destroy};
  p->url = strdup(url);
  pthread_mutex_init(&p->lock, NULL);
  return &p->base;
}
