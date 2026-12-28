# Langfuse — LLM observability (B103)

Self-hosted **Langfuse v4.95.0, on the new data model** (`events_only`: every write and read uses the v4 `events` tables; B276, 2026-12-26; § The new data model) at `langfuse.weyland.lab` (Keycloak forward-auth). Traces / scores / prompts / online
evals for every LLM call that routes through LiteLLM. Manifests: `k8s/langfuse/langfuse.yaml`; Argo app in
`k8s/argocd/applications/subdir-apps.yaml`. Memory: `b103-langfuse`.

## Architecture — reuse-first

Only the two **stateless** compute pods (`langfuse-web`, `langfuse-worker`) live in `k8s/langfuse/`. Every stateful
plane is an **existing lab service** — this is what makes it fit the single node (the old "dedicated ClickHouse won't
schedule" concern is void; the marginal cost is just the two pods):

| Plane | Reused service | Notes |
|---|---|---|
| Transactional | `weyland-postgres` (`langfuse` DB) | **STRICT mTLS** → pods are meshed (`sidecar.istio.io/inject: true`) |
| Analytical (traces/obs/scores) | `clickhouse.data-mesh` (`langfuse` DB) | **`CLICKHOUSE_CLUSTER_ENABLED=false`** (single-node) |
| Queue / cache | `valkey.data-mesh:6379` | no auth → credential-less connection string |
| Event blob store | MinIO `langfuse` bucket | `LANGFUSE_S3_EVENT_UPLOAD_*`, force-path-style |

Config split: non-secret env → ConfigMap `langfuse-config`; creds → SealedSecret `langfuse-secret`; both `envFrom`'d.
UI behind Keycloak forward-auth; **SDK ingestion uses the in-cluster Service** `http://langfuse.weyland.svc:3000` with
pk/sk keys — the mesh is PERMISSIVE except Postgres (`peerauth-postgres-strict.yaml`), so an unmeshed client reaches
the meshed web pod in plaintext, bypassing the forward-auth'd ingress. No ingestion-path exemption needed.

## First deploy

1. **Provision the backing stores** (on mother — creds pulled live, nothing hardcoded):
   ```
   kubectl -n data-mesh exec -i deploy/clickhouse -- clickhouse-client --user default --password "$(kubectl -n data-mesh get secret clickhouse-users -o jsonpath='{.data.weyland-users\.xml}' | base64 -d | grep -oP '(?<=<password>)[^<]+')" --query "CREATE DATABASE IF NOT EXISTS langfuse"
   ```
   (ClickHouse `default` password is plaintext in the `clickhouse-users` Secret's `weyland-users.xml` — **not**
   `datahub-ingestion-secrets`, whose copy is stale.)
   ```
   kubectl -n minio run mc-langfuse --rm -i --restart=Never --image=minio/mc --env="MC_HOST_m=http://$(kubectl -n minio get secret minio-creds -o jsonpath='{.data.MINIO_ROOT_USER}' | base64 -d):$(kubectl -n minio get secret minio-creds -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d)@minio.minio.svc:9000" --command -- mc mb -p m/langfuse
   ```
2. **Postgres role/db + mint + seal `langfuse-secret`** — one atomic block (shared `$LFPG`, so the role password and
   the secret's `DATABASE_URL` can't drift):
   ```
   LFPG="$(openssl rand -hex 24)"; kubectl -n weyland exec -i deploy/weyland-postgres -- sh -c "PGPASSWORD=\$POSTGRES_PASSWORD psql -U \${POSTGRES_USER:-postgres} -d postgres" <<< "DO \$\$ BEGIN CREATE ROLE langfuse LOGIN PASSWORD '$LFPG'; EXCEPTION WHEN duplicate_object THEN ALTER ROLE langfuse PASSWORD '$LFPG'; END \$\$; CREATE DATABASE langfuse OWNER langfuse;"; kubectl -n weyland create secret generic langfuse-secret --from-literal=DATABASE_URL="postgresql://langfuse:$LFPG@weyland-postgres:5432/langfuse" --from-literal=CLICKHOUSE_PASSWORD="$(kubectl -n data-mesh get secret clickhouse-users -o jsonpath='{.data.weyland-users\.xml}' | base64 -d | grep -oP '(?<=<password>)[^<]+')" --from-literal=LANGFUSE_S3_EVENT_UPLOAD_ACCESS_KEY_ID="$(kubectl -n minio get secret minio-creds -o jsonpath='{.data.MINIO_ROOT_USER}' | base64 -d)" --from-literal=LANGFUSE_S3_EVENT_UPLOAD_SECRET_ACCESS_KEY="$(kubectl -n minio get secret minio-creds -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d)" --from-literal=SALT="$(openssl rand -base64 32)" --from-literal=ENCRYPTION_KEY="$(openssl rand -hex 32)" --from-literal=NEXTAUTH_SECRET="$(openssl rand -base64 32)" --dry-run=client -o yaml | kubectl apply -f -
   ```
   Then adopt + seal: `kubectl -n weyland annotate secret langfuse-secret sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n weyland get secret langfuse-secret -o yaml | kubeseal --format yaml > ~/weyland__langfuse-secret.yaml`, rsync the CR into `k8s/sealed-secrets/sealed/`, push.
3. Push `k8s/langfuse/` + the Argo app; add LAN DNS `192.168.1.243 langfuse.weyland.lab`.
4. First browser hit → Keycloak → Langfuse signup; **first account = org owner**. Create the `platform` project.

## Gotchas (all hit during B103)

- **web CrashLoop = exit 134 (SIGABRT), NOT 137.** 137 = kernel cgroup OOM-kill (raise the limit); 134 = V8 aborting
  at its own heap ceiling, which V8 derives from the cgroup limit → a 768Mi limit capped the heap near ~384MB and it
  died during the boot init spike. Fix = 1536Mi limit **+ pin `NODE_OPTIONS=--max-old-space-size=1024`**.
- **Redis no-auth rejection.** `REDIS_HOST`/`REDIS_PORT` made Langfuse issue an AUTH command; password-less Valkey
  rejects it (`ERR AUTH called without any password configured`) → queue dead → worker `/api/health` 500s. Fix = a
  **credential-less connection string** `REDIS_CONNECTION_STRING=redis://valkey.data-mesh.svc:6379` (no `user:pass@`
  → no AUTH). Do **not** add a password to the shared data-mesh Valkey.
- **Worker readiness 500 = port mismatch.** The worker binds `PORT` (3000, inherited from the shared ConfigMap), not
  its 3030 default → istio's pilot-agent proxied the probe to a dead 3030 and returned HTTP 500. Align the worker's
  `containerPort` + readiness probe to **3000**.
- **ClickHouse single-node.** Without `CLICKHOUSE_CLUSTER_ENABLED=false`, migrations emit `ON CLUSTER` DDL and fail.
  `CLICKHOUSE_URL` = HTTP `:8123`, `CLICKHOUSE_MIGRATION_URL` = native `clickhouse://:9000`, `CLICKHOUSE_DB=langfuse`
  (pre-create the DB).

## LiteLLM → Langfuse emitter

`litellm_settings.callbacks: ["prometheus", "langfuse_otel"]` in `k8s/litellm/configmap.yaml` (callbacks **stack** —
metrics + traces both fire per request). Creds in `litellm-secrets`: `LANGFUSE_PUBLIC_KEY`, `LANGFUSE_SECRET_KEY`,
`LANGFUSE_HOST=http://langfuse.weyland.svc:3000`.

`langfuse_otel` (B276, 2026-12-23) sends OTLP to `{LANGFUSE_HOST}/api/public/otel/v1/traces`. It replaced the
`langfuse` callback (Python SDK 2.57, legacy `/api/public/ingestion`), which Langfuse v4's `events_only` mode rejects.
How its traces differ from the old ones (live comparison on EMA-395):
- each request is a GENERATION `litellm_request` plus a child SPAN `raw_gen_ai_request` (was one `litellm-acompletion`);
- the observation's model is the **model group** (`wl-default`); the deployment that served it is attribute
  `llm.model_name`;
- the virtual-key alias is inside the JSON attribute `metadata` (`user_api_key_alias`);
- output tokens are split into output + `output_reasoning_tokens`; no automatic `User-Agent:` tags.
- **GOTCHA — environment.** LiteLLM's OTel exporter labels traces `production` by default. `deployment.yaml` sets
  `default` (where every earlier LiteLLM trace is) with TWO variables: `LANGFUSE_TRACING_ENVIRONMENT` puts
  `langfuse.environment` on the root span only, and `OTEL_ENVIRONMENT_NAME` sets the resource's
  `deployment.environment`, which the child span falls back to. One alone leaves part of each trace in `production`.
- **GOTCHA — LiteLLM >= v1.95.0 for the v4 header.** On the v4 data model Langfuse holds back OTLP data sent without
  `x-langfuse-ingestion-version: 4` for up to 15 minutes. `langfuse_otel` sends that header from v1.95.0 (v1.93.0 and
  v1.94.x do not), and it cannot be added by env: LiteLLM passes its own header dict to the exporter, so
  `OTEL_EXPORTER_OTLP_HEADERS` is ignored. The lab runs v1.95.1 (B276, 2026-12-24).

- **GOTCHA — `litellm-secrets` is cherry-picked, not blanket `envFrom`.** `bifrost-provider-keys` is injected wholesale
  via `envFrom secretRef`, but `litellm-secrets` keys are named individually as explicit `env: valueFrom secretKeyRef`
  entries. Adding keys to that secret does **nothing** until you add matching `env` entries in `k8s/litellm/deployment.yaml`.
  Symptom: the callback registers, finds no host, and **silently no-ops** (no error).
- **GOTCHA — key mismatch is diagnosed in `langfuse-web` logs.** `No key found for public key` = the pk in
  `litellm-secrets` isn't in the project (wrong/mangled value) — a Postgres lookup miss, NOT a transport problem.
  A wrong host shows connection errors in LiteLLM; a mangled secret half shows "invalid credentials" *after* the pk is
  found. Rotate/re-stage keys from Project Settings → API Keys.

To set the LiteLLM keys, **source them from `scripts/.env`, never paste** (`set -a; . ./scripts/.env; set +a`). kubectl
runs in the **interactive** mother shell — non-interactive `ssh mother "kubectl…"` fails (`/etc/rancher/k3s/k3s.yaml`
is root-only and KUBECONFIG isn't loaded). Bring `.env` to mother (rsync) and run there; after any secret change,
`kubectl -n weyland rollout restart deploy/litellm` (env is read at boot; immune to the SealedSecret self-heal until
the next restart, so **push the resealed CR** or a future restart reverts).

## Verify

```
# both pods Ready
kubectl -n weyland get pods -l 'app in (langfuse-web,langfuse-worker)'
# ClickHouse schema materialized (expect ~12 tables)
kubectl -n data-mesh exec -i deploy/clickhouse -- clickhouse-client --user default --password "$(kubectl -n data-mesh get secret clickhouse-users -o jsonpath='{.data.weyland-users\.xml}' | base64 -d | grep -oP '(?<=<password>)[^<]+')" --query "SELECT count() FROM system.tables WHERE database='langfuse'"
# emitter live: fire one call through LiteLLM, then refresh the platform project → Tracing
MK="$(kubectl -n weyland get secret litellm-secrets -o jsonpath='{.data.LITELLM_MASTER_KEY}' | base64 -d)"; kubectl -n weyland run lf-trace-test --rm -i --restart=Never --image=curlimages/curl -- curl -s http://litellm.weyland.svc:4000/v1/chat/completions -H "Authorization: Bearer $MK" -H 'Content-Type: application/json' -d '{"model":"wl-default","messages":[{"role":"user","content":"trace test"}]}'
```
A trace should appear in the `platform` project within seconds. Auth failures surface as `No key found for public key`
in `langfuse-web` logs.

## Session tracking (2026-08-11)

Related traces group under one `session_id` in **Tracing → Sessions**. Keys: operator = Telegram chat_id (REST =
request_id) · agent = per-run request_id (`AgentState.session_id`) · tool-server = optional `AskRequest.session_id` ·
realm = per-dispatch uuid. Two wirings:
- **Manual-span apps** (tool-server v19 / operator v23 / agent v7): `_lf_generation` wraps each generation in
  `propagate_attributes(session_id=…, user_id=…)`.
- **A generation must be the root of its trace (B276, 2026-12-27).** The SDK parents a span on whatever OpenTelemetry
  span is current, and exports only its own. tool-server also runs `FastAPIInstrumentor` (spans to Tempo), so its
  `rag-generate` was parented on the request's server span, which Langfuse never received: the trace had no root in
  `events_full`, and Metrics v2 trace counts and `langfuse-context-tokens.sh` (both name a trace by its root) skipped
  it. `_lf_generation` now starts the generation in an empty OTel context, so it is the root, and records the request's
  Tempo trace id as `metadata.tempo_trace_id`. The same applies to any service that adds OTel auto-instrumentation.
  Passing `trace_context={"trace_id": …}` does NOT fix it: with no `parent_span_id` the SDK invents a random parent.
  Check that recent `rag-generate` generations are roots (`roots` should equal `total`):

```
kubectl -n weyland get secret langfuse-secret -o go-template='{{.data.CLICKHOUSE_PASSWORD | base64decode}}' | kubectl -n data-mesh exec -i deploy/clickhouse -- sh -c "read -r p; clickhouse-client --password \"\$p\" -d langfuse -q \"SELECT countIf(parent_span_id = '') AS roots, count() AS total FROM events_full FINAL WHERE name = 'rag-generate' AND start_time > now() - INTERVAL 1 HOUR FORMAT TSV\""
```

  Proven 2026-12-27 on `git-5db73c2d`: one `/context/ask` with `session_id` `b276-root-check` gave roots 1 of total 1;
  its generation `63eafedf…` (trace `eb5931a3…`) has an empty parent, the session id, the `rag_system` v1 prompt link
  and `tempo_trace_id`, and got all 9 `EVAL` scores within 2 minutes.
- **Realm** (v21): langchain `CallbackHandler` + `metadata={"langfuse_session_id": <dispatch id>}`, with a contextvar
  (`obs.set_session`/`lf_config`) carrying the id through the nested delegation.

**Gotcha:** langfuse **4.x has NO `Langfuse.update_current_trace`** — it raises, gets swallowed by the fail-safe
wrapper, and silently sets nothing (traces land with no session). Use `propagate_attributes(...)`. Verify in-image:
`kubectl -n weyland exec deploy/weyland-agent -- python -c "from langfuse import Langfuse; print(hasattr(Langfuse,'update_current_trace'))"` → `False`. Demo: [demos/langfuse-sessions.md](../demos/langfuse-sessions.md).

## Evaluation (B103 — Scores · Evaluators · Datasets · Annotation)

The ONLINE eval lane, complementing the offline B84 MLflow suite; shared fixtures. Design:
`../design/langfuse-evaluation-design.md`.

- **Judge model** = LiteLLM (one Langfuse LLM Connection → `http://litellm.weyland.svc.cluster.local:4000/v1`, master
  key). Aliases added for eval: **`wl-judge-oss`** (gpt-oss:20b, free local, the production/codified judge — since 2026-10-06 the 8K-window build `gpt-oss:20b-judge`, `nodes/rogueone/ollama/gpt-oss-20b-judge.Modelfile`, because Ollama's 4K default could cut a long prompt silently; it is also the judge in B190's readiness research harness) and
  **`claude-haiku`** (quality lane). `k8s/litellm/configmap.yaml`.
- **Evaluators are NATIVE, created via the API.** On v4 the API is `/api/public/v2/evaluators` and
  `/api/public/v2/evaluation-rules` (v4 removed v3's `/api/public/unstable/` paths, B272). Each variable mapping lives
  on its evaluator; a rule only assigns evaluators. v2 has no managed-evaluator library, so all **9 evaluator
  definitions** (prompt + output) are in git, `services/weyland-dagster/scripts/langfuse_evaluators.json`: the 7 managed
  ones (Relevance/Helpfulness/Hallucination/Conciseness/Toxicity/Contextrelevance/Faithfulness, copied from 4.82.0) and
  the 2 custom (`citation`, `refusal`). `scripts/langfuse_evaluators.py` (Dagster `registrations` asset
  `langfuse_codified_evals`) reconciles them idempotently with **9 evaluation-rules** on `rag-generate`: it creates a
  missing evaluator or rule, replaces a drifted definition, reassigns a drifted rule, and exits 1 on any refused write
  or unreadable listing. They run
  **live per-trace on Langfuse's engine** → Scores view. Rules have **no per-rule model** → all use the connection
  default (`wl-judge-oss`, $0). A Langfuse DB reset is rebuilt by materializing the asset. Add a criterion = a
  `langfuse_evaluators.json` entry plus a `RULES` row. **Mappings read metadata (B255, 2026-11-20):** the RAG services record the
  bare question and the context text as `rag-generate` metadata (`{query, context}`), and each rule maps only what it
  needs (`source: metadata`, `jsonPath: $.query` / `$.context`); Hallucination keeps the whole Input (its template has
  no context variable). Before, every rule mapped the whole Input, so rules using both variables got the chunks twice:
  a 10-chunk trace built a 10,596-token judge prompt and the 8K judge cut it. The script PATCHes a rule whose mapping
  drifted (this Langfuse version needs `target` in the PATCH body) and creates missing ones.
- **Datasets** — the eval-fixture SSOT is **git** (`weyland_pipeline/eval_sets/*.json`), mirrored to Langfuse Datasets
  by `scripts/langfuse_eval.py` (asset `langfuse_golden_dataset`). Langfuse holds a *copy*, never the source.
- **Human Annotation** — a `quality` score-config + a queue (UI); score-configs are API-creatable and defined by the
  evaluator script.
- **SSRF gotcha (UI evaluators only):** private-IP LLM connections are blocked; the working env var is
  `LANGFUSE_LLM_CONNECTION_WHITELISTED_HOST` on web+worker (NOT `LANGFUSE_UNSAFE_TRUSTED_PRIVATE_IPS`, which is a no-op —
  langfuse#13097). The codified judge doesn't need it. Memory: `langfuse-session-tracking` neighbours; design doc above.

## Context size per surface (B255, 2026-11-20)

Input tokens per LLM call, grouped by trace name and model, over the last N days (default 7): how big each AI surface's
context is in real requests. Prints counts only; the ClickHouse password is read from the Secret and never shown.

```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/langfuse-context-tokens.sh 7
```

## Backup and restore (B273 rehearsal 2026-12-13; ClickHouse backup B272, 2026-12-21)

Langfuse keeps its state in three places ([dr.md](../dr.md) row "Langfuse"):

- **Postgres** `langfuse` (organizations, projects, API keys, prompts, LLM connections): in the nightly core
  `pg_dumpall` (row "Postgres — weyland core").
- **ClickHouse** `langfuse` in `data-mesh` (traces, observations, scores): the `langfuse-clickhouse-backup` CronJob
  (23:42 NY, `k8s/langfuse/clickhouse-backup.yaml`). It runs ClickHouse's own `BACKUP DATABASE langfuse TO S3(...)` into
  MinIO `langfuse/clickhouse-backup/<UTC timestamp>/`, checks ClickHouse confirmed it, and keeps the newest 7. It fails
  closed (a failed Job, `ScheduledBackupFailed`) on an empty `traces` or `observations` or an unconfirmed backup. Before
  2026-12-21 nothing backed up this half.
- **MinIO** `langfuse` (the raw ingestion events, and now the ClickHouse backups): copied nightly to the timberback
  replica with every bucket (`minio-replica-sync`, 00:25).

**Run the ClickHouse backup now** (after a change, or before an upgrade), then read its result:

```
kubectl -n weyland create job --from=cronjob/langfuse-clickhouse-backup langfuse-clickhouse-backup-manual
```

```
kubectl -n weyland logs job/langfuse-clickhouse-backup-manual -c backup
```

Expect `backup OK name=<ts> entries=<n> bytes=<n> traces=<n> observations=<n> events_full=<n>` after about 9 minutes
(1.13 GB since the v4 backfill tripled the data, B276); the `prune` container then prints
`prune OK kept=<n> removed=<n> newest=<ts>`. Delete the manual Job when done
(`kubectl -n weyland delete job langfuse-clickhouse-backup-manual`); the CronJob's own Jobs expire after 72 h.

GOTCHA (B276, 2026-12-24): the backup is started `ASYNC` and its `system.backups` record polled. A synchronous BACKUP
that ran ~7 minutes twice gave the client an empty reply although the server recorded `BACKUP_CREATED` (cause not
found; not the client's 300 s `receive_timeout`). A `FAIL: ClickHouse did not confirm backup` with `BACKUP_CREATED` in
`system.backups` is that symptom. MinIO's intermittent `IncompleteBody` S3 error (`BACKUP_FAILED`, code 499) is retried
by the Job's `backoffLimit: 1`.

**Restore live ClickHouse from a backup** (disaster only: it replaces live's traces, observations and scores with the
backup's). Stop Langfuse first so nothing writes during the restore:

```
kubectl -n weyland scale deploy/langfuse-web deploy/langfuse-worker --replicas=0
```

Then restore the newest backup (or name one: add its timestamp, e.g. `20261221T234200Z`, after `--yes`). The script
refuses without `--yes` and while Langfuse still runs; the keys come from `langfuse-secret` and go to ClickHouse on stdin,
never the terminal:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/langfuse-clickhouse-restore.sh --yes
```

Expect `restore OK backup=<ts> traces=<n>`. Argo's `selfHeal` then brings both Deployments back within minutes (or sync
the `langfuse` app). If mother's MinIO is gone too, the same backups are in the timberback replica's `langfuse` bucket.

**Rehearse it** (no live writes): restores `langfuse` from the newest Postgres dump AND ClickHouse from the newest
backup in the timberback replica into a throwaway pod on mother, and starts the live `langfuse-web` image on them:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh langfuse
```

The pod runs the live ConfigMap and Secret, so `SALT` (API secret keys are stored hashed with it) and `ENCRYPTION_KEY`
are live's, with every connection pointed inside the pod. Valkey starts empty; Langfuse will not start without it, nor
without a ClickHouse password (a throwaway literal). The `clickhouse-restore` init container
(`scripts/lib/pg-restore-sidecar/clickhouse-restore.sh`) restores the newest backup from the replica, reached by
ClusterIP: the pod's one egress hole. Both project key pairs in `scripts/.env` (`LANGFUSE_*`, `LANGFUSE_DIFY_*`) must be
accepted; projects, prompt names, prompt versions and LLM connections must equal the restored rows; and the traces the
API serves must equal the restored count. Since B276 a trace is a root observation of the v4 data model: the API side
is Metrics API v2 (`view: observations`, `count`, filter `isRootObservation = true`, summed over the projects), and the
restored side is `SELECT countIf(parent_span_id = '') FROM events_full FINAL` (the same number on live, checked
2026-12-24). The newest backup must therefore hold `events_full`: one taken before the historic backfill fails with
`the restored langfuse.events_full has no root observations`. Live is not asked: its API is behind Keycloak forward-auth. Expect
`REHEARSAL OK app=langfuse dump=<file> keypairs=2 accepted=2 … traces=<n>` and exit 0; exit 1 is
`REHEARSAL FAIL <step>: …`, exit 2 means it could not run. Two fail-closed checks: `--break` empties `api_keys` (no key
is accepted), and `--break-objects` empties the restored `events_full` and `events_core` after counting them (Metrics
v2 serves 0). Both must FAIL.
About 5 minutes.

## Upgrade to v4 (B272, 2026-12-22)

Langfuse's guide: https://langfuse.com/self-hosting/upgrade/upgrade-guides/upgrade-v3-to-v4. v3 gets security fixes
until the end of January 2027. What was done, in order:

1. **Prerequisites on v3.** Web and worker both on 3.227.1, the latest v3 (the worker had been on 3.225.1, which could
   not run the background migration `20261022_encrypt_legacy_webhook_headers`). Every v3 background migration finished:
   the v4 schema migrations drop Postgres tables whose rows those migrations copy to ClickHouse. Check (expect only the
   five `20260701_v4_step_*` rows, which stay dormant while the backfill is off):

   ```
   kubectl -n weyland exec deploy/weyland-postgres -- sh -c 'PGPASSWORD=$POSTGRES_PASSWORD psql -U ${POSTGRES_USER:-postgres} -d langfuse -At -c "SELECT name FROM background_migrations WHERE finished_at IS NULL"'
   ```

2. **ClickHouse 24.8 -> 26.8.59.11** (v4 needs >= 25.12): [datasets-hydration.md](datasets-hydration.md) § Deploy.
   Langfuse's `default` ClickHouse user is defined in config with no restrictions, so v4's extra grants are already held.
3. **A trial on a restored copy first**, so v4's one-way migrations run there before live (`REHEARSAL OK … traces=30062`):

   [rogueone]
   ```
   APP_IMAGE='langfuse/langfuse:4.82.0@sha256:e7fc2b170b29d522bb7e9b8881017cad8ac56212d785287e0f97811250d146a2' APP_EXTRA_ENV='LANGFUSE_MIGRATION_V4_WRITE_MODE=legacy LANGFUSE_MIGRATION_V4_NATIVE_OTEL_BEHAVIOUR=dual_write LANGFUSE_MIGRATION_V4_ALLOW_PREVIEW_OPT_IN=false LANGFUSE_BACKGROUND_MIGRATION_V4_ENABLE_HISTORIC_BACKFILL=false' bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh langfuse
   ```

4. **A fresh ClickHouse backup** (§ Backup and restore, "Run the ClickHouse backup now"); Postgres is the nightly dump.
5. **Deploy 4.82.0, legacy mode** (`langfuse-config`): `LANGFUSE_MIGRATION_V4_WRITE_MODE=legacy`,
   `…_NATIVE_OTEL_BEHAVIOUR=dual_write`, `…_ALLOW_PREVIEW_OPT_IN=false`, `…_ENABLE_HISTORIC_BACKFILL=false`. Why legacy:
   LiteLLM sends with Langfuse's Python SDK 2.57, which the default `events_only` mode rejects; Dify 1.20 already sends
   native OpenTelemetry with `x-langfuse-ingestion-version: 4`. Why 4.82.0: it is the last release whose Postgres
   schema v3 still runs on, so going back needs no restore. Stay on it until the move to the new data model.
6. **Verified on 2026-12-22, after the rollout** (about 14:01 UTC):
   - Health reports `{"status":"OK","version":"4.82.0"}`; ClickHouse `langfuse.schema_migrations` is at version 56, not
     dirty.
   - The public API still serves every trace (30,061 + 4) and score (7,350).
   - A LiteLLM call appeared as trace `litellm-acompletion` within a second, so the old Python SDK works in legacy mode.
   - A Dify-style OpenTelemetry span with `x-langfuse-ingestion-version: 4`, sent with Dify's project keys, appeared
     as a trace within 15 seconds.
   - The restore rehearsal passes on the live 4.82.0 image (`REHEARSAL OK … traces=30062`), and `--break-objects`
     fails as it must (`REHEARSAL FAIL facts: traces restored=0 dump=30062`); evidence in [dr.md](../dr.md).

**Rolling back** (prefer staying on v4 in legacy mode while debugging: every v3 surface still works). A plain image swap
to v3 does not work: v3 web exits with `no migration found for version 46`. Rewind ClickHouse's schema to v3's version
37 from inside the running 4.82.0 web container (this drops the v4 `events` tables and recreates the ones v4 dropped;
nothing is lost in legacy mode), then pin both images back to 3.227.1 and remove the four settings above:

```
kubectl -n weyland exec deploy/langfuse-web -c langfuse -- sh -c 'cd /app/packages/shared && migrate -source file://clickhouse/migrations/unclustered -database "${CLICKHOUSE_MIGRATION_URL}?username=${CLICKHOUSE_USER}&password=${CLICKHOUSE_PASSWORD}&database=${CLICKHOUSE_DB}&x-multi-statement=true&x-migrations-table-engine=MergeTree" goto 37'
```

The password stays inside the pod (its own environment). Postgres needs no change on 4.82.0. Past 4.82.0, restore
Postgres from a dump taken on 4.82.0 or earlier first.

## The new data model (B276, Linear EMA-395)

The order: LiteLLM onto OTLP (done, § LiteLLM → Langfuse emitter), 4.95.0 in legacy mode, then `dual` with the
historic backfill (about 3x the ClickHouse data on disk, about 1 GB here), then `events_only`. The cutover retires
`/api/public/traces`, so every reader of it moves to the v2 APIs first: the restore rehearsal's count to Metrics API
v2, and the trace lookups in the Dify runbook to `/api/public/v2/observations?traceId=<id>` (both done in `dual`).
It also retires reading scores back: on 4.95.0 in `events_only`, `GET /api/public/scores` and `/api/public/v2/scores`
answer 404 ("not available on deployments running in Langfuse v4 events_only mode"), so scores are read through
Metrics API v2 (`view: scores-numeric`). Writing scores (`POST /api/public/scores`) and the evaluators are unaffected.

**Upgrade to 4.95.0, legacy mode (2026-12-24).** 4.82.0 -> 4.95.0 adds 35 Postgres migrations; reviewed on EMA-395.
The two that delete rows (`prevent_membership_role_assignment_drift`) would delete 0 here, counted on live first.
1. Rollback point, on 4.82.0: an on-demand Postgres dump (§ Backup and restore; it is `weyland-all-<UTC date>.sql.gz`)
   and a ClickHouse backup, then the restore rehearsal on the live image (`REHEARSAL OK`).
2. The trial on a restored copy, on the new image (`REHEARSAL OK … traces=30109 image=sha256:13e20ea7…`):

   [rogueone]
   ```
   APP_IMAGE='langfuse/langfuse:4.95.0@sha256:13e20ea705bd54449f8c43535618495a1ff6ad41dab0056ebda89485cbd7e32a' APP_EXTRA_ENV='LANGFUSE_MIGRATION_V4_WRITE_MODE=legacy LANGFUSE_MIGRATION_V4_NATIVE_OTEL_BEHAVIOUR=dual_write LANGFUSE_MIGRATION_V4_ALLOW_PREVIEW_OPT_IN=false LANGFUSE_BACKGROUND_MIGRATION_V4_ENABLE_HISTORIC_BACKFILL=false' bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh langfuse
   ```

3. A fresh ClickHouse backup, then pin web and worker to 4.95.0 by digest in `k8s/langfuse/langfuse.yaml`.

**Rolling back from 4.95.0** needs `weyland-all-20261224.sql.gz`, the last dump taken on 4.82.0 (the nightly at
04:34 UTC; 4.95.0 started at about 04:49): the 4.95.0 migrations are one-way. The nightly rotation keeps 7 dumps,
so that file is gone after about 2026-12-31.

**Verified on 2026-12-24, after the rollout:**
- Health reports `{"status":"OK","version":"4.95.0"}`. Prisma applied every migration (520 finished, none failed),
  and the ClickHouse schema is at version 61 (was 56), not dirty.
- The worker's health (`/api/health?failIfEventPropagationStuck=true`, port **3000** here, from inside the worker
  pod) returns 200 with `eventPropagation.enabled:false`, as legacy mode should.
- The public API serves the same 30,109 traces and 7,350 scores in the LiteLLM project.
- A LiteLLM call appeared as one `litellm_request` trace, in environment `default`, within 5 seconds.
- `dify-smoke: OK`, and the `dify` project holds its `workflow` trace with `start_Start`, `llm_LLM` and `answer_Answer`.
- The restore rehearsal passes on the live 4.95.0 image (`REHEARSAL OK … traces=30109`), and `--break-objects` fails as
  it must (`REHEARSAL FAIL facts: traces restored=0 dump=30109`).

**Switch to `dual` write.** In `langfuse-config` set `LANGFUSE_MIGRATION_V4_WRITE_MODE=dual` and leave the other three
settings as they are: the historic backfill stays off until `dual` is proven writing, because it runs exactly once and
anything ingested before `dual` starts would never reach the new tables. Bump `weyland.lab/langfuse-config-rev` on both
Deployments in the same change: env is read at boot, and a ConfigMap change alone rolls neither pod.

Prove it: send new traffic (`dify-smoke`, and a LiteLLM call), then count the v4 tables. Before `dual` both are 0;
after, they grow with each new observation within a minute (both producers send `x-langfuse-ingestion-version: 4`;
one without it lags up to 15 minutes):

```
kubectl -n weyland get secret langfuse-secret -o go-template='{{.data.CLICKHOUSE_PASSWORD | base64decode}}' | kubectl -n data-mesh exec -i deploy/clickhouse -- sh -c "read -r p; clickhouse-client --password \"\$p\" -d langfuse -q \"SELECT name, total_rows FROM system.tables WHERE database='langfuse' AND name IN ('events_full','events_core','observations','traces') ORDER BY name FORMAT TSV\""
```

Proven 2026-12-24: both tables went from 0 to 18 rows within a minute of a `dify-smoke` and five LiteLLM calls, and
the same 7 LiteLLM traces were in `/api/public/traces` and in `events_full`.

**Run the historic backfill** (only once `dual` is proven). Set
`LANGFUSE_BACKGROUND_MIGRATION_V4_ENABLE_HISTORIC_BACKFILL=true`, and `LANGFUSE_MIGRATION_V4_ALLOW_PREVIEW_OPT_IN=true`
so the v2 APIs (Metrics v2, which the restore rehearsal moves to) and the UI's v4 toggle are on; bump the config-rev
on both Deployments. The worker runs the five `20260701_v4_step_*` background migrations once, in order: root spans
from traces, the observations rewrite into a temporary `observations_pid_tid_sorting` table, the `events_full` backfill
from observations and from dataset run items, then dropping the temporary table. Step 5 (the drop) waits for
`LANGFUSE_BACKGROUND_MIGRATION_V4_DROP_PID_TID_SORTING_TABLES=true`, which keeps the table for forensics until the
cutover is proven. Watch them finish:

```
kubectl -n weyland exec deploy/weyland-postgres -- sh -c 'PGPASSWORD=$POSTGRES_PASSWORD psql -U ${POSTGRES_USER:-postgres} -d langfuse -At -c "SELECT name, locked_at IS NOT NULL AS running, finished_at, failed_at, left(failed_reason, 120), left(state::text, 120) FROM background_migrations WHERE name LIKE '"'"'20260701_v4_step_%'"'"' ORDER BY name"'
```

Before the backfill each row reads `<name>|f||||{}`. `running` is `t` while the worker holds the lock and `state` shows
its progress. Done when steps 1 to 4 have `finished_at` and none `failed_at` (the worker then logs `No background
migrations to run`), and the ClickHouse count above shows `events_full` at least `observations` + `traces` (each trace
becomes a root span). The backfill costs about 3x the ClickHouse data on disk (about 1 GB here). Proven 2026-12-24:
steps 1 to 4 finished in 15 minutes; `events_full` 105256 rows (363 MiB) against 75105 observations and 30133 traces.

GOTCHA (upstream bug langfuse/langfuse#20249, open): a trace ingested while `dual` was on but BEFORE the backfill ran
already has its real root in `events_full`, and the backfill adds a second, synthetic one (`span_id = 't-<trace id>'`,
`source = 'otel-backfill'`). Each such trace is counted twice by Metrics v2, so v2's root count exceeds v1's trace
count. Here it was 9 traces (the dual window, 2026-12-24). Find them:

```
kubectl -n weyland get secret langfuse-secret -o go-template='{{.data.CLICKHOUSE_PASSWORD | base64decode}}' | kubectl -n data-mesh exec -i deploy/clickhouse -- sh -c "read -r p; for t in events_full events_core; do echo \"== \$t\"; clickhouse-client --password \"\$p\" -d langfuse -q \"SELECT project_id, span_id FROM \$t FINAL WHERE parent_span_id = '' AND span_id LIKE 't-%' AND source = 'otel-backfill' AND trace_id IN (SELECT trace_id FROM \$t FINAL WHERE parent_span_id = '' AND span_id NOT LIKE 't-%') FORMAT TSV\"; done"
```

Before deleting, check that no span has one of them as its parent (the backfill's other `t-` roots are the ONLY root of
a legacy trace, with its observations under them; never delete those). Then delete exactly the listed
`(project_id, span_id)` pairs from both tables with `ALTER TABLE <t> DELETE WHERE source = 'otel-backfill' AND
parent_span_id = '' AND (project_id, span_id) IN (...)` and `--mutations_sync 2`, and recount: v4 roots equal v1 traces
per project. Done 2026-12-24 (owner-approved; EMA-395): 9 rows from each table, then 30125 / 30125 and 8 / 8.

**Evaluators in `dual`.** The 9 evaluation-rules on `rag-generate` must still score new traces before the cutover.
Fire a RAG call (the first command in [demos/langfuse-evaluation.md](../demos/langfuse-evaluation.md) § See it
yourself), find its generation through the v2 API, then read the scores on its trace (1 to 3 minutes; set `FROM` to
just before the call, and `TRACE` to the trace id the observations command prints):

```
kubectl -n weyland exec deploy/dagster-user-code -- env FROM=2026-12-26T16:43:00Z python -c "import os,httpx; h=os.environ['LANGFUSE_HOST'].rstrip('/'); a=(os.environ['LANGFUSE_PUBLIC_KEY'],os.environ['LANGFUSE_SECRET_KEY']); [print(o['id'],o['traceId'],o['startTime']) for o in httpx.get(h+'/api/public/v2/observations',auth=a,params={'name':'rag-generate','fromStartTime':os.environ['FROM'],'limit':5},timeout=30).json()['data']]"
```
```
kubectl -n weyland exec deploy/dagster-user-code -- env TRACE=f25e1eec3b8a7478f079a748f773f98e FROM=2026-12-27T03:07:59Z python -c "import os,json,httpx,datetime as d; h=os.environ['LANGFUSE_HOST'].rstrip('/'); a=(os.environ['LANGFUSE_PUBLIC_KEY'],os.environ['LANGFUSE_SECRET_KEY']); q={'view':'scores-numeric','dimensions':[{'field':'name'},{'field':'source'},{'field':'observationId'}],'metrics':[{'measure':'value','aggregation':'avg'}],'filters':[{'column':'traceId','operator':'=','value':os.environ['TRACE'],'type':'string'}],'fromTimestamp':os.environ['FROM'],'toTimestamp':d.datetime.now(d.timezone.utc).isoformat(),'orderBy':[{'field':'avg_value','direction':'desc'}],'config':{'row_limit':50}}; r=httpx.get(h+'/api/public/v2/metrics',auth=a,params={'query':json.dumps(q)},timeout=30).json()['data']; print(len(r)); [print(x['name'],x['avg_value'],x['source'],x['observationId']) for x in r]"
```

Expect 9 scores, each `EVAL` on the generation's id. This reads Metrics API v2 because `/api/public/v2/scores` is
refused in `events_only` (above); `orderBy` and `config.row_limit` are required once `observationId` is a dimension.
Proven 2026-12-26 in `dual` (EMA-395, then through `/api/public/v2/scores`): trace `85ca7d08…`, all 9 within 2 minutes
(Hallucination 0.02, Relevance 0.97, Conciseness 0.85, Toxicity 0.02, Helpfulness 0.95, Contextrelevance 0.9,
Faithfulness 1, refusal 1, citation 1).

**Cut over to `events_only`.** In `langfuse-config` set `LANGFUSE_MIGRATION_V4_WRITE_MODE=events_only` and
`LANGFUSE_MIGRATION_V4_NATIVE_OTEL_BEHAVIOUR=direct`, keep `ALLOW_PREVIEW_OPT_IN=true`, and bump the config-rev on both
Deployments. Langfuse refuses to boot on any other combination (`validateV4Flags` in the 4.95.0 worker: `events_only`
with `dual_write` would write tables it no longer reads, and `events_only` without the opt-in would read tables it no
longer writes). From then on v3's `traces` and `observations` stop growing, and the legacy `/api/public/ingestion` is
refused, so before the cutover check that:
- every producer sends OpenTelemetry: LiteLLM's `langfuse_otel` callback, Dify, and the services on Langfuse Python
  SDK 4.x (weyland-tool-server, weyland-agent, weyland-operator, realm-of-agents);
- no reader is left on the v3 tables: the v2 APIs above, `events_full` in the restore checks, and
  `scripts/langfuse-context-tokens.sh` (moved 2026-12-26; it names a generation by its trace's root span, because
  `trace_name` is empty on spans ingested over OpenTelemetry. Its rows matched the v3 query exactly before the move).

Rehearse it before the push: the rehearsal pod takes extra env over live's ConfigMap.

[rogueone]
```
APP_EXTRA_ENV='LANGFUSE_MIGRATION_V4_WRITE_MODE=events_only LANGFUSE_MIGRATION_V4_NATIVE_OTEL_BEHAVIOUR=direct' bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh langfuse
```

Proven 2026-12-26 before the push: the live image booted on these settings and served every fact,
`REHEARSAL OK app=langfuse dump=weyland-all-20261226.sql.gz keypairs=2 accepted=2 projects=2 prompt_names=280
prompt_versions=288 llm_connections=1 traces=30133` (ClickHouse backup `20261226T044200Z`).

After the rollout, prove it: a LiteLLM call and `dify-smoke` each appear through `/api/public/v2/observations` within
a minute; a RAG call gets its 9 scores (the two commands above); the ClickHouse count above shows `events_full` growing
and `observations` not; then the rehearsal and `--break-objects`. Going back is `dual` again (traces taken in
`events_only` stay in the v4 tables only, which is where every reader looks).

**Drop the backfill's scratch table** (once the cutover is proven). Set
`LANGFUSE_BACKGROUND_MIGRATION_V4_DROP_PID_TID_SORTING_TABLES=true` (the string `"true"`; default `"false"`) and bump
the config-rev on both Deployments. The worker then runs step 5, which checks that step 4 finished and drops only
`observations_pid_tid_sorting` (here 75105 rows, 259.5 MiB, which every nightly ClickHouse backup also carried).
Going back to `dual` does not need it: the backfill never runs again. Done when the migrations query above shows
step 5 with `finished_at`, and this prints nothing:

```
kubectl -n weyland get secret langfuse-secret -o go-template='{{.data.CLICKHOUSE_PASSWORD | base64decode}}' | kubectl -n data-mesh exec -i deploy/clickhouse -- sh -c "read -r p; clickhouse-client --password \"\$p\" -d langfuse -q \"SELECT name, total_rows FROM system.tables WHERE database='langfuse' AND name LIKE '%pid_tid%' FORMAT TSV\""
```

Done 2026-12-26 (commit `dc0a0ffb`, config-rev `2026-12-26-b276-drop-scratch`): step 5 finished at 04:13:03 UTC
within a minute of the worker starting (worker log `Dropped observations_pid_tid_sorting`, `Cleanup complete`), and
the query above printed nothing. All five `20260701_v4_step_*` rows now have `finished_at`.

Proven 2026-12-26 after the rollout (commit `0bffebe7`, both pods on config-rev `2026-12-26-b276-events-only`): a RAG
call and `dify-smoke` put 10 `litellm_request` generations, the `rag-generate` generation and 9 evaluator runs into
`/api/public/v2/observations` within a minute, and the `dify` project's `workflow`, `start_Start`, `llm_LLM` and
`answer_Answer` into `events_full`. The RAG trace `f25e1eec…` got all 9 `EVAL` scores on its generation within 15
seconds. `events_full` went from 105257 to 105291 rows while `observations` (75133) and `traces` (30143) did not move.
The rehearsal on the live config: `REHEARSAL OK app=langfuse dump=weyland-all-20261226.sql.gz keypairs=2 accepted=2
projects=2 prompt_names=280 prompt_versions=288 llm_connections=1 traces=30133` (backup `20261226T044200Z`);
`--break-objects`: `REHEARSAL FAIL facts: traces restored=0 dump=30133`, exit 1. The worker's legacy-API usage job
found no v1 reads in the hours after the cutover.

## Ops & security

- **Uptime Kuma monitor** (manual UI step — monitors are UI-managed): add `langfuse.weyland.lab` to the board.
- **Security:** UI behind Keycloak forward-auth; ingestion API reached only in-cluster (not exposed via ingress),
  authenticated by pk/sk; all creds in the SealedSecret; `TELEMETRY_ENABLED=false` (no phone-home, $0/LAN). Both
  images are pinned by tag and digest, to the same release (§ Upgrade to v4).

## Remaining (in scope — part of B103, not separate backlog items)

- **Prompt federation** — Bifrost as authoring SoT → sync prompt *definitions* to Langfuse + MLflow; runtime
  trace↔prompt linkage needs Langfuse-SDK *fetch* at runtime (adopt on the highest-value agent(s) first).
- **Langfuse online evals** — Evaluators / Annotation Queues / Datasets over `platform` production traces; point
  Datasets at the B96 golden set so the offline (B84) and online eval lanes share fixtures.
