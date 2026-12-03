# The ItemStore on Postgres (RPostgres over DBI), the long tail's integration tier: Postgres only, by design (B268).
# Sourced only when GOLDEN_DATABASE_URL is set and RPostgres is installed (the integration step only, never the image).
# R is single-threaded, so one connection per store serves every request. Proven against a real Postgres
# (integration/, the integration-r CI step), never a mock.

# nocov start: the integration tier measures this file (integration-r), never the unit lane, which has no RPostgres

# The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden"): 0x676F6C64656E,
# kept as text (an R integer is 32-bit, and sprintf("%d") refuses a double this large).
MIGRATION_LOCK <- "113728257549678"

ITEMS_TABLE <- "
CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)"
ITEM_COLUMNS <- "id, name, array_to_json(tags)::text AS tags"

# postgresql://user:password@host:port/database as RPostgres's arguments (it does not expand a URI given as dbname:
# observed, it connected to the local socket instead)
pg_connect <- function(url) {
  m <- regmatches(url, regexec("^postgres[a-z]*://([^:@/]*):?([^@/]*)@([^:/]+):?([0-9]*)/(.+)$", url))[[1]]
  if (!length(m)) stop("GOLDEN_DATABASE_URL is not a postgresql:// URL", call. = FALSE)
  DBI::dbConnect(RPostgres::Postgres(), user = m[2], password = m[3], host = m[4],
                 port = if (nzchar(m[5])) as.integer(m[5]) else 5432L, dbname = m[6], bigint = "integer")
}

pg_store <- function(url) {
  con <- NULL
  closed <- FALSE
  query <- function(sql, params = NULL) DBI::dbGetQuery(con, sql, params = params)
  rows <- function(df) {
    lapply(seq_len(nrow(df)), function(i) {
      list(id = as.integer(df$id[i]), name = df$name[i], tags = jsonlite::fromJSON(df$tags[i], simplifyVector = FALSE))
    })
  }
  list(
    # Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
    # behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
    open = function() {
      con <<- pg_connect(url)
      DBI::dbWithTransaction(con, {
        DBI::dbExecute(con, "SET LOCAL client_min_messages TO warning")
        DBI::dbGetQuery(con, sprintf("SELECT pg_advisory_xact_lock(%s)", MIGRATION_LOCK))
        DBI::dbExecute(con, ITEMS_TABLE)
      })
      closed <<- FALSE
    },
    close = function() {
      if (!is.null(con)) DBI::dbDisconnect(con)
      con <<- NULL
      closed <<- TRUE
    },
    is_closed = function() closed,
    # tags travel as a JSON array (a text[] literal would need its own escaping)
    create = function(name, tags) {
      sql <- paste("INSERT INTO items (name, tags) VALUES ($1, ARRAY(SELECT json_array_elements_text($2::json)))",
                   "RETURNING", ITEM_COLUMNS)
      rows(query(sql, list(name, to_json(as.list(tags)))))[[1]]
    },
    get = function(id) {
      found <- rows(query(sprintf("SELECT %s FROM items WHERE id = $1", ITEM_COLUMNS), list(id)))
      if (length(found)) found[[1]] else NULL
    },
    list = function(limit, offset) {
      rows(query(sprintf("SELECT %s FROM items ORDER BY id LIMIT $1 OFFSET $2", ITEM_COLUMNS), list(limit, offset)))
    }
  )
}
# nocov end
