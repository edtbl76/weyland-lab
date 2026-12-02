# The process (B268): startup refusal (C6), the store opens before serving, and the graceful stop (C8).
#
# Julia's runtime ends the process on SIGTERM itself (it prints "signal 15: Terminated" and exits 143, with no hook
# and no atexit), and it delivers SIGINT as an InterruptException into whichever task is running (an in-flight
# request answered 500 when probed). So the stop signal is SIGUSR2, watched with libuv's own signal handle on Julia's
# event loop (the callback runs on the loop, never inside the signal handler), and the image's STOPSIGNAL names it:
# OpenResty's path does the same with SIGQUIT. On it: not ready, HTTP.jl's graceful close (stops accepting, waits for
# in-flight requests), then the store closes.
const STOP_SIGNAL = 12        # SIGUSR2
const UV_SIGNAL = 16          # libuv's handle type for a signal watcher
const STOP = Ref{Base.Event}()

_on_stop(::Ptr{Cvoid}, ::Cint) = (notify(STOP[]); nothing)

function watch_stop_signal()
    STOP[] = Base.Event()
    # zeroed: at exit Julia walks every libuv handle and reads its data pointer (uninitialised memory segfaulted)
    handle = Libc.calloc(1, ccall(:uv_handle_size, Csize_t, (Cint,), UV_SIGNAL))
    rc = ccall(:uv_signal_init, Cint, (Ptr{Cvoid}, Ptr{Cvoid}), Base.eventloop(), handle)
    rc == 0 || error("uv_signal_init failed: $rc")
    rc = ccall(
        :uv_signal_start,
        Cint,
        (Ptr{Cvoid}, Ptr{Cvoid}, Cint),
        handle,
        @cfunction(_on_stop, Cvoid, (Ptr{Cvoid}, Cint)),
        STOP_SIGNAL,
    )
    rc == 0 || error("uv_signal_start failed: $rc")
    return handle
end

function main(env = ENV)
    rt = try
        runtime_from_env(env)
    catch e
        println(
            stderr,
            JSON3.write(
                Dict("event" => "startup_refused", "error" => sprint(showerror, e)),
            ),
        )
        flush(stderr)
        exit(1)
    end
    watcher = watch_stop_signal()
    install!(rt)
    open!(rt)
    server = Oxygen.serve(;
        host = "0.0.0.0",
        port = parse(Int, get(env, "PORT", "8080")),
        async = true,
        middleware = [golden_middleware],
        catch_errors = false,
        docs = false,
        metrics = false,
        show_banner = false,
        access_log = nothing,
    )
    write_line(rt, JSON3.write(Dict("event" => "started", "service" => SERVICE_NAME)))
    wait(STOP[])
    draining!(rt)
    close(server)           # graceful: waits for in-flight requests
    close!(rt)
    write_line(rt, "{\"event\":\"store_closed\"}")
    ccall(:uv_signal_stop, Cint, (Ptr{Cvoid},), watcher)
    return nothing
end
