/* The HTTP-side rules: the error envelope (C3), the request id and the access-log line (C4), the query, id and body
 * rules (C2). A rule that fails fills in a golden_problem; the handler answers it as the envelope. */
#include <cjson/cJSON.h>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"

void golden_set_problem(golden_problem *p, int status, const char *code, const char *message) {
  p->status = status;
  snprintf(p->code, sizeof p->code, "%s", code);
  snprintf(p->message, sizeof p->message, "%s", message);
}

void golden_add_field(golden_problem *p, const char *field, const char *message) {
  golden_set_problem(p, 422, "validation_failed", "the request is invalid");
  if (p->nfields == GOLDEN_MAX_FIELDS) return;
  snprintf(p->fields[p->nfields].field, sizeof p->fields[0].field, "%s", field);
  snprintf(p->fields[p->nfields].message, sizeof p->fields[0].message, "%s", message);
  p->nfields++;
}

void golden_json_string(gbuf *b, const char *s) {
  gbuf_add(b, "\"");
  for (const unsigned char *c = (const unsigned char *)s; *c; c++) {
    switch (*c) {
      case '"': gbuf_add(b, "\\\""); break;
      case '\\': gbuf_add(b, "\\\\"); break;
      case '\n': gbuf_add(b, "\\n"); break;
      case '\r': gbuf_add(b, "\\r"); break;
      case '\t': gbuf_add(b, "\\t"); break;
      default:
        if (*c < 0x20) gbuf_printf(b, "\\u%04x", *c);
        else gbuf_addn(b, (const char *)c, 1);
    }
  }
  gbuf_add(b, "\"");
}

void golden_envelope(gbuf *b, const golden_problem *p, const char *request_id) {
  gbuf_add(b, "{\"error\":{\"code\":");
  golden_json_string(b, p->code);
  gbuf_add(b, ",\"message\":");
  golden_json_string(b, p->message);
  gbuf_add(b, ",\"request_id\":");
  golden_json_string(b, request_id);
  if (p->nfields > 0) {
    gbuf_add(b, ",\"fields\":[");
    for (int i = 0; i < p->nfields; i++) {
      gbuf_add(b, i ? ",{\"field\":" : "{\"field\":");
      golden_json_string(b, p->fields[i].field);
      gbuf_add(b, ",\"message\":");
      golden_json_string(b, p->fields[i].message);
      gbuf_add(b, "}");
    }
    gbuf_add(b, "]");
  }
  gbuf_add(b, "}}");
}

char *golden_request_id(const char *sent) {
  if (sent && *sent) return strdup(sent);
  unsigned char bytes[16];
  FILE *f = fopen("/dev/urandom", "rb");
  if (f == NULL || fread(bytes, 1, sizeof bytes, f) != sizeof bytes) abort(); /* no randomness: never a fixed id */
  fclose(f);
  char *id = malloc(33);
  for (int i = 0; i < 16; i++) snprintf(id + 2 * i, 3, "%02x", bytes[i]);
  return id;
}

void golden_access_line(gbuf *b, const char *method, const char *path, int status, const char *request_id,
                        double ms) {
  gbuf_add(b, "{\"method\":");
  golden_json_string(b, method);
  gbuf_add(b, ",\"path\":");
  golden_json_string(b, path);
  gbuf_printf(b, ",\"status\":%d,\"request_id\":", status);
  golden_json_string(b, request_id);
  gbuf_printf(b, ",\"duration_ms\":%.3f}", ms);
}

static int all_digits(const char *s) {
  for (; *s; s++)
    if (!isdigit((unsigned char)*s)) return 0;
  return 1;
}

long golden_int_param(const char *raw, const char *name, long fallback, long low, long high, golden_problem *p) {
  if (raw == NULL) return fallback;
  const char *digits = raw[0] == '-' ? raw + 1 : raw;
  size_t n = strlen(digits);
  if (n < 1 || n > 9 || !all_digits(digits)) {
    golden_add_field(p, name, "must be an integer");
    return fallback;
  }
  long value = strtol(raw, NULL, 10);
  if (value < low || value > high) {
    char message[96];
    snprintf(message, sizeof message, "must be between %ld and %ld", low, high);
    golden_add_field(p, name, message);
    return fallback;
  }
  return value;
}

long golden_item_id(const char *raw, golden_problem *p) {
  size_t n = strlen(raw);
  long id = n >= 1 && n <= 9 && all_digits(raw) ? strtol(raw, NULL, 10) : 0;
  if (id < 1) golden_add_field(p, "id", "must be a positive integer");
  return id;
}

size_t golden_char_length(const char *s) {
  size_t n = 0;
  for (const unsigned char *c = (const unsigned char *)s; *c; c++) n += (*c & 0xC0) != 0x80; /* not a continuation */
  return n;
}

int golden_item_body(const char *raw, size_t len, char **name, char ***tags, size_t *ntags, golden_problem *p) {
  *name = NULL;
  *tags = NULL;
  *ntags = 0;
  cJSON *doc = cJSON_ParseWithLength(raw, len);
  if (doc == NULL) {
    golden_add_field(p, "body", "malformed JSON");
    return -1;
  }
  if (!cJSON_IsObject(doc)) {
    cJSON_Delete(doc);
    golden_add_field(p, "body", "must be a JSON object");
    return -1;
  }
  const cJSON *n = cJSON_GetObjectItemCaseSensitive(doc, "name");
  const cJSON *t = cJSON_GetObjectItemCaseSensitive(doc, "tags");
  int name_good = cJSON_IsString(n) && golden_char_length(n->valuestring) >= 1 &&
                  golden_char_length(n->valuestring) <= 64;
  int tags_good = t == NULL || cJSON_IsNull(t);
  if (cJSON_IsArray(t)) {
    tags_good = cJSON_GetArraySize(t) <= 5;
    const cJSON *e;
    cJSON_ArrayForEach(e, t) tags_good = tags_good && cJSON_IsString(e);
  }
  if (!name_good) golden_add_field(p, "name", "must be a string of 1-64 characters");
  if (!tags_good) golden_add_field(p, "tags", "must be a list of at most 5 strings");
  if (name_good && tags_good) {
    *name = strdup(n->valuestring);
    *ntags = cJSON_IsArray(t) ? (size_t)cJSON_GetArraySize(t) : 0;
    *tags = calloc(*ntags ? *ntags : 1, sizeof **tags);
    if (cJSON_IsArray(t)) {
      size_t i = 0;
      const cJSON *e = NULL;
      cJSON_ArrayForEach(e, t) { (*tags)[i++] = strdup(e->valuestring); }
    }
  }
  cJSON_Delete(doc);
  return name_good && tags_good ? 0 : -1;
}

void golden_item_json(gbuf *b, const golden_item *item) {
  gbuf_printf(b, "{\"id\":%ld,\"name\":", item->id);
  golden_json_string(b, item->name);
  gbuf_add(b, ",\"tags\":[");
  for (size_t i = 0; i < item->ntags; i++) {
    if (i) gbuf_add(b, ",");
    golden_json_string(b, item->tags[i]);
  }
  gbuf_add(b, "]}");
}
