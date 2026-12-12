# Definition of Done

The weyland Definition of Done — the hard gate every body of work passes before it's "done." This page is the
**canonical, published** version (the RAG corpus + the shared reference); it supersedes any private note. A
capability is **NOT done** until ALL nine pillars hold. "Ran once" ≠ done.

> Added 2026-07-14; grown through B64 (render-verify), B69 (operational completeness), B111 (metrics-scrape
> ServiceMonitor + Grafana dashboard made explicit monitoring criteria), 2026-08-05 (tier rebalance at close-out —
> keep High/Medium/Low roughly equal), 2026-08-05 (B82 — one source of truth for a cross-surface taxonomy), and
> 2026-08-06 (B47 — the security / code-quality scan as a standing per-batch gate, Pillar 7), and 2026-08-23
> (B135 — **Pillar 8, cascading changes**: the DoD graded the thing built but never what it implied, so a new
> dataset could ship uncatalogued and a new timer undocumented without a single check going red), and
> 2026-09-01 (**Pillar 5 — full-tracker reconciliation on every DoD run**, not just the unit in hand: the
> Linear ↔ backlog sync is a standing sweep the gate drives to clean each time, because grading only the
> current item let drift accumulate on every other one), and 2026-09-26 (B194 — **Pillar 9, disaster recovery**:
> "backed up" was one bullet inside Pillar 6, so a backup could run nightly for months with no restore ever tried,
> its copy on the same disk as the original, and no single page listing what the lab could lose).
> Applies retroactively and going forward.

## 1. Documentation sweep (every batch)

- **arch.md** — a **substantial** entry: comparative placement (why this vs the alternatives), a decision
  matrix/tradeoffs, and diagrams. Not a one-line entry — `arch.md` is a deliverable.
- **api.md + hosts.md** — updated for EVERY endpoint / host / IP / DNS / subdomain change.
- **placement.yaml — a row for every new workload** (B198): a Deployment/StatefulSet/DaemonSet/CronJob, a host systemd
  service or timer, a Proxmox guest — with its `state`, `move` and `target` (where it goes on the two-node cluster). GUARDED, not hand-ticked: the
  nightly `placement-coverage` CronJob fails naming anything running with no row (and prints the row to add); run
  `scripts/embed-placement.sh` after editing the file so the CronJob reads the same inventory.
  **Host units and host config files** (B180) also carry `source` (the repo copy) and `path` (where it is installed),
  and a timer carries `every`; a non-unit host file (a drop-in, an `/etc` config, an apparmor profile) goes under
  `host_config:`. GUARDED: `check-placement.sh` fails on a host file in the repo with no row, and the nightly
  `machine-inv-drift` host check fails (Kuma → Telegram) on a file not installed or differing from its repo copy, a
  hand-installed unit with no row, a failed unit, or a stale timer.
- **schedules.md — the timer reconciliation check (every batch that adds/moves/removes a timer).** `docs/schedules.md`
  is the single source of truth for **every timer class** — Dagster schedules, DataHub managed ingestion, k8s
  CronJobs, node systemd timers, **and Woodpecker crons**. On any timer change, **reconcile the live timer against
  `schedules.md` in the same batch** — a timer that runs but has no row (or a row with no live timer) is **drift**,
  same failure mode as an unlisted host in `hosts.md`. The row must record the **NY-equivalent time, cadence, weight
  (heavy/light), and owner system**. Two hard constraints on every new/changed timer:
  - **Off-hours rule** — it runs ONLY in the pre-dawn window (~00:00–06:00 NY), **never mid-day**; the single node
    cannot absorb a scheduled job stacking on a manual/interactive load (2026-08-07 incident: a noon
    `timeseries`/`catalog`/`datahub_catalog_emit` cluster + a manual datasets-hydrate saturated mother, control
    plane unreachable). **Mid-day is manual-only.** (schedules.md Design Rule #5.)
  - **No heavy-on-heavy** — a new heavy timer must not share its slot with an existing heavy job; check the
    timetable for the nearest heavy neighbour before picking a time. **Clock caveat:** Woodpecker crons run in **UTC**
    (not NY-pinnable) — pick the UTC expression so the NY-equivalent stays off-hours in **both** EDT and EST.
  - **One clock** — a k8s CronJob sets `timeZone: America/New_York` (schedules.md Design Rule #1). Four weekly scans
    sat on `Etc/UTC` at Sunday 08:00–11:00 NY, mid-day and sliding an hour at each DST change, until the 2026-10-19
    DoD audit (B228).
  - **Prove a timer change now, not at its next tick** — the applied spec plus one on-demand run from the same
    definition (Pillar 5: never wait on a scheduled run).
  - **A change to what a timer DOES re-runs all of these, not only the duration** (2026-10-21). B213 made the weekly
    scan-suite ~25 minutes longer and its DoD re-checked the freshness budget, but not the off-hours or one-clock rules
    the same job was already breaking; B228 caught that three days later. Changing a job's runtime, weight or
    dependencies counts as changing its timer.
- **Runbook** — `docs/runbooks/<x>.md` with the real operational commands.
- **Query cookbook** — `docs/query/<x>.md` if the workflow adds a queryable surface.
- **platform-map** — `docs/platform-map.html` (+ `docs/data-mesh-map.html`) refreshed for any component add / remove /
  rename / status change (the visual maps iframe'd by the **Platform Maps** nav section, `docs/platform-maps/`). They
  drift silently — a removed service leaves a ghost card.
- **Port catalog** — the Port.io catalog (blueprints + entities: `component` / `resource` / `k8s_workload`
  links, integrations) reflects the change. Port is the "see" layer; if it claims an integration/entity that
  isn't real (or misses one that is), that's **drift** — reconcile it, don't let it accumulate.
- **Relevance sweep — EVERY docs-site section, every batch** (not just the new page): check `runbooks/` ·
  `demos/` · `diagrams/` (C4 **and** `flow-*`) · `query/` · `concepts/` · `validation/` · `units/` · top-level
  (`arch`/`hosts`/`api`/`tools`/`schedules`/`README`/`platform-map`). Renaming/retiring one thing stales others.

## 2. Diagrams

- **Architecture (C4)** — the LikeC4 model (`docs/architecture/weyland.likec4`) updated to place the new
  component; explorer at `likec4.weyland.lab`, embedded in the C4 doc pages.
- **Sequence diagram** — every end-to-end workflow as a `docs/diagrams/flow-*.md` sequence diagram (real
  participants, ordered messages). An inline diagram in a demo does **not** satisfy this.
- **Maps** (B189, 2026-11-06) — the hand-written HTML maps under `docs/` (`maps.md` indexes them) show the systems a
  change adds or alters: a new or changed CI step on the **CI Architecture Map**, a new external system or platform
  service on the **Platform Map**, a golden-path change on the **Golden Paths Map**, and so on. `scripts/check-maps.sh`
  (repo-guards) fails when a pipeline step is missing from the CI map, its step count is stale, or a LikeC4 `ext` has no
  `data-c4` row on the Platform Map. The guard cannot judge content: a row that exists but is out of date is caught only
  by reading the map. Found when the CI map still said 23 steps against 70, and Slack, IRM and Trunk were on no map.
- **Runbook and map per deployed app** (B239, 2026-11-08) — every `deployed: true` entry in the application registry
  (`applications.yaml`) names its runbook (`runbook:`) or records why it has none (`runbook: null` + `runbook_gap:`),
  and appears on at least one map (by name, key or `map_label:`). `scripts/check-doc-coverage.py` (repo-guards)
  enforces both. Found when an audit showed Dagster, the tool-server and the RAG indexer with no runbook, and
  Sourcebot, Zoekt, Promptfoo, the A2A Inspector and OpenSearch Dashboards on no map, and no guard noticed.

## 3. Demos — `docs/demos/` (exhaustive, not sampled) — AND the demo IS the test

- A demo per workflow, with **both** a **UI walkthrough** (real URLs) and a **CLI walkthrough** (real commands,
  host-labeled, no placeholders). `docs/demos/README.md` is the ledger.
- **UAT — eyes-on, where a UI is a valid deliverable.** When the workflow produces a **UI** (a dashboard, a catalog /
  data-product page, an IDP entity, a rendered view), the UI walkthrough MUST include explicit **UAT steps**: the exact
  places to click and what to **visually confirm** — it renders without error, shows the *right* data, and is in the
  expected state. A **human puts eyes on it.** The CLI test passing is necessary but **not sufficient** when a UI is
  the deliverable — a green pipeline can sit behind a blank or wrong dashboard. List UAT steps per UI surface.
- **The demo IS the validation** — it must be **RUN end-to-end against live infra**. There are no separate
  test-instruction files; the demo's CLI steps + expected output ARE the test. A demo written but not executed
  is **not done** (still MEDIUM, not DONE). This is the anti-fabrication guarantee.
- **Enforcement (per batch, at close-out):** audit every completed item against the `docs/demos/README.md` ledger
  **as part of the close-out** (same step as the Linear sync) — a new/changed capability with no ledger row, or a
  stale one, is **not done**. (This check is what surfaced the B70/B94 demo gaps on 2026-07-23.)

## 4. Cleanup / teardown

- Any demo that CREATES data ships a teardown that removes it. Read-only demos say so.

## 5. Close-out / tracking (the unit isn't done until the tracker says so)

- **Linear** — flip the tracked issue (`EMA-*`) to Done with a completion comment (what shipped, gotchas, links).
- **Tick every acceptance box against its evidence (2026-10-21).** A closing comment that claims the criteria is
  not a ticked criterion: the DoD re-audit found 102 unticked boxes across 20 Done issues. Each `- [ ]` under
  `## Acceptance criteria` is ticked with its evidence beside it. A criterion met differently than written is
  **amended** to say what was done and why, then ticked (EMA-294 criterion 6 is the example); one not met keeps the
  issue open. `check-linear-sync.sh` check J fails a Done issue closed from 2026-10-21 on with an unticked box. Linear
  stores a tick as `[X]`; read it back over GraphQL, since the MCP response can be stale.
- **Both directions agree.** Check A fails a backlog DONE whose issue is open. Check I (2026-10-21) fails the converse:
  an issue terminal in Linear for more than 24 h while its backlog entry still carries an open marker. That is how
  B205 sat Done in Linear and LOW in the backlog for 11 days. Lead a closed entry's status with `DONE`
  (`**DONE 2026-10-19 · HIGH …**`): the first status word is the one that counts.
- **backlog.md** — flip the item to DONE with a substantial summary (backlog = ordered source; Linear = status).
- **Memory** — capture any durable, non-obvious lesson.
- **VERIFY IT — `bash scripts/check-linear-sync.sh`. Do not hand-tick this pillar.**
- **Close on evidence you can produce NOW — never wait on a scheduled run (2026-10-19, B228).** An item is not
  held open for "next Sunday's scan", "tonight's nightly" or "the next cron tick". Produce the evidence instead: the
  live spec the cluster applied (`kubectl get cronjob <x> -o custom-columns=…schedule,timeZone`), a run on demand from
  the same definition (`kubectl create job <x>-smoke --from=cronjob/<x>`, the runbook's runner, `woodpecker-cli
  pipeline create`), and the gates. "Left: the next scheduled run" is never an acceptance criterion. Say exactly
  which run proves what — a run from BEFORE a change still proves a job template the change did not touch, and the
  record must say so. (The owner, twice: "We DONT WAIT FOR TONIGHTS RUN" 2026-10-17; "We DONT WAIT ON SCANS to close
  work" 2026-10-19.)
- **Every DoD run reconciles the WHOLE tracker, not just the unit in hand (2026-09-01).**
  `check-linear-sync.sh` is a full backlog ↔ Linear sweep, so run it and drive it to **clean (exit 0)** on
  *every* DoD invocation — then **fix every drift it names, whichever item it belongs to**, before Pillar 5
  can go green. Grading only the item being closed is exactly what let the tracker drift: an item closed in
  code but never flipped, or flipped in one document and not the other, stays invisible from inside the
  checklist for the *current* unit (that is how B143 sat open two days and B148's own row was fabricated).
  The backlog is the ordered source of truth; Linear is status; wherever they disagree, **this step makes
  them agree now** rather than deferring it. A sweep that still reports drift = Pillar 5 is **not** done,
  even if the unit in hand is perfectly tracked.

> ### Why this pillar has a checker now (added 2026-08-26, B148)
>
> Pillar 5 was **the only pillar with nothing that could contradict the person filling it in.** Every other
> pillar has one — `check-mermaid.sh`, `check-doc-counts.sh`, `check-cron-freshness-budgets.sh`, the bats
> suite, eyes on a UI. Here the tick *was* the work, so it recorded intent rather than outcome.
>
> It failed exactly that way on the day it was noticed: the **B148** close-out recorded
> *"5 — Linear EMA-207, backlog flipped"* while **no Linear call had been made at all**. The issue sat in
> `Backlog`. Checking then found **B143** had also been open for two days after shipping. Neither was
> visible from inside the checklist, because the checklist is where the claim was made.
>
> `scripts/check-linear-sync.sh` compares the two documents that make claims about each other. It
> reconciles **every** backlog item (widened 2026-09-10 — all ~168 `### B/U<n>` + `**B/U<n>**` items,
> not just the ~45 with an inline `Linear EMA-##` ref), joining by the **B/U-number in the Linear title**
> (the inline ref is only a fallback for numberless titles like B156→EMA-213). Six checks:
>
> - **STATUS drift — a backlog entry marked DONE whose Linear issue is not terminal.** One-way until 2026-10-21;
>   its converse is now check I (closed in Linear for more than 24 h while the backlog still says open).
> - **A project-less OPEN issue.** This team runs multiple products (Weyland Lab, Stud.IO, …) and project
>   is the only thing separating them, so a project-less issue is invisible to *both* filtered views.
> - **PRIORITY drift — a backlog HIGH/MEDIUM/LOW tag that disagrees with the Linear priority** (Linear is
>   the tier SoT). The class that slipped past the status-only guard twice (B134, B87). Open items only.
> - **MISSING from Linear — a backlog item with no Linear issue at all** (untracked; the B128/B151 class).
> - **ORPHAN in Linear — a weyland-numbered open issue no backlog item covers**, scoped away from the
>   other products' projects, which keep their own backlogs.
> - **UNNUMBERED weyland issue — a weyland-project issue (open OR done) whose title carries no number
>   and which no backlog entry references.** The class that hid EMA-172/191/208 for weeks: the checks
>   above join on the number in the Linear title (and ORPHAN skips terminal issues), so an issue created
>   straight in Linear without a B-number is invisible to number-based reconciliation — the number is
>   both the fix and the precondition for detection.
>
> Runs **blocking in CI** (`.woodpecker/ci.yml` step `linear-sync`, secret `linear_api_key`, events
> cron+manual) *and* by hand at close-out. Locally it needs `LINEAR_API_KEY` in the gitignored
> `scripts/.env` (Linear → Settings → Security & access); a read-scoped key is sufficient.
> Exit **1** = drift; exit **2** = the guard could not run. A missing token must never read as a clean
> backlog. 36 bats cases; `--list` prints every item's verdict (status · project · tier vs linpri · orphans · unnumbered).
- **Tier rebalance — keep High / Medium / Low roughly equal. PROPOSE IT, NEVER APPLY IT UNILATERALLY (2026-08-23).**
  Completing work drains the **High** lane, so at close-out re-tier to refill it: promote the strongest
  **Medium → High**, then backfill **Low → Medium** (and, as the tail grows, close or promote stale **Low** items — a
  Low that never rises is a drop candidate). It's a pull system: High pulls from Medium, Medium pulls from Low.
  - **The rebalance is a DISCUSSION, and the human has final say.** Present the current spread, name the specific
    items proposed to move and *why each one*, and then **stop and ask**. Do not move a single item's priority
    before an explicit answer. Priority encodes what the human intends to work on next — that is theirs to set, and
    it is not recoverable from the backlog text, so a well-reasoned guess is still a guess.
  - **"No move" is a legitimate outcome and must be offered as one.** If the lanes are already within tolerance,
    say so and propose nothing; forcing a promotion to look diligent is exactly the box-checking this gate exists
    to prevent. Count *per project* as well as overall — one project's cluster of frontend work can make a shared
    High lane look healthy while another project's High is quietly empty.
  - Once decided, apply the move in **both** `backlog.md` (the HIGH/MEDIUM/LOW tag) and **Linear** (priority field + the
    `High`/`Medium`/`Low` label), in the **same** close-out step as the status flip — the two must never diverge.
  This keeps the roadmap from silently emptying High while Low accumulates. Judgment, not arithmetic: "roughly
  equal," re-derived from the current open set, not forced to exact counts.

## 6. Operational completeness (deployed capabilities must be DURABLE, not "runs once")

Grade every deployed capability against the 5 gap types (see [completeness-audit.md](completeness-audit.md)). ANY
open gap = not done:

- **Reproducible from git (GitOps)** — the workload + config rebuild from the repo: Argo-onboarded, image on
  `registry.weyland.lab` (no `:local` / `imagePullPolicy: Never`), no un-codified crontab / systemd / UI-only config.
- **Secrets restorable** — no imperative-only secret: SealedSecrets/ESO/SOPS, or a committed
  `<name>-secret.example.yaml` + `runbooks/secrets.md` index; bricking keys (e.g. lakeFS `AUTH_ENCRYPT_SECRET_KEY`)
  escrowed.
- **Monitored + alerted — the four signals (metrics, logs, traces, profiles) + alerts + synthetic, all required:**
  - **Metrics** — if the service exposes `/metrics`, ship a **ServiceMonitor** so Prometheus scrapes it (the
    retroactive gap: most pre-B65 services have none — audit `count(up) by (job)`), **plus** a **Grafana dashboard**
    for its metrics (or an explicit confirmation an existing one covers it — no active service without a dashboard).
    **Both halves are now GUARDED, not hand-ticked:** ServiceMonitor coverage by `scripts/check-servicemonitor-coverage.sh`
    (B148, nightly `servicemonitor-coverage` CronJob) and dashboard coverage by `scripts/check-dashboard-coverage.sh`
    (nightly `dashboard-coverage` CronJob + `dashboard-coverage.bats` in CI), which fails when a scraped job has no
    dashboard scoping a panel to it (`job="<job>"`) or charting a metric distinctive to it. A service covered by an
    out-of-band board the guard cannot see (its own UI, an Istio/Ray board, Uptime Kuma) is documented in the guard's
    ACCEPTED list with the reason — the same "state the condition, don't trust it" posture as the ServiceMonitor guard.
  - **Logs** — the service's container/app logs reach **Loki** (Alloy collects cluster-wide by default) and are
    **queryable in Grafana**; confirm it, and prefer structured/JSON logs where the app supports it.
  - **Traces** — if the service sits in a **multi-hop** request path, it emits spans to **Tempo** (OTel) and they
    appear in Grafana. For a **single-hop** service (e.g. an egress gateway like Bifrost), request-level tracing
    exported **to metrics** — a tracing plugin → Prometheus (latency histograms + per-request cost/tokens/errors) —
    satisfies this; full distributed spans only earn their keep across hops. Note **N/A** if it's not in a traced path.
  - **Profiles** — if the service is a profiling target (Go / pprof, or SDK-instrumented), continuous profiles reach
    **Pyroscope** and appear in Grafana's **Profiles Drilldown**; note **N/A** for services that don't profile.
  - **Alerts** — down/absence alerting routed to Telegram, with a **dead-man's-switch** (Watchdog → external
    heartbeat, not `null`). The **down case is GUARDED, not hand-ticked**: `scripts/check-alert-coverage.sh`
    (nightly `alert-coverage` CronJob + `alert-coverage.bats` in CI) fails if any scraped job has no down/absent
    alert — satisfied by the **blanket `TargetDown`** net (kube-prometheus-stack, `count(up==0) BY (job)`, one
    rule protects every job) OR a **job-scoped** rule (`up{job="J"}==0` / `absent(...)`, e.g. `LancedbExporterDown`).
    A dedicated per-service down alert is NOT required on top of the blanket net; add **service-specific**
    PrometheusRules (error-rate, saturation, a real exported metric — verify it EXISTS first, see the Bifrost
    board that charted metrics that never did) by judgment, not as blanket coverage.
  - **Synthetic 1:1** — **blackbox is the synthetic source of record.** Every user-facing host in `hosts.md` has a
    **blackbox probe target** (`k8s/monitoring/blackbox-exporter.yaml`, kept alphabetical) — **1:1, no orphans**, a
    **git-vs-git diff** of that target list against `hosts.md` each batch (add an ingress → add its probe in the same
    change, at a **working path** not blindly root). Two documented carve-outs: **(a) on-demand** hosts (the excluded
    list in the blackbox config — Flink session cluster, GPU benches) and **(b) DNS aliases** that aren't HTTPS
    ingresses (e.g. `ollama.weyland.lab` → the LAN IP:11434). Kuma is **supplementary** (UI / status page / push-heartbeat monitors / the Port `uptime_monitor`
    blueprint), NOT the coverage-of-record — don't reconcile against Kuma's PVC state.
- **Backed up (if stateful)** — any PVC/DB/object store with non-reproducible data has a backup (CronJob +
  rotation); reproducible stores say so. **Graded in full by Pillar 9** (restore tested, blast radius, a
  [dr.md](dr.md) row) — this bullet only asks that the job exists.
- **Triggered** — anything that must stay fresh has a schedule/sensor + a freshness signal, not manual-only. The
  freshness signal is **GUARDED, not hand-ticked**: a k8s CronJob needs a budget in `cron-freshness-rules.yaml`
  (`scripts/check-cron-freshness-budgets.sh`), and a Dagster schedule whose code `default_status` is RUNNING needs a
  budget row in `k8s/dagster/freshness.yaml` at ≥ 110% of its interval, with none for a STOPPED schedule
  (`scripts/check-dagster-watchdog-budgets.sh`, B196). Both run in `repo-guards`. A budgeted Dagster job that has never
  run fires `DagsterJobNeverRan`, so a schedule that never fires is not silently "fresh".

## 7. Security & code-quality scan (every batch that touches code)

Scanners are a **gate**, not a dashboard to admire. Any batch that adds or changes **code, a Dockerfile, or a k8s
manifest** runs the relevant scan and **triages the result before "done":**

- **Run** the `code-scan-suite` (the multi-language 22-tool suite — see `quality-tools.yaml`, the registry source of
  truth; B120) on-demand with **`./scripts/run-scan-suite.sh`** (clears any prior adhoc job → launches from
  `cronjob/code-scan-suite` → waits → prints findings; raw form:
  `kubectl -n weyland create job scan-suite-adhoc --from=cronjob/code-scan-suite`) — and, for changes SonarQube covers,
  `sonar-scan`. Both feed Port `security_scan` / `code_quality` (the **Code Health** dashboard). It's also a weekly
  CronJob (B69); this pillar is the **per-batch** gate on top of that safety net, not a substitute for it.
- **Shell inside a manifest is shell too** (B230, 2026-10-19). CI lints `scripts/**` AND every ConfigMap `*.sh` key and every inline
  `sh -c '<script>'` in a container's command/args (since 2026-10-21) (`scripts/check-configmap-shellcheck.sh`, in the CI
  `shellcheck` step). Run both before handoff — the exact CI
  command plus the ConfigMap guard (`docker run --rm -v "$PWD:/repo:ro" -w /repo --entrypoint sh
  koalaman/shellcheck-alpine:stable -c 'apk add --no-cache python3 py3-yaml bash >/dev/null; bash scripts/check-configmap-shellcheck.sh'`).
  A script that runs in another image must also be checked IN that image for the tools it calls (B229: the
  sonar-scanner image has no `find`).
- **SonarQube pre-check BEFORE handoff** (2026-10-13). CI's `sonar-gate` step BLOCKS the build and that night's image
  ship, and nothing in the local guard suite runs Sonar — B190 reported "all gates pass" and failed CI #279 on 18
  new-code issues. Scan every changed file Sonar covers with
  **`python3 scripts/sonar_api.py precheck <file>...`** (throwaway project, server default profiles = the ones
  `weyland-lab` uses, always cleaned up): it must print `precheck: clean`. Exit 1 names each finding; fix it or, for a
  hotspot that is genuinely fine, `sonar_api.py review-safe` after the push. Exit 2 means it could not scan — not clean.
  A finding the real project already has is listed as `already open` and not counted, **unless it sits on a line the
  change edits**: CI counts that line as new code, so the precheck does too (2026-10-16, after CI #387 and #388).
- **Triage every NEW critical / high.** Most highs are phantom (see [[code-quality-scan-triage]]) — **fix** the real
  ones; **explicitly accept** the false/systemic ones with a *documented reason* in the right place: `.trivyignore`
  (Trivy / KSV — rule-id + why), `osv-scanner.toml` (dependency CVEs), or a **bare `# nosemgrep: <rule-id>`** (Semgrep —
  rule-id ONLY; prose after `nosemgrep:` suppresses nothing). Never leave a new high un-triaged, and never blanket-
  suppress to make a number green.
- **…and zero STANDING unaccepted findings in production lockfiles** (2026-10-26). `scripts/scan-diff.py` also lists
  every OSV finding left outside `golden-paths/`, new or not, and exits 1 on any. A diff alone never re-raises a
  finding present in both runs: weyland-dagster's PyJWT/soupsieve (2 high) sat behind "0 new" for seven weeks while
  GitHub's Dependabot alerts showed them. Fix it, or accept it in `osv-scanner.toml` with a reason and an expiry.
- **Re-scan after fixes** so Port reflects the true state — a `202` from the ingest URL is queue-acceptance, **not**
  proof of an entity. "Scanned once and ignored" is not done.
- **RBAC / SA hardening guard (B95).** Any change touching a `ServiceAccount`, `RoleBinding`, `ClusterRoleBinding`, or
  `automountServiceAccountToken` runs **`./scripts/check-sa-automount-collisions.sh`** — it fails if any binding grants
  permissions to a `default` ServiceAccount (the automount-off SA), the collision that silently broke lancedb-sync
  (2026-07-20). A workload that calls the k8s API gets a **dedicated** SA (automount on), never `default`. See
  `k8s/rbac-default-sa-noautomount.yaml`.
- **AI code-review lane (B106) — run it on the change, triage like the scanners.** The adopted $0 stack (7 tools;
  [runbooks/code-review-stack.md](runbooks/code-review-stack.md)) sits ON TOP of the scanners — LLM contextual review
  the SAST lane can't do. For a change on a **PR**: the cloud bots (**DeepSource · CodeRabbit · Sourcery · Greptile**)
  auto-review + **PR-Agent** via `./scripts/pr-agent-review.sh <pr-url>` (routed through the LiteLLM gateway) — confirm
  they ran and address the real findings. For **direct-to-main** work: run **CodeScene** on the changed files via its
  MCP (`code_health_review` / `pre_commit_code_health_safeguard`) and fix Code-Health regressions before done;
  **ProxyAI** covers in-IDE review during authoring. Triaged like the scanners — fix the real ones, document-accept noise.

Runbook: [runbooks/code-quality.md](runbooks/code-quality.md).

## 8. Cascading changes (what else must move because this moved?)

**A change is almost never local.** The other seven pillars grade the thing you built; this one grades
everything that thing *implies*. Answer it explicitly before "done" — and **"nothing cascades" is a valid
answer that must still be written down**, because an unasked question and a genuinely-empty answer look
identical in a commit.

This exists because the failure it catches is silent by construction: nothing errors, no test goes red, no
alert fires. The new thing works perfectly and the surfaces that should have learned about it simply never
did. That is how the catalog starts lying, how a dataset becomes invisible to governance, and how a doc
becomes confidently wrong.

### Trigger → cascade

| You added / changed | Then these must move too |
|---|---|
| **A dataset / table / mart** | **DataHub** — ingested, in a **domain**, tagged to a **data product**, glossary terms attached, **column lineage** resolving upstream (not just the table node); **dbt** — is it a source or a mart, does it need tests-as-assertions; **data-quality** — a Soda/GE check, or a written reason it has none; **BI** — a Lightdash/Superset/Cube surface, or a written reason nobody queries it; **query cookbook** — `docs/query/<store>.md` gains real, dataset-specific queries; **the storage grid** — `docs/data-domain-storage-grid.csv` says which domain lives where; **retention/backup** if it is not reproducible |
| **A deployed service** | `applications.yaml` registry entry (or an explicit `kind: plumbing` with a reason) → Port `component`; **Kuma monitor**; a `*Down` **PrometheusRule**; **ServiceMonitor + Grafana dashboard** if it exposes `/metrics`; logs reaching Loki; LikeC4 placement; `arch.md` §6 inventory row. **`scripts/check-onboarding-completeness.sh` (repo-guards) is the standing gate for this row (B154):** each deployed service declares `deployed`/`metrics`/`ingress`; the guard VERIFIES the file-checkable gates (registry+`port_component`, LikeC4 placement, declaration completeness) and ACCOUNTS the rest per service — `--list` prints the DoD §6 matrix where ServiceMonitor/dashboard/`*Down` are LIVE (reconciled by servicemonitor-/dashboard-/alert-coverage, new services included), Kuma is MANUAL (UI-configured), logs are AUTO (Alloy), and `arch.md` §6 is curated. An undeclared conditional gate fails the guard — nothing is silently skipped. Onboard a new service with `scripts/onboard-service.sh` so it lands complete. |
| **An endpoint / host / DNS name** | `api.md`, `hosts.md`, a **blackbox probe target at a working path** (1:1, no orphans), forward-auth or a written reason it is not gated, `/etc/hosts` for new subdomains |
| **A timer** (Dagster · DataHub · k8s CronJob · systemd · **Woodpecker cron**) | `schedules.md` row with NY-equivalent + cadence + weight + owner; the off-hours and no-heavy-on-heavy checks; **a freshness signal** — something that notices when it stops, not just when it fails |
| **An image** | `scripts/ci/images.tsv` (or a written exclusion); the ship loop's gates then cover it; a `readinessProbe` on whatever runs it, since the SMOKE gate makes that a shipping requirement |
| **A repo** | every lane in the coverage matrix — CI, Port integration selectors, PR-lifecycle `PR_REPOS`, code-review stack, scan-suite, `tofu/github/` |
| **A classification used on ≥2 surfaces** | the single registry (see the cross-cutting rule below) — never re-encode it per surface |
| **A shared type / function / module** | every **call site** — `bash scripts/graphify.sh affected "<symbol>"` names them with file:line. This row exists because the other rows are all about infrastructure surfaces (services, endpoints, timers, docs) and none of them cover CODE cascade. Found 2026-08-26: `guardrails/verdict.py` is duplicated byte-for-byte between `weyland-guard` and `weyland-tool-server`, where `Hook` values are URL paths and `Decision` values are parsed from the response — a wire contract kept in sync by nothing, and no Pillar 8 row would have asked about it. (Resolved 2026-10-15, B206: both services import one package, `grkit.verdict`, pinned once — `scripts/tests/grkit-pin.bats`.) |
| **State** (a DB, PVC, bucket, or SaaS system the lab depends on) | a **[dr.md](dr.md) row** (mechanism, copy location + blast radius, RPO, retention, alert, restore command, last restore test); the backup job itself cascades through the timer row above; a restore drill before done (Pillar 9) |
| **A retirement / rename** | **the reverse sweep** — this is the one most often skipped |

### Answering the code half — `scripts/graphify.sh affected`

The table above is answered by reading and remembering. The **code** cascade — what breaks if I change
this symbol — is answered by a command:

```
bash scripts/graphify.sh affected GuardrailPipeline    # file:line for every dependent
bash scripts/graphify.sh god-nodes                     # the hubs a change is most likely to ripple from
```

**ADVISORY, NEVER A GATE**, and the reason is specific rather than cautious:

- **It is blind to shell.** Bash `source` is not a dependency edge (`.ts` 1029 import edges, `.py` 448,
  `.sh` **0**), and raw graphify answers `No affected nodes found` — byte-identical to the answer for a
  genuinely unused file. The wrapper refuses to pass that through and greps instead, but a gate built on
  it would be blind to the guard surface, which is exactly the "control that measures nothing" this
  document keeps legislating against.
- **A duplicated symbol is unanswerable.** Same-named symbols in different files collide, so
  `affected Decision` returns `No unique node match`. The wrapper then lists the colliding files —
  which is how the duplication above was confirmed. Useful, but not a pass/fail signal.
- **An empty answer is not evidence of no impact.** Treat it as "the graph had nothing to say."

Rebuild the graph first (`scripts/graphify.sh build`, ~16s) — it reads tracked source, not the working
tree. Full evaluation, limits and staged plan: `docs/concepts/graphify-adoption.md`.

### The reverse sweep

Removals and renames cascade *harder* than additions, because nothing fails: **platform-map** ghost cards,
orphan blackbox probes, stale Port entities and `k8s_workload` links, dangling doc links, a `schedules.md`
row whose timer is gone, a registry key with no workload, a dashboard querying a metric nobody emits, an
alert on a series that no longer exists. Sweep for the *absence* you created, not just the presence.

### How to run it

Walk the trigger table for the change, write the cascade list into the design/plan doc, then close each
item or record why it does not apply. Grade it like the scanners: **an unanswered cascade is not done**, and
a cascade deliberately deferred gets a backlog item, not silence.

**Worked example (B135/B131, 2026-08-23):** adding one CronJob cascaded into `schedules.md` (its row), the
`pr-lifecycle` `applications.yaml` entry (two jobs now share that Argo app, so the reason text was stale), a
sealed secret plus the `seal-secrets.sh` allow-list plus the count in `secrets.md`, a runbook, `arch.md`
§6/§9/§10b, and the freshness rule — which turned out to be missing **the watchdog itself**. Running the
timer reconciliation the same batch also surfaced three *unrelated* backup CronJobs that had no row and were
silently running on the wrong clock. None of that was the feature; all of it was the feature's wake.

## 9. Disaster recovery (every batch that adds or changes state)

**The question:** if this is lost, how do we get it back, and have we proven it? [dr.md](dr.md) is the catalog, and
this pillar gates on it. Pillar 6 asks that a backup *runs*; this pillar asks that it *restores*.

- **A dr.md row** for every system that holds non-reproducible state: the data, the mechanism, where the copy lands,
  cadence / RPO, retention, the alert when it stops, the restore command, and the **date of the last restore test**.
- **A restore test that actually ran** — restore into scratch and compare, the way the rogueone restic demo diffs
  byte-identical. "The job is green" is not a restore test. A new backup is not done until its first drill.
- **The application runs on the restored state (B273, 2026-12-11)** — matching row counts prove the data came back,
  not that the system works on it. Start the application (or its documented rebuild) on the restored copy in a scratch
  target, never over live, and assert through its own API: credentials decrypt, logins work, the objects it owns are
  listed. State split across stores restores as a pair from the same night. The row's **App-level restore** cell
  records the date and evidence, or `N/A — <reason>`; `scripts/check-dr-catalog.py` (CI) fails a row with neither,
  and a `GAP` must name the issue that closes it.
- **Blast radius stated** — say which physical medium the copy lives on. A copy on the same disk as the original
  protects against deletion, not disk loss; write that down rather than letting the row imply more.
- **Restore command in a runbook** — verbatim, per the operational just-dos. A restore improvised under pressure is
  where the second outage comes from.
- **Reproducible systems say so** — a row stating the rebuild path (re-hydrate, re-sync from git) instead of a backup.
- **Escrowed keys named** — any key a restore depends on (SealedSecrets controller key, restic password) is listed
  with where it is escrowed.

N/A only for a change that adds or alters no state at all, stated in one line. A gap found here is a **Closing Gaps**
item: it goes into dr.md's gap list and the backlog, not into silence.

## Cross-cutting: verify the render, sweep for drift

A green build is **not** proof of done — **verify the actual rendered output** the user sees after each step,
page by page. And **re-audit prior pages for drift** after each step: moving/renaming/retiring things silently
stales docs, diagrams, the platform-map, and the Port catalog. Sweep every time; don't assume earlier-verified
surfaces are still correct.

## Cross-cutting: naming & structure

Names and placement are part of "done," not cosmetic. Name every file/artifact by **what it contains or does**,
never by the batch that created it — no `b##-*` / batch-named catch-alls (meaningless to a future reader, and they
collect unrelated things into a grab-bag). Follow the **existing convention of the directory** you're adding to
(e.g. `k8s/argocd/applications/` is category-named — helm-apps / subdir-apps / loose-apps / raw-extras); put each
thing in the file its type belongs to instead of inventing a new bucket. A batch-named or miscategorized file is
drift, and gets cleaned up like any other drift.

## Cross-cutting: one source of truth for a cross-surface taxonomy (possible process)

Some bodies of work introduce a **classification that must hold identically across more than one surface** — e.g.
the B82 application taxonomy (which apps are data-owning **Applications**) spans **DataHub** (Application entities),
**Port** (the `component` / `k8s_workload` catalog), the **docs** (arch + a concept page), and the **diagrams**
(LikeC4 + platform-map). When that happens, do **not** re-encode the classification per surface — that is exactly how
drift starts. Define it **once** as a canonical, machine-readable **registry** (a single YAML/JSON/table that IS the
source of truth), and make every surface **consume or DoD-check against that one registry**. If a thing isn't in the
registry, it isn't in any surface — drift becomes impossible **by construction**, not by discipline.

**Onboarding a new app (standing close-out rule).** The moment a body of work stands up a **new deployed service**
— a pod, a UI, a runner, an nginx — it is **not done until it is registered in `applications.yaml`** (the live B82
registry): add a `port_component` entry (pure-compute → `datahub_application: false`; owns cataloged data → `true`
with `owns` URN patterns), then `tofu apply` the Port catalog (+ `emit_applications` for DataHub if it's data-owning)
and confirm `scripts/check-app-registry.sh` is green. A new service that ships without a registry entry is drift by
definition — Port and DataHub silently fall out of sync with what's actually running. The same onboarding also covers the **operational surfaces** (§6 operational
completeness): an **Uptime Kuma monitor** (LAN health → the `uptime_monitor` Port blueprint) **and** a **Prometheus
`*Down` alert** (a `PrometheusRule`, like every other service carries) — a service the catalog knows about but nothing
watches is only half-onboarded. Applies to every change that deploys a new app; the registry entry, the drift-guard
pass, the **Kuma monitor**, and the **Down alert** are all part of that change's close-out. (Example: `ge-docs`, the GE
Data Docs server — registered here as a pure-compute `ui` component, with a Kuma monitor + `GeDocsDown` rule, when its
build lands.)

This is a **possible process**: reach for it whenever the same set of things must be classified identically in **≥2
surfaces** (Port ↔ DataHub ↔ docs ↔ diagrams). Skip it for single-surface work. When it applies, the registry is the
deliverable the other surfaces are graded against in the drift sweep above.

## Why

## Applying this to REPO TOOLING (something that deploys nothing)

**Five of the nine pillars presume the thing runs somewhere.** LikeC4 placement, a UI walkthrough with
real URLs, a Kuma monitor, a `*Down` rule, a schedules row — all of it assumes a deployed workload. A
repo guard (`scripts/check-*.sh`, `scripts/graphify.sh`) deploys nothing, so those pillars evaluate to
N/A every time.

Until 2026-08-26 that N/A was decided **by convention, per run, by whoever held the gate** — and this
document says elsewhere that *"an unasked question and a genuinely-empty answer look identical."* The
same principle applies to the gate's own applicability. Ten `check-*.sh` guards now exist; none appear
in the LikeC4 model or `tools.md`, and that was never written down. So:

| Pillar | For repo tooling |
|---|---|
| **1 Docs** | The **runbook section** is the home, not `arch.md`. `tools.md` is explicitly *"every RUNNING tool… all `*.weyland.lab` UIs"* — a local script does not belong there. Add an `arch.md` row only if the tool changes how a deployed system is operated. |
| **2 Diagrams** | LikeC4 placement is **N/A** — it is not a deployed component. A `docs/diagrams/flow-*.md` **is** required when the logic is non-obvious (a decision matrix, a fallback path, a refusal). |
| **3 Demos** | The **CLI walkthrough is the whole demo** — there is no UI to put eyes on. It must still be RUN, and it must include the **negative case**: show the guard failing, with its exit code. A guard nobody has watched fail is not a guard. |
| **4 Cleanup** | Say where it writes. Prefer writing **outside the repo** entirely over gitignoring output. |
| **5 Tracking** | Unchanged. `scripts/check-linear-sync.sh`. |
| **6 Ops** | Not N/A — **restated**: say explicitly whether it runs **by hand at close-out, in CI, or on a timer, and why**. Each has a real trade: a by-hand guard only runs when someone remembers; a CI guard needs whatever credentials it reads; a CronJob needs a schedules row + freshness budget + failure rule. Record the choice, not just the outcome. |
| **7 Scan** | `shellcheck --severity=warning` (on `scripts/**` and, via `check-configmap-shellcheck.sh`, on every ConfigMap `*.sh` and inline `sh -c` script) and a `bats` suite. All are CI steps. |
| **8 Cascade** | Unchanged, and usually the only one doing real work on a tooling change. |
| **9 DR** | **N/A** when the tool holds no state; say so in one line. A tool that writes state (a snapshot, a cache worth keeping) gets a dr.md row. |

**Exit codes are part of the contract**, not an implementation detail: **1** = the estate has a defect,
**2** = the guard could not do its job. Conflating them means a missing credential reads exactly like a
clean estate — which is the failure this entire document exists to prevent.

---

Every capability must be **placed** (arch/diagrams), **operable** (runbook/api/hosts), **demonstrable** (UI+CLI
demo, executed), **investigable** (sequence diagram + history), **reversible** (cleanup), **closed out** (Linear +
backlog), **operationally durable** (reproducible / secret-restorable / monitored / backed-up / triggered),
**scanned** (the security / code-quality gate, findings triaged not ignored), and **recoverable** (a dr.md row
and a restore that was actually tested).
Add all nine pillars as explicit acceptance criteria in every design/plan doc.
