# Golden path — Ada / AWS (Ada Web Server)

A blessed paved-road **Ada** HTTP service on **AWS (the Ada Web Server)**, built with **Alire** (`alr`).
**Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
alr build                                    # bin/server and bin/test_runner
./bin/test_runner                            # in-process (AWS + AWS.Client) and the built server as a process
./bin/test_runner --selfcheck                # the deliberate failure (proves the lane propagates)
(cd integration && alr build && ./bin/items_backends)   # Postgres (the integration-ada CI step; needs libpq-dev)
./bin/server                                 # serve on $PORT (default 8080); SIGTERM drains and stops
```

## Deep contract v2, in AWS's idiom

`Golden.Settings`, `Golden.Stores`, `Golden.Http` and `Golden.Metrics` hold the rules; `Golden.App` is an AWS
dispatcher (`AWS.Dispatchers.Handler`, AWS's own extension point) built with the `Runtime` it serves; `server.adb` is
the process.

| Row | Here |
|---|---|
| C1 routing | the dispatcher's route table: `GET /items`, `GET /items/{id}`, `POST /items` |
| C2 validation | GNATCOLL.JSON parses the body, rules by hand (`Golden.Http.Item_Body`); a bad body, query, id or JSON is a 422 naming the field; names count characters, not bytes |
| C3 errors | a rule fills in a `Problem` and the dispatcher answers it as the envelope; any exception is a 500 whose detail goes to the log |
| C4 middleware | `Dispatch` wraps every route: `X-Request-ID` (echoed, or 32 hex from `/dev/urandom`) + one JSON access-log line |
| C5 metrics | Prometheus text by hand, in a protected object, by the route's template |
| C6 config | `Golden.Settings.From_Env` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the dispatcher holds the `Runtime` (its store, settings, metrics); the store is an interface, memory by default |
| C8 lifecycle | the store opens before serving; SIGTERM (a protected handler, `Attach_Handler`): not ready, wait until no request is in flight, then `AWS.Server.Shutdown`, then the store closes |
| C9 tests | AUnit: in-process over AWS on a free port with `AWS.Client` (AWS has no mock request API), and `bin/server` as a process |
| C10 OpenAPI | skipped: AWS produces no native document |
| C11 tracing | skipped (owner-approved): no maintained OpenTelemetry SDK for Ada |

**The drain:** `AWS.Server.Shutdown` does not drain. It shuts the socket of every slot that is not closed, a request
mid-response included (AWS 25.2, `Get_For_Shutdown`), so the stop waits for the in-flight count to reach zero first.
The drain test proves it: without the wait, the request in flight is cut (`Socket closed by peer`).

**Dependencies:** `alire.toml` pins exact versions, each released well over 14 days ago: aws 25.2.0, aunit 24.0.0, and
the gnatcoll family at 25.0.0 (gnatcoll, xmlada, libgpr), with the toolchain at gnat_native 14.2.1 + gprbuild 26.0.1.
Postgres (the integration tier) is `integration/`, an Alire crate of its own (this crate by path + gnatcoll_postgres
25.0.0) that registers its store with `Golden.Stores.Register_Postgres_Store`; the image carries no Postgres client,
and a configured `GOLDEN_DATABASE_URL` stops startup instead. GNATCOLL.SQL.Exec does not raise on a failed statement, so
the store checks every one. The long tail's integration tier is Postgres only, by design.

**Coverage:** GCC's gcov in the test lane, ratcheted: `GOLDEN_COVERAGE=yes` instruments this project's units only, and
the figure is the executed lines of `src/*.adb`.

**Image:** `bin/server` (built alone: no test runner, no AUnit) on `ubuntu:noble-20261110`, rootless (uid 10001).
`.smoke`: `sh smoke/v2_smoke.sh /app/server` (the long tail's shared POSIX-sh smoke, a synced copy of
[golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).

**Scan lane:** the free-toolchain Ada scanner is `gnatcheck` (LKQL/`libadalang-tools`); where it is not installed the
lane falls back to the compiler's own `-gnatwa` warnings. There is no SPARK/`gnatprove` step: this is plain Ada.

## Ephemeral Job (spin up in-cluster to exercise, then tear down)

Works as the Python FastAPI reference — see [../../python/fastapi/README.md](../../python/fastapi/README.md)
and `scripts/run-golden-path-jobs.sh` (reads `.smoke`). buildkit builds
`registry.weyland.lab/golden-ada-aws`, the run-to-completion Job starts it, runs the v2 smoke sequence (`smoke/v2_smoke.sh`), exits 0, and is deleted. Never a Deployment.

## Scaffold a REAL service FROM this

```
scripts/new-service.sh ada/aws <your-service>
```

Rewrites the service name (`Golden.Service_Name` in `src/golden.ads`), and gives you a runnable,
gate-passing starting point. The declaration below is what makes the scaffolded service pass the
onboarding gates (B154/B155) **by construction** — fill each `<...>` and the guards go green:

```yaml
# --- applications.yaml (append under `applications:`) — check-onboarding-completeness.sh ---
- {key: <your-service>, deployed: true, metrics: true, ingress: <true|false>, name: <Your Service>,
   group: <ai-serving|data-platform|serving|...>, datahub_application: false, owns: [],
   capabilities: [], likec4: <yourServiceCamelId>, port_component: <your-service>,
   description: "<one line>"}

# --- apis.yaml (append under `apis:`) — check-api-lifecycle.sh ---
# AWS serves no native OpenAPI, so author the spec file by hand (there is no /openapi.json
# spec_source to capture). Point `spec` at the committed doc and omit spec_source.
- {id: <your-service>, owner: <your-service>, kind: openapi, status: published, version: "1.0",
   base: "http://<your-service>.weyland.svc:8080",
   spec: docs/api/specs/<your-service>.openapi.json, consumers: []}
```

```
# --- weyland.likec4 (add to the right zone) ---
yourServiceCamelId = component "Your Service" "<one line>"
```

After scaffolding: author `docs/api/specs/<svc>.openapi.json`, run `scripts/gen-api-contract-lock.sh`,
and the onboarding + API-lifecycle guards pass.

## Contract compliance

| Facet | This golden path |
|---|---|
| HTTP surface | `/health` `/ready` `/metrics` `/hello` + `/items` (`Golden.App`'s dispatcher) |
| Self-test | `test/handlers_tests.adb` (4 AUnit cases over the payload builders) + `test/selfcheck_tests.adb` (deliberate fail, gated by `--selfcheck` via `test/golden_suite.adb`) |
| Build | multi-stage non-root `Dockerfile` (Alire `gnat_native=14.2.1` + `gprbuild=26.x` build → `ubuntu:24.04` runtime) → `registry.weyland.lab/golden-ada-aws` |
| Observability | structured JSON logging on startup + `/metrics` (Prometheus text exposition, hello counter) |
| Toolchain | Alire (`alr`) 2.1.x; root marker `alire.toml` (+ `golden_ada_aws.gpr`); test runner `bin/test_runner` |

## Toolchain notes / gotchas

- **The Alire toolchain pin is load-bearing.** AWS 25.x pulls `gnatcoll`/`libgpr` 25.x, which do **not**
  compile under the FSF GNAT 13.3 that Ubuntu ships (a `GPR.Util … Timeval` skew). The combination that
  builds cleanly is Alire's **binary** `gnat_native=14.2.1` + `gprbuild=26.x`
  (`alr --force toolchain --select gnat_native=14.2.1 gprbuild=26.0.1`), which the Dockerfile pins.
- **A `rm apt-lists` build stage denies Alire its own apt fallback**, so the build stage pre-installs
  everything AWS's build shells out to: `build-essential` (the toolchain gcc compiles+links AWS's C
  helper `xoscons` / `aws-os_lib-tmplt.c` — needs C headers + `crt*.o` + `make`), `libssl-dev` (AWS
  declares `openssl` as a system dep and links `-lssl -lcrypto`), and `git`/`curl` (Alire clones its
  crate index over git and downloads the toolchain over curl).
- **Runtime shared libs — the fiddly part.** The AWS binary is **not** self-contained. It dynamically
  needs `libssl.so.3` + `libcrypto.so.3` (OpenSSL 3, dragged in by `curl` in the runtime) **and**
  `libgnat-14.so` + `libgnarl-14.so` — the GNAT runtime, which lives inside the Alire toolchain, not in
  any apt package. The Dockerfile copies those two `.so` out of the build stage into `/usr/local/lib`
  and `ldconfig`s them. The runtime base is `ubuntu:24.04` to match the build base's glibc 2.39 and
  OpenSSL 3.0 (the glibc/openssl-skew trap the C golden path documents).
- **`alire.toml` must be pure ASCII** — Alire's TOML parser rejects a UTF-8 em dash with
  `invalid UTF-8 encoding`. Use `-`, not `—`, even in comments.
