# C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B268.
SERVICE_NAME <- "golden-r-plumber"
DEFAULT_GREETING <- "hello, weyland"
EMPTY_GREETING <- "GOLDEN_GREETING must not be empty"

# One value from an env list (as.list(Sys.getenv()) or a test's list), with a default when absent.
env_get <- function(env, name, default = "") {
  value <- env[[name]]
  if (is.null(value)) default else value
}

settings_from_env <- function(env = as.list(Sys.getenv())) {
  greeting <- env_get(env, "GOLDEN_GREETING", DEFAULT_GREETING)
  if (!nzchar(trimws(greeting))) stop(EMPTY_GREETING, call. = FALSE)
  list(greeting = greeting)
}
