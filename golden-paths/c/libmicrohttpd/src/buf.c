#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"

void gbuf_init(gbuf *b) {
  b->cap = 256;
  b->len = 0;
  b->data = malloc(b->cap);
  if (b->data == NULL) abort();
  b->data[0] = '\0';
}

static void grow(gbuf *b, size_t extra) {
  if (b->len + extra + 1 <= b->cap) return;
  while (b->len + extra + 1 > b->cap) b->cap *= 2;
  b->data = realloc(b->data, b->cap);
  if (b->data == NULL) abort();
}

void gbuf_addn(gbuf *b, const char *s, size_t n) {
  grow(b, n);
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
}

void gbuf_add(gbuf *b, const char *s) { gbuf_addn(b, s, strlen(s)); }

void gbuf_printf(gbuf *b, const char *fmt, ...) {
  va_list ap, again;
  va_start(ap, fmt);
  va_copy(again, ap);
  int n = vsnprintf(NULL, 0, fmt, ap);
  va_end(ap);
  if (n > 0) {
    grow(b, (size_t)n);
    vsnprintf(b->data + b->len, (size_t)n + 1, fmt, again);
    b->len += (size_t)n;
  }
  va_end(again);
}

void gbuf_free(gbuf *b) {
  free(b->data);
  b->data = NULL;
  b->len = b->cap = 0;
}
