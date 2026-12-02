# The HTTP-side rules: the error envelope (C3), the request id and the access-log line (C4), the query and id rules
# (C2). A handler throws an ApiError; the middleware (app.jl) answers it. B268.
struct ApiError <: Exception
    status::Int
    code::String
    message::String
    fields::Vector{Dict{String,String}}
end
ApiError(status, code, message) = ApiError(status, code, message, Dict{String,String}[])

field(name, message) = Dict("field" => name, "message" => message)
invalid(fields) = ApiError(422, "validation_failed", "the request is invalid", fields)
not_found(message) = ApiError(404, "not_found", message)
not_ready() = ApiError(503, "not_ready", "the service is starting")
method_not_allowed() = ApiError(405, "method_not_allowed", "method not allowed")
internal() = ApiError(500, "internal", "internal error")

json_response(status, value) =
    HTTP.Response(status, ["Content-Type" => "application/json"], JSON3.write(value))

# C3's one error shape: {"error": {code, message, request_id[, fields]}}.
function envelope(e::ApiError, request_id)
    body = Dict{String,Any}(
        "code" => e.code,
        "message" => e.message,
        "request_id" => request_id,
    )
    isempty(e.fields) || (body["fields"] = e.fields)
    return json_response(e.status, Dict("error" => body))
end

# The id to use: the one sent, or a new 32-hex one.
request_id(sent) = isempty(sent) ? bytes2hex(rand(UInt8, 16)) : sent

# C4's JSON access-log line, in the order every ecosystem writes it (a Dict would not keep it).
access_line(method, path, status, rid, seconds) = string(
    "{\"method\":",
    JSON3.write(method),
    ",\"path\":",
    JSON3.write(path),
    ",\"status\":",
    status,
    ",\"request_id\":",
    JSON3.write(rid),
    ",\"duration_ms\":",
    round(seconds * 1000; digits = 3),
    "}",
)

# C2's rule for a query parameter: the default when absent, else an Int in [low, high] or a 422 naming it.
function int_param(query, name, default, low, high)
    raw = get(query, name, nothing)
    raw === nothing && return default
    value = tryparse(Int, raw)
    value === nothing && throw(invalid([field(name, "must be an integer")]))
    low <= value <= high || throw(invalid([field(name, "must be between $low and $high")]))
    return value
end

# C2's rule for the path id: a positive integer or a 422 naming it.
function item_id(raw)
    value = occursin(r"^[0-9]+$", raw) ? tryparse(Int, raw) : nothing
    (value === nothing || value < 1) &&
        throw(invalid([field("id", "must be a positive integer")]))
    return value
end
