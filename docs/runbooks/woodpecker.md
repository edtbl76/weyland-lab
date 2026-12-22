# B56 — Woodpecker CI Runbook — weyland (CI/CD)

Self-hosted CI/CD (Woodpecker) on k3s — the Port **CI/CD** category and the lab's first build automation.
Server + agents in ns `woodpecker`; UI at `woodpecker.weyland.lab`; GitHub OAuth login. Now a **shared build farm
running a mixed fleet** on ONE server, routed by the built-in `backend` agent label: **weyland jobs = `kubernetes`
backend** (steps run as **pods in the cluster**, so pipelines can build/deploy the weyland apps); **STUD.io jobs =
`local` backend** (steps run on **rogueone's host shell** + native docker, which carry the real
Go/Node/pyenv/Playwright toolchain). STUD.io's full CI (3 workflows) runs green on the farm as of B57b — see
[the CLI/mixed-fleet section](#studio-ci--cli-access-mixed-fleet-b57b). Chart: `woodpecker-ci/woodpecker`.

---

## What it is
- **woodpecker-server** (StatefulSet) — UI + orchestration (HTTP :80, gRPC :9000), SQLite at `/var/lib/woodpecker`.
- **woodpecker-agent** (×2) — pull work, spawn each step as a **k8s pod** (the chart's RBAC lets them create
  pods/PVCs in ns `woodpecker`). Server↔agent share `woodpecker-default-agent-secret` (chart-created).
- Values: `k8s/woodpecker/woodpecker-values.yaml`.

## Deploy
1. **GitHub OAuth app** (github.com → Settings → Developer settings → OAuth Apps → New): Homepage
   `https://woodpecker.weyland.lab`, callback `https://woodpecker.weyland.lab/authorize`. → Client ID + Secret.
2. Secret + namespace + cert + install:
```bash
kubectl create namespace woodpecker
kubectl create secret generic woodpecker-secret -n woodpecker \
  --from-literal=WOODPECKER_GITHUB_CLIENT='<id>' --from-literal=WOODPECKER_GITHUB_SECRET='<secret>'
# wildcard cert into the ns (ingress TLS):
kubectl get secret weyland-wildcard-tls -n weyland -o json | jq 'del(.metadata.namespace,.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.managedFields,.metadata.ownerReferences)' | kubectl apply -n woodpecker -f -
helm repo add woodpecker-ci https://woodpecker-ci.org && helm repo update
helm install woodpecker woodpecker-ci/woodpecker -n woodpecker -f k8s/woodpecker/woodpecker-values.yaml
```
3. **rogueone `/etc/hosts`:** `192.168.1.243 woodpecker.weyland.lab` (it doesn't use CoreDNS; the OAuth redirect
   is browser-mediated so login works on the LAN). Then `https://woodpecker.weyland.lab` → Login → GitHub.

## The LAN trigger constraint (important)
**GitHub can't reach `woodpecker.weyland.lab`** (no public ingress), so it can't deliver push webhooks → **pushes
do NOT auto-trigger builds**. Activating a repo still works (login + repo list are outbound/browser). Trigger via
the **Run pipeline** button or **cron**. (Same wall that parked B30. To get push-triggered CI you'd expose
Woodpecker publicly or run a poller — not done.)

## STUD.io CI & CLI access (mixed fleet, B57b)
STUD.io's CI was migrated off its own local Woodpecker onto this server (B57b, proven live 2026-08-17). Key wiring:
- **Local-backend agents:** STUD.io's 4 agents (`woodpecker-agent-1..4`, systemd units on **rogueone**, registered
  `agent_id` 4–7) advertise `backend=local` and run steps on the host shell + native docker (`studio_db` on
  `/var/run/docker.sock`). Every STUD.io workflow pins `labels: {backend: local}` so it can't schedule onto a
  weyland k8s agent (an UNLABELED workflow in v3.17 can land on ANY connected agent).
- **Two LAN NodePorts** (Argo apps `woodpecker-grpc` + `woodpecker-http` in `raw-extras.yaml`) bridge the
  off-cluster agents + CLI:
  - **gRPC `192.168.1.243:30900`** (`woodpecker-grpc-lan`) — how the local agents register (h2c; trust =
    `WOODPECKER_AGENT_SECRET`).
  - **HTTP `192.168.1.243:30980`** (`woodpecker-http-lan`) — the REST/UI port for the CLI. The public URL is behind
    `traefik-forward-auth` (Keycloak), which **302-redirects Bearer API calls** to login, so `woodpecker-cli` can't
    use `woodpecker.weyland.lab`. This NodePort bypasses Traefik; trust = the caller's PAT. (Replaces the old ad-hoc
    port-forward; the lab is NodePorts only.)
- **CLI** (`~/.local/bin/woodpecker-cli` v3.17; creds in `~/.config/studio/woodpecker-cli.env` — `WOODPECKER_SERVER=http://192.168.1.243:30980` + PAT, gitignored). Trigger + watch a STUD.io run:
```bash
. ~/.config/studio/woodpecker-cli.env; export PATH="$HOME/.local/bin:$PATH"
woodpecker-cli pipeline create edtbl76/stud.io --branch main   # runs all 3 workflows
woodpecker-cli pipeline ps  edtbl76/stud.io <N>                 # poll step state
woodpecker-cli pipeline log show edtbl76/stud.io <N> <STEP>     # tail a step log
```
- **Repo secrets on the server** (repo `edtbl76/stud.io`, events `push`,`manual`): `sonar_token`,
  `minio_svc_access_key`, `minio_svc_secret_key`. Missing/wrong-event secrets → whole-config PARSE error
  ("secret not found"), not just a failed step.
- Same LAN-webhook constraint as below applies — STUD.io runs are CLI/manual-triggered (auto-trigger = B57a).

## weyland image CI → CD (B57a)
The weyland-lab pipeline (`.woodpecker/`, eight workflows since B200; the build is `.woodpecker/deliver.yml`) builds the weyland-built images (`weyland-tool-server`, `weyland-dagster-*`,
`weyland-rag-index`, `feast-server`, `weyland-flink*`, `store-scaler`, `scan-suite`, `guardrails-structure`,
`nemo-guardrails`) and deploys them **via git**, replacing the manual `scripts/build-push-images.sh` + hand-bumped
tags. Steps: `detect-changes → build → kubeconform → deploy-handoff`.
- **git-as-seam:** CI never calls `argocd sync`. `deploy-handoff` bumps the image tag in the tracked manifests,
  pushes a branch, and opens a **PR** (`github_token` repo secret); **you merge** → Argo reconciles → rollout.
- **SoT = `scripts/ci/images.tsv`** (image → build context → tracked manifests, lockstep pairs together). The three
  step scripts are `scripts/ci/{detect-changes,build-images,open-deploy-pr}.sh`.
- **Change detection is stateless:** each manifest already carries `:git-<oldsha>`; `detect-changes` diffs the
  image's context from that SHA to HEAD and rebuilds only what changed (BuildKit registry cache makes it cheap).
- **Tags = `git-<short-sha>`** (was hand-bumped `vN`). `IfNotPresent` + a unique tag → nodes re-pull.
- **Trigger:** nightly cron `nightly-images` **01:00 NY** (`0 5 * * *` **UTC** — Woodpecker crons are UTC, see
  `schedules.md`) + manual (`woodpecker-cli pipeline create edtbl76/weyland-lab --branch main`). No LAN webhooks.
- **On-demand golden-path smoke (B164) — build+serve SPECIFIC golden paths in minutes, skipping the ~75-min lane suite:**
  ```bash
  woodpecker-cli pipeline create edtbl76/weyland-lab --branch main \
    --var SMOKE_ONLY=smoke --var GOLDEN_PATH_ONLY='dart/shelf erlang/cowboy'
  ```
  `SMOKE_ONLY=smoke` makes every heavy lane skip (they carry `when: *skip_on_smoke` = `SMOKE_ONLY != "smoke"`); only
  `golden-path-smoke` runs, scoped by `GOLDEN_PATH_ONLY` (space-separated `<lang>/<framework>`; unset = all ~44).
  Since B200 step 4 the smoke runs as three workflows, `golden-path-1..3`, each on a round-robin third of the selected
  paths (`GOLDEN_PATH_SHARD`). A smoke run of one path builds it in one shard; the other two report "no golden path
  in this shard" and pass.
  Proven #133/#134 (~1 min for one path, ~15 min for all 9 B164 paths). Notes hard-won building this:
  - **The sentinel is the STRING `smoke`, never a boolean.** `--var SMOKE_ONLY=true` is YAML-coerced to a bool and the
    string compare then errors → the pipeline is filtered empty (server returns HTTP 204, CLI prints `error: EOF`).
  - **Gate on `--var` at the STEP, never the workflow.** Re-tested on v3.18 (2026-11-18, B200, throwaway branch
    `b200-var-test`, #681/#682): a workflow-level `when: evaluate` NEVER sees a `--var`, not even in the first workflow
    (both var-gated workflows were filtered out with `B200_TEST=go`: HTTP 204, CLI `error: EOF`). A workflow-level
    `evaluate` on a built-in (`CI_PIPELINE_EVENT`) works, and a STEP-level `evaluate` sees the var in any workflow of a
    split. A workflow whose steps are all skipped still runs its clone (~8 s) and reports success. (The older note said
    "only the FIRST workflow's `when`"; that was wrong, not merely out of date.) (`pipeline deploy`/`deployment`-event selection is a 403 for this token — permission-walled.)
  - A plain `create` with no var, and the nightly cron, still run the **full** pipeline (manual-full preserved).
- **Lean language matrix (B177) — skip the ~46 fixture-language lanes when you didn't touch them.** Steps inside one
  workflow run SEQUENTIALLY (RWO workspace); since B200 the lanes are spread over four parallel `fixtures-*` workflows,
  but every skipped lane is still time and memory you don't need. When a change
  is production/docs/scripts only (not `golden-paths/`), gate the fixture lanes off with `RUN_FIXTURES=0`. Compute it
  from the working tree **BEFORE you push** (an empty post-push diff fails closed to the full matrix — by design):
  ```bash
  eval "$(SELECT_BASE=<pre-push origin/main sha> bash scripts/ci/select-fixtures.sh --plan)"   # sets the three vars below
  # ... git push ...
  woodpecker-cli pipeline create edtbl76/weyland-lab --branch main --var RUN_FIXTURES="$RUN_FIXTURES" \
    --var FIXTURE_LANES="$FIXTURE_LANES" --var GOLDEN_PATH_ONLY="$GOLDEN_PATH_ONLY"
  ```
  **Per-lane selection (2026-10-18):** `--plan` narrows a change confined to golden paths (or to lane steps in
  `.woodpecker/fixtures-*.yml`) to just the lanes that test it — `FIXTURE_LANES` = the lane keys (`test-<key>`/`scan-<key>`, e.g.
  `swift`), `GOLDEN_PATH_ONLY` = the changed golden paths that have a Dockerfile (for `golden-path-smoke`). The mapping is
  the lanes' OWN discovery (`run-lang-tests.sh <lang> --list-roots`), so `golden-paths/mobile/swift-ios` selects `swift`.
  `FIXTURE_LANES=''` = every lane (full), `'none'` = no lane (a golden path only the smoke covers, e.g. `python/flask` —
  python is a production lane that always runs). Anything shared, unmapped or unreadable stays full. The Swift 6.4.1 push
  that ran all 46 lanes (#413) replays as `FIXTURE_LANES='swift' GOLDEN_PATH_ONLY='swift/vapor-app'`. Plain `0`/`1`
  output (no `--plan`) is unchanged.
  Each fixture lane gates on its own key — `SMOKE_ONLY != "smoke" && RUN_FIXTURES != "0" && (FIXTURE_LANES == "" ||
  (" " + FIXTURE_LANES + " ") contains " <key> ")` — and `golden-path-smoke` additionally skips in a narrowed run with no
  smoke target; `ci-select-fixtures.bats` fails any fixture step that does not gate on its own key. An UNSET var reads `"" != "0"`
  → runs, so a plain `create` and the nightly cron still do the **full** matrix (the safe default — B160's "CI is the
  proving ground" for the golden paths). Production lanes (test-python/shell/java, scan-java, the two integration
  lanes) keep `when: *skip_on_smoke` and always run. The selector reads `ci-langs.yaml` (the manifest: production
  lanes + `fixture_trigger_paths`) and fails closed — an undeterminable diff, any change under a trigger path, or a
  missing/unparseable manifest all yield `1`. Tests: `scripts/tests/ci-select-fixtures.bats`.
  **Trigger paths cover the machinery, not just the fixtures (2026-10-03):** the golden-path smoke runner
  (`scripts/run-golden-path-jobs.sh`), the `scripts/lib/common.sh` it sources and the `k8s/golden-paths/` RBAC were
  missing, so a change to the smoke runner got a LEAN run that skipped `golden-path-smoke`, the only step that runs it.
  An audit in `ci-select-fixtures.bats` now fails if any script a lean-gated step runs, or anything it sources, is not
  a trigger path. **After a push**, compute the selector against the pre-push commit:
  `RUN_FIXTURES="$(SELECT_BASE=<origin/main before the push> bash scripts/ci/select-fixtures.sh)"`. `golden-path-smoke` is
  lean-gated too (`SMOKE_ONLY == "smoke" || RUN_FIXTURES != "0"`), so a lean run skips the all-~44-paths build.
  **The pipeline (`.woodpecker/` since B200; `.woodpecker.yml` before) is compared by content, not by name (2026-10-16):** pipeline #382 ran the full matrix for hours
  because one line was added to `repo-guards`, a step every lean run executes anyway. The selector now loads the
  merge-base and current copies and compares only what can change a fixture lane: every top-level key (labels, `when`,
  shared anchors) and every step whose `when` gates on `RUN_FIXTURES`, with anchors resolved. A change confined to
  ungated steps selects lean. A base it cannot read or parse, or a file with no gated step at all, still selects `1`.
  Decision flow: [flow-lean-ci-selector.md](../diagrams/flow-lean-ci-selector.md).
  **Full-matrix memory safety (B177 Phase 2 — closed on evidence, 2026-09-24):**
  - **Per-step caps already exist.** The `woodpecker` ns has the B93 `default-memory` LimitRange (128Mi request / 2Gi
    limit) on every step that declares no resources; the heavy compile lanes carry explicit 4–6Gi limits. Measured
    #168 step peaks: most < 1 GiB, heaviest ~1.2–2.8 GiB. Mother's kubelet already reserves 2Gi system + 1Gi kube with
    `eviction-hard memory.available<1.5Gi` (`nodes/mother/host/rancher/k3s/config.yaml`).
  - **The nightly full matrix is not the problem.** 19 recorded `nightly-images` cron runs: **0 killed**; every failure
    was a code-level lane (sonar-gate, scan-erlang, test-haskell, linear-sync, test-python). Memory is flat day and
    night (~4–7 GiB free), so moving the 01:00 cron buys nothing.
  - **Ad-hoc FULL runs are the exposure.** The only two kills (#169/#170) were full runs launched ~23:43–00:45, as the
    Dagster pre-dawn batch started; free memory dipped to 1.36 GiB (below the eviction threshold) and the kernel
    OOM-killer fired. **So: trigger ad-hoc runs LEAN (above)** — including image ships: `RUN_FIXTURES=0
    bash scripts/ship-images.sh` (the loop passes it through since 2026-09-26; see `ship-images.md`). A third kill,
    **#191 (2026-09-26, 15:05–16:54, daytime)**, was a full ad-hoc ship: the agent lost the API server
    (`http2: client connection lost`) and the server expired the task (`queue: task expired`) at minute 108. If you genuinely need the full matrix on demand, run it
    outside 00:00–01:00, or let the 01:00 nightly do it. **Even a LEAN run is killed if it is still running when the
    nightly fires** (#252, 2026-10-04, a lean ship started 00:54): at 05:01 UTC the server logged `database is locked`
    (SQLite, while the cron created the full matrix), the agent's lease extension failed (`sql: no rows in result
    set`), and the server expired the task (`queue: task expired`) — every remaining step `killed`. Nothing is wrong
    with the change; re-run the ship once the nightly is past. (The "no ship after ~00:30" rule this led to was
    retired 2026-10-12, below.)
    **Fixed at the root 2026-10-05 (B201):** `WOODPECKER_DATABASE_MAX_CONNECTIONS: '1'` (woodpecker-values.yaml) — SQLite
    admits one writer; a 100-connection pool made the metrics writer, cron scheduler, lease extensions and log store
    race inside it (9 locks on 10-04). Alerts `WoodpeckerDatabaseLocked` / `WoodpeckerTaskExpired` (Loki ruler,
    `k8s/loki/loki-rules-configmap.yaml`) — both fire on the 10-04 incident replayed. The 00:30 rule was kept until a lean
    run started ~00:55 had survived the nightly (B201 acceptance).
    **Proven on demand 2026-10-06 03:01Z (no waiting for 01:00):** lean #270 started, then the REAL `nightly-images`
    cron fired via the API (`POST /api/repos/2/cron/2` → #271, event `cron`) 20 s later — the #252 collision. #270
    finished `success`; #271 ran 17 steps clean until stopped; server + agents logged **0** `database is locked` /
    `task expired` / lease failures (51 server lines scanned). Repeated twice more the same hour (#272/#273,
    #274/#275): 3/3 lean runs `success`, 0 locks. **The "no ship after 00:30" rule is RETIRED (2026-10-12, owner):**
    7 consecutive lock-free nights (10-05→12) confirmed it, two with real overlaps (night 2: lean #279 under the
    nightly #280; night 6: a manual ship #320 alongside the nightly #319). Ships may start at any hour. If a lock ever
    returns, `WoodpeckerDatabaseLocked` / `WoodpeckerTaskExpired` page Telegram; reinstate the rule while you look.
    **Soak check (one per night, B201 criterion 3)** — in Grafana → Explore → Loki (agents: the Grafana MCP
    `query_loki_logs`), over the night 04:00–11:00 UTC (00:00–07:00 NY), and its control:
    ```
    {namespace="woodpecker", container="server"} |~ "database is locked|task expired"
    ```
    Pass = 0 lines **and** proof that Loki can see this stream (a query that cannot see the stream also returns 0).
    The server logs at **error level only**, so a healthy night writes **nothing** — "the unfiltered selector returns
    lines for the window" fails on every clean night (found 2026-10-08: no server line since 2026-10-06 18:03 across
    several pipelines). The stream proof is instead: (a) the unfiltered selector over a wider window back to the
    pod's last line returns that line, from the **same** pod (`kubectl -n woodpecker logs woodpecker-server-0
    --tail=1 --timestamps` names it), and (b) the positive control: the SAME `|~` filter with that last line's message
    added as an alternative (e.g. `|~ "cannot close log stream|database is locked|task expired"`) over `now-7d` returns
    it, which proves the line filter matches on this stream. The old control (2026-10-04's #252 incident) aged out of
    Loki's 7-day retention (`loki-values.yaml` `retention_period: 168h`) on 2026-10-11 and now returns 0, like a
    blind query. If the pod's last line is itself older than 7 days, neither proof is possible: record the night as
    **unprovable**, never as a pass. Tally: `docs/backlog.md` B201.
    **Alert delivery drill** (proves a Loki-rule alert reaches Telegram; expires in 2 min, labelled `drill=true`):
    ```
    kubectl -n weyland exec deploy/weyland-guard -c weyland-guard -- python -c "import json,datetime as dt,urllib.request; n=dt.datetime.now(dt.timezone.utc); a=[{'labels':{'alertname':'WoodpeckerTaskExpired','severity':'warning','source':'loki','drill':'true'},'annotations':{'summary':'DRILL — WoodpeckerTaskExpired (delivery test; nothing is wrong)'},'startsAt':n.isoformat(),'endsAt':(n+dt.timedelta(minutes=2)).isoformat()}]; print(urllib.request.urlopen(urllib.request.Request('http://monitoring-kube-prometheus-alertmanager.monitoring.svc.cluster.local:9093/api/v2/alerts',data=json.dumps(a).encode(),headers={'content-type':'application/json'},method='POST'),timeout=10).status)"
    ```
    Pass = `alertmanager_notifications_total{integration="telegram"}` +1, `…_failed_total` unchanged (2026-10-06:
    13,476 → 13,477, failed 17 → 17). If the nightly itself ever starts getting killed, the remaining
    lever is capacity (headroom on mother) — a sizing decision, not a CI change.
- **Build engine = a persistent `buildkitd` Deployment** (`k8s/woodpecker/buildkitd.yaml`, Argo app
  `woodpecker-buildkitd`), NOT build-in-the-step-pod. The `build` step is a thin `buildctl --addr tcp://buildkitd:1234`
  client that mounts nothing. **On timberback since 2026-11-17** (B200 step 3a): pinned there with a 12 GiB limit and
  its own cache volume `buildkitd-cache-tb`, because on mother it peaked at 5.34 of 6 GiB with one golden-path stream.
  Callers reach it through the Service, so nothing else changed; the image is pinned by digest (it was `:latest`).

**Why the daemon (hard-won 2026-08-18):** daemonless BuildKit inside an ephemeral Woodpecker step pod could not do
its snapshot mounts on this k3s cluster. In order we cleared: (1) **`fs.inotify.max_user_instances` on MOTHER** — the
step pods run on mother, so raise it there (512→8192; codified `nodes/mother/host/sysctl.d/99-weyland-buildkit.conf`;
setting it on rogueone does nothing); (2) rootless BuildKit's nested userns doesn't inherit that raise; (3) privileged
needs **AppArmor-unconfined** too; (4) `/var/lib/buildkit` on the pod's nested overlay forces the `runc-native`
snapshotter, whose bind-mounts EPERM; (5) even overlayfs-on-a-real-fs-PVC + **repo `--trusted-security`** (without
which Woodpecker silently drops `privileged`), the mount **still** EPERM'd in the step pod. A long-lived buildkitd does
those mounts in its own stable mount namespace — the standard buildkit-in-k8s pattern — and moots all of the above.
The daemon is privileged + AppArmor-unconfined **in its own manifest** (accepted: internal CI daemon, ns-isolated).
- **Build-status → Port** (`ci_pipeline`) is **DONE (B63, 2026-08-19)** — a `notify-port` step feeds the
  `weyland_ci_reliability` dashboard; see [the CI reliability signal section](#woodpecker--port-ci-reliability-signal-b63-done-2026-08-19).

## Pipelines
- The pipeline is the **`.woodpecker/` directory on GitHub**, one `*.yml` per workflow (B200, 2026-11-18; it was
  `.woodpecker.yml`). Woodpecker reads it from the forge, NOT your local checkout: if it's only local, the UI says
  "nothing to run". Steps use the k8s backend (each step = a pod). Layout and rules: `.woodpecker/README.md`.
- `.yamllint` at the repo root tunes the `yaml-syntax` check: `extends: relaxed` + `line-length: disable`
  (80-col is meaningless for commented k8s manifests; keeps the checks that catch real breakage).

**Run the nightly now** (`nightly-images`, cron 2 on repo 2), for example after the scheduled run failed on a
since-fixed commit. It fires the cron immediately, as event `cron`, on the CURRENT `main`, the same as the 05:00 UTC
run; the response names the new pipeline. Never run it while another pipeline is mid-flight: the server's SQLite
lock makes overlapping runs collide (§ above, the #252 collision).

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && curl -sS -m 30 -X POST "$WOODPECKER_SERVER/api/repos/2/cron/2" -H "Authorization: Bearer $WOODPECKER_TOKEN" | python3 -c "import json,sys; d=json.load(sys.stdin); print('pipeline', d['number'], d['event'], d['commit'][:8], d['status'])"
```

Used 2026-11-04: #574 failed on the pre-fix commit (trivy's installer, B88 follow-up); the on-demand run became #576
on `644db2d4`.

## Woodpecker → Port: CI reliability signal (B63, DONE 2026-08-19)
A `notify-port` step POSTs each run's terminal status to a Port webhook DS, mapped to the **`ci_pipeline`** blueprint
(id `repo-number`, unique per run → build history). A **`weyland_ci_reliability`** Port dashboard aggregates it
(status pie + counters + runs table) — the weyland reliability view Port's stock **GitHub-Actions-only** DORA boards
can't provide. Docs: [../diagrams/flow-ci-reliability-signal.md](../diagrams/flow-ci-reliability-signal.md) ·
[../demos/ci-reliability-signal.md](../demos/ci-reliability-signal.md).
- The ingest URL lives in a **Woodpecker repo secret `port_ingest_url`** (env `from_secret`) — keeps the key OUT of
  the public YAML. Events: weyland-lab `cron,manual`; stud.io `manual,pull_request,push`.
- Payload built with `printf` (clean JSON, no quote-escaping): number/status/repo/branch/commit/event/url.
- **The step differs by backend, because of a DAG subtlety:**
  - **weyland-lab** (`kubernetes`, **eight** workflows since B200) — `notify-port` runs in the `finish` workflow, which
    `depends_on` every other workflow and runs on success or failure. It does NOT read `$CI_PIPELINE_STATUS` (that sees
    only `finish`, which succeeds: #683). It asks the API through `scripts/ci/pipeline-status.sh`. (Until B200 the
    pipeline was one workflow, so the env var was final at the last step; proven then by run #12.)
  - **STUD.io** (`local`, **three parallel** workflows) — `$CI_PIPELINE_STATUS` reflects the **whole** pipeline, which
    isn't final while sibling workflows run, so it reads **empty** at main's notify time. Fix = **two status-gated
    steps** (`notify-port-pass` / `notify-port-fail`) that **hardcode** the status, each `depends_on` **every** prior
    step. Proven: #14 → failure, #15 → success. Only `main` reports (all 3 share the pipeline number → id collision).

## What lives ONLY in the server's SQLite, and how to recreate it (B137)

The server's whole state — activated repos, their ids, trust flags, repo secrets, and **crons** — is a SQLite file
on a PVC at `/var/lib/woodpecker`. None of it is in git and there is no OpenTofu provider for it, so a rebuild or a
lost PVC loses all of it **silently**. Deleting the manifest is not an option the way it was for a finished Flink
job: these are live configuration. So the definition is recorded here instead, and the live state is watched.

Verified against the live API 2026-08-24. Values are the ones to recreate, not a recollection:

| Repo id | Repo | active | `trusted` |
|---|---|---|---|
| 1 | `edtbl76/stud.io` | true | network `false` · volumes `false` · security `false` |
| 2 | `edtbl76/weyland-lab` | true | network `false` · volumes `false` · **security `true`** |
| 3 | `edtbl76/ServiceTransformation` | true | network `false` · volumes `false` · security `false` (B245; `local` backend) |
| 4 | `edtbl76/emangini-tailwind-nextjs-contentlayer` | true | network `false` · volumes `false` · security `false` (B245; `kubernetes`) |
| 5 | `edtbl76/Algopedia` | true | network `false` · volumes `false` · security `false` (B245; `kubernetes`) |
| 6 | `edtbl76/grkit` | true | network `false` · volumes `false` · security `false` (B245; `local`; replaced GitHub Actions) |
| 7 | `edtbl76/MyBodyGraph` | true | network `false` · volumes `false` · security `false` (B245; `local`; private; its GitHub Actions `deploy.yml` gates on this pipeline's `ci/woodpecker/...` commit status) |
| 8 | `edtbl76/freejack` | true | network `false` · volumes `false` · security `false` (B245; `local`; private) |

Repos 3–8 were activated 2026-11-11 with `woodpecker-cli repo add <GitHub repo id>` (ids from
`gh api repos/edtbl76/<repo> --jq .id`). **Org secret** (owner `edtbl76`, every repo inherits it; a repo secret of the same
name wins, so weyland-lab keeps its own): `trunk_org_token`, events `cron, manual, push`, recreated with:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && woodpecker-cli org secret add --org edtbl76 --name trunk_org_token --value "$TRUNK_ORG_TOKEN" --event manual --event push --event cron
```

`weyland-lab`'s `trusted.security: true` is load-bearing: without it Woodpecker **silently drops** `privileged`
from a step, which is one of the five things that had to be cleared before BuildKit worked (see the buildkitd
section above). A rebuilt repo defaults it to `false` and the failure looks like an unrelated EPERM.

**Crons** — repo 2 only:

| id | name | schedule | timezone | branch | enabled |
|---|---|---|---|---|---|
| 2 | `nightly-images` | `0 5 * * *` | UTC | `main` | **true** |

**`--enabled` is not a default.** `nightly-images` was created `enabled: false` on 2026-08-18 and never fired for
four days while `docs/schedules.md` documented a running daily build. A disabled cron emits nothing at all — no
run, no error, no metric — and `next_exec` simply freezes at its first-ever slot.

**Repo secrets** (values are NOT recorded here; recreate from `scripts/.env` and the Port webhook DS):

| Repo | Secret | Events |
|---|---|---|
| 2 `weyland-lab` | `cosign_key`, `github_token`, `port_client_id`, `port_client_secret`, `port_ingest_url` | `cron`, `manual` |
| 2 `weyland-lab` | `linear_api_key` (**READ-ONLY** key = `LINEAR_API_KEY_RO` in `scripts/.env`), `sonar_token` | `cron`, `manual`, `push` |
| 2 `weyland-lab` | `linear_comment_key` (**write** key = `LINEAR_API_KEY` — the B190 `issue-readiness` step posts one comment per issue) | `cron`, `manual`, `push` |
| 2 `weyland-lab` | `slack_webhook_deploys` (B184 — Slack `#deploys` incoming webhook = `SLACK_WEBHOOK_DEPLOYS`; the `notify-slack` step posts a failed pipeline) | `cron`, `manual`, `push` |
| 2 `weyland-lab` | `trunk_org_token` (B189 — Trunk's legacy org token = `TRUNK_ORG_TOKEN`; the `trunk-upload` step uploads every pipeline's JUnit to Trunk Flaky Tests). No image filter: Woodpecker's image filters work for plugins only, and on a commands step the whole pipeline errors (#588) | `cron`, `manual`, `push` |
| 1 `stud.io` | `sonar_token`, `minio_svc_access_key`, `minio_svc_secret_key` | `manual`, `push` |
| 1 `stud.io` | `port_ingest_url` | `manual`, `pull_request`, `push` |

(Re-listed live 2026-09-24 with `woodpecker-cli repo secret ls <repo>` — the table had drifted: `cosign_key`,
`port_client_*`, `linear_api_key` and `sonar_token` were missing.)

**Rotate/set a repo secret** (canonical command; value read from `scripts/.env`, never pasted; re-state EVERY
event — see below). `linear_api_key` holds the **read-only** Linear key: `check-linear-sync.sh` only reads, and
the write-capable `LINEAR_API_KEY` stays local for the view/initiative scripts (least privilege, 2026-09-24):

```bash
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && woodpecker-cli repo secret update --repository edtbl76/weyland-lab --name linear_api_key --value "$LINEAR_API_KEY_RO" --event cron --event manual --event push
```

The B190 `issue-readiness` step's secret (create once with `add`; rotate with `update` and the same flags). It must
exist BEFORE the pipeline (`.woodpecker/platform.yml`) references it — a missing secret fails the whole config, every step:

```bash
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && woodpecker-cli repo secret add --repository edtbl76/weyland-lab --name linear_comment_key --value "$LINEAR_API_KEY" --event cron --event manual --event push
```

The B184 `notify-slack` step's secret (a failed pipeline → Slack `#deploys`). Same rule: create it BEFORE the config
that references it lands:

```bash
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && woodpecker-cli repo secret add --repository edtbl76/weyland-lab --name slack_webhook_deploys --value "$SLACK_WEBHOOK_DEPLOYS" --event cron --event manual --event push
```

The **events list is part of the secret**, not decoration: a secret that exists but does not cover the triggering
event produces a whole-config **PARSE** error ("secret not found"), not a failed step.

Recreate via the REST API (the CLI's `repo cron update` 404s on a positional repo argument, as `pipeline last`
does). `$WOODPECKER_SERVER` is the LAN NodePort `http://mother:30980`, never `woodpecker.weyland.lab` — the public
host is behind `traefik-forward-auth`, which 302-redirects Bearer calls to a login page:

```bash
set -a && . scripts/.env && set +a
curl -sS -X POST "$WOODPECKER_SERVER/api/repos/2/cron" -H "Authorization: Bearer $WOODPECKER_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"name":"nightly-images","schedule":"0 5 * * *","branch":"main"}'
curl -sS -X PATCH "$WOODPECKER_SERVER/api/repos/2/cron/2" -H "Authorization: Bearer $WOODPECKER_TOKEN" \
  -H 'Content-Type: application/json' -d '{"enabled":true}'
```

**This table is not the safety net — the watchdog is.** `cron-freshness-check` (k8s CronJob, 04:30 NY,
`k8s/pr-lifecycle/cron-freshness.yaml`) asks the Woodpecker API every day whether each cron is `enabled` and
whether `next_exec` has gone stale, and POSTs a synthetic `ScheduledWorkNotRunning` alert to Alertmanager when
either fails. It exists because a Woodpecker cron is **not a Kubernetes object** — no CronJob, no Job, no pod — so
kube-state-metrics cannot see it and no `kube_cronjob_*` metric ever will. It also fails loudly on zero crons
found, so a wiped database reads as an alert rather than a quiet green.

## Backup + restore — `woodpecker-backup` (B201, 2026-10-05)

Until 2026-10-05 the SQLite file above had NO backup (the table above is the by-hand rebuild — repos, trust flags and
the cron, but not the secret VALUES). `k8s/woodpecker/woodpecker-backup.yaml` (Argo app `woodpecker-backup`): a CronJob
at **23:50 NY** runs `scripts/sqlite_backup.py --db woodpecker.sqlite --require users --require pipelines` (the script
shared with `open-webui-backup`; embedded by `scripts/embed-sqlite-backup.sh`) **as uid 1000** — the server's own user
— and writes a consistent snapshot (SQLite online backup API) + `manifest.json` to PVC `woodpecker-backup` (mother NVMe),
keeps 7. Fails closed on a missing/corrupt db or an empty `users`/`pipelines` table → `ScheduledBackupFailed` (critical);
`ScheduledJobStale` after 26h. **The copy holds the repo secrets in the clear** (Woodpecker stores them unencrypted) —
same boundary as the live PVC.

Run one now (and before any Woodpecker upgrade):
```
kubectl -n woodpecker create job --from=cronjob/woodpecker-backup woodpecker-backup-manual-$(date +%s)
```
Expect `sqlite-backup OK (woodpecker.sqlite): /backup/woodpecker/<ts> — counts={'users': N, 'pipelines': N} files=['woodpecker.sqlite']`.

**Restore drill (non-destructive)** — opens the newest backup READ-ONLY in a throwaway pod; prints integrity, the
counts and the real table list:
```
kubectl -n woodpecker run woodpecker-restore-drill --rm -i --restart=Never --image=python:3.12-alpine --overrides='{"spec":{"automountServiceAccountToken":false,"securityContext":{"runAsUser":1000,"runAsGroup":1000,"runAsNonRoot":true},"containers":[{"name":"drill","image":"python:3.12-alpine","stdin":true,"command":["python3","-c","import glob,json,os,shutil,sqlite3; d=sorted(glob.glob(\"/backup/woodpecker/2*\"))[-1]; m=json.load(open(d+\"/manifest.json\")); shutil.copy(d+\"/woodpecker.sqlite\",\"/tmp/r.db\"); c=sqlite3.connect(\"/tmp/r.db\"); q=lambda s: c.execute(s).fetchone()[0]; print(\"backup\",os.path.basename(d),\"integrity\",q(\"pragma integrity_check\"),\"manifest\",m[\"counts\"]); print(\"tables:\",sorted(r[0] for r in c.execute(\"select name from sqlite_master where type=\u0027table\u0027\")))"],"volumeMounts":[{"name":"b","mountPath":"/backup","readOnly":true}]}],"volumes":[{"name":"b","persistentVolumeClaim":{"claimName":"woodpecker-backup"}}]}}'
```
Pass = `integrity ok`, counts matching the manifest, and the tables include `users`, `pipelines`, `repos`, `secrets`,
`crons`. Record the date in `docs/dr.md`. **First drill 2026-10-05** on `20261006T025115Z`: passed (users 1, pipelines
284); 20 tables, incl. `log_entries` — the step logs live in this SQLite file too (the log store defaults to the
database), the heaviest writer during a pipeline and one more reason for the one-connection pool.

**Restore (destructive).** Argo selfHeal reverts a scale-down, so pause the `woodpecker` app first:
`argocd app set woodpecker --sync-policy none --grpc-web` → `kubectl -n woodpecker scale statefulset/woodpecker-server
--replicas=0` → a one-off pod (uid 1000) mounting `data-woodpecker-server-0` (rw) + `woodpecker-backup` (ro) copies the
chosen `woodpecker.sqlite` over `/data/woodpecker.sqlite` and DELETES `woodpecker.sqlite-wal` / `-shm` → scale back to 1
→ `argocd app set woodpecker --sync-policy automated --self-heal --auto-prune --grpc-web`. Verify with
`woodpecker-cli repo ls` (both repos) and `woodpecker-cli repo cron ls edtbl76/weyland-lab` (`nightly-images`).


**Application-level rehearsal (B273, first run 2026-12-12).** The drill above proves the FILE; this proves the APP runs on
it ([dr.md](../dr.md) App-level restore):

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/sqlite-restore-rehearsal.sh woodpecker
```

It restores the newest backup into a throwaway pod on mother and starts the live server image (by digest) with no
agents and all traffic denied (forge calls are refused at once), then asks its API, with `WOODPECKER_TOKEN`, for the
repos, every repo's secret names and the crons, and compares them with live. The token is signed with the user's hash
stored in the database, so only the right database accepts it; `--break` empties `users` and must print
`REHEARSAL FAIL auth`. Expect `REHEARSAL OK app=woodpecker backup=<ts> …` and exit 0; `REHEARSAL FAIL <step>: …` is exit 1, and exit 2
means it could not run. The pod, ConfigMap and NetworkPolicy are deleted on exit.

## Agent pools — which node a workflow runs on (B200, 2026-11-18)

Two kubernetes-backend agent pools, chosen by label. An agent takes a workflow only if it carries **every** label the
workflow lists; an agent's extra labels do not matter.

| Pool | Where defined | Labels | Workflow slots | Step pods pinned to |
|---|---|---|---|---|
| mother | Helm chart, `k8s/woodpecker/woodpecker-values.yaml` (`woodpecker-agent`, 2 replicas) | `node=mother` | 1 per agent | mother (`WOODPECKER_BACKEND_K8S_POD_NODE_SELECTOR`) |
| timberback | `k8s/woodpecker/agent-timberback.yaml` (Argo app `woodpecker-agent-timberback`, 1 replica) | `node=timberback` | 7 (`WOODPECKER_MAX_WORKFLOWS`; 6 until step 4) | timberback |

A workflow picks its pool with `labels: { backend: kubernetes, node: <mother|timberback> }`. **A workflow whose steps mount
a node-local volume must name its `node`**: one that names only `backend` matches both pools, and on timberback a step that
mounts a `ci-cache-*` volume (on mother) cannot schedule. weyland-lab's `platform`, `deliver` and `finish` name
`node: mother`; `fixtures-haskell`, `fixtures-a/-b/-c` and `golden-path-1/-2/-3` name `node: timberback` (B200 steps 3-4), and
`fixtures-b` mounts timberback's own caches (`ci-cache-{npm,cargo,go}-tb`, `k8s/woodpecker/ci-caches-timberback.yaml`).
`scripts/tests/pipeline-layout.bats` fails if a workflow mounts a cache that lives on the other pool's node. Algopedia and
emangini-tailwind-nextjs-contentlayer name only `backend: kubernetes` and mount no volumes (checked 2026-11-18), so they
may run on either pool. The other repos run on rogueone's `backend: local` agents. That was CI #676: killed after 3 h with "0/2 nodes ... PersistentVolume's node affinity".
A step pod's workspace volume is created on its pod's node, so pinning the pod pins the volume too.

**Sizing the timberback pool:** slots = the workflows that should run at once, capped by measured memory. Steps within a
workflow run one at a time, so a workflow needs about its biggest step (CI #675: 2.96 / 2.90 / 2.63 GiB at most).
Seven slots is ~21 GiB worst case on a node with 85.5 GiB allocatable (CI #691 never took it below 70 GiB available). Too few slots shows as queue time (workflow
created to started); too many shows as timberback free memory under ~20 GiB during a full run.

**When timberback is down** its agent goes with it, so its seven workflows queue with no pod at all (`PodUnschedulable`
never fires for a pod that was never created) until the 3-hour pipeline timeout. Two existing alerts catch it instead,
both warnings routed to Slack and Telegram after 15 minutes: `KubeNodeNotReady` (the node) and
`KubeStatefulSetReplicasMismatch` (`woodpecker-agent-timberback` not ready). Stop the pipeline rather than wait out the timeout
(`woodpecker-cli pipeline stop edtbl76/weyland-lab <number>`); nothing on mother is affected.

List the agents with their labels and slots (from the REST API; the CLI has no agent command, and the response carries
each agent's token, so print only these fields):

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && curl -sS -m 30 "$WOODPECKER_SERVER/api/agents?perPage=50" -H "Authorization: Bearer $WOODPECKER_TOKEN" | python3 -c 'import json,sys; [print(a["id"], a["name"], a["backend"], "capacity", a["capacity"], "labels", a["custom_labels"], "last_contact", a["last_contact"]) for a in json.load(sys.stdin) if a["backend"] == "kubernetes"]'
```

The newest `last_contact` rows are the live agents: each restart registers a new row because the agents keep no state.

## Toolchain caches (B88 #6)

Toolchain cache PVCs: mother's two (`maven`, `trivy`) in `k8s/woodpecker/ci-caches.yaml` (RWO local-path, **hand-applied**: no Argo app includes the file, so a rebuild re-runs `kubectl apply -f /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/woodpecker/ci-caches.yaml`; listed in [cluster-bootstrap.md](../cluster-bootstrap.md)), timberback's three `-tb` copies (cargo, go, npm) in `ci-caches-timberback.yaml` (Argo); unlike
`buildkitd-cache-tb`, which Argo manages in `buildkitd.yaml`) are mounted per-lane in `.woodpecker/*.yml` via the step-level `volumes: [<pvc>:<path>]` key, each
with the matching cache env var: `ci-cache-cargo` → `CARGO_HOME=/cache/cargo` (+ a **literal** `PATH` incl.
`/cache/cargo/bin`, so `command -v cargo-llvm-cov` finds the cached binary — never `$PATH` in YAML); `ci-cache-maven`
→ `/root/.m2/repository`; `ci-cache-trivy` → `TRIVY_CACHE_DIR`; `ci-cache-go` → `GOMODCACHE`/`GOCACHE`; `ci-cache-npm`
→ `npm_config_cache`. Warm-vs-cold: `cargo install` stops recompiling (scan-rust 125s→6s), the 109 MB trivy DB stops
re-downloading (build 682s→370s) — ~9 min/run. RWO is correct: each cache is mounted by ONE workflow only (on mother: maven by `platform`, trivy by `deliver`;
on timberback: the `-tb` cargo/go/npm copies by `fixtures-b`, since B200 step 3; mother's cargo/go/npm were removed at the B200 close-out), whose steps run in order, so there is one writer at a time, which the caches need anyway
(`scripts/tests/pipeline-layout.bats` fails if a second workflow mounts one). **Apply the PVCs before the run** or step pods hang Pending.

## Image pins (2026-12-07)

**Rule:** every image the lab builds from or runs is `<image>:<exact version>@sha256:<digest>`. The digest makes it
immutable; the version tag beside it is for the person reviewing a bump. Never a floating word (`latest`, `stable`,
`edge`, `main`, …). It covers four surfaces: `.woodpecker/*.yml` steps and services, Dockerfile `FROM` and
`COPY --from=<image>`, `image:` in every manifest, and Helm values `repository:` + `tag:` pairs (the digest goes on the
tag line: `tag: v4@sha256:…`). Guard: `scripts/check-image-pins.sh` in `repo-guards` (tests:
`scripts/tests/image-pins.bats`). `scripts/local-gates.py` reads its images from `platform.yml`, so local runs the
exact images CI does.

- **Our own registry** (`registry.weyland.lab/`) needs no digest when the tag is `git-<sha>` (written by
  `ship-images.sh`) or an exact version: nothing re-pushes those tags. A floating own tag (`v4`) carries a digest.
- **Exceptions** live in `/home/edwardmangini/IdeaProjects/weyland/image-pin-exemptions.yaml`, one entry per
  file and image, each with a reason. An entry with no reason, or one whose image is gone, fails the guard.
  Kinds today: images a Helm chart picks itself (the chart version is pinned), images built on a node (`:local`), two
  bare-digest images whose version can no longer be established, and batch 2 (below).

**Why:** nightly #803 failed with no commit behind it. `koalaman/shellcheck-alpine:stable` had moved to shellcheck
0.12.0 (released 2026-12-03, four days old), which flags `state=timeout` as SC2209, while local-gates still ran the
cached 0.11.0 and passed. The cluster had the same problem: two nodes ran two different builds of one CronJob's
`python:3.12-alpine`, and the core Postgres floated on `pgvector:pg16`.

**How each image was pinned on 2026-12-07** (so no running code changed by accident):
- a **running long-lived workload** (Deployment, StatefulSet, DaemonSet) got the digest its pod was running, read from
  the pod's `imageID`, labelled with the version that digest is (found from its tags, or from the image's own
  `*_VERSION` / OCI version label). No version changed; each restarts once when Argo syncs.
- a CronJob, Job, init container or Dockerfile got the version CI pins for the same image when there is one, so CI and
  the cluster agree; otherwise the tag's current version, stepped back when it was under 14 days old.

**Rolling out the cluster pins (owner, 2026-12-07: "Two batches"):** pushing a pin restarts each changed workload once
(the pod spec changes even when the image is identical), because every Argo app auto-syncs.
- **Batch 1** (pushed first): Dockerfiles, CronJobs and Jobs, and stateless services.
- **Batch 2** (owner, 2026-12-08: "Do it."): the stateful core: Postgres (core and MusicBrainz), Valkey, Neo4j,
  Mongo, Timescale, Cassandra, MySQL, ClickHouse, CockroachDB, Qdrant, Weaviate, MinIO, etcd, Redpanda, Keycloak,
  Langfuse and traefik-forward-auth, each on the digest it was running (all confirmed fetchable by digest first).
  Found while pinning, and left as they are because pinning must not change versions:
  - **Langfuse web and worker run different versions** (web 3.227.1, worker 3.225.1): each floated on `:3` and pulled
    at a different time. B272 (EMA-378) moved the worker to 3.227.1 on 2026-12-22: on 3.225.1 it could not run the
    v3 background migration `20261022_encrypt_legacy_webhook_headers` ("Cannot find module"), which v4 requires finished.
  - **Weaviate runs a release candidate**, `1.38.0-rc.1`.
  - **traefik-forward-auth** is a 2020 build whose exact version can't be established (it is not the image `2.2.0`
    is now), so it is pinned as `:2@<digest>`.

**Bump an image** (a deliberate change, reviewed like code):
1. Pick the version and check that it was **released** at least 14 days ago. That is the release date, not the
   image's push date: official images are rebuilt for OS patches, which re-pushes old versions.
2. Resolve its multi-arch index digest. Paste the whole `<image>:<version>@<digest>` into every line that uses the image:

[rogueone]
```
docker buildx imagetools inspect node:24.22.3-alpine3.24 | grep -m1 '^Digest:'
```
3. Run `python3 /home/edwardmangini/IdeaProjects/weyland/scripts/local-gates.py`; it pulls and runs the new image.

**A rebuild is not a bump:** when upstream re-pushes the same tag for an OS patch, our digest keeps the old build until
someone bumps it on purpose. That's intended: CI and the cluster change only by a commit.

**Docker Hub's anonymous limit** (found 2026-12-07): the nodes have no Docker Hub mirror (k3s `registries.yaml` mirrors
only our registry), so every Docker Hub pull counts against an hourly per-IP limit (100/hour). Many digest lookups or a
CI run that pulls dozens of new images can use it up; a pod that then needs a pull fails with `429 Too Many
Requests`. Pins help (a pinned image with the default `IfNotPresent` is never re-pulled once a node has it). Check the
remaining quota before a bulk lookup with a HEAD on Docker's test repo (`ratelimitpreview/test`): it returns
`ratelimit-remaining`.

**Held back on 2026-12-07 by the 14-day rule** (each was the floating tag's target that day; bump when eligible):

| Image | Pinned | Held back from (released) | Eligible from |
|---|---|---|---|
| `koalaman/shellcheck-alpine` | v0.11.0 | v0.12.0 (2026-12-03); SC2209 at `run-scan-suite.sh:41` already fixed | 2026-12-17 |
| `alpine` (was `latest`) | 3.24.4 | 3.25.0 (2026-12-03) | 2026-12-17 |
| `node` (24, 24-alpine, 24-slim) | 24.22.3 | 24.23.0 (2026-11-30); `-alpine3.24`, not 3.25 | 2026-12-14 |
| `erlang` | 27.3.4.19 | 27.3.4.20 (2026-11-24) | 2026-12-08 |
| `rust` (was `1-slim`) | 1.100.0-slim | 1.100.1 (2026-11-27) | 2026-12-11 |
| `cljkondo/clj-kondo` | 2026.10.26 | 2026.12.07 / 2026.12.01 | 2026-12-15 |
| `pipelinecomponents/yamllint` | 0.35.27 | 0.35.28 to 0.35.31 (pushed 2026-11-28/29) | 2026-12-13 |

## Gotchas (hard-won)
- **Install apt packages through `scripts/ci/apt-install.sh`, never a bare `apt-get install`** (2026-11-10). Nightly
  #622's `test-ada` failed on `404 Not Found` for `perl-base`: the install ran ~3 min on a slow mirror, and Ubuntu's
  security pocket replaced the package in between, so the fresh index already pointed at a deleted `.deb`. The helper
  re-runs `apt-get update` and retries up to 3 times (15 s apart), then fails closed naming the packages; it passes its
  arguments through to `apt-get install -y`, so a step keeps its own flags. `scripts/tests/apt-install.bats` fails if
  any step in `.woodpecker/*.yml` calls `apt-get install` directly. The helper is a fixture trigger path (`ci-langs.yaml`),
  so changing it re-runs the fixture lanes.
- **Step `volumes` need repo trust:** the SERVER rejects them with `Insufficient trust level to use volumes` unless
  the repo's `trusted.volumes` is set (`PATCH /api/repos/<id>` `{"trusted":{"volumes":true}}`). **`woodpecker-cli
  lint` does NOT catch this** — trust is a server-side repo setting, so lint passes and the pipeline compiles to
  `error`. Same lint-vs-server class as the colon-space trap below.
- **YAML colon-space:** a `curl -H "Content-Type: application/json"` line in `commands` makes YAML parse it as a
  *map* (`cannot unmarshal map … into string`). Put multi-command shell in a **`|` literal block**.
- **Port webhook mapping must be Saved** before the event fires — there's **no replay**; re-run the pipeline
  after saving the mapping (first run's event is lost if the mapping wasn't saved yet).
- **notify step with no `depends_on` fires a false green (B63):** `when: status:` evaluates the moment a step is
  eligible, not at workflow end. A notify step whose only implicit dep is `clone` runs right after `build` — while the
  status is still `success` — and reports before scan/e2e/perf fail. Make notify the **terminal stage**:
  `depends_on: [<every other step>]`.
- **`$CI_PIPELINE_STATUS` is wrong on a multi-workflow run (B63, B200):** STUD.io's parallel workflows read it
  **empty** while siblings ran (Port drops an empty-enum `status` silently: ingest returns `ok:true` but writes **no
  entity**), and weyland-lab's separate `finish` workflow read it as **`success`** while another workflow had failed
  (#683, 2026-11-18), with `when: status` likewise seeing only its own workflow. Never trust it across workflows:
  weyland-lab's `finish` asks the API instead (`scripts/ci/pipeline-status.sh`; anonymous read, public repo), and
  STUD.io hardcodes the status in two `when:status`-gated steps.
- **Config must be on GitHub**, not just local — Woodpecker reads from the forge head.
- Benign agent log: `could not persist agent config at /etc/woodpecker/agent.conf` (agent persistence is off;
  harmless — the agent just re-registers on restart).
- `WOODPECKER_BACKEND_K8S_STORAGE_RWX: false` + `local-path`: each workflow's workspace is an RWO volume on its pool's
  node, so steps inside one workflow run sequentially; workflows run in parallel (B200).
- **A step can run under a dedicated ServiceAccount (B153):** the agent sets
  `WOODPECKER_BACKEND_K8S_SERVICE_ACCOUNT_NAME_ALLOW_FROM_STEP: 'true'` (woodpecker-values.yaml), so a step may
  opt into a named SA via `backend_options.kubernetes.serviceAccountName`. **OFF by default** upstream (a
  multi-tenant privilege-escalation vector) — safe here (solo, single-repo). Used by the **`golden-path-smoke`**
  step, which runs as **`golden-path-runner`** (a dedicated SA in ns `woodpecker`, automount on) so its Job-management
  RBAC is bound to that SA, NOT the namespace `default` SA — which the B95 automount hardening
  (`k8s/rbac-default-sa-noautomount.yaml`) + `scripts/check-sa-automount-collisions.sh` forbid. Without the flag the
  agent silently IGNORES `serviceAccountName` and the step runs as `default` → its kube calls get Forbidden. RBAC +
  SA live in `k8s/golden-paths/golden-paths-rbac.yaml` (Argo app `golden-paths`); the step itself is
  `scripts/run-golden-path-jobs.sh` (see [demos/golden-paths.md](../demos/golden-paths.md), [design/golden-paths.md](../design/golden-paths.md)).
  Its smoke Jobs are named per run (`gp-<path>-p<CI_PIPELINE_NUMBER>`), so a manual pipeline that overlaps the
  nightly-images cron no longer deletes the cron's Jobs (the #238/#239 collision, 2026-10-03).

## Pointers
- **Step catalog (café menu of every CI step + how to select a subset):** [woodpecker-step-menu.md](woodpecker-step-menu.md)
- Values: `k8s/woodpecker/woodpecker-values.yaml` · pipeline: `.woodpecker/` (8 workflows, layout in its `README.md`) + `.yamllint` (repo root)
- Port: `ci_pipeline` blueprint + `woodpecker` webhook DS + `weyland_ci_reliability` dashboard (B63) + Launcher `endpoint/woodpecker`
- STUD.io CI: 3 workflows (main · plugin-scanner · roadie) on the farm via `local`-backend agents on rogueone (B57b DONE) — `flow-woodpecker-studio-ci` + `demos/woodpecker-studio-ci.md`
- weyland image CI→CD (B57a DONE): buildkitd daemon → registry → tag-bump PR → Argo — `flow-weyland-image-ci` + `demos/weyland-image-ci.md`
- CI reliability signal (B63 DONE): run outcome → `ci_pipeline` → dashboard — `flow-ci-reliability-signal` + `demos/ci-reliability-signal.md`
