#include "http_client.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

int http_call(unsigned short port, const char *method, const char *path, const char *extra_headers, const char *body,
              http_result *out) {
  memset(out, 0, sizeof *out);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0) return -1;
  struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons(port)};
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) {
    close(fd);
    return -1;
  }
  size_t blen = body ? strlen(body) : 0;
  char head[2048];
  int hlen = snprintf(head, sizeof head,
                      "%s %s HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n%s%s%zu\r\n\r\n", method, path,
                      extra_headers ? extra_headers : "", body ? "Content-Type: application/json\r\nContent-Length: " : "Content-Length: ",
                      blen);
  if (write(fd, head, (size_t)hlen) != hlen || (blen && write(fd, body, blen) != (ssize_t)blen)) {
    close(fd);
    return -1;
  }
  size_t cap = 4096, len = 0;
  char *all = malloc(cap);
  for (;;) {
    if (all == NULL) break;
    if (len + 1024 > cap) {
      char *bigger = realloc(all, cap * 2);
      if (bigger == NULL) { /* out of memory: no answer, never a truncated one */
        free(all);
        all = NULL;
        break;
      }
      all = bigger;
      cap *= 2;
    }
    ssize_t n = read(fd, all + len, cap - len - 1);
    if (n <= 0) break;
    len += (size_t)n;
  }
  close(fd);
  if (all == NULL) return -1;
  all[len] = '\0';
  char *end = strstr(all, "\r\n\r\n");
  if (strncmp(all, "HTTP/1.", 7) != 0 || end == NULL) {
    free(all);
    return -1;
  }
  out->status = atoi(all + 9);
  *end = '\0';
  out->headers = all;
  out->body = strdup(end + 4);
  return 0;
}

const char *http_header(const http_result *r, const char *name, char *buf, size_t n) {
  buf[0] = '\0';
  size_t nl = strlen(name);
  for (const char *line = r->headers; line && *line;) {
    const char *next = strstr(line, "\r\n");
    if (strncasecmp(line, name, nl) == 0 && line[nl] == ':') {
      const char *v = line + nl + 1;
      while (*v == ' ') v++;
      size_t vl = next ? (size_t)(next - v) : strlen(v);
      if (vl >= n) vl = n - 1;
      memcpy(buf, v, vl);
      buf[vl] = '\0';
      return buf;
    }
    line = next ? next + 2 : NULL;
  }
  return buf;
}

void http_result_free(http_result *r) {
  free(r->headers);
  free(r->body);
  r->headers = r->body = NULL;
}
