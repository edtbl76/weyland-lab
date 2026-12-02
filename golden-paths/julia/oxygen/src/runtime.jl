# The runtime (C7): settings, the store, the metrics, readiness and the log. The app installs one (install!) and the
# routes and the middleware read it; the tests install their own. B268.
mutable struct Runtime
    settings::Settings
    store::AbstractStore
    metrics::Metrics
    ready::Bool
    log::Function
    test_routes::Bool
end

stdout_line(line) = (println(stdout, line); flush(stdout))
Runtime(settings, store; log = stdout_line) =
    Runtime(settings, store, Metrics(), false, log, false)

# C6 + C7 from the env: refuses a bad configuration before anything serves.
runtime_from_env(env) = Runtime(settings_from_env(env), store_from_env(env))

write_line(rt::Runtime, line) = rt.log(line)
open!(rt::Runtime) = (open!(rt.store); rt.ready = true; rt)    # C8: the store opens, then ready
draining!(rt::Runtime) = (rt.ready = false; rt)                # C8: the stop has begun
close!(rt::Runtime) = (rt.ready = false; close!(rt.store); rt)
