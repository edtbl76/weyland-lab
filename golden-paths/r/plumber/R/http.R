# The HTTP-side rules: the error envelope (C3), the request id and access-log line (C4), the query and id rules (C2).
# An API error is a condition of class golden_api_error, raised with stop(). B268.
api_error <- function(status, code, message, fields = list()) {
  structure(class = c("golden_api_error", "error", "condition"),
            list(message = message, call = NULL, status = status, code = code, fields = fields))
}
field <- function(name, message) list(field = name, message = message)
invalid <- function(fields) api_error(422L, "validation_failed", "the request is invalid", fields)
not_found <- function(message) api_error(404L, "not_found", message)
not_ready <- function() api_error(503L, "not_ready", "the service is starting")
method_not_allowed <- function() api_error(405L, "method_not_allowed", "method not allowed")
internal <- function() api_error(500L, "internal", "internal error")

to_json <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))

# A JSON response on plumber's res (returning res makes plumber send it as-is).
respond <- function(res, status, value) {
  res$status <- status
  res$setHeader("Content-Type", "application/json")
  res$body <- to_json(value)
  res
}

# C3's one error shape: {"error": {code, message, request_id[, fields]}}.
envelope <- function(res, err, request_id) {
  body <- list(code = err$code, message = err$message, request_id = request_id)
  if (length(err$fields)) body$fields <- err$fields
  respond(res, err$status, list(error = body))
}

# The id to use: the one sent, or a new 32-hex one.
request_id <- function(sent) {
  if (!is.null(sent) && nzchar(sent)) return(sent)
  paste(sprintf("%02x", sample.int(256L, 16L, replace = TRUE) - 1L), collapse = "")
}

# C4's JSON access-log line, in the order every ecosystem writes it.
access_line <- function(method, path, status, rid, seconds) {
  sprintf('{"method":%s,"path":%s,"status":%d,"request_id":%s,"duration_ms":%.3f}',
          to_json(method), to_json(path), as.integer(status), to_json(rid), seconds * 1000)
}

# C2's rule for a query parameter: the default when absent, else an integer in [low, high] or a 422 naming it.
int_param <- function(query, name, default, low, high) {
  raw <- query[[name]]
  if (is.null(raw)) return(default)
  value <- if (grepl("^-?[0-9]{1,9}$", raw)) as.integer(raw) else NA_integer_
  if (is.na(value)) stop(invalid(list(field(name, "must be an integer"))))
  if (value < low || value > high) stop(invalid(list(field(name, sprintf("must be between %d and %d", low, high)))))
  value
}

# C2's rule for the path id: a positive integer or a 422 naming it.
item_id <- function(raw) {
  value <- if (grepl("^[0-9]{1,9}$", raw)) as.integer(raw) else NA_integer_
  if (is.na(value) || value < 1L) stop(invalid(list(field("id", "must be a positive integer"))))
  value
}

is_string <- function(x) is.character(x) && length(x) == 1L

# C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field named.
item_body <- function(raw) {
  body <- tryCatch(jsonlite::fromJSON(raw, simplifyVector = FALSE), error = function(e) e)
  if (inherits(body, "error")) stop(invalid(list(field("body", "malformed JSON"))))
  if (!is.list(body) || is.null(names(body))) stop(invalid(list(field("body", "must be a JSON object"))))
  fields <- list()
  name <- body$name
  chars <- if (is.character(name) && length(name) == 1L) nchar(name, type = "chars") else -1L
  if (chars < 1L || chars > 64L) {
    fields <- c(fields, list(field("name", "must be a string of 1-64 characters")))
  }
  tags <- body$tags
  if (is.null(tags)) {
    tags <- list()
  } else if (!(is.list(tags) && is.null(names(tags)) && length(tags) <= 5L &&
                 all(vapply(tags, is_string, logical(1))))) {
    fields <- c(fields, list(field("tags", "must be a list of at most 5 strings")))
  }
  if (length(fields)) stop(invalid(fields))
  list(name = name, tags = tags)
}
