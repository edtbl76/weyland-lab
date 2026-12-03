# C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (R's Prometheus clients
# are thin; the format is a few lines). B268.
BUCKETS <- c(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10)

new_metrics <- function() {
  m <- new.env()
  m$hello <- 0L
  m$requests <- list()   # a count per route and status (the key joins them with a tab)
  m$latency <- list()    # a histogram per route: its buckets, sum and count
  m
}

hit_hello <- function(m) m$hello <- m$hello + 1L

# One request under its route template ("unmatched" when no route matched).
observe_request <- function(m, route, status, seconds) {
  key <- paste(route, status, sep = "\t")
  m$requests[[key]] <- (if (is.null(m$requests[[key]])) 0L else m$requests[[key]]) + 1L
  h <- m$latency[[route]]
  if (is.null(h)) h <- list(buckets = integer(length(BUCKETS)), sum = 0, count = 0L)
  h$buckets <- h$buckets + as.integer(seconds <= BUCKETS)
  h$sum <- h$sum + seconds
  h$count <- h$count + 1L
  m$latency[[route]] <- h
}

render_metrics <- function(m) {
  out <- c("# HELP golden_hello_requests_total Calls to the demo /hello endpoint",
           "# TYPE golden_hello_requests_total counter", paste0("golden_hello_requests_total ", m$hello),
           "# HELP http_requests_total HTTP requests by route template and status",
           "# TYPE http_requests_total counter")
  for (key in sort(names(m$requests))) {
    parts <- strsplit(key, "\t", fixed = TRUE)[[1]]
    out <- c(out, sprintf('http_requests_total{route="%s",status="%s"} %d', parts[1], parts[2], m$requests[[key]]))
  }
  out <- c(out, "# HELP http_request_duration_seconds HTTP request latency by route template",
           "# TYPE http_request_duration_seconds histogram")
  for (route in sort(names(m$latency))) {
    h <- m$latency[[route]]
    out <- c(out,
             sprintf('http_request_duration_seconds_bucket{route="%s",le="%s"} %d', route, format(BUCKETS), h$buckets),
             sprintf('http_request_duration_seconds_bucket{route="%s",le="+Inf"} %d', route, h$count),
             sprintf('http_request_duration_seconds_sum{route="%s"} %s', route, format(h$sum, digits = 15)),
             sprintf('http_request_duration_seconds_count{route="%s"} %d', route, h$count))
  }
  paste0(paste(out, collapse = "\n"), "\n")
}
