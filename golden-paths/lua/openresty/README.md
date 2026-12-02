# Golden path — Lua / OpenResty

Blessed paved-road OpenResty service (nginx + LuaJIT). **Runnable · ephemeral · extendable.** Meets the golden-path
contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`)
and deep contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B268.

```
busted                                   # the contract in-process (spec/contract_spec.lua) and OpenResty for real (spec/process_spec.lua)
busted --run=selfcheck                   # the deliberate failure (proves the lane propagates)
luacheck .                               # the scan lane
resty -I lua integration/items_backends.lua   # Postgres (the integration-lua CI step; needs pgmoon + lua-resty-openssl)
openresty -p "$PWD" -c "$PWD/nginx.conf" -g 'daemon off;'   # serve on 8080
```

The lanes run in `openresty/openresty:1.27.1.2-13-alpine-fat` (OpenResty's LuaJIT, cjson, luarocks) with busted 2.2.0
and luacheck 1.2.0: the specs need OpenResty's own Lua, and the process specs start the real server.

## Deep contract v2, in OpenResty's idiom

The logic is `golden.app`, a plain function of a request table that returns a response, so busted tests every row
in-process; `golden.server` is the glue that hosts it in nginx's phases.

| Row | Here |
|---|---|
| C1 routing | a route table in `golden.app`: `GET /items`, `GET /items/{id}`, `POST /items` |
| C2 validation | by hand (OpenResty has no validation library): a bad body, query, id or JSON is a 422 naming the field |
| C3 errors | a handler raises an API error table and `handle()` answers the envelope; any other error is a 500 whose detail goes to the log |
| C4 middleware | `handle()` itself: `X-Request-ID` + one JSON access-log line (nginx's own access log is off) |
| C5 metrics | Prometheus text written by hand (`golden.metrics`), by the route template; one worker, so one set of counters |
| C6 config | `golden.settings` in `init_by_lua`: a bad value raises, nginx exits 1 before it serves |
| C7 DI | the runtime passed to `handle()`: its store, settings and metrics |
| C8 lifecycle | `init_worker_by_lua` opens the store; a graceful quit (SIGQUIT, the image's `STOPSIGNAL`) finishes in-flight requests, then `exit_worker_by_lua` closes the store |
| C9 tests | busted in-process, and OpenResty for real |
| C10 OpenAPI | skipped: OpenResty produces no native document |
| C11 tracing | skipped: no registry-published OpenTelemetry SDK for OpenResty (owner, 2026-12-01) |

**nginx notes.** nginx clears the environment for Lua, so `nginx.conf` names every variable with `env`. `ngx.now()` is
a cached clock: `golden.app` calls `ngx.update_time()` first, or every duration reads 0. SIGTERM is nginx's FAST stop
(it does not drain), which is why the image sets `STOPSIGNAL SIGQUIT`. A cosocket resolves names with nginx's own
resolver, which ignores `/etc/resolv.conf`'s search domains and `/etc/hosts`; a Kubernetes short name such as
`postgres` is "Host not found" to it. The Postgres store therefore resolves its host once through libc
(`getaddrinfo`, over LuaJIT's FFI) when it is built.

**Dependencies:** none in the image beyond OpenResty itself. The integration tier's client (pgmoon 1.18.0 with lpeg
1.1.0, plus lua-resty-openssl 1.9.0 for Postgres's SCRAM-SHA-256 login) is installed by the integration step only:
the Dockerfile fails if pgmoon is there, and a configured `GOLDEN_DATABASE_URL` stops nginx at startup instead of
falling back to memory. Its store connects per call through nginx's keepalive pool (a cosocket cannot be shared by
requests in flight), and the migration holds the shared advisory lock. The long tail's integration tier is Postgres
only, by design.

**Image:** `openresty/openresty:1.27.1.2-13-alpine`, rootless (uid 10001). `.smoke`:
`sh smoke/v2_smoke.sh openresty -p /app -c /app/nginx.conf -g "daemon off;"` (the long tail's shared POSIX-sh smoke, a
synced copy of [golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).
Scaffold: `scripts/new-service.sh lua/openresty <your-service>`.
