/* C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "golden.h"

int golden_settings_from_env(golden_settings *out, char *err, size_t errlen) {
  const char *greeting = getenv("GOLDEN_GREETING");
  if (greeting == NULL) greeting = GOLDEN_DEFAULT_GREETING;
  int blank = 1;
  for (const char *c = greeting; *c; c++) blank = blank && isspace((unsigned char)*c);
  if (blank || strlen(greeting) >= sizeof out->greeting) {
    snprintf(err, errlen, "%s", GOLDEN_EMPTY_GREETING);
    return -1;
  }
  snprintf(out->greeting, sizeof out->greeting, "%s", greeting);

  const char *port = getenv("PORT");
  if (port == NULL) port = "8080";
  size_t n = strlen(port);
  int digits = n >= 1 && n <= 5;
  for (const char *c = port; *c; c++) digits = digits && isdigit((unsigned char)*c);
  long value = digits ? strtol(port, NULL, 10) : 0;
  if (value < 1 || value > 65535) {
    snprintf(err, errlen, "%s", GOLDEN_BAD_PORT);
    return -1;
  }
  out->port = (unsigned short)value;
  return 0;
}
