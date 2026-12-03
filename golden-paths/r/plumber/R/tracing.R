# C11: OpenTelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set (otel is the API, otelsdk the exporter):
# one server span per request, named "METHOD route-template" with the HTTP attributes. Unset: no tracer at all. B268.
tracing_start <- function(rt, env = as.list(Sys.getenv())) {
  if (!nzchar(env_get(env, "OTEL_EXPORTER_OTLP_ENDPOINT", ""))) return(invisible(NULL))
  if (!requireNamespace("otelsdk", quietly = TRUE)) {
    stop("OTEL_EXPORTER_OTLP_ENDPOINT is set but otelsdk is not installed", call. = FALSE)
  }
  # otel picks its exporter from the environment when the first tracer is made
  Sys.setenv(OTEL_TRACES_EXPORTER = "http", OTEL_SERVICE_NAME = env_get(env, "OTEL_SERVICE_NAME", SERVICE_NAME))
  rt$tracer <- otel::get_tracer(SERVICE_NAME)
  invisible(rt$tracer)
}

span_start <- function(rt, method) {
  if (is.null(rt$tracer)) return(NULL)
  rt$tracer$start_span(method, options = list(kind = "server"))
}

span_end <- function(span, method, route, status) {
  if (is.null(span)) return(invisible(NULL))
  span$update_name(paste(method, route))
  span$set_attributes(list(http.request.method = method, http.route = route,
                           http.response.status_code = as.integer(status)))
  if (status >= 500) span$set_status("error")
  span$end()
}

tracing_shutdown <- function(rt) {
  if (!is.null(rt$tracer)) otel::get_default_tracer_provider()$flush()
  invisible(NULL)
}
