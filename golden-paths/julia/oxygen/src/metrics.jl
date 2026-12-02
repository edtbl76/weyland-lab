# C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (Julia's Prometheus
# clients are thin or stale; the format is a few lines). B268.
const BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0)

mutable struct Histogram
    buckets::Vector{Int}
    sum::Float64
    count::Int
end

mutable struct Metrics
    hello::Int
    requests::Dict{Tuple{String,Int},Int}
    latency::Dict{String,Histogram}
    lock::ReentrantLock
end
Metrics() =
    Metrics(0, Dict{Tuple{String,Int},Int}(), Dict{String,Histogram}(), ReentrantLock())

hit_hello!(m::Metrics) = lock(() -> (m.hello += 1), m.lock)

# One request under its route template ("unmatched" when no route matched).
function observe!(m::Metrics, route, status, seconds)
    lock(m.lock) do
        m.requests[(route, status)] = get(m.requests, (route, status), 0) + 1
        h = get!(() -> Histogram(zeros(Int, length(BUCKETS)), 0.0, 0), m.latency, route)
        for (i, le) in enumerate(BUCKETS)
            seconds <= le && (h.buckets[i] += 1)
        end
        h.sum += seconds
        h.count += 1
    end
end

function render(m::Metrics)
    io = IOBuffer()
    lock(m.lock) do
        println(io, "# HELP golden_hello_requests_total Calls to the demo /hello endpoint")
        println(io, "# TYPE golden_hello_requests_total counter")
        println(io, "golden_hello_requests_total ", m.hello)
        println(io, "# HELP http_requests_total HTTP requests by route template and status")
        println(io, "# TYPE http_requests_total counter")
        for ((route, status), n) in sort(collect(m.requests))
            println(
                io,
                "http_requests_total{route=\"",
                route,
                "\",status=\"",
                status,
                "\"} ",
                n,
            )
        end
        println(
            io,
            "# HELP http_request_duration_seconds HTTP request latency by route template",
        )
        println(io, "# TYPE http_request_duration_seconds histogram")
        for (route, h) in sort(collect(m.latency); by = first)
            for (i, le) in enumerate(BUCKETS)
                println(
                    io,
                    "http_request_duration_seconds_bucket{route=\"",
                    route,
                    "\",le=\"",
                    le,
                    "\"} ",
                    h.buckets[i],
                )
            end
            println(
                io,
                "http_request_duration_seconds_bucket{route=\"",
                route,
                "\",le=\"+Inf\"} ",
                h.count,
            )
            println(io, "http_request_duration_seconds_sum{route=\"", route, "\"} ", h.sum)
            println(
                io,
                "http_request_duration_seconds_count{route=\"",
                route,
                "\"} ",
                h.count,
            )
        end
    end
    return String(take!(io))
end
