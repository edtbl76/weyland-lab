# Dify — the low-code LLM-app front door (B161)

Dify (open-source, self-hosted) at `dify.weyland.lab`, behind Keycloak forward-auth. Its one job in the lab is the
**visual, non-code canvas** for LLM apps, workflows and agents; every other plane it bundles is wired to an estate
service instead (positioning: [concepts/dify-evaluation.md](../concepts/dify-evaluation.md)).

| Piece | Where |
|---|---|
| Chart | community `BorisPolonsky/dify-helm` **0.41.0** (Dify **1.20.0**, since 2026-12-10); Dify ships no official chart |
| Argo app | `dify` in `k8s/argocd/applications/helm-apps.yaml` (chart + `k8s/dify/values.yaml` + `k8s/dify/manifests/`) |
| Runtime | 9 Deployments in their own namespace **`dify`**, all pinned to **timberback**, always on (owner, 2026-12-05); meshed by the namespace's `istio-injection=enabled` |
| Images | mirrored to `registry.weyland.lab` (`dify-api`, `dify-web`, `dify-sandbox`, `dify-plugin-daemon`, `dify-agent-backend`, `dify-agent-local-sandbox`, `nginx`) |
| App + plugin DB | `weyland-postgres`, databases `dify` and `dify_plugin`, role `dify` (STRICT mTLS, so Dify's pods are meshed) |
| Cache / broker | `valkey.data-mesh:6379`, db 4 (app), 5 (Celery), 6 (agent); no auth |
| Knowledge | external Qdrant (`qdrant.weyland:6333`); Dify adds no vector store of its own |
| Files, plugins | MinIO buckets `dify` and `dify-plugins`, user `dify` with policy `dify-rw` (those two buckets only) |
| Credentials | SealedSecret `dify-secrets` (`k8s/sealed-secrets/sealed/dify__dify-secrets.yaml`, sealed for `dify`) |
| Edge | `manifests/ingress.yaml` + a forward-auth Middleware local to `dify` (`manifests/forward-auth.yaml`), the wildcard cert copied in |

**Why its own namespace (owner, 2026-12-06):** the `weyland` namespace injects an Istio sidecar only into a pod
*labelled* `sidecar.istio.io/inject=true`, and this chart cannot label its pods (its Istio label block is commented
out). The first deploy, in `weyland`, came up unmeshed and the plugin daemon could not reach STRICT-mTLS Postgres.
`dify` carries `istio-injection=enabled`, which meshes every pod.

Owner decisions (EMA-218, 2026-12-05): always-on on timberback; chart 0.40.0 / Dify 1.18.0, upgraded to 0.41.0 / Dify 1.20.0
on 2026-12-10 (owner: "Just do it now", ahead of the chart clearing the 14-day rule on 2026-12-14; Dify 1.20.0
itself was 22 days old); no squid SSRF proxy (no eligible tag), a NetworkPolicy fences the code sandboxes instead.

## Credentials: placeholders in values, the real ones from dify-secrets

The chart writes every credential into per-component Secrets from `values.yaml`, so every credential value there is a
placeholder (`OVERRIDDEN-BY-dify-secrets`). Each component overrides the real ones from `dify-secrets` through
`extraEnv` (an explicit env entry wins over envFrom). The components share one internal token (`INTERNAL_API_KEY`, the
chart's own `global.internalApiKey` model) for their calls to each other; `SECRET_KEY`, `AGENT_SERVER_SECRET_KEY`,
`DB_PASSWORD` and the S3 keys are separate.

**After any change to the values or the chart version, render and check** (a missed override means a pod runs on a
placeholder; for `SECRET_KEY`, a string anyone can read in git):

[rogueone]
```
helm template dify dify --repo https://borispolonsky.github.io/dify-helm --version 0.41.0 -n dify -f /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/dify/values.yaml | python3 /home/edwardmangini/IdeaProjects/weyland/scripts/check-dify-values.py
```

It must print `check-dify-values: OK, every placeholder credential is overridden from dify-secrets`. Exempt by name: the
worker's `check-api` init container (it only waits for the api's `/health`) and the chart's two Helm `test` hooks,
which Argo CD does not sync.

## First deploy (and a full re-provision)

1. Mirror the images (pull `langgenius/...`, tag `registry.weyland.lab/<name>:<tag>`, `scripts/push-image.sh`).
2. Provision the stores and seal the credentials, in one run (it prints no credential; re-running re-mints them and
   resets them in place, so push the new sealed file after):

   [rogueone]
   ```
   bash /home/edwardmangini/IdeaProjects/weyland/scripts/dify-bootstrap.sh
   ```
   It creates the role and both databases (with `uuid-ossp`, which Dify's migrations need and the non-superuser role
   cannot create), the MinIO user, policy and buckets, and writes the SealedSecret.
3. Push `k8s/dify/`, the Argo app and the sealed file; Argo creates the `dify` namespace and syncs both apps.
   Then copy the wildcard certificate into it (mkcert-made, replicated by hand into each namespace that serves TLS):

   [rogueone]
   ```
   kubectl get secret weyland-wildcard-tls -n weyland -o json | jq 'del(.metadata.namespace,.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.managedFields,.metadata.ownerReferences)' | kubectl apply -n dify -f -
   ```
4. rogueone resolves lab names from `/etc/hosts`, not the LAN wildcard: add `192.168.1.243 dify.weyland.lab`.
5. First browser visit: Keycloak, then Dify's own setup page. **The first account created is the workspace owner.**

## Wire it to the estate (in Dify's UI; this state lives in its database)

- **Models:** Settings → Model Provider → install *OpenAI-API-compatible* from the marketplace, and add each model with
  API endpoint `http://litellm.weyland.svc.cluster.local:4000/v1` and Dify's own LiteLLM virtual key (alias `dify`,
  `DIFY_LITELLM_KEY` in `scripts/.env`; [model-gateway.md § 1d](model-gateway.md)). The key may call only the local lanes
  `wl-local`, `wl-private-rag`, `wl-private-reason`, `wl-judge` (owner, 2026-12-06: "Local-only lanes"): Ollama on the
  LAN, no paid fallback, so Dify cannot spend. Any other alias answers 403. No vendor keys in Dify.
- **Tools:** Tools → MCP → add an MCP server (HTTP): URL `http://bifrost.weyland.svc.cluster.local:8080/mcp`, header
  `x-bf-vk` = Dify's own Bifrost virtual key (`DIFY_BIFROST_VK` in `scripts/.env`). The key (`dify`, owner 2026-12-06:
  "Approve as listed") is scoped by `register_bifrost_vk_mcp.py` to read-only tools: the fleet's reads, Context7, GitHub
  read tools (130 tools, checked 2026-12-06); no Perplexity, Playwright, Linear, memory or any write, because a published
  workflow runs with no person approving each call. Not the weyland-mcp-gateway: it takes only short-lived Keycloak
  tokens, which Dify's MCP client cannot renew.
- **Traces, two layers (owner 2026-12-07: "Model calls + a dify project").**
  - *Model calls, automatic:* every Dify model request goes through LiteLLM, whose Langfuse callback traces it into the
    `platform` project with the key alias `dify` in its metadata (proven 2026-12-07: the `wl-local` provider check,
    trace `7eeb92b5-…`). Nothing to configure per app.
  - *Whole workflow runs (each step and tool call), per app:* in Langfuse, project `dify` → Settings → API Keys holds
    the keys; in Dify, open the app → Monitoring → Tracing → Langfuse, and enter the public key, the secret key and the
    host `http://langfuse.weyland.svc.cluster.local:3000` (the in-cluster Service; the fence admits `langfuse-web:3000`
    only). Switch it on for each app that should be traced; an app without it still gets its model calls traced.
  - **Every app type traces fully since Dify 1.20 (2026-12-10).** Dify 1.20 sends Langfuse traces over OpenTelemetry
    (`POST /api/public/otel/v1/traces`, upstream PR #45606), which Langfuse v4 also accepts. Proven live on a Chat app:
    message `d1336f2f-…` became trace `d1336f2f2cb3…` (the message id without dashes) holding the `message` chain
    with the `llm` generation (`wl-local`) under it, and the worker logged `200 OK` for the export.
    **History, Dify 1.18 (2026-12-07 to 12-10):** its Langfuse plugin posted to the legacy `/api/public/ingestion`
    endpoint and sent every observation outside a workflow with no `id`; Langfuse rejected each one inside an HTTP
    207 that Dify never read, so a Chat, Agent or Completion app recorded only its top-level trace. Chatflow and
    Workflow apps were unaffected. This is why Langfuse v4 (B272, EMA-378) waited for the upgrade.
  - **Proven on Langfuse v4.82.0 (B272, 2026-12-22).** Tracing is now on for the smoke app `weyland-smoke`
    (Langfuse, `capture_content` on), so every smoke run is also a tracing check. After the switch, the smoke printed
    `dify-smoke: OK`, the worker logged `POST …/api/public/otel/v1/traces "HTTP/1.1 200 OK"`, and the `dify` project
    held trace `a1f632e9552f…` with the `workflow` chain and, under it, `start_Start`, the `llm_LLM` generation
    (`wl-local`) and `answer_Answer`. The switch went through the console API the UI calls
    (`POST /console/api/apps/<id>/trace-config`, then `POST /console/api/apps/<id>/trace`), run inside `dify-api`.
    The smoke deletes its conversation, so that trace was found by a window starting at the run and then read by id.
  - **Finding a trace:** look it up by id, `GET /api/public/v2/observations?traceId=<message id without dashes>`
    (Langfuse's v4 data model, B276; the root is the `workflow` observation, the one with no parent), with the `dify`
    project's keys, from inside the cluster (`langfuse.weyland.svc.cluster.local:3000`; the LAN URL is behind
    forward-auth). Never through a time window alone: a wrong window looks just like a dropped trace. A missing trace
    shows in the worker log: `tasks.trace_delivery_task.deliver_trace_event`, then the export's HTTP status.

## Smoke test (B161, 2026-12-09)

The one command that answers "does Dify work end to end?":

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/dify-smoke.sh
```

It must print `dify-smoke: OK app=... chat=...s tokens=N file=round-trip (...) conversation=deleted` and exit 0. Each
step is checked in order. The first failure prints `dify-smoke: FAIL <step>: <reason>` and exits 1:

| Step | Proves |
|---|---|
| `login` | console login with the admin account (`DIFY_ADMIN_EMAIL` / `DIFY_ADMIN_PASSWORD` in `scripts/.env`): api, Postgres `dify`, Valkey |
| `app` | the app `weyland-smoke` exists and has an API key |
| `chat` | one blocking message through the Service API, needing a real answer and more than 0 tokens: workflow engine, plugin daemon, the provider credential decrypting (the tenant key in the `dify` bucket), LiteLLM `wl-local`, Ollama |
| `files` | a file uploaded and read back byte for byte: MinIO bucket `dify` |
| `cleanup` | the conversation it made is deleted |

**Why it runs inside the api pod:** every external path to Dify sits behind forward-auth, and there is no NodePort
(api.md § Dify). The wrapper pipes `scripts/dify_smoke.py` into `deploy/dify-api` (container `api`, which has httpx),
which calls the in-cluster Service `http://dify.dify.svc`, the same nginx proxy a browser reaches. The credentials
travel on stdin only: never in argv, never printed. A first call after the model has idled loads it into Ollama
(40 s seen); the chat timeout is 180 s.

**The app `weyland-smoke`** (a Chatflow: Start, then LLM on `wl-local` at temperature 0, then Answer) is defined in git
at `scripts/dify-apps/weyland-smoke.yml`, in Dify's own YAML app format. A plain run never creates it: after a restore,
a missing app means lost data, so the run fails. On a rebuilt Dify, or to re-publish after editing the YAML, import
and publish it and make its API key (idempotent):

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/dify-smoke.sh --install
```

Do not edit the app in Dify's UI; change the YAML and re-run `--install`. `--install` re-publishes, but it does not
re-import an app that already exists, so delete the app in the UI first. Each run leaves one small uploaded file
(Dify's Service API cannot delete uploads). Tests: `scripts/tests/test_dify_smoke.py` (the verdicts, on response
shapes observed live on 2026-12-09) and `scripts/tests/dify-smoke.bats` (the wrapper).

## Monitoring and alerts (B161, 2026-12-08)

Dify exports no metrics, and its ingress sits behind forward-auth, so a probe of `https://dify.weyland.lab` follows the
redirect to Keycloak and passes even with Dify down. Two layers, each covering what the other cannot:

- **Is Dify serving? `DifyDown`** (`k8s/dify/manifests/alerts.yaml`): api, web or proxy has had no ready replica for
  5 minutes, or the api Deployment is gone. It reads kube-state-metrics' available replicas, which count only pods
  whose readiness probe passed, so it is only as good as the probes: api `GET /health`, web `GET /apps`, and proxy
  `GET /` on its `dify` port (8080; through nginx to web, added 2026-12-08 because the chart gives the proxy none).
- **Is a component broken? `DifyComponentUnavailable`**: any Dify Deployment short of ready replicas for 15 minutes.
  The plugin daemon gained a readiness probe (`GET /health/check` on 5002) on 2026-12-08. **Worker and beat have no
  health check at all**: Celery remote control does not answer (`celery -A celery_entrypoint.celery inspect ping`
  gets "No nodes replied"), so this alert sees them only crash, not hang.
- **Is it flapping? `DifyRestarting`**: any Dify container restarted more than 3 times in an hour. The other two alerts
  wait 5 and 15 minutes, so a container that dies and comes back in 30 seconds never trips them (see the api below).
- **Can people reach it? `WeylandEndpointDown`**: `https://dify.weyland.lab` is in the `weyland-blackbox` Probe list
  (`k8s/monitoring/blackbox-exporter.yaml`), which proves TLS, Traefik and the sign-in redirect, not Dify itself.
  Before 2026-12-08 it was missing, and `IngressNotProbed` had fired since the first deploy (2026-12-06).
- **Status page: the Kuma monitor `Dify`** (added 2026-12-09, HTTP(s) on `https://dify.weyland.lab`, 60 s, Telegram).
  Like every gated UI, it follows the redirect to Keycloak, so it proves the same edge as the blackbox probe, not Dify
  itself. It puts Dify on the Kuma status board, beside the other services.

Tests: `scripts/tests/fixtures/alert-rules/dify.test.yaml`, run by `scripts/tests/alert-rules.bats` (promtool).
Why no in-cluster probe of `/health`: the blackbox exporter resolves names on the LAN DNS on purpose (so forward-auth
URLs resolve as a browser sees them), so it cannot reach `dify-api.dify.svc`; a LAN NodePort for the api would expose
Dify's API around Keycloak.

### The api's liveness-kill loop (found and fixed 2026-12-08)

The api was killed by its liveness probe 14 times in its first 2.5 days, about 30 seconds down each time, with nothing
in its own log. Cause: gunicorn runs one gevent worker with `--worker-connections 10` (Dify's default). Behind the
Istio sidecar, Envoy keeps a pool of open connections to the api (all from `127.0.0.6`) and grows it whenever
requests overlap; each pooled connection holds a slot for good. At 10, the health check (a NEW connection) gets no
slot: `/health` times out while ordinary requests still flow on the pooled connections, and the kubelet kills a
working api. The sidecar's log shows it (`Request to probe app failed ... /health: context deadline exceeded` while
the api is still logging requests). Fix: `SERVER_WORKER_CONNECTIONS=100` in `values.yaml` (api env). To check the
headroom, count the api's established connections on 5001:

```
kubectl -n dify exec deploy/dify-api -c api -- sh -c 'awk "NR>1 && \$2 ~ /:1389\$/ && \$4==\"01\"" /proc/net/tcp /proc/net/tcp6 | wc -l'
```

## Backup and restore (B161, 2026-12-08)

Dify keeps no state of its own; it lives on shared servers that are already backed up ([dr.md](../dr.md) row "Dify"):

| State | Where | Copy |
|---|---|---|
| databases `dify`, `dify_plugin` | core Postgres | nightly `pg_dumpall` (23:30 NY) |
| buckets `dify` (workspace private keys, uploads), `dify-plugins` | MinIO | `minio-backup` mirror (22:30 NY) + the timberback replica |
| knowledge vectors | Qdrant | none: re-index the knowledge base from its documents |
| cache, Celery queue | Valkey db 4-6 | none: transient |

**Restore the database and the `dify` bucket as a pair.** Dify encrypts each stored credential (model providers, the
MCP tool provider, Langfuse keys) with the workspace's public key in `tenants.encrypt_public_key`, and decrypts with the
private key at `privkeys/<tenant>/private.pem` in the `dify` bucket. A database restored without that bucket, or the
reverse, loads but every stored credential fails to decrypt (`PrivkeyNotFoundError`, or a decrypt error), and each would
have to be re-entered by hand. `SECRET_KEY` (in `dify-secrets`, sealed in git) signs login tokens and file links but does not encrypt stored
credentials: losing it logs everyone out and breaks old file links, nothing more.

Drill (non-destructive; both databases, from the newest dump into a scratch Postgres):

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-restore-drill.sh dify accounts tenants apps workflows provider_models provider_model_credentials tool_mcp_providers trace_app_config messages conversations workflow_runs
```

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-restore-drill.sh dify_plugin plugins plugin_installations plugin_declarations ai_model_installations
```

Then each bucket ([storage-minio.md](storage-minio.md) § Backup mirror — restore drill, steps 1-3), once with `dify`
and once with `dify-plugins`:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/minio-restore-drill.sh dify | ssh emangini@mother 'KUBECONFIG=$HOME/.kube/config kubectl create -f -'
```

**Application-level rehearsal (B273, first run 2026-12-12).** The drills above show each half restores; this shows
the restored PAIR works. It runs the live `dify-api` image (pinned by digest) on the newest dump plus the `dify`
bucket's `privkeys/` from the backup mirror, in one throwaway pod on mother (namespace `minio`, all traffic denied, a
scratch Postgres and Valkey on localhost), and decrypts every stored credential through Dify's own `decrypt_token`.
It passes only on 0 restore errors and every credential decrypted, with as many found as live holds; it prints counts,
never a value, and deletes the pod, ConfigMap and NetworkPolicy on exit:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/dify-restore-rehearsal.sh
```

Expect `REHEARSAL OK tokens=<n> tenants=<n> dump=… bucket-mirror-run=… image=sha256:…` and exit 0; `REHEARSAL FAIL
<step>: <reason>` is exit 1, and exit 2 means it could not run (it prints the check container's last lines). The
credentials are found by their encoding (base64 of `HYBRID:`), not by a list of tables (`scripts/lib/dify-restore-rehearsal/scan.sql`), so a credential
table added in a later Dify is covered with no edit. `--no-key` leaves the key out and must print `REHEARSAL FAIL
decrypt: PrivkeyNotFoundError:<n>`: that is the failure this rehearsal exists to catch.

A real restore (documented, not yet exercised): restore both databases from the same night's dump (`psql -f` the
database's section, as the drill extracts it), mirror both buckets back from the backup PVC (storage-minio.md, "A real
restore"), then restart `dify-api`, `dify-worker` and `dify-plugin-daemon`. Prove it with the smoke test (§ Smoke test,
without `--install`): its `chat` step answers only if the provider key decrypted, and its `app` step fails if the
restore lost the apps.

## Known limits

- **Agent working files are ephemeral.** The agent local sandbox's home and workspace volumes are off (a volume would
  be node-local state on timberback needing its own backup); an agent's files do not survive a pod restart.
- **No per-user SSO.** Dify's OSS edition has no OIDC; Keycloak gates the host, and Dify keeps its own accounts.
- **SSRF is fenced by NetworkPolicy, not a proxy.** Upstream routes user-supplied URLs through a squid SSRF proxy; there
  was no eligible squid tag. `manifests/netpol-sandbox.yaml` lets the two code sandboxes reach DNS, istiod and public
  addresses only. `manifests/netpol-runtime.yaml` (owner: "Fence api/worker too") lets every other Dify pod reach DNS,
  istiod, the Dify pods, exactly the estate services it uses (weyland-postgres, Valkey, Qdrant, MinIO, LiteLLM, Bifrost,
  Langfuse) and public addresses: a workflow's HTTP Request node cannot reach any other cluster service or a
  LAN host. **Residual risk:** Qdrant must stay reachable for knowledge bases and has no API key, so a workflow could
  read or write any Qdrant collection, not only Dify's. A Qdrant API key closes it, and touches every Qdrant client.
