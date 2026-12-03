# C7: the store the env asks for. A configured backend without the integration packages (RPostgres and DBI: installed
# only by the integration step, never the image) is a startup failure, never a silent fallback to memory. B268.
WITHOUT_BACKENDS <- "GOLDEN_DATABASE_URL is set but the integration packages are not installed"

# What the backend needs and this install lacks.
missing_backends <- function() {
  needed <- c("RPostgres", "DBI")
  needed[!vapply(needed, requireNamespace, logical(1), quietly = TRUE)]
}

store_from_env <- function(env = as.list(Sys.getenv())) {
  url <- env_get(env, "GOLDEN_DATABASE_URL", "")
  if (!nzchar(url)) return(memory_store())
  missing <- missing_backends()
  if (length(missing)) {
    stop(paste0(WITHOUT_BACKENDS, " (missing: ", paste(missing, collapse = ", "), ")"), call. = FALSE)
  }
  if (!exists("pg_store")) source(file.path(GOLDEN_DIR, "R", "pgstore.R"))
  pg_store(url)
}
