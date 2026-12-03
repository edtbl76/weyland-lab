# Deep contract v2 (B268), in-process: the minimal contract and C1-C8 + C10, one test per row, through the REAL router
# (`golden_call` around plumber's `pr$call`: the function httpuv calls for every request), each test on a freshly
# built runtime (store, settings, metrics, captured log). The server run for real is test-process.R.
library(testthat)

if (!exists("build_router")) {
  hit <- Find(file.exists, c(file.path("..", "plumber.R"), "plumber.R",
                             file.path("golden-paths", "r", "plumber", "plumber.R")))
  if (is.null(hit)) stop("test-contract.R: cannot locate plumber.R")
  source(hit, chdir = TRUE)
}

# A fresh runtime and its router, with the log captured.
fresh <- function(env = list(), store = memory_store()) {
  lines <- character()
  rt <- new_runtime(settings_from_env(env), store, log = function(line) lines <<- c(lines, line))
  rt$test_routes <- TRUE
  runtime_open(rt)
  list(rt = rt, pr = build_router(rt), lines = function() lines)
}

# A Rook request environment, as httpuv hands one to the router.
rook_req <- function(method, path, body = "", rid = NULL) {
  parts <- strsplit(path, "?", fixed = TRUE)[[1]]
  raw <- charToRaw(body)
  input <- new.env()
  input$read <- function(l = -1L) raw
  input$read_lines <- function() if (length(raw)) strsplit(rawToChar(raw), "\n", fixed = TRUE)[[1]] else character()
  input$rewind <- function() invisible(0L)
  req <- new.env()
  req$REQUEST_METHOD <- method
  req$PATH_INFO <- parts[1]
  req$QUERY_STRING <- if (length(parts) > 1) paste0("?", parts[2]) else ""
  req$rook.input <- input
  if (!is.null(rid)) req$HTTP_X_REQUEST_ID <- rid
  req
}

# One request through golden_call (what httpuv calls): status, the decoded body (NULL when not JSON), the headers, the
# raw body.
call <- function(app, method, path, body = "", rid = NULL) {
  res <- golden_call(app$rt, rook_req(method, path, body, rid))
  raw <- if (is.raw(res$body)) rawToChar(res$body) else paste(as.character(res$body), collapse = "")
  decoded <- tryCatch(jsonlite::fromJSON(raw, simplifyVector = FALSE), error = function(e) NULL)
  list(status = res$status, body = decoded, headers = res$headers, raw = raw)
}
code_of <- function(r) r$body$error$code
names_field <- function(r, f) {
  any(vapply(r$body$error$fields %||% list(), function(x) identical(x$field, f), logical(1)))   # base R's %||% (4.4+)
}

test_that("the minimal contract: /health, /hello and /metrics", {
  app <- fresh()
  r <- call(app, "GET", "/health")
  expect_equal(list(r$status, r$body), list(200L, list(status = "ok")))
  r <- call(app, "GET", "/hello")
  expect_equal(r$body, list(service = "golden-r-plumber", message = "hello, weyland"))
  expect_equal(SERVICE_NAME, "golden-r-plumber")
  expect_match(call(app, "GET", "/metrics")$raw, "\ngolden_hello_requests_total 1\n", fixed = TRUE)
})

test_that("C1: create, get and list", {
  app <- fresh()
  made <- call(app, "POST", "/items", '{"name":"widget","tags":["a"]}')
  expect_equal(list(made$status, made$body), list(201L, list(id = 1L, name = "widget", tags = list("a"))))
  expect_equal(call(app, "GET", "/items/1")$body, made$body)
  expect_equal(call(app, "GET", "/items")$body, list(items = list(made$body), limit = 20L, offset = 0L))
})

test_that("C1: limit and offset page the list", {
  app <- fresh()
  for (n in c("a", "b", "c")) call(app, "POST", "/items", jsonlite::toJSON(list(name = n), auto_unbox = TRUE))
  r <- call(app, "GET", "/items?limit=1&offset=1")
  expect_equal(length(r$body$items), 1L)
  expect_equal(list(r$body$items[[1]]$id, r$body$items[[1]]$name), list(2L, "b"))
  expect_equal(list(r$body$limit, r$body$offset), list(1L, 1L))
  expect_match(r$raw, '"tags":[]', fixed = TRUE)
})

test_that("C2: an invalid body is a 422 naming the field", {
  app <- fresh()
  cases <- list(c('{"name":""}', "name"), c(sprintf('{"name":"%s"}', strrep("x", 65)), "name"),
                c('{"tags":[]}', "name"),
                c('{"name":"ok","tags":["1","2","3","4","5","6"]}', "tags"), c('{"name":"ok","tags":[1]}', "tags"),
                c('{"name":"ok","tags":"not-a-list"}', "tags"), c('{"name":1}', "name"), c("[1]", "body"))
  for (case in cases) {
    r <- call(app, "POST", "/items", case[1])
    expect_equal(list(r$status, code_of(r), names_field(r, case[2])), list(422L, "validation_failed", TRUE),
                 info = case[1])
  }
  # 64 characters, not bytes: a multi-byte name at the limit is valid
  expect_equal(call(app, "POST", "/items", sprintf('{"name":"%s"}', strrep("é", 64)))$status, 201L)
})

test_that("C2: an invalid query or id is a 422 naming it", {
  app <- fresh()
  for (case in list(c("/items?limit=0", "limit"), c("/items?limit=101", "limit"), c("/items?offset=-1", "offset"),
                    c("/items?limit=x", "limit"), c("/items/abc", "id"), c("/items/0", "id"))) {
    r <- call(app, "GET", case[1])
    expect_equal(list(r$status, names_field(r, case[2])), list(422L, TRUE), info = case[1])
  }
})

test_that("C2: malformed JSON is a 422", {
  app <- fresh()
  r <- call(app, "POST", "/items", '{"name":')
  expect_equal(list(r$status, code_of(r)), list(422L, "validation_failed"))
})

test_that("C3: an unknown id is a 404 envelope with the request id", {
  app <- fresh()
  r <- call(app, "GET", "/items/999", rid = "rid-404")
  expect_equal(r$status, 404L)
  expect_equal(r$body, list(error = list(code = "not_found", message = "item 999 not found", request_id = "rid-404")))
})

test_that("C3: an unknown route is a 404 envelope", {
  app <- fresh()
  r <- call(app, "GET", "/nope", rid = "rid-nope")
  expect_equal(list(r$status, code_of(r), r$body$error$request_id), list(404L, "not_found", "rid-nope"))
})

test_that("C3: a method the route does not take is an envelope", {
  app <- fresh()
  r <- call(app, "DELETE", "/health", rid = "rid-method")
  expect_true(r$status %in% c(404L, 405L))
  expect_equal(r$body$error$request_id, "rid-method")
})

test_that("C3: an unhandled error is a 500 that hides the detail", {
  app <- fresh()
  r <- call(app, "GET", "/boom", rid = "rid-boom")
  expect_equal(list(r$status, code_of(r), r$body$error$request_id), list(500L, "internal", "rid-boom"))
  expect_false(grepl("secret detail", r$raw, fixed = TRUE))
  expect_true(any(grepl("secret detail", app$lines(), fixed = TRUE)))
  expect_equal(call(app, "GET", "/health")$status, 200L)
})

test_that("C3: a store failure is a 500 on every items route", {
  broken <- memory_store()
  broken$create <- broken$get <- broken$list <- function(...) stop("store detail: connection reset")
  app <- fresh(store = broken)
  for (r in list(c("POST", "/items", '{"name":"x"}'), c("GET", "/items/1", ""), c("GET", "/items", ""))) {
    out <- call(app, r[1], r[2], r[3])
    expect_equal(list(out$status, code_of(out), grepl("store detail", out$raw, fixed = TRUE)),
                 list(500L, "internal", FALSE), info = r[2])
  }
  expect_equal(sum(grepl("store detail", app$lines(), fixed = TRUE)), 3L)
})

test_that("C4: the request id is echoed or generated", {
  app <- fresh()
  expect_equal(call(app, "GET", "/health", rid = "abc-123")$headers[["X-Request-ID"]], "abc-123")
  expect_match(call(app, "GET", "/health")$headers[["X-Request-ID"]], "^[0-9a-f]{32}$")
})

test_that("C4: one JSON access-log line per request", {
  app <- fresh()
  call(app, "GET", "/items/42", rid = "log-rid")
  mine <- grep('"path":"/items/42"', app$lines(), fixed = TRUE, value = TRUE)
  expect_equal(length(mine), 1L)
  line <- '^\\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\\}$'
  expect_match(mine, line)
})

test_that("C5: per-route counter and histogram by template", {
  app <- fresh()
  call(app, "GET", "/items/12345")
  raw <- call(app, "GET", "/metrics")$raw
  expect_match(raw, '\nhttp_requests_total{route="/items/{id}",status="404"} 1\n', fixed = TRUE)
  expect_match(raw, "\nhttp_request_duration_seconds_bucket{", fixed = TRUE)
  expect_false(grepl('route="/items/12345"', raw, fixed = TRUE))
})

test_that("C6: the greeting shapes /hello, and an empty one is refused", {
  app <- fresh(env = list(GOLDEN_GREETING = "hi there"))
  expect_equal(call(app, "GET", "/hello")$body$message, "hi there")
  expect_error(settings_from_env(list(GOLDEN_GREETING = " ")), EMPTY_GREETING, fixed = TRUE)
})

test_that("C6: a backend without the integration packages is refused", {
  expect_true(length(missing_backends()) > 0)   # the unit lane runs WITHOUT RPostgres: it never reaches the image
  expect_error(store_from_env(list(GOLDEN_DATABASE_URL = "postgresql://x")), WITHOUT_BACKENDS, fixed = TRUE)
})

test_that("C7: the injected store serves the routes", {
  store <- memory_store()
  store$create("pre-seeded", list("di"))
  app <- fresh(store = store)
  expect_equal(call(app, "GET", "/items/1")$body$name, "pre-seeded")
})

test_that("C8: /ready is 503 once draining, and closing closes the store", {
  store <- memory_store()
  app <- fresh(store = store)
  expect_equal(call(app, "GET", "/ready")$status, 200L)
  runtime_draining(app$rt)
  r <- call(app, "GET", "/ready")
  expect_equal(list(r$status, code_of(r)), list(503L, "not_ready"))
  runtime_close(app$rt)
  expect_true(store$is_closed())
})

test_that("C10: plumber's own OpenAPI document describes the routes", {
  app <- fresh()
  r <- call(app, "GET", "/openapi.json")
  expect_equal(r$status, 200L)
  expect_match(r$body$openapi, "^3\\.")
  expect_true(all(c("/items", "/items/{id}") %in% names(r$body$paths)))
  expect_true("post" %in% names(r$body$paths[["/items"]]))
})
