# MLflow — runbook (B10+B16)

Experiment tracking + model registry at `mlflow.weyland.lab` (Keycloak SSO via `traefik-forward-auth`). Reuses the shared **Postgres**
(backend store) and **MinIO** (artifact store — **two-plane**: small artifacts proxied, big models direct) — fits the lab's reuse ethos.

> **B47 upgrade (2.18 → 3.14).** MLflow 3.x replaces the Flask/gunicorn server with **FastAPI/uvicorn**.
> The Postgres backend schema was migrated with **`mlflow db upgrade <backend-store-uri>`** (run once
> against the `mlflow` db). The 3.x server needs an explicit **`--allowed-hosts`** (host allow-list; set
> to the LAN/ingress hosts or the API 400s on `Host`), and the pod memory `limits` were raised to **4Gi**
> (3.x boots heavier — the old 1Gi OOM'd on start).

- Manifest: `k8s/mlflow/mlflow.yaml` (Middleware + Deployment + Service + Ingress).
- Backend store: Postgres `mlflow` db owned by the `mlflow` role.
- Artifact store: MinIO `mlflow` bucket. **Two-plane:** small artifacts proxy **through** MLflow (`--serve-artifacts`); **big models upload DIRECT to MinIO** (experiment `artifact_location=s3://mlflow/…`) because the proxy times a multi-GB `model.pkl` out through the 1Gi pod. See [remote-training.md](remote-training.md) / [mlflow-training.md](mlflow-training.md).
- **Meshed:** the pod carries `sidecar.istio.io/inject: "true"` — STRICT-mTLS Postgres resets a non-meshed client (`read ECONNRESET`). See [[postgres-strict-needs-mesh]].

## Deploy (first time)
Postgres db + role, secrets, bucket, then apply:
```
kubectl exec -n weyland deploy/weyland-postgres -- psql -U weyland -c "CREATE ROLE mlflow LOGIN PASSWORD 'weyland_dev_password';"
kubectl exec -n weyland deploy/weyland-postgres -- psql -U weyland -c "CREATE DATABASE mlflow OWNER mlflow;"
kubectl create secret generic mlflow-secret -n weyland --from-literal=POSTGRES_USER=mlflow --from-literal=POSTGRES_PASSWORD=weyland_dev_password
kubectl create secret generic mlflow-auth -n weyland --from-literal=users="admin:$(openssl passwd -apr1 weyland_dev_password)"
mc mb weyland/mlflow
kubectl apply -f k8s/mlflow/mlflow.yaml && kubectl rollout status deploy/mlflow -n weyland
```

## Smoke test (no installs)
```
kubectl exec -n weyland deploy/mlflow -- python -c "import mlflow; mlflow.set_tracking_uri('http://localhost:5000'); mlflow.set_experiment('smoke'); r=mlflow.start_run(); mlflow.log_param('p',1); mlflow.log_metric('m',0.5); open('/tmp/a.txt','w').write('hi'); mlflow.log_artifact('/tmp/a.txt'); mlflow.end_run(); print('OK', r.info.run_id)"
```
`OK <run_id>` + a file under `mc ls --recursive weyland/mlflow/` + the run in the UI = full stack good.

## GenAI Tracing (B100 Phase 1)
MLflow 3.x **Traces** capture per-step GenAI observability (prompt / retrieved context / tool calls / answer spans) —
the one pane the mesh traces (Tempo) can't give. Live-surface coverage:

| Surface | How | Experiment |
|---|---|---|
| `weyland-agent` (B70) | `mlflow.langchain.autolog()` + `mlflow.llama_index.autolog()` (LangGraph loop + retrievers) | `agentic-rag` |
| `weyland-operator` (B66) | `mlflow.langchain.autolog()` (ReAct loop + tools) | `operator` |
| tool-server `/context/ask` (B100) | **manual spans** — the RAG generate is a raw `httpx`→Ollama call (not a LangChain/OpenAI client) so autolog can't see it: a `context_ask` parent + `retrieve` / `generate` children | `tool-server-rag` |
| eval harness | → **B84** (batch, ~360 traces/run — folds into the eval-observability theme) | — |

- **Fail-safe everywhere:** tracing degrades to a no-op if MLflow is unreachable — observability never takes an
  answer offline (the tool-server wraps each span in a try/except; the agent/operator guard the autolog init).
- **`mlflow.langchain.autolog()` needs the full `langchain` package** in the image (langchain-openai/langgraph pull
  only `langchain-core`) — the tool-server instead uses **`mlflow-skinny`** (manual tracing only, no autolog, lighter).
- Verify a surface's traces (swap `<svc>`/`<exp>`):
  `kubectl -n weyland exec deploy/<svc> -- python -c "import mlflow; mlflow.set_tracking_uri('http://mlflow.weyland.svc.cluster.local:5000'); from mlflow import MlflowClient; e=MlflowClient().get_experiment_by_name('<exp>'); print(len(mlflow.search_traces(experiment_ids=[e.experiment_id])))"`

## Prompt Registry (B100 Phase 2)
Inline prompts are promoted to versioned **MLflow Prompt Registry** artifacts — hot-swappable without a redeploy, and
a trace pins the prompt version that produced each answer. Registered prompts (`@production` alias):

| Prompt | Used by | Notes |
|---|---|---|
| `rag_system` | tool-server `/context/ask` **+** weyland-agent generate | one prompt, two services (identical text) |
| `operator_system` | weyland-operator | static |
| `agent_grade` · `agent_reflect` | weyland-agent grade/reflect | templated (`{question}`/`{context}`/`{backend}`/`{others}`) — rendered via `render_prompt`, `str.format` at the call site |

- **Source of truth:** `scripts/register_prompts.py` (the canonical templates). Run it to sync — idempotent (new
  version only on change, then moves `@production`). rogueone's shell python lacks mlflow → run it inside a pod that
  has it: `kubectl -n weyland exec -i deploy/weyland-agent -- python < scripts/register_prompts.py`.
- **Runtime fetch:** each service embeds `prompts.py` — `load_prompt(name, fallback)` (static) / `render_prompt(name,
  fallback, **vars)` (templated). **TTL-cached** (`PROMPT_TTL`, default 300s) so a version bump takes effect within
  the TTL with **no redeploy**; **fail-safe** → last-cached, else the **baked fallback** constant (a registry outage
  never breaks a request). Each service also bakes a matching copy of the text as that fallback.
- **API:** the Prompt Registry moved to the **`mlflow.genai`** namespace in 3.x (top-level deprecated) — both the
  script and `prompts.py` prefer `mlflow.genai.*` with a top-level fallback. `mlflow-skinny` (the tool-server) has it.
- **Hot-swap workflow:** edit the template in `register_prompts.py` → re-run it (new version + alias moves) → services
  serve the new prompt within `PROMPT_TTL`, no rebuild. Confirm with
  `kubectl -n weyland exec deploy/<svc> -- sh -c "cd /app && python -c \"import prompts; prompts.load_prompt('<name>','fb'); print(prompts.loaded_version('<name>'))\""`.

## Backup and restore — application-level rehearsal (B273, first run 2026-12-13)

The `mlflow` database (experiments, models, the AI Gateway's endpoints and its KEK-encrypted secrets) is in core
Postgres and the nightly `pg_dumpall` ([dr.md](../dr.md) rows "Postgres — weyland core" and "MLflow KEK"). This proves
the server runs on the newest dump and the restored gateway still works:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh mlflow
```

It restores the `mlflow` database into a throwaway pod on mother and starts the live image (by digest) with the KEK
from Secret `mlflow-kek` and live's server flags. Its artifact store is the `mlflow` bucket as the NVMe backup
mirror holds it (row "MinIO buckets"), served read-only as S3 by an `rclone` sidecar behind a key made for the run.
All traffic is denied except one rule:
egress to rogueone's Ollama front door (`192.168.1.230:11434`). It compares experiments and registered models with the
restored rows (they change during the day), gateway endpoints and secret names with live, and makes one real chat
through the restored `ollama-qwen25-7b` endpoint: that call decrypts the stored front-door token with the KEK, the
check the 2026-10-25 incident showed lists alone miss. For every experiment that has artifacts, it downloads the
smallest file of the earliest run that has one, through the server (proxied `mlflow-artifacts:` and direct `s3://`
locations alike), and the checksums must match live's. Expect `REHEARSAL OK app=mlflow dump=<file> … chat=ok` and
exit 0. `--break` starts it with a wrong KEK and must print `REHEARSAL FAIL facts: chat restored=fail:400 live=ok`.
`--break-objects` serves an empty bucket in place of the mirror and must print
`REHEARSAL FAIL facts: artifact_experiments restored=0 live=4`. About 5 minutes (the dump restore is most of it).

**2026-12-14:** `weyland-all-20261214.sql.gz`, 0 restore errors, all facts equal to live, chat ok, 4 of 4
experiments with artifacts read back from the mirror with live's checksums. `--break` and `--break-objects`: FAIL.

Two things it found (2026-12-13), both true of any restore of this image without internet:
- **Offline, MLflow never starts unless `LITELLM_LOCAL_MODEL_COST_MAP=True`.** MLflow imports LiteLLM, which fetches
  its model price list from GitHub at import; when that fails, the warning it logs deadlocks the import (seen in a
  faulthandler stack dump) and the server never listens. The rehearsal sets it; a restore on an isolated network must too.
- **Below live's 8 GiB limit, the first gateway chat kills the server** (live idles at about 3.5 GiB; a 3 GiB cap
  dropped the connection mid-request). Give a restored server live's limit.

## Gotchas
- **The image: `weyland-mlflow` (B227, 2026-10-24), no install on start.** Until B227 the container ran
  `pip install psycopg2-binary boto3 'mlflow[gateway]==3.16.1' litellm` before the server on every start: three
  unpinned packages (litellm on the gateway's request path; the Postgres and S3 drivers) could move on any restart,
  every boot needed PyPI egress and took 1–2 min longer, and no scanner could see what was installed. Now
  `services/weyland-mlflow/` builds `FROM ghcr.io/mlflow/mlflow:v3.16.1@sha256:06058cc8…` (the digest the pod ran)
  plus `requirements.txt`, the pod's FULL `pip freeze` (125 packages, `pip check` clean, `litellm==1.105.1`). Built
  locally on 2026-10-24, its `pip freeze` was identical to the pod's, line for line (including the base's
  `importlib_metadata` 9.0.1 → 8.9.0 that the old install made), and it passed `db upgrade`, `/health`, an artifact
  round-trip and the drivers' imports. CI builds it (`scripts/ci/images.tsv` row `weyland-mlflow`), signs it, and
  trivy grades it; Dependabot watches the lockfile (security updates only). A ship checks it with a real transaction
  (`txn_mlflow`: `/health` plus a non-empty AI Gateway endpoint list, which is read from Postgres).
  **Never move the mlflow version by itself in that lockfile:** `mlflow`, `mlflow-skinny` and `mlflow-tracing` move
  together with the base tag, and the DB migrations are forward-only (next bullet). Runs as the upstream image's user
  (root), as before. **Live since 2026-10-24** (`git-bfa17089`): Ready 39 s after the pod started, freeze == lockfile
  in the pod, `db upgrade` a no-op, 18 gateway endpoints, `verify_gateway_guardrails.py` exit 2 with 0 FAIL (the RUN
  is in [demos/mlflow.md](../demos/mlflow.md)). It rolled out in two changes: CI built the image first, then the
  Deployment moved to its `git-<sha>` tag and dropped the install (an image the cluster cannot pull would leave a
  `Recreate` Deployment down). Since then the bump PR moves that tag like any CI image's.
  **Roll back** by reverting the manifest commit (`9a4bfe99`): the database is untouched (`db upgrade` is a no-op on 3.16.1).
- **A download from OUTSIDE the cluster hangs unless the client streams through the server (found 2026-10-24, B227;
  true since 3.16.1).** A 3.16 server that proxies an S3 store advertises `multipart_downloads_enabled: true`
  (`/api/3.0/mlflow/server-info`), so the client downloads from a presigned MinIO URL, and that URL names
  `minio.minio.svc.cluster.local:9000`, which resolves only in-cluster; the client retries about every 70 s, forever.
  Uploads are proxied and work. Any off-cluster client that DOWNLOADS (rogueone scripts, a laptop) sets
  `MLFLOW_ENABLE_PROXY_MULTIPART_DOWNLOAD=false`; with it, a log-then-download round-trip from rogueone printed `ok`.
  In-cluster clients are unaffected, and no lab code downloads artifacts from outside the cluster today. The same
  class as the registry's presigned redirects ([remote-training.md](remote-training.md) § the registry).
  The guard that keeps this closed: `scripts/check-dockerfile-installs.sh` now reads k8s manifests too
  ([code-quality.md](code-quality.md)).
- **MLflow 3.17 needs four server settings the 3.16 server did not (2026-10-25).** After 3.17.2 shipped, every AI
  Gateway CALL failed while `/health`, the endpoint list and the ship's transaction all passed. Three causes, one after
  another, each read from 3.17.2's own source before it was fixed:
  1. **`MLFLOW_GATEWAY_URI=http://localhost:5000`.** The gateway routes guarded requests back through the server over
     HTTP. `mlflow server` overwrites `MLFLOW_TRACKING_URI` with the backend-store URI (`gateway_utils.py`
     `_resolve_gateway_uri`), so without the gateway variable every call was 500 "Gateway provider requires an HTTP(S)
     tracking URI", and the error body echoed the DB URI. `MLFLOW_TRACKING_URI=http://localhost:5000` is set too (it
     feeds the server's trace export).
  2. **`--workers 2`.** A guardrail's judge calls the gateway on the same server (`gateway/guardrails.py`). With one
     worker the request waited on itself: each attempt timed out at ~30 s into a 502, and the Ollama front door saw no
     request at all. Two workers serve ONE guarded request at a time; more concurrency needs more workers (~1-1.5 GiB
     each, 8Gi limit).
  3. **`MLFLOW_GATEWAY_API_BASE_ALLOW_PRIVATE_IPS=true` + `MLFLOW_GATEWAY_API_BASE_ALLOWED_SCHEMES=http,https`.** 3.17's
     SSRF policy allows public HTTPS upstreams only; the Ollama front door is `http://192.168.1.230:11434/v1`. 3.17 has
     no host allowlist, so this restores exactly the private reach 3.16.1 had (its other fixes stay); who can define an
     upstream is still bounded by `mlflow-front-door-only`. The scheme list is also checked when a secret is WRITTEN:
     `register_gateway_endpoints.py` stores http api_bases. Proven on the image before it was pushed: without the
     settings a secret is refused, with them a real chat to a private http Ollama answered 200.
  Live after the fix: a guarded chat through `:30500` answered 200 "OK" (22 s, guardrails and judge included). Both
  checks that missed it now make a real call: the ship's `txn_mlflow` and the upgrade drill (next bullet).
- **The KEK: the gateway secrets' own key (B227 follow-on, 2026-10-25).** Until then every gateway secret (the Ollama
  front-door token, the hosted API keys) was encrypted with MLflow's PUBLIC default passphrase, so anyone with a DB dump
  could decrypt them. Now the server runs on `MLFLOW_CRYPTO_KEK_PASSPHRASE` from Secret `mlflow-kek` with
  `MLFLOW_CRYPTO_KEK_VERSION=2`, and `k8s/mlflow/kek-rotate-configmap.yaml` re-encrypts the secrets ONCE at the start of
  the server's command (`mlflow crypto rotate-kek`, v1 -> v2; it rotates only while a secret is still on v1, so a
  restart never rotates again; the Deployment is Recreate, so no server runs during it, as MLflow requires). Proven on
  the image (a secret made under the default key, rotated, then a real chat on the new key answered 200; without the
  rotation the new key gave "Failed to decrypt secret"), then by the upgrade drill on a restored copy. Make the
  Secret ONCE, before the manifest change, on rogueone (each prints nothing):
  [rogueone]
  ```
  printf 'MLFLOW_CRYPTO_KEK_PASSPHRASE=%s\n' "$(python3 -c 'import secrets; print(secrets.token_urlsafe(36))')" >> /home/edwardmangini/IdeaProjects/weyland/scripts/.env
  ```
  [rogueone]
  ```
  kubectl -n weyland create secret generic mlflow-kek --from-env-file=<(grep '^MLFLOW_CRYPTO_KEK_PASSPHRASE=' /home/edwardmangini/IdeaProjects/weyland/scripts/.env) --dry-run=client -o yaml | kubectl apply -f -
  ```
  Check the stored value is not empty (expect 64: a 48-character passphrase, base64):
  ```
  kubectl -n weyland get secret mlflow-kek -o jsonpath='{.data.MLFLOW_CRYPTO_KEK_PASSPHRASE}' | wc -c
  ```
  Seal it into git, like the Ollama token (`model-serving-ollama.md` § Front door):
  [rogueone]
  ```
  kubectl -n weyland annotate secret mlflow-kek sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n weyland get secret mlflow-kek -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/weyland__mlflow-kek.yaml
  ```
  **Never lose or change it casually:** the gateway secrets are readable only with it. To change it, follow
  MLflow's procedure with the CURRENT passphrase as the old one (`mlflow crypto rotate-kek`, then version 3);
  restoring a dump from before 2026-10-25 needs the default passphrase and version 1 (`dr.md`).
- **Prove an upgrade on a restored copy FIRST (B227 follow-on, 2026-10-24).** Before the bump PR that moves the
  Deployment to a new MLflow version is merged, drill that CI-built image against the newest core dump:

  [rogueone]
  ```
  bash /home/edwardmangini/IdeaProjects/weyland/scripts/mlflow-upgrade-drill.sh registry.weyland.lab/weyland-mlflow:git-<sha>
  ```
  A throwaway pod on mother (no sidecar, no service-account token, the backup mounted read-only) restores the `mlflow`
  database into a scratch Postgres on `127.0.0.1`, runs that image's real `mlflow db upgrade` on it (timed), counts 10
  tables (runs, experiments, registry, endpoints, secrets, guardrails, budgets, …) before and after, then starts the
  upgraded server on the copy and asks `/health` and the gateway endpoint list. Exit 0 PASS · 1 a named problem
  (upgrade failed, a count moved, a table missing, no endpoints) · 2 it could not run. Nothing reaches the live
  database. Tests: `scripts/tests/mlflow-upgrade-drill.bats`. The drill runs PRODUCTION's server config, read from
  `k8s/mlflow/mlflow.yaml`: the URI scheme, the `--workers` count and every literal env value of the live container
  (secret-sourced entries are never copied). Its verdict also needs a REAL guarded chat through the gateway, using the
  restored copy's own endpoint and secret (`ollama-qwen25-7b`, free, local). Added 2026-10-25, after the drill passed
  3.17.2 with its own config (one worker, no gateway env, endpoints only listed) while production's gateway failed.
  **First real run (2026-10-24, 3.16.1 → 3.17.2): it caught an outage.** 3.17.2's base ships SQLAlchemy 2.1, which maps
  a bare `postgresql://` to the psycopg v3 driver; the image has psycopg2, so `db upgrade` failed and the server would
  not have started. The manifest now says `postgresql+psycopg2://` (works on SQLAlchemy 2.0 and 2.1), and the re-run
  PASSED: `b7e2c1a4d9f3 -> dc11669786a5 in 50 s`, all 10 counts unchanged, the upgraded server answering with 18
  gateway endpoints. Expect that one-time ~50 s at the first start of a new version.
- **Upgrades migrate the DB schema — roll back by RESTORE, not by image tag (B215, 2026-10-17).** The server runs
  `mlflow db upgrade` on start, so a 3.16.1 → 3.15.1 image revert would meet a newer schema. Before any MLflow bump,
  confirm the core Postgres dump from the night before contains the `mlflow` database
  (`zgrep -c '^\\connect mlflow' /mnt/minio/backups/pg/weyland-all-<YYYYMMDD>.sql.gz` on mother — 1 or more). To roll back:
  revert the image in git, then restore that dump's `mlflow` database ([dr.md](../dr.md), Postgres — weyland core).
- **No native auth** — access is gated by **Keycloak SSO** via the shared `traefik-forward-auth` Middleware
  (forward-auth → Keycloak, SSO across `*.weyland.lab`), like Kiali. The old `mlflow-auth` basicAuth dev-password
  Middleware is retired/superseded by the forward-auth gate.
- **Clients:** browser UI = `https://mlflow.weyland.lab` (Keycloak SSO). **Programmatic clients can't use the SSO
  ingress** (forward-auth is browser-only) → they use the **LAN NodePort**
  `MLFLOW_TRACKING_URI=http://192.168.1.243:30500` (`mlflow-lan`, unauth). The two-plane artifact path means
  clients **do** need MinIO creds + `AWS_CA_BUNDLE` (mkcert root) for the direct upload to `s3.weyland.lab`.
- **LAN NodePort (`mlflow-lan`, :30500).** Added for the external Ray training worker (svc DNS is cluster-only,
  the ingress is browser-SSO). Unauthenticated MLflow API on the LAN — `externalTrafficPolicy: Local` preserves
  the source IP, so **a NetworkPolicy admits only rogueone (`192.168.1.230/32`) on it since B211 (2026-10-14)**
  (`k8s/mlflow/netpol.yaml`, git-durable; the in-cluster callers are listed there). It replaces the hand-run
  `iptables -I INPUT … ! -s 192.168.1.230 -j DROP` pin, which was not reboot-persistent and likely never applied: a
  NodePort is DNATed to the local pod before INPUT. Another LAN machine now gets a timeout on :30500. See
  [remote-training.md](remote-training.md).
