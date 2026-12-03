# The process (B268): startup refusal (C6), the store opens before serving, and the graceful stop (C8).
#
# R's runtime cannot drain on a signal: SIGTERM ends the process, and SIGINT interrupts whatever R code is running, so
# an in-flight request is cut off (probed: a 500, or the connection dropped). run.sh (the image's CMD) therefore turns
# SIGTERM into a stop file, and this loop checks for it between httpuv service calls. R is single-threaded, so a
# request in flight always finishes before the loop looks again; then the loop flushes what is queued, stops the
# server and closes the store.
main <- function(env = as.list(Sys.getenv())) {
  rt <- tryCatch(runtime_from_env(env), error = function(e) {
    cat(to_json(list(event = "startup_refused", error = conditionMessage(e))), "\n", sep = "", file = stderr())
    quit(save = "no", status = 1)
  })
  tracing_start(rt, env)
  rt$test_routes <- identical(env_get(env, "GOLDEN_TEST_ROUTES", ""), "1")
  pr <- build_router(rt)
  runtime_open(rt)
  stop_file <- env_get(env, "GOLDEN_STOP_FILE", "")
  port <- as.integer(env_get(env, "PORT", "8080"))
  server <- httpuv::startServer("0.0.0.0", port, list(call = function(req) golden_call(rt, req)))
  write_line(rt, to_json(list(event = "started", service = SERVICE_NAME)))
  while (!(nzchar(stop_file) && file.exists(stop_file))) httpuv::service(100)
  runtime_draining(rt)
  for (i in 1:10) httpuv::service(20)   # send what is already answered
  httpuv::stopServer(server)
  runtime_close(rt)
  write_line(rt, '{"event":"store_closed"}')
  tracing_shutdown(rt)
  invisible(NULL)
}
