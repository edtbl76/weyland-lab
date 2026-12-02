# The request handling (B268): Oxygen's router, with ONE middleware in front of every route doing C3 (every error
# becomes the envelope: serve and internalrequest both run with catch_errors=false, so each exception reaches it), C4
# (X-Request-ID and the access line) and C5 (by the template the router matched: req.context[:route]).
const RUNTIME = Ref{Runtime}()
const ROUTES_REGISTERED = Ref(false)

is_object(v) = v isa JSON3.Object
is_list(v) = v isa JSON3.Array

# C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field named.
function item_body(raw)
    body = try
        JSON3.read(raw)
    catch
        throw(invalid([field("body", "malformed JSON")]))
    end
    is_object(body) || throw(invalid([field("body", "must be a JSON object")]))
    fields = Dict{String,String}[]
    name = get(body, :name, nothing)
    (name isa AbstractString && 1 <= length(name) <= 64) ||
        push!(fields, field("name", "must be a string of 1-64 characters"))
    tags = get(body, :tags, nothing)
    if tags === nothing
        tags = String[]
    elseif !(is_list(tags) && length(tags) <= 5 && all(t -> t isa AbstractString, tags))
        push!(fields, field("tags", "must be a list of at most 5 strings"))
    end
    isempty(fields) || throw(invalid(fields))
    return String(name), String[t for t in tags]
end

item_json(i::Item) = Dict("id" => i.id, "name" => i.name, "tags" => i.tags)

function register_routes!()
    ROUTES_REGISTERED[] && return
    @get "/health" function (req)
        return json_response(200, Dict("status" => "ok"))
    end
    @get "/ready" function (req)
        RUNTIME[].ready || throw(not_ready())
        return json_response(200, Dict("status" => "ready"))
    end
    @get "/hello" function (req)
        rt = RUNTIME[]
        hit_hello!(rt.metrics)
        return json_response(
            200,
            Dict("service" => SERVICE_NAME, "message" => rt.settings.greeting),
        )
    end
    @get "/metrics" function (req)
        return HTTP.Response(
            200,
            ["Content-Type" => "text/plain; version=0.0.4; charset=utf-8"],
            render(RUNTIME[].metrics),
        )
    end
    @get "/items" function (req)
        query = queryparams(req)
        limit = int_param(query, "limit", 20, 1, 100)
        offset = int_param(query, "offset", 0, 0, typemax(Int32))
        items = [item_json(i) for i in list_items(RUNTIME[].store, limit, offset)]
        return json_response(
            200,
            Dict("items" => items, "limit" => limit, "offset" => offset),
        )
    end
    @post "/items" function (req)
        name, tags = item_body(String(req.body))
        return json_response(201, item_json(create!(RUNTIME[].store, name, tags)))
    end
    @get "/items/{id}" function (req, id::String)
        n = item_id(id)
        found = get_item(RUNTIME[].store, n)
        found === nothing && throw(not_found("item $n not found"))
        return json_response(200, item_json(found))
    end
    # C10: the framework's own OpenAPI document (Oxygen builds it from the routes)
    @get "/openapi.json" function (req)
        return HTTP.Response(
            200,
            ["Content-Type" => "application/json"],
            JSON3.write(Oxygen.getschema()),
        )
    end
    # the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
    @get "/boom" function (req)
        RUNTIME[].test_routes || throw(not_found("no route for GET /boom"))
        error("secret detail")
    end
    @get "/slow" function (req)
        RUNTIME[].test_routes || throw(not_found("no route for GET /slow"))
        gate = ENV["GOLDEN_SLOW_GATE"]
        touch(joinpath(gate, "entered"))
        while !isfile(joinpath(gate, "release"))
            sleep(0.05)
        end
        return json_response(200, Dict("done" => true))
    end
    ROUTES_REGISTERED[] = true
    return nothing
end

# C7: the runtime every route and the middleware read.
function install!(rt::Runtime; test_routes::Bool = false)
    rt.test_routes = test_routes || get(ENV, "GOLDEN_TEST_ROUTES", "") == "1"
    RUNTIME[] = rt
    register_routes!()
    return rt
end

# C3 + C4 + C5 around every request.
function golden_middleware(handler)
    return function (req::HTTP.Request)
        rt = RUNTIME[]
        started = time()
        rid = request_id(HTTP.header(req, "X-Request-ID", ""))
        path = HTTP.URI(req.target).path
        resp = try
            handler(req)
        catch e
            if e isa ApiError
                envelope(e, rid)
            else
                write_line(
                    rt,
                    JSON3.write(
                        Dict(
                            "event" => "unhandled_error",
                            "request_id" => rid,
                            "error" => sprint(showerror, e),
                        ),
                    ),
                )
                envelope(internal(), rid)
            end
        end
        if !haskey(req.context, :route)   # the router matched nothing: its plain 404 / 405 become the envelope
            resp.status == 404 &&
                (resp = envelope(not_found("no route for $(req.method) $path"), rid))
            resp.status == 405 && (resp = envelope(method_not_allowed(), rid))
        end
        HTTP.setheader(resp, "X-Request-ID" => rid)
        took = time() - started
        observe!(rt.metrics, get(req.context, :route, "unmatched"), resp.status, took)
        write_line(rt, access_line(req.method, path, resp.status, rid, took))
        return resp
    end
end

# One request through the installed runtime, in-process: the same middleware and router the server runs.
handle(req::HTTP.Request) =
    Oxygen.internalrequest(req; middleware = [golden_middleware], catch_errors = false)
