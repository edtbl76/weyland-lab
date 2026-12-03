/* A small HTTP/1.1 client over a raw socket (Connection: close): enough for the tests and the integration tier, so
 * neither needs libcurl. */
#ifndef HTTP_CLIENT_H
#define HTTP_CLIENT_H

#include <stddef.h>

typedef struct {
  int status;
  char *headers; /* the raw header block */
  char *body;
} http_result;

/* 0, or -1 when it could not connect or the answer was not HTTP. extra_headers: "Name: value\r\n" lines, or NULL. */
int http_call(unsigned short port, const char *method, const char *path, const char *extra_headers, const char *body,
              http_result *out);
/* The value of header name (case-insensitive) in buf, or "" when absent. */
const char *http_header(const http_result *r, const char *name, char *buf, size_t n);
void http_result_free(http_result *r);

#endif
