/* C7: the in-memory ItemStore (the default) and the registry that the integration tier adds Postgres to. */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"

void golden_item_free(golden_item *item) {
  free(item->name);
  for (size_t i = 0; i < item->ntags; i++) free(item->tags[i]);
  free(item->tags);
  memset(item, 0, sizeof *item);
}

void golden_items_free(golden_item *items, size_t n) {
  for (size_t i = 0; i < n; i++) golden_item_free(&items[i]);
  free(items);
}

static void copy_item(golden_item *to, long id, const char *name, char *const *tags, size_t ntags) {
  to->id = id;
  to->name = strdup(name);
  to->ntags = ntags;
  to->tags = calloc(ntags ? ntags : 1, sizeof *to->tags);
  for (size_t i = 0; i < ntags; i++) to->tags[i] = strdup(tags[i]);
}

typedef struct {
  golden_store base;
  pthread_mutex_t lock; /* libmicrohttpd serves each connection on its own thread */
  golden_item *items;
  size_t n, cap;
  int closed;
} memory_store;

static int mem_open(golden_store *s, char *err, size_t errlen) {
  (void)err;
  (void)errlen;
  memory_store *m = (memory_store *)s;
  pthread_mutex_lock(&m->lock);
  m->closed = 0;
  pthread_mutex_unlock(&m->lock);
  return 0;
}

static void mem_close(golden_store *s) {
  memory_store *m = (memory_store *)s;
  pthread_mutex_lock(&m->lock);
  m->closed = 1;
  pthread_mutex_unlock(&m->lock);
}

static int mem_create(golden_store *s, const char *name, char *const *tags, size_t ntags, golden_item *out, char *err,
                      size_t errlen) {
  (void)err;
  (void)errlen;
  memory_store *m = (memory_store *)s;
  pthread_mutex_lock(&m->lock);
  if (m->n == m->cap) {
    m->cap = m->cap ? m->cap * 2 : 16;
    m->items = realloc(m->items, m->cap * sizeof *m->items);
    if (m->items == NULL) abort();
  }
  copy_item(&m->items[m->n], (long)m->n + 1, name, tags, ntags);
  copy_item(out, m->items[m->n].id, name, tags, ntags);
  m->n++;
  pthread_mutex_unlock(&m->lock);
  return 0;
}

static int mem_get(golden_store *s, long id, golden_item *out, char *err, size_t errlen) {
  (void)err;
  (void)errlen;
  memory_store *m = (memory_store *)s;
  pthread_mutex_lock(&m->lock);
  int found = id >= 1 && (size_t)id <= m->n;
  if (found) {
    const golden_item *it = &m->items[id - 1];
    copy_item(out, it->id, it->name, it->tags, it->ntags);
  }
  pthread_mutex_unlock(&m->lock);
  return found;
}

static int mem_list(golden_store *s, long limit, long offset, golden_item **out, size_t *n, char *err,
                    size_t errlen) {
  (void)err;
  (void)errlen;
  memory_store *m = (memory_store *)s;
  pthread_mutex_lock(&m->lock);
  size_t from = (size_t)offset < m->n ? (size_t)offset : m->n;
  size_t to = from + (size_t)limit < m->n ? from + (size_t)limit : m->n;
  *n = to - from;
  *out = calloc(*n ? *n : 1, sizeof **out);
  for (size_t i = from; i < to; i++)
    copy_item(&(*out)[i - from], m->items[i].id, m->items[i].name, m->items[i].tags, m->items[i].ntags);
  pthread_mutex_unlock(&m->lock);
  return 0;
}

static void mem_destroy(golden_store *s) {
  memory_store *m = (memory_store *)s;
  for (size_t i = 0; i < m->n; i++) golden_item_free(&m->items[i]);
  free(m->items);
  pthread_mutex_destroy(&m->lock);
  free(m);
}

golden_store *golden_memory_store_new(void) {
  memory_store *m = calloc(1, sizeof *m);
  if (m == NULL) abort();
  m->base = (golden_store){mem_open, mem_close, mem_create, mem_get, mem_list, mem_destroy};
  pthread_mutex_init(&m->lock, NULL);
  return &m->base;
}

int golden_memory_store_is_closed(golden_store *s) {
  memory_store *m = (memory_store *)s;
  pthread_mutex_lock(&m->lock);
  int closed = m->closed;
  pthread_mutex_unlock(&m->lock);
  return closed;
}

static golden_postgres_factory postgres;

void golden_register_postgres_store(golden_postgres_factory make) { postgres = make; }

const char *golden_missing_backends(void) { return postgres ? "" : "postgres"; }

golden_store *golden_store_from_env(char *err, size_t errlen) {
  const char *url = getenv("GOLDEN_DATABASE_URL");
  if (url == NULL || *url == '\0') return golden_memory_store_new();
  if (postgres == NULL) {
    snprintf(err, errlen, "%s (missing: %s)", GOLDEN_WITHOUT_BACKENDS, golden_missing_backends());
    return NULL;
  }
  golden_store *s = postgres(url);
  if (s == NULL) snprintf(err, errlen, "GOLDEN_DATABASE_URL is not a usable Postgres URL");
  return s;
}
