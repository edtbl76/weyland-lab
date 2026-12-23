# Golden path — Perl / Mojolicious

Blessed paved-road Mojolicious service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
cpanm --installdeps . && prove -l t/        # the contract in-process (t/contract.t) and the service for real (t/process.t)
prove -l selfcheck/                          # the deliberate failure (proves the lane propagates)
cpanm --with-feature=integration --installdeps . && prove -l integration/   # Postgres (the integration-perl CI step)
perl script/golden_perl_mojolicious         # serve on $PORT (default 8080)
```

## Deep contract v2, in Mojolicious's idiom

| Row | Here |
|---|---|
| C1 routing | `GET /items`, `GET /items/:id`, `POST /items` |
| C2 validation | Mojolicious::Validator (`name`: a string of 1-64 characters) plus the tags rule; a JSON number is not a string |
| C3 errors | a route dies with a `Golden::ApiError` and `answer()` renders the envelope; Mojolicious's own `not_found` and `exception` renderings become the envelope (a 500's detail goes to the log) |
| C4 middleware | the `around_dispatch` hook: `X-Request-ID` + one JSON access-log line |
| C5 metrics | Prometheus text written by hand (`Golden::Metrics`: Perl's client libraries are stale), by the matched route pattern |
| C6 config | `Golden::Settings` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the app's `runtime` attribute: its store, settings and metrics |
| C8 lifecycle | `script/golden_perl_mojolicious`: the store opens before the daemon listens; SIGTERM marks it not ready, `Mojo::IOLoop->stop_gracefully` finishes in-flight requests, then the store closes |
| C9 tests | Test::Mojo in-process, and the script for real |
| C10 OpenAPI | skipped: Mojolicious produces no native document |
| C11 tracing | OpenTelemetry (Perl SDK) over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set: JSON, gzip-compressed |

**Dependencies:** the cpanfile pins EVERY distribution, transitive ones too (CPAN has no lock file), each the newest
release at least 14 days old. The pins alone are not a lock: cpanm resolves an unversioned dependency to CPAN's
newest release whenever it meets the dependent first, and Perl's per-run hash order decides that (a clean install failed
6 runs in 6 on 2026-12-22, when Future-AsyncAwait 0.73 came out). So every install passes `--mirror-index
cpanfile.index`, an index of exactly the pinned releases, and a module outside it fails the install. After changing a
pin, regenerate it: `python3 scripts/perl-lock-index.py generate golden-paths/perl/mojolicious`; CI's repo-guards run
`check`, which fails when the two differ. The integration tier's client (Mojo::Pg over DBD::Pg) is the cpanfile's `integration`
feature: the image never installs it, its Dockerfile fails if it is there, and a configured `GOLDEN_DATABASE_URL` stops
startup instead of falling back to memory. The long tail's integration tier is Postgres only, by design.

**Image:** perl:5.40-slim, rootless. `.smoke`: `sh smoke/v2_smoke.sh perl script/golden_perl_mojolicious` (the long
tail's shared POSIX-sh smoke, a synced copy of [golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).
Scaffold: `scripts/new-service.sh perl/mojolicious <your-service>`.
