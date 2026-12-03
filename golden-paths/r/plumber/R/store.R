# C7's default store: in memory, alive as long as the process. Every store is a list of functions: open, close,
# is_closed, create(name, tags), get(id) (NULL when absent), list(limit, offset). B268.
memory_store <- function() {
  items <- list()
  closed <- FALSE
  list(
    open = function() closed <<- FALSE,
    close = function() closed <<- TRUE,
    is_closed = function() closed,
    create = function(name, tags) {
      item <- list(id = length(items) + 1L, name = name, tags = as.list(tags))
      items[[length(items) + 1L]] <<- item
      item
    },
    get = function(id) if (id >= 1L && id <= length(items)) items[[id]] else NULL,
    list = function(limit, offset) {
      if (offset >= length(items)) return(list())
      items[(offset + 1L):min(offset + limit, length(items))]
    }
  )
}
