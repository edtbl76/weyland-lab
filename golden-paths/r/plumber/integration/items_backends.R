# Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own router on
# it. Run by Rscript from the path's directory, printing TAP that scripts/ci/tap2junit.pl turns into JUnit (the
# integration-r CI step). A missing GOLDEN_DATABASE_URL FAILS: never "passed".
source("plumber.R", chdir = TRUE)
# the store a configured database loads (its lock key is asserted below)
source(file.path(GOLDEN_DIR, "R", "pgstore.R"))

tap <- new.env()
tap$n <- 0L
tap$failed <- 0L
ok <- function(cond, name, detail = "") {
  tap$n <- tap$n + 1L
  if (!isTRUE(cond)) tap$failed <- tap$failed + 1L
  cat(if (isTRUE(cond)) "ok " else "not ok ", tap$n, " - ", name, "\n", sep = "")
  if (!isTRUE(cond) && nzchar(detail)) cat("# ", gsub("\n", "\n# ", detail), "\n", sep = "")
}

database <- Sys.getenv("GOLDEN_DATABASE_URL")
if (!nzchar(database)) {
  cat("Bail out! integration tier: GOLDEN_DATABASE_URL is missing;",
      "refusing to run (an unchecked backend is never 'passed')\n")
  quit(save = "no", status = 1)
}
env <- list(GOLDEN_DATABASE_URL = database)

ok(identical(MIGRATION_LOCK, format(0x676F6C64656E, scientific = FALSE)) && MIGRATION_LOCK == "113728257549678",
   "the migration takes the same advisory lock as every other ecosystem")

local({
  store <- store_from_env(env)
  store$open()
  made <- store$create("pg-item", list("x"))
  again <- store_from_env(env)
  again$open()
  got <- again$get(made$id)
  ok(!is.null(got) && identical(got$name, "pg-item") && identical(got$tags, list("x")) && identical(got$id, made$id),
     "Postgres stores items across a reopen", paste(capture.output(str(got)), collapse = "\n"))
  store$close()
  again$close()
})

# Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), with
# eight forked processes, each on its own connection (R is single-threaded). CREATE TABLE IF NOT EXISTS alone fails
# one opener (23505 / 42P07); the advisory lock serialises them.
local({
  admin <- pg_connect(database)
  DBI::dbExecute(admin, "SET client_min_messages TO warning")
  # a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
  DBI::dbExecute(admin, "DROP DATABASE IF EXISTS golden_race_r WITH (FORCE)")
  DBI::dbExecute(admin, "CREATE DATABASE golden_race_r")
  race <- sub("/[^/]*$", "/golden_race_r", database)
  results <- parallel::mclapply(1:8, function(i) {
    tryCatch({
      s <- store_from_env(list(GOLDEN_DATABASE_URL = race))
      s$open()
      s$close()
      ""
    }, error = function(e) conditionMessage(e))
  }, mc.cores = 8)
  errors <- unlist(results)
  errors <- errors[nzchar(errors)]
  ok(length(errors) == 0L, "concurrent opens migrate the table once", paste(errors, collapse = "; "))
  DBI::dbExecute(admin, "DROP DATABASE IF EXISTS golden_race_r WITH (FORCE)")
  DBI::dbDisconnect(admin)
})

# This path's own router on Postgres: an item created through it is read back through a NEW runtime on a NEW store,
# so the handler is on the database, not on memory.
local({
  rook <- function(method, path, body = "") {
    raw <- charToRaw(body)
    input <- new.env()
    input$read <- function(l = -1L) raw
    input$read_lines <- function() if (length(raw)) strsplit(body, "\n", fixed = TRUE)[[1]] else character()
    input$rewind <- function() invisible(0L)
    req <- new.env()
    req$REQUEST_METHOD <- method
    req$PATH_INFO <- path
    req$QUERY_STRING <- ""
    req$rook.input <- input
    req
  }
  installed <- function() {
    rt <- new_runtime(settings_from_env(list()), store_from_env(env), log = function(line) NULL)
    build_router(rt)
    runtime_open(rt)
    rt
  }
  first <- installed()
  made <- golden_call(first, rook("POST", "/items", '{"name":"api-postgres","tags":["it"]}'))
  id <- jsonlite::fromJSON(made$body)$id
  runtime_close(first)
  second <- installed()
  got <- golden_call(second, rook("GET", paste0("/items/", id)))
  item <- jsonlite::fromJSON(got$body, simplifyVector = FALSE)
  ok(made$status == 201L && got$status == 200L && identical(got$body, made$body) &&
       identical(item$name, "api-postgres") && identical(item$tags, list("it")),
     "the handler on Postgres", paste(made$status, made$body, "/", got$status, got$body))
  runtime_close(second)
})

cat("1..", tap$n, "\n", sep = "")
quit(save = "no", status = if (tap$failed == 0L) 0L else 1L)
