# Deep contract v2 (B268), for real: `sh run.sh` (the image's CMD) as a child process: start and stop (SIGTERM), the
# startup refusals (C6), the drain (C8) and an exported span (C11). run.sh turns SIGTERM into a stop file that R's
# own service loop checks between requests: R's runtime cannot drain on a signal itself (SIGTERM ends it; SIGINT
# interrupts the running request).
library(testthat)

path_dir <- normalizePath(Find(function(d) file.exists(file.path(d, "run.sh")),
                               c("..", ".", file.path("golden-paths", "r", "plumber"))))

sh <- function(cmd) system(cmd, intern = TRUE, ignore.stderr = TRUE)
free_port <- function() httpuv::randomPort(host = "127.0.0.1")
slurp <- function(f) if (file.exists(f)) paste(readLines(f, warn = FALSE), collapse = "\n") else ""
# a protobuf body's bytes with NULs dropped, so its strings can be matched
text_of <- function(f) {
  b <- readBin(f, "raw", file.size(f))
  rawToChar(b[b != as.raw(0)])
}
alive <- function(pid) system(sprintf("kill -0 %d 2>/dev/null", pid)) == 0

# Starts `sh run.sh` with env under a parent shell that records its exit code; returns list(port, pid, out, rc).
start <- function(env = character()) {
  port <- free_port()
  out <- tempfile()
  pidfile <- tempfile()
  rc <- tempfile()
  vars <- paste(sprintf("%s='%s'", names(env), env), collapse = " ")
  launch <- paste("cd '%s' && (env PORT=%d %s sh run.sh > '%s' 2>&1 & p=$!; echo $p > '%s';",
                  "wait $p; echo $? > '%s') >/dev/null 2>&1 &")
  system(sprintf(launch, path_dir, port, vars, out, pidfile, rc))
  deadline <- Sys.time() + 10
  while (!(file.exists(pidfile) && length(readLines(pidfile, warn = FALSE))) && Sys.time() < deadline) Sys.sleep(0.05)
  list(port = port, pid = as.integer(readLines(pidfile)), out = out, rc = rc)
}
# the HTTP status, 0 when nothing answers (curl's refused connection while the server starts is expected, not a warning)
status_of <- function(port, path, timeout = 2) {
  probe <- sprintf("curl -s -m %d -o /dev/null -w '%%{http_code}' http://127.0.0.1:%d%s", timeout, port, path)
  out <- suppressWarnings(sh(probe))
  if (length(out) == 1L && grepl("^[0-9]+$", out)) as.integer(out) else 0L
}
wait_ready <- function(s, seconds = 120) {
  deadline <- Sys.time() + seconds
  while (Sys.time() < deadline) {
    if (!alive(s$pid)) return(FALSE)
    if (isTRUE(status_of(s$port, "/ready") == 200L)) return(TRUE)
    Sys.sleep(0.25)
  }
  FALSE
}
wait_exit <- function(s, seconds = 60) {
  deadline <- Sys.time() + seconds
  while (Sys.time() < deadline) {
    if (!alive(s$pid)) return(TRUE)
    Sys.sleep(0.1)
  }
  FALSE
}
exit_code <- function(s) {
  deadline <- Sys.time() + 10   # the parent shell writes it just after run.sh exits
  while (!(file.exists(s$rc) && length(readLines(s$rc, warn = FALSE))) && Sys.time() < deadline) Sys.sleep(0.05)
  if (file.exists(s$rc)) as.integer(readLines(s$rc)) else NA_integer_
}
stop_proc <- function(s) system(sprintf("kill -9 %d 2>/dev/null; pkill -9 -P %d 2>/dev/null", s$pid, s$pid))

test_that("C8: serves until stopped (SIGTERM), then closes the store", {
  s <- start()
  on.exit(stop_proc(s), add = TRUE)
  expect_true(wait_ready(s), info = slurp(s$out))
  expect_match(slurp(s$out), '"event":"started"', fixed = TRUE)
  system(sprintf("kill -TERM %d", s$pid))
  expect_true(wait_exit(s), info = slurp(s$out))
  expect_equal(exit_code(s), 0L, info = slurp(s$out))
  expect_match(slurp(s$out), '"event":"store_closed"', fixed = TRUE)
})

test_that("C6: startup refuses bad configuration and exits", {
  for (case in list(c("GOLDEN_GREETING", " ", "GOLDEN_GREETING must not be empty"),
                    c("GOLDEN_DATABASE_URL", "postgresql://x", "integration packages are not installed"))) {
    s <- start(setNames(case[2], case[1]))
    expect_true(wait_exit(s, 120), info = case[1])
    out <- slurp(s$out)
    expect_equal(exit_code(s), 1L, info = out)
    stop_proc(s)
    expect_match(out, case[3], fixed = TRUE)
    expect_false(grepl('"event":"started"', out, fixed = TRUE), info = out)
  }
})

test_that("C8: a graceful stop drains an in-flight request before the store closes", {
  gate <- tempfile()
  dir.create(gate)
  s <- start(c(GOLDEN_TEST_ROUTES = "1", GOLDEN_SLOW_GATE = gate))
  on.exit(stop_proc(s), add = TRUE)
  expect_true(wait_ready(s), info = slurp(s$out))
  slow <- "(curl -s -m 60 -o '%s/answer' -w '%%{http_code}' http://127.0.0.1:%d/slow > '%s/code') >/dev/null 2>&1 &"
  system(sprintf(slow, gate, s$port, gate))
  deadline <- Sys.time() + 20
  while (!file.exists(file.path(gate, "entered")) && Sys.time() < deadline) Sys.sleep(0.05)
  expect_true(file.exists(file.path(gate, "entered")))
  system(sprintf("kill -TERM %d", s$pid))
  Sys.sleep(1)
  expect_false(grepl("store_closed", slurp(s$out), fixed = TRUE))   # the store stays open while a request is in flight
  file.create(file.path(gate, "release"))
  deadline <- Sys.time() + 20
  while (slurp(file.path(gate, "code")) == "" && Sys.time() < deadline) Sys.sleep(0.1)
  expect_equal(c(slurp(file.path(gate, "code")), slurp(file.path(gate, "answer"))), c("200", '{"done":true}'))
  expect_true(wait_exit(s), info = slurp(s$out))
  expect_match(slurp(s$out), "store_closed", fixed = TRUE)
})

test_that("C11: a request exports a server span over OTLP/HTTP", {
  skip_if_not(requireNamespace("otelsdk", quietly = TRUE), "otelsdk is not installed in this lane")
  spool <- tempfile()
  dir.create(spool)
  rport <- free_port()
  # a stand-in OTLP/HTTP receiver: httpuv in a second R process, each POST body to a file
  recv <- tempfile(fileext = ".R")
  receiver <- 'n <- 0L
httpuv::runServer("127.0.0.1", %d, list(call = function(req) {
  body <- req$rook.input$read()
  n <<- n + 1L
  if (grepl("/v1/traces", req$PATH_INFO)) writeBin(body, file.path("%s", paste0("span-", n)))
  list(status = 200L, headers = list("Content-Type" = "application/x-protobuf"), body = raw(0))
}))'
  writeLines(sprintf(receiver, rport, spool), recv)
  rpidfile <- tempfile()
  system(sprintf("Rscript '%s' >/dev/null 2>&1 & echo $! > '%s'", recv, rpidfile))
  rpid <- as.integer(readLines(rpidfile))
  on.exit(system(sprintf("kill -9 %d 2>/dev/null", rpid)), add = TRUE)
  s <- start(c(OTEL_EXPORTER_OTLP_ENDPOINT = sprintf("http://127.0.0.1:%d", rport)))
  on.exit(stop_proc(s), add = TRUE)
  expect_true(wait_ready(s), info = slurp(s$out))
  expect_equal(status_of(s$port, "/health"), 200L)
  system(sprintf("kill -TERM %d", s$pid))
  expect_true(wait_exit(s), info = slurp(s$out))
  bodies <- ""
  deadline <- Sys.time() + 20
  while (Sys.time() < deadline) {
    files <- list.files(spool, full.names = TRUE)
    bodies <- paste(vapply(files, text_of, ""), collapse = "")
    if (grepl("GET /health", bodies, fixed = TRUE, useBytes = TRUE)) break
    Sys.sleep(0.2)
  }
  expect_true(grepl("golden-r-plumber", bodies, fixed = TRUE, useBytes = TRUE), info = slurp(s$out))   # the service
  expect_true(grepl("GET /health", bodies, fixed = TRUE, useBytes = TRUE))                             # named by route
})
