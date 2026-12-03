# The runtime (C7): settings, the store, the metrics, readiness, the log and the tracer. main() builds one from the env
# and the router reads it; the tests build their own. B268.
stdout_line <- function(line) {
  cat(line, "\n", sep = "")
  flush(stdout())
}

new_runtime <- function(settings, store, log = stdout_line) {
  rt <- new.env()
  rt$settings <- settings
  rt$store <- store
  rt$metrics <- new_metrics()
  rt$ready <- FALSE
  rt$log <- log
  rt$test_routes <- FALSE
  rt$tracer <- NULL
  rt
}

# C6 + C7 from the env: refuses a bad configuration before anything serves.
runtime_from_env <- function(env = as.list(Sys.getenv())) new_runtime(settings_from_env(env), store_from_env(env))

write_line <- function(rt, line) rt$log(line)
runtime_open <- function(rt) {          # C8: the store opens, then ready
  rt$store$open()
  rt$ready <- TRUE
  invisible(rt)
}
runtime_draining <- function(rt) rt$ready <- FALSE   # C8: the stop has begun
runtime_close <- function(rt) {
  rt$ready <- FALSE
  rt$store$close()
  invisible(rt)
}
