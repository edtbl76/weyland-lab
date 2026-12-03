# The router (B268): plumber, built with the runtime it serves (C7); its error handler and 404 handler do C3.
# golden_call wraps it for every request (the function httpuv calls, and the tests): C4, C5, C11's span, and the 405
# plumber renders itself. A wrapper, not plumber's hooks: handlers return the response object, so plumber skips its
# serialize step and the hooks around it never see the final status. The route template for C5 is the matched
# endpoint's path, written the way every ecosystem labels it ("/items/{id}", not plumber's "/items/<id>").
item_json <- function(i) list(id = i$id, name = i$name, tags = as.list(i$tags))

endpoint_template <- function(pr, req) {
  for (e in pr$endpoints[["__no-preempt__"]]) {
    if (req$REQUEST_METHOD %in% e$verbs && e$matchesPath(req$PATH_INFO)) {
      return(gsub("<([^>:]+)(:[^>]*)?>", "{\\1}", e$path))
    }
  }
  "unmatched"
}

build_router <- function(rt) {
  pr <- plumber::pr()
  pr$handle("GET", "/health", function(req, res) respond(res, 200L, list(status = "ok")))
  pr$handle("GET", "/ready", function(req, res) {
    if (!isTRUE(rt$ready)) stop(not_ready())
    respond(res, 200L, list(status = "ready"))
  })
  pr$handle("GET", "/hello", function(req, res) {
    hit_hello(rt$metrics)
    respond(res, 200L, list(service = SERVICE_NAME, message = rt$settings$greeting))
  })
  pr$handle("GET", "/metrics", function(req, res) {
    res$setHeader("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
    res$body <- render_metrics(rt$metrics)
    res
  })
  pr$handle("GET", "/items", function(req, res) {
    query <- req$argsQuery
    limit <- int_param(query, "limit", 20L, 1L, 100L)
    offset <- int_param(query, "offset", 0L, 0L, .Machine$integer.max)
    respond(res, 200L, list(items = lapply(rt$store$list(limit, offset), item_json), limit = limit, offset = offset))
  })
  # parsers = none at all: the handler validates the raw body itself (plumber's JSON parser would turn malformed JSON
  # into a 500 before C2 sees it)
  pr$handle("POST", "/items", function(req, res) {
    body <- item_body(rawToChar(req$bodyRaw))
    respond(res, 201L, item_json(rt$store$create(body$name, body$tags)))
  }, parsers = character())
  pr$handle("GET", "/items/<id>", function(req, res, id) {
    n <- item_id(id)
    found <- rt$store$get(n)
    if (is.null(found)) stop(not_found(sprintf("item %d not found", n)))
    respond(res, 200L, item_json(found))
  })
  # C10: plumber's own OpenAPI document
  pr$handle("GET", "/openapi.json", function(req, res) {
    res$setHeader("Content-Type", "application/json")
    res$body <- to_json(pr$getApiSpec())
    res
  })
  # the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
  pr$handle("GET", "/boom", function(req, res) {
    if (!isTRUE(rt$test_routes)) stop(not_found("no route for GET /boom"))
    stop("secret detail")
  })
  pr$handle("GET", "/slow", function(req, res) {
    if (!isTRUE(rt$test_routes)) stop(not_found("no route for GET /slow"))
    gate <- Sys.getenv("GOLDEN_SLOW_GATE")
    file.create(file.path(gate, "entered"))
    while (!file.exists(file.path(gate, "release"))) Sys.sleep(0.05)
    respond(res, 200L, list(done = TRUE))
  })

  pr$setErrorHandler(function(req, res, err) {
    if (inherits(err, "golden_api_error")) return(envelope(res, err, req$golden_rid))
    write_line(rt, to_json(list(event = "unhandled_error", request_id = req$golden_rid, error = conditionMessage(err))))
    envelope(res, internal(), req$golden_rid)
  })
  pr$set404Handler(function(req, res) {
    envelope(res, not_found(sprintf("no route for %s %s", req$REQUEST_METHOD, req$PATH_INFO)), req$golden_rid)
  })
  rt$router <- pr
  pr
}

# One request through the router: X-Request-ID, the access line, the metrics and the span (C4, C5, C11).
golden_call <- function(rt, req) {
  started <- proc.time()[["elapsed"]]
  rid <- request_id(req$HTTP_X_REQUEST_ID)
  req$golden_rid <- rid
  span <- span_start(rt, req$REQUEST_METHOD)
  out <- rt$router$call(req)
  if (identical(as.integer(out$status), 405L)) {   # plumber renders it itself: the envelope here too
    e <- method_not_allowed()
    out <- list(status = e$status, headers = list("Content-Type" = "application/json"),
                body = to_json(list(error = list(code = e$code, message = e$message, request_id = rid))))
  }
  out$headers[["X-Request-ID"]] <- rid
  took <- proc.time()[["elapsed"]] - started
  route <- endpoint_template(rt$router, req)
  observe_request(rt$metrics, route, out$status, took)
  write_line(rt, access_line(req$REQUEST_METHOD, req$PATH_INFO, out$status, rid, took))
  span_end(span, req$REQUEST_METHOD, route, out$status)
  out
}
