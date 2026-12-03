/* C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (the format is a few
 * lines). Locked: every libmicrohttpd connection thread records into it. */
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"

#define BUCKETS 11
static const double bounds[BUCKETS] = {0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0};
static const char *const labels[BUCKETS] = {"0.005", "0.01", "0.025", "0.05", "0.1", "0.25",
                                            "0.5",   "1.0",  "2.5",   "5.0",  "10.0"};

#define MAX_ROUTES 16
#define MAX_STATUSES 8

typedef struct {
  char route[32];
  int statuses[MAX_STATUSES], counts[MAX_STATUSES], nstatuses;
  long buckets[BUCKETS], count;
  double sum;
} route_metrics;

struct golden_metrics {
  pthread_mutex_t lock;
  long hello;
  route_metrics routes[MAX_ROUTES];
  int nroutes;
};

golden_metrics *golden_metrics_new(void) {
  golden_metrics *m = calloc(1, sizeof *m);
  if (m == NULL) abort();
  pthread_mutex_init(&m->lock, NULL);
  return m;
}

void golden_metrics_free(golden_metrics *m) {
  pthread_mutex_destroy(&m->lock);
  free(m);
}

void golden_metrics_hit_hello(golden_metrics *m) {
  pthread_mutex_lock(&m->lock);
  m->hello++;
  pthread_mutex_unlock(&m->lock);
}

void golden_metrics_observe(golden_metrics *m, const char *route, int status, double seconds) {
  pthread_mutex_lock(&m->lock);
  route_metrics *r = NULL;
  for (int i = 0; i < m->nroutes && r == NULL; i++)
    if (strcmp(m->routes[i].route, route) == 0) r = &m->routes[i];
  if (r == NULL && m->nroutes < MAX_ROUTES) { /* the route table is fixed, so the label set is bounded */
    r = &m->routes[m->nroutes++];
    strncpy(r->route, route, sizeof r->route - 1);
  }
  if (r != NULL) {
    int s = 0;
    while (s < r->nstatuses && r->statuses[s] != status) s++;
    if (s == r->nstatuses && s < MAX_STATUSES) r->statuses[r->nstatuses++] = status;
    if (s < r->nstatuses) r->counts[s]++;
    for (int b = 0; b < BUCKETS; b++)
      if (seconds <= bounds[b]) r->buckets[b]++;
    r->sum += seconds;
    r->count++;
  }
  pthread_mutex_unlock(&m->lock);
}

static int by_route(const void *a, const void *b) {
  return strcmp(((const route_metrics *)a)->route, ((const route_metrics *)b)->route);
}

void golden_metrics_render(golden_metrics *m, gbuf *out) {
  pthread_mutex_lock(&m->lock);
  route_metrics sorted[MAX_ROUTES];
  memcpy(sorted, m->routes, sizeof sorted);
  int n = m->nroutes;
  long hello = m->hello;
  pthread_mutex_unlock(&m->lock);
  qsort(sorted, (size_t)n, sizeof sorted[0], by_route);

  gbuf_add(out, "# HELP golden_hello_requests_total Calls to the demo /hello endpoint\n"
                "# TYPE golden_hello_requests_total counter\n");
  gbuf_printf(out, "golden_hello_requests_total %ld\n", hello);
  gbuf_add(out, "# HELP http_requests_total HTTP requests by route template and status\n"
                "# TYPE http_requests_total counter\n");
  for (int i = 0; i < n; i++) {
    route_metrics *r = &sorted[i];
    for (int a = 1; a < r->nstatuses; a++) /* statuses in order (an insertion sort: a route has a few) */
      for (int b = a; b > 0 && r->statuses[b - 1] > r->statuses[b]; b--) {
        int st = r->statuses[b], ct = r->counts[b];
        r->statuses[b] = r->statuses[b - 1];
        r->counts[b] = r->counts[b - 1];
        r->statuses[b - 1] = st;
        r->counts[b - 1] = ct;
      }
    for (int s = 0; s < r->nstatuses; s++)
      gbuf_printf(out, "http_requests_total{route=\"%s\",status=\"%d\"} %d\n", r->route, r->statuses[s],
                  r->counts[s]);
  }
  gbuf_add(out, "# HELP http_request_duration_seconds HTTP request latency by route template\n"
                "# TYPE http_request_duration_seconds histogram\n");
  for (int i = 0; i < n; i++) {
    route_metrics *r = &sorted[i];
    for (int b = 0; b < BUCKETS; b++)
      gbuf_printf(out, "http_request_duration_seconds_bucket{route=\"%s\",le=\"%s\"} %ld\n", r->route, labels[b],
                  r->buckets[b]);
    gbuf_printf(out, "http_request_duration_seconds_bucket{route=\"%s\",le=\"+Inf\"} %ld\n", r->route, r->count);
    gbuf_printf(out, "http_request_duration_seconds_sum{route=\"%s\"} %.6f\n", r->route, r->sum);
    gbuf_printf(out, "http_request_duration_seconds_count{route=\"%s\"} %ld\n", r->route, r->count);
  }
}
