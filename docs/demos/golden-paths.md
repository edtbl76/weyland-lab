# Demo — Golden paths per language (B153)

Twenty-one **blessed, paved-road service templates** — one framework-agnostic **contract** (`GET /health` `/ready`
`/metrics` (Prometheus) `/hello`), many frameworks: Python (FastAPI/Flask/Litestar/Django) · Java
(Spring Boot/Quarkus/Micronaut) · Go (net/http/Gin/Echo/Fiber) · Rust (Axum/Actix-web/Rocket) · Node
(Express/Fastify/NestJS) · Frontend (Next.js/React Router (Remix until 2026-10-27)/Vite+React/Astro). Each is **runnable + ephemeral +
extendable**: it carries a lane test + a deliberate-fail selfcheck + a coverage baseline + a non-root multi-stage
Dockerfile + a run-to-completion smoke Job + an onboarding-declaration template, so `scripts/new-service.sh
<lang>/<framework> <name>` scaffolds a service that already passes the estate's gates. The golden paths also
**replaced the B88 hello fixtures** as the CI test/scan lane fixtures (one artifact is both the template and the
build-infra probe). Design: [../design/golden-paths.md](../design/golden-paths.md).

**B160 extended the suite to 35 paths across 11 ecosystems** (2026-09-09): the original 21 plus **.NET**
(ASP.NET Core, #97), **Kotlin** (Ktor, #100), **Scala** (http4s, #102), **PHP** (Slim, #104), **Ruby**
(Rails + Sinatra, #106), **Elixir** (Phoenix + Plug, #107), **Clojure** (Ring+Compojure + Ring, #108),
**C++** (cpp-httplib, #109), **C** (libmicrohttpd, #109), **Angular** and **Vue** (frontend, #111). Same
contract, same ephemeral-Job smoke; each was verified through its own scoped pipeline
(`--var GOLDEN_PATH_ONLY=<lang/fw ...>`) and proven locally in the toolchain's docker image before the CI
run. Details + the per-ecosystem engineering notes: [../design/golden-paths.md](../design/golden-paths.md)
§"B160 — extended language wave"; the visual matrix is [../golden-paths-map.html](../golden-paths-map.html).

The proof that a path is real is not "its tests pass" but "the built image SERVES the contract on the platform".
That is the **`golden-path-smoke`** CI step: for each path it builds the image against the estate's persistent
**buildkitd** (`woodpecker` ns), applies a **run-to-completion Job** in the dedicated **`golden-paths`** namespace
that starts the image and curls `/ready` + `/hello`, asserts exit 0, prints the log, and **tears the Job down** —
golden paths are never Deployments. Fail-closed: a build/apply failure is exit 2, a smoke failure exit 1.

**Job names are run-scoped (2026-10-03):** `gp-<lang>-<framework>-<run>`, where `<run>` is `p<pipeline number>` in CI
(e.g. `gp-go-gin-p240`), `h<epoch>` by hand, or `GOLDEN_PATH_RUN_ID`; each Job is also labelled `golden-path/run`.
Before this, two overlapping runs used the same names and deleted each other's Jobs mid-smoke — pipelines #238
(manual) and #239 (nightly-images) failed together on 2026-10-03, 13 + 12 `SMOKE FAILED` with no log. List one run's
Jobs while it is going: `kubectl -n golden-paths get jobs -l golden-path/run=p240`.

## Sequence

```mermaid
sequenceDiagram
    participant CI as golden-path-smoke step
    participant BK as buildkitd
    participant Reg as registry
    participant K as k8s API
    participant Job as smoke Job
    loop each of the 21 golden paths
        CI->>CI: copy path into a fresh mktemp context
        CI->>BK: buildctl build --no-cache
        BK->>Reg: push the path image
        CI->>K: apply run-to-completion Job under SA golden-path-runner
        K->>Job: start image in ns golden-paths
        Job->>Job: curl /ready and /hello then exit 0
        CI->>K: wait for complete then read log then delete Job
    end
    CI-->>CI: all 21 served then torn down
    Note over CI: build fail exit 2 · smoke fail exit 1 · never a silent pass
```

## Run it

In CI it runs itself — the `golden-path-smoke` step in `.woodpecker/golden-path-1..3.yml` (three shards, `GOLDEN_PATH_SHARD`) (after the test/scan lanes) invokes
`scripts/run-golden-path-jobs.sh` in a `moby/buildkit` step pod that also installs `kubectl`, under the dedicated
**`golden-path-runner`** SA (`backend_options.kubernetes.serviceAccountName`, enabled by the agent's
`WOODPECKER_BACKEND_K8S_SERVICE_ACCOUNT_NAME_ALLOW_FROM_STEP`). RBAC is least-privilege: Job management ONLY in
`golden-paths` (`k8s/golden-paths/golden-paths-rbac.yaml`, Argo app `golden-paths`). By hand from any in-cluster
context that can reach `buildkitd.woodpecker.svc:1234`:

```bash
bash scripts/run-golden-path-jobs.sh            # all paths
bash scripts/run-golden-path-jobs.sh go/echo    # one path
bash scripts/run-golden-path-jobs.sh --dry-run  # plan only, no build/apply
```

Scope a CI run to one language while developing — the step reads the `GOLDEN_PATH_ONLY` pipeline variable
(unset = all 21, the cron/full-regression default; set = only those path(s), so a new language
builds+smokes in seconds instead of rebuilding every path cold):

```bash
woodpecker-cli pipeline create --branch main --var GOLDEN_PATH_ONLY=dotnet/aspnet edtbl76/weyland-lab
```

## Validated live — pipeline #95 (2026-09-08)

`golden-path-smoke` green end-to-end. Every one of the 21 paths built via buildkitd and served in-cluster:

```
== frontend/astro ==   SMOKE OK: image serves + SSR-renders
...
== python/fastapi ==   SMOKE OK: image serves — /ready ok, /hello -> {'service': 'golden-python-fastapi', 'message': 'hello, weyland'}
...
== rust/rocket ==      SMOKE OK: image serves
OK — all 21 golden path(s) served in-cluster and were torn down.
```

Getting this green flushed a chain of latent build bugs the retired hello fixtures never exercised — all fixed:
the Java lanes moved to JDK 21 (paths target release 21); the node test runner now installs deps on the
`node --test` branch (Fastify needs its module); the Go Dockerfile bases moved `golang:1.23`→`1.26`; each path now
builds from a **fresh mktemp context** (identical per-language Dockerfiles were cross-contaminating buildkit's
incremental context sync — `golden-go-fiber` had been building `golden-go-echo`'s source); and the Java runtime
stage copies `smoke.sh` from the context, not the build stage.

## Validated live again — CI #530 (2026-10-27), after the B227 dependency sweep

Every golden path's dependencies moved that week (Dependabot showed 242 alerts; the samples held most of them): Ruby
puma 7.2 with committed `Gemfile.lock`s, Rust prometheus 0.14 (actix without default features), Go x/net 0.62, Next
16, vitest 5, Astro 7, Angular 22 (TypeScript 6, jest 30), **Remix migrated to React Router 8** (`frontend/react-router`),
Expo SDK 58. The full fixture matrix then ran (CI #530, the first green run with all of it); its `golden-path-smoke`:

```
== frontend/react-router ==   ... > react-router build ... SMOKE OK: image serves + SSR-renders
== ruby/rails ==              SMOKE OK: image serves
== rust/actix ==              SMOKE OK: image serves
...
OK — all 44 golden path(s) served in-cluster and were torn down.
```

The Expo app is a client with no smoke Job; the same run's `test-react-native` exported its web bundle (`Exported:
dist`), after `CI=true` was set on that step (Expo 58's CLI rejects Woodpecker's `CI=woodpecker` as a boolean, CI
#528). The go x/net bump re-ran its own lane (CI #534: `test-go` + echo/gin smoke green). End state on
2026-10-28: a full-repo `osv-scanner` run exits 0, and the one accepted sample finding with no upstream fix
(deepmerge 4.3.1, test/build-time config merging) is recorded in `osv-scanner.toml`.

Two build bugs the sweep surfaced, both fixed: the six frontend Dockerfiles `COPY . .` after `npm ci` with no
`.dockerignore`, so a local checkout's `node_modules` overwrote the fresh install (a local Next 16 build shipped Next
15); and `.react-router/` (generated route types) is now ignored by git and the image build.

## Negative case — watched failing (the exit contract is real)

The exerciser is fail-closed, and it was watched failing repeatedly on the road to green — a step nobody has
seen fail is not a gate. The contract: **2** = could not run (a build/apply couldn't complete), **1** = an image
built but its smoke MISBEHAVED, **0** = every path served. Observed live:

- **exit 2 — build failure (#94, java/micronaut):** the runtime stage copied `smoke.sh` from the build stage where
  it never existed → `failed to compute cache key: "/app/smoke.sh": not found` → the script printed
  `BUILD FAILED: registry.weyland.lab/golden-java-micronaut:latest` and exited **2**. The CI step went red; nothing
  read as a pass.
- **exit 2 — wrong source compiled (#92/#93, go/fiber):** `go build` failed on an import fiber's source never
  had → `BUILD FAILED` → exit **2** (root-caused to buildkit context reuse; fixed with a fresh mktemp context).
- **fail-closed decision checks (bats-proven, no cluster):** an explicit target with no Dockerfile, a path missing
  its `.smoke`, or an empty tree each exit **2** with a named reason (`scripts/tests/run-golden-path-jobs.bats`).

Because each failure is exit 2 (not 1) and the step carries **no `failure: ignore`**, a build that can't run can
never be mistaken for a clean pass — the exact absence-as-success this whole effort removes.

## Deep contract v2 — the python/fastapi reference (B163 / B260, RUN 2026-11-25)

The paths are being deepened to one uniform contract (`/items` with validation, an error envelope, request-id
middleware, config, DI, lifecycle, tracing) in each framework's idiom:
[concepts/golden-path-capabilities.md](../concepts/golden-path-capabilities.md). The reference:

**1. Unit tier** (the `test-python` lane): 30 TestClient tests, one per contract row, 100% coverage of `main.py`.

**2. The image serves the v2 sequence** (what `golden-path-smoke` runs in its Job):

[rogueone]
```
cd /home/edwardmangini/IdeaProjects/weyland/golden-paths/python/fastapi && docker build -q -t golden-python-fastapi:local . && docker run --rm golden-python-fastapi:local python smoke.py
```
Seen: `SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence` (create → get → list → 404 envelope
→ 422 envelope → X-Request-ID echo).

**3. Integration tier against real backends** (`.woodpecker/golden-integration.yml`): Postgres, Valkey, Redpanda and
MinIO started as Woodpecker `services:` sidecars; CI #741: `golden-integration: python OK (1 path(s))`, 5 passed,
45 s in parallel with the other workflows. **Node (B262):** `integration-node`, the same sidecars; locally against real
containers, 2026-11-27: `golden-integration: node OK (3 path(s))`, 6/6 per path (the shared adapters, including kafkajs
to Redpanda, and each path's HTTP API on Postgres). The Node image smoke is the same sequence:

[rogueone]
```
cd /home/edwardmangini/IdeaProjects/weyland/golden-paths/node/nestjs && docker build -q -t golden-node-nestjs:local . && docker run --rm golden-node-nestjs:local sh -c "$(cat .smoke)"
```

**4. A scaffold works out of the box:** `scripts/new-service.sh python/fastapi orders-api <dir>` produced a service
whose tests pass (30, 100%) and whose image passes the same smoke.

**Watched failing:**
- `GOLDEN_GREETING=other` → `SMOKE FAIL: /hello returned 200 {... 'message': 'other'}`, exit 1; `GOLDEN_GREETING=` →
  the service refuses to start (`ValueError: GOLDEN_GREETING must not be empty`).
- The integration tests with no backend settings: `refusing to run (an unchecked backend is never 'passed')`; with
  Valkey stopped: `FAILED integration/test_backends.py::test_valkey_serves_the_second_read`.
- The runner: an unknown ecosystem, a backend that never answers, and nothing to test are each exit 2
  (`scripts/tests/golden-integration.bats`).
- On the way to green: CI #739 (MinIO killed at teardown, exit 137, because `commands:` wraps a service in a shell; and
  a JUnit report written relative to the wrong directory) and CI #740 (`trunk-upload`: "no JUnit reports" — it reads
  only `<dir>/<source>/*.xml`). Each failed the workflow loudly; each fix has a regression test.

## Next

- **B160** — extend the suite to a second wave of languages (Angular, C#/.NET, PHP, Ruby, Elixir, Kotlin, Scala, C/C++, Clojure).
- **B163** — deepen all 48 paths to deep contract v2: Python (B260, B261) and Node (B262) are done, and B263's Java batch
  (Spring Boot, Quarkus, Micronaut: `golden-integration: jvm OK (3 path(s))` against real backends, 2026-11-29) and
  its second batch (Ktor, http4s, Ring, Compojure: `kotlin OK`, `scala OK`, `clojure OK (2 path(s))`); Go (B264, CI
  #758/#760) and Rust (B265, CI #763); .NET, Ruby and PHP (B266, CI #768 and #772), the BEAM (B267, CI #772) and the long tail
  (B268, CI #789/#790), the frontends (B269, CI #792/#793) and the mobile clients (B270, CI #794/#795), below.

**B266 in CI #768 (49fc24d4, 2026-12-01)**, read from the step logs:

```
test-dotnet       self-check OK: dotnet propagated the deliberate failure (exit 1)
                  Passed!  - Failed:     0, Passed:    35, Skipped:     0, Total:    35 - Tests.dll (net10.0)
test-ruby         24 tests, 80 assertions, 0 failures, 0 errors, 0 skips          (rails, then sinatra)
test-php          OK (25 tests, 101 assertions)        (4 of them start FrankenPHP for real)
integration-dotnet  Passed: 7 ... golden-integration: dotnet OK (1 path(s))
integration-ruby    7 tests, 12 assertions, 0 failures (x2) ... golden-integration: ruby OK (2 path(s))
integration-php     OK (7 tests, 15 assertions) ... golden-integration: php OK (1 path(s))
golden-path-smoke   dotnet/aspnet, ruby/rails, ruby/sinatra, php/slim:
                    SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence
sonar-gate          QUALITY GATE STATUS: PASSED   (new coverage 85.0, 0 new issues)
```

Watched failing on the way: each process test of the PHP path under a mutation (no tracer flush: no span; an early
store close: `the store closed while a request was in flight`); the migration race test with the advisory lock removed
(PHP 3/3, Ruby 3/3: `42P07` / `23505`); a dev package in the PHP image (`integration/dev package vendor/predis is in
the image`); CI #767 red on an Ubuntu mirror outage and on Sonar (7 duplicated literals, coverage 78.3% < 80%).

**B267 in CI #772 (e7052f0b, 2026-12-01)**, read from the step logs:

```
test-elixir       23 tests, 0 failures, 1 excluded     (phoenix; then plug, the same; 4 of each run `mix run` for real)
test-erlang       All 22 tests passed.                   (cowboy; 4 of them start the application in a BEAM of its own)
integration-beam  7 tests, 0 failures (x2) ... golden-integration: beam OK (3 path(s))
golden-path-smoke elixir/phoenix, elixir/plug, erlang/cowboy:
                  SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence
coverage ratchet  coverage held: phoenix 81.31%, plug 85.49%, cowboy 59%   (and .NET, Ruby, PHP: B266's lanes)
```

Watched failing on the way: a drain test that released its request at 0.5 s passed with Cowboy's drain removed (Ranch
gives every connection 5 s), so it holds the request 6 s and now fails without the drain; the Elixir smokes broke
`kubectl apply` (a raw `"` in the YAML, CI #769) and were then OOMKilled at 256Mi with two VMs (CI #770, read from
kube-state-metrics); the race test without the advisory lock (3/3 per language: `42P07` / `23505`); an integration
client made a runtime dependency (`integration client redix is in the release`).

**B268 in CI #789 (7bdb168d) and #790 (d4fe730d), 2026-12-03**, read from the step logs: the long tail, ten paths, every
one Postgres only.

```
test-<lang>        self-check OK: <lang> propagated the deliberate failure (exit 1)      (all ten)
coverage ratchet   swift 97.03 (+ mobile/swift-ios 100.00), dart 75.60, haskell 77.92, julia 98.58, perl 92.5,
                   r 80.58, lua 96.35, ada 97.47, c 98.10, cpp 96.90   (held or recorded)
integration-<lang> ok 1 - the migration takes the same advisory lock as every other ecosystem
                   ok 2 - Postgres stores items across a reopen
                   ok 3 - concurrent opens migrate the table once
                   ok 4 - the handler on Postgres
                   golden-integration: <lang> OK (1 path(s))   (perl lua julia r dart swift haskell ada c: #789; cpp: #790)
golden-path-smoke  swift/vapor-app dart/shelf haskell/scotty julia/oxygen perl/mojolicious r/plumber lua/openresty
                   ada/aws c/libmicrohttpd cpp/httplib: SMOKE OK
```

Watched failing on the way: the drain without the in-flight wait (AWS and libmicrohttpd cut the request: their stop
does not drain; cpp-httplib's does, so its test fails instead when the store closes first); the race test without the
advisory lock (3/3 for Ada, C and C++; Haskell 2/3); test-swift OOMKilled building SwiftPM's coverage JSON (CI #784);
the Ada image unbuildable from a comment on its `FROM` line (CI #787); integration-cpp OOMKilled compiling libpqxx
under the 2Gi default (CI #789, reproduced locally); and two CI flakes traced to their causes, not retried: a test stub
that raced its writer (CI #785/#786) and rocket's coverage depending on a connect-retry race (CI #788).

**B269 in CI #792 (424a30ec) and #793 (d7292f0c), 2026-12-04**, read from the step logs: the six frontends on the
adapted v2, each smoke serving the recorded contract fixture (eight real python/fastapi answers) as its backend.

```
test-node          self-check OK: react propagated the deliberate failure (exit 1)
                   self-check OK: nextjs propagated the deliberate failure (exit 1)
                   coverage held: vite-react, astro, react-router, nextjs 100%; angular, vue recorded 100%
golden-path-smoke  frontend/angular frontend/vite-react frontend/vue:
                     SMOKE OK: image serves; /items and /items/1 render the contract fixture (spa)
                   frontend/nextjs frontend/react-router frontend/astro:
                     SMOKE OK: image serves; /items and /items/1 render the contract fixture (ssr)
sonar-gate         OK (the two render.mjs hotspots reviewed SAFE, with the reason)
```

Watched failing on the way: four mutations per frontend (no empty state, no field error, no loading state, an envelope
without its request id), each Red; the SPA smoke against a build whose list hides the item names; the SSR smoke against
a build that renders no item elements (the names were still in Next's RSC payload); jsdom refusing to run the bundles'
ES modules until `render.mjs` evaluated them with `vm.SourceTextModule`; Node's fetch rejecting Angular's jsdom
`AbortSignal`; Angular's scripts resolving against `/items/` instead of `<base href>`. Found on the way: react-router
8.5.0's two HIGH SSR advisories, fixed by an owner-approved re-lock at 8.5.2.

**B270 in CI #795 (575d3853), 2026-12-04**, read from the step logs: the mobile clients on the adapted v2, each tested
over the same recorded contract fixture. Widget and component level only: no emulator, simulator or device runs.

```
test-flutter        +19 ~1: All tests passed!        coverage held: flutter:golden-paths/mobile/flutter = 100.00%
                    ✓ Built build/web
test-react-native   Tests: 16 passed, 16 total       coverage held: react-native:golden-paths/mobile/react-native = 100%
                    Exported: dist
test-swift-tokamak  Executed 21 tests, with 0 failures    Bundle generation finished successfully
test-swift          [25/25] Testing AppTests... (swift-ios: 24, plus the gated selfcheck)
                    coverage held: swift:golden-paths/mobile/swift-ios = 100.00%
                    (its SwiftUI screens are never compiled in the lab: no macOS, B168)
sonar-gate          OK
```

Watched failing on the way: four mutations per client (no empty state, no field error, no loading state or a reload
that keeps the stale list, an envelope without its request id), each Red; every selfcheck; CI #794 (82a134c1) red on
the new Flutter coverage ratchet, 100% to 99.38%: the formatter had put the "No tags." branch on its own line, and no
test showed a tagless item (now one does, with the recorded `create_second` item). Also found: the scaffolder refused
every mobile path (no Dockerfile) and a scaffolded frontend kept "edit the source" in its JSON fixture copy; both
fixed (owner-approved), and a scaffold of each mobile client passes its lane in its CI image.

**B163 close-out in CI #796 (634bc978), 2026-12-04**, read from the step logs: the four JVM paths outside Java, which
had no coverage extractor, now ratcheted (owner: "Close the JVM gap first"; JaCoCo 0.8.16 and lein-cloverage 1.2.4
owner-approved).

```
test-kotlin    coverage held: kotlin:golden-paths/kotlin/ktor = 53.0%           (Gradle's jacoco plugin, an init script)
test-scala     coverage held: scala:golden-paths/scala/http4s = 44.7%           (the JaCoCo agent on sbt, JaCoCo's CLI)
test-clojure   coverage held: clojure:golden-paths/clojure/compojure = 84.02%
               coverage held: clojure:golden-paths/clojure/ring = 83.93%        (cloverage, the :default selector)
```

Watched failing on the way: http4s measured 41.4% at first, because the agent's package list was read from the Scala
sources only and missed the shared Java integration module (a test written Red, then fixed); the Sonar precheck failed
closed on the Groovy init script (no analyser; `.gradle` now a known non-analysed type, test first). 47 of the 48
paths now hold a coverage line; swift-tokamak cannot (carton reports no coverage), the one recorded exception.
