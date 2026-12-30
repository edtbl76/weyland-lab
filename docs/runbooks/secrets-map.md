# Secrets map — which system uses which provider key

Every model-provider key the lab holds, by its variable name in the gitignored `scripts/.env` on rogueone, the system
that uses it, how it gets there, and how to rotate it. **Names only — never a value.** The mechanics of sealing and
restoring live in [secrets.md](secrets.md); this page is the *who uses what*.

Created 2026-10-17 after the lab's Google, Anthropic and OpenAI keys were exposed through OpenCode's old web console
and the shared Anthropic key was used by someone else (~$60 in one day; the lab's own Anthropic spend over the prior
30 days was $0.0013). All three were rotated; the Google (Gemini) key's rotation was confirmed by the owner on 2026-10-19. The rule since: **one key
per consumer**, so a leak means revoking one key and touching one system.

## Model-provider keys

| Variable (`scripts/.env`) | Provider · owner type | Used by | How it gets there | Rotate |
|---|---|---|---|---|
| `ANTHROPIC_BIFROST_KEY` | Anthropic · user-bound | **nobody since B217 (2026-12-30)** — kept only as the rollback until the keys are archived | still sealed into `weyland/bifrost-provider-keys` as `ANTHROPIC_API_KEY`, but Bifrost's static `anthropic-env` key was deleted (`register_bifrost_anthropic_wif.py purge-static`) and `register_bifrost_providers.py` no longer registers Anthropic; the `anthropic-model-watch` CronJob no longer reads it. Rollback: re-add `anthropic-env` (`env.ANTHROPIC_API_KEY`) in Bifrost | archive (B217) |
| `OPENAI_BIFROST_KEY` | OpenAI · service account `weyland-bifrost` (project `weyland`, Restricted: List models read, Chat completions + Responses write) | **Bifrost** | same, sealed as `OPENAI_API_KEY` | § Bifrost |
| `ANTHROPIC_LITELLM_KEY` | Anthropic · user-bound | **nobody since B217 (2026-12-30)** | still in SealedSecret `weyland/litellm-secrets` key `ANTHROPIC_API_KEY`, but nothing reads it: LiteLLM's `anthropic/*` and `claude-haiku` go through Bifrost `/anthropic` with the `realm-llm` virtual key (`BIFROST_REALM_VK`), guarded by `scripts/tests/litellm-routes.bats` | archive (B217) |
| `ANTHROPIC_MLFLOW_KEY` | Anthropic · user-bound | **nobody since B217 (2026-12-30)** | no longer read by `register_gateway_endpoints.py`; the gateway secret `anthropic` now holds `BIFROST_MLFLOW_VK` (below) | archive (B217) |
| `OPENAI_MLFLOW_KEY` | OpenAI · service account (project `weyland`, Restricted: Chat completions + Responses write) | **MLflow AI Gateway** | same, gateway secret `openai` | § MLflow gateway |
| `BIFROST_ANTHROPIC_KC_CLIENT_SECRET` | lab-owned · Keycloak client `bifrost-anthropic` (tofu output `bifrost_anthropic_client_secret`, `tofu/keycloak/anthropic-wif.tf`) · B217 | **Bifrost's `anthropic-wif-token` sidecar** (signs in to Keycloak for the JWT Bifrost exchanges with Anthropic) | `seal_bifrost_anthropic_wif.sh` → SealedSecret `weyland/bifrost-anthropic-wif` key `KC_CLIENT_SECRET` | regenerate the client secret in tofu, update `.env`, re-seal, restart Bifrost ([mcp-gateway.md](mcp-gateway.md) § Anthropic workload identity) |
| `ANTHROPIC_WIF_RULE_ID` / `_ORG_ID` / `_SERVICE_ACCOUNT_ID` / `_WORKSPACE_ID` | Anthropic Console identifiers (federation rule `bifrost-anthropic`, service account `bifrost`) · not credentials · B217 | **Bifrost** (`anthropic-wif` reads them as `env.*` references) | same SealedSecret; sealed because the repo is public | change in the Console, update `.env`, re-seal |
| `BIFROST_MLFLOW_VK` | lab-owned · Bifrost **virtual key** `mlflow-gateway`, Anthropic only · B217 (2026-12-30) | **MLflow AI Gateway** (its Anthropic endpoint, through Bifrost `/anthropic/v1`) | `register_bifrost_anthropic_wif.py ensure-vk mlflow-gateway >> scripts/.env` (never printed), then `register_gateway_endpoints.py` stores it as gateway secret `anthropic` with that `api_base` | delete the key in Bifrost, re-run both commands |
| `BIFROST_MODEL_WATCH_VK` | lab-owned · Bifrost **virtual key** `anthropic-model-watch`, Anthropic only · B217 | **`anthropic-model-watch` CronJob** (free `GET /v1/models?provider=anthropic` through Bifrost) | `ensure-vk anthropic-model-watch >> scripts/.env`, then `seal_bifrost_anthropic_wif.sh` → `weyland/bifrost-anthropic-wif` key `BIFROST_MODEL_WATCH_VK` | delete in Bifrost, re-run ensure-vk, re-seal; the Job's next run proves it |
| `ANTHROPIC_OPENCODE_WORKSPACE_KEY` | Anthropic · user-bound, its **own workspace** with a lower spend limit | **OpenCode only** (rogueone, interactive) | passed at launch as `ANTHROPIC_API_KEY` in an otherwise empty environment ([coding-agents.md](coding-agents.md) § Launch) — never sealed, never in a cluster | revoke + recreate in the Console, nothing else to update |
| `OPENCODE_ZEN_API_KEY` | OpenCode Zen | **Bifrost** (`opencode-zen` provider) and **LiteLLM** (via Bifrost's secret) | sealed into `weyland/bifrost-provider-keys` by `seal_bifrost_keys.sh` | § Bifrost — *issued by OpenCode; NOT part of the 2026-10-17 exposure (owner: only the Google, Anthropic and OpenAI keys were exposed from the web console), so not rotated* |
| `OLLAMA_PROXY_TOKEN` | lab-owned · generated (`openssl rand -hex 32`) · the Ollama front door (B211, 2026-10-22) | **rogueone `ollama-proxy`** (checks it); sent as `OLLAMA_API_KEY` by LiteLLM, Dagster user-code, tool-server, weyland-agent, guardrails-structure, promptfoo, nemo-guardrails, and as `LLM_API_KEY` by the operator; stored by the MLflow gateway (`ollama-local`) and Open WebUI (connection key) | Secret `weyland/ollama-proxy-token` (`token`), sealed (`seal-secrets.sh` allow-list); `/etc/ollama-proxy-secret/token.map` on rogueone (root, 0600) | [model-serving-ollama.md](model-serving-ollama.md) § Front door, *Rotate the token* |
| `REGISTRY_PUSH_USER` / `REGISTRY_PUSH_PASSWORD` | lab-owned · the registry's push identity (B211) | **Traefik** (basic auth on `registry-push.weyland.lab`), `docker login` on rogueone and CI's push | hashed with `openssl passwd -apr1` into Secret `weyland/registry-push-auth` (`users`), sealed (`seal-secrets.sh` allow-list); exact commands in [write-surfaces.md](write-surfaces.md) § Registry | change both in `scripts/.env`, re-create + re-seal `registry-push-auth`, then `docker login registry-push.weyland.lab` again |
| `TRINO_PW_<ID>` (14: `DBT`, `CUBE`, `DATAHUB`, `DATAHUB_COVERAGE`, `MCP`, `PROMETHEUS`, `NOTEBOOK`, `ANALYST`, `PERF`, `LIGHTDASH`, `SUPERSET`, `EMANGINI`, `RANGER`) | lab-owned · generated (`scripts/trino-credentials.sh generate`) · one Trino login per caller (B233, 2026-10-23) | **Trino** (checks the bcrypt hash in `password.db`); each caller logs in as its own identity — table in [trino.md](trino.md) § Authentication | `trino-credentials.sh apply` → Secret `<ns>/trino-<id>` (`username`/`password`) for the 9 in-cluster callers, sealed (`seal-secrets.sh` allow-list); typed into Lightdash, Superset, DataGrip and (via `ranger_setup.py`) Ranger | [trino.md](trino.md) § Authentication, *Rotate a login* (`generate --rotate <id>`) |
| `TRINO_SHARED_SECRET` | lab-owned · generated · Trino internal communication (required once an authenticator is on) | **Trino** | Secret `data-mesh/trino-auth` (`TRINO_SHARED_SECRET`, beside `password.db` and the mkcert `tls.pem`), sealed | same section |
| `OJAY_FLOYD_LITELLM_KEY` | lab-owned · a LiteLLM **virtual key** (alias `ojay-floyd`, B234, 2026-10-30), scoped to `wl-private-rag` + `wl-private-reason` only | **OJay Floyd** → LiteLLM | minted inside the litellm pod with its master key and appended to `.env` without printing ([model-gateway.md](model-gateway.md) § 1d); stored hashed in the `litellm` database | § LiteLLM virtual keys |
| `SDD_SELECTOR_LITELLM_KEY` | lab-owned · a LiteLLM **virtual key** (alias `sdd-selector`, B86.1, 2026-11-02), scoped to `wl-private-rag` only (checked: that lane 200, `wl-default` 403) | **`scripts/select_sdd_framework.py`** → LiteLLM (its one extraction call per read) | minted inside the litellm pod with its master key and appended to `.env` without printing ([model-gateway.md](model-gateway.md) § 1d); stored hashed in the `litellm` database | § LiteLLM virtual keys |

Not in `.env`: the **`litellm` database password** (core Postgres role `litellm`, B234). It is generated, set and sealed in
one command and never printed, so it exists only inside SealedSecret `weyland/litellm-db` (`DATABASE_URL`). Re-key it
with § 1d's `ALTER ROLE` variant ([model-gateway.md](model-gateway.md)).

Not in `.env` either: the **n8n Linear write key** (U14, 2026-11-04). It is a Linear personal API key, Read + Write,
limited to team EMA, used only by the n8n workflow `alert-to-linear`. It lives in one place, the n8n credential
**`Linear write key`** (Header Auth, encrypted in n8n's SQLite under `N8N_ENCRYPTION_KEY`), and was pasted there by the
owner, never through a terminal. It is one key per consumer, separate from the agents' `LINEAR_API_KEY` and the backup's
`LINEAR_API_KEY_RO`. To rotate or recover it, revoke it in Linear (Settings → Security & access → API), make a new one
with Read + Write, and paste it into that credential. There is no re-import: the workflow references the credential by
id. [alert-to-linear.md](alert-to-linear.md).

Not provider keys either: the **Slack incoming-webhook URLs** (B184, B237), `SLACK_WEBHOOK_ALERTS` / `_DEPLOYS` / `_ERRORS` / `_LINEAR_UPDATES`
in `scripts/.env`. Each is a capability (anyone holding it can post into that channel).
- `#alerts`: sealed `monitoring/slack-webhooks`, read by Alertmanager, and pasted into Uptime Kuma.
- `#deploys`: sealed `argocd/argocd-notifications-secret`, and the Woodpecker repo secret `slack_webhook_deploys`.
- `#errors`: pasted into GlitchTip's per-project alerts.
- `#linear-updates` (B237, `SLACK_WEBHOOK_LINEAR_UPDATES`): sealed `weyland/linear-digest-slack`, read by the Dagster
  user-code pod for the weekly Linear digest.

Rotate in the Slack app's Incoming Webhooks page, then follow [secrets.md](secrets.md) § Slack webhooks.

Also not in a provider table: **`GRAFANA_IRM_AM_URL`** (B184 phase 2), the Grafana Cloud IRM Alertmanager-integration
URL. Anyone holding it can page the on-call. It is sealed as `monitoring/grafana-irm` and read by Alertmanager
(`url_file`). Rotate it in IRM (regenerate the integration URL), then follow [secrets.md](secrets.md) § On-call.

**Trunk Flaky Tests** (B189, 2026-11-06): **`TRUNK_ORG_TOKEN`** in `scripts/.env` is Trunk's **legacy org token**, and
it is **unscoped**: it can do anything in the `weyland` Trunk org. It is the only key the uploader accepts (the CLI rejects
v2 keys, and the v2 API has no upload endpoint). It reaches CI as the Woodpecker repo secret **`trunk_org_token`**, requested
only by the `trunk-upload` step (no image filter: Woodpecker applies those to plugins only, and the pipeline refuses to
start otherwise). `TRUNK_UPLOAD_TOKEN` in `.env` is a v2 key scoped to "Upload test results"
only. Nothing uses it yet, and it is **kept on purpose**: once the CLI accepts v2 keys, it replaces the org token in the
Woodpecker secret, and the unscoped token leaves CI. Rotate the org token in Trunk's Legacy Keys
screen, update `.env`, then `repo secret update` per [trunk-flaky-tests.md](trunk-flaky-tests.md) § Install.

Not provider keys, listed so nobody hunts for them: Open WebUI's `OPENAI_API_KEY` is the dummy `nemo-guardrails`
(it talks to the guardrails service); the eval scripts set `OPENAI_API_KEY` to `gateway`/`ollama`; Codex uses a ChatGPT
sign-in, not an API key. Other providers' keys (Gemini, Groq, Mistral, …) are still shared names in `.env`, sealed into
`bifrost-provider-keys` for Bifrost and LiteLLM.

Spend caps: Anthropic — the lab workspace $200/month; OpenCode's workspace lower. OpenAI — project `weyland`'s budget.
Keys do not expire (reminders do not get acted on here); the caps bound a leak instead. Short-lived credentials: B217.

## Rotate

Edit the new value into `scripts/.env` yourself — never paste a key into chat. Then, per consumer (all on rogueone):

### Bifrost (and OpenCode Zen)
```
bash /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/seal_bifrost_keys.sh
```
It stops (exit 1) if `ANTHROPIC_BIFROST_KEY` or `OPENAI_BIFROST_KEY` is missing rather than sealing a secret without
it. Commit + push the changed `k8s/sealed-secrets/sealed/weyland__bifrost-provider-keys.yaml`, wait for Argo to show
`sealed-secrets-manifests` Synced on that commit, then restart (env is read at start):
```
kubectl -n weyland rollout restart deploy/bifrost deploy/litellm
```
(LiteLLM reads Bifrost's secret for OpenCode Zen and the other shared providers, so it restarts too.)

### LiteLLM (its Anthropic key) — retired by B217 (2026-12-30)
LiteLLM holds no Anthropic key: its `anthropic/*` and `claude-haiku` entries go through Bifrost's `/anthropic` route with
the `realm-llm` virtual key, and Bifrost egresses on workload identity. Nothing to rotate. The `ANTHROPIC_API_KEY` slot in
`litellm-secrets` stays only until the B217 archive step removes it.

### Anthropic workload identity (Bifrost, B217)
No long-lived Anthropic key exists to rotate: Bifrost exchanges a 300 s Keycloak JWT for a 600 s Anthropic token. What can
be rotated is the Keycloak client secret and the two consumer virtual keys — see their rows above, and
[mcp-gateway.md](mcp-gateway.md) § Anthropic workload identity for the commands and the Keycloak signing-key procedure.

### LiteLLM virtual keys (per-app, B234)
A leaked app key is revoked alone: `/key/block` on that key ([model-gateway.md](model-gateway.md) § 1d, *revoke one
key*; measured 2026-10-30 — the blocked key 401, every other key unaffected). Then mint a replacement with § 1d's mint
command, after deleting the old `OJAY_FLOYD_LITELLM_KEY=` line from `scripts/.env` (the command appends).

### MLflow gateway
```
GATEWAY_ROTATE_SECRETS=openai,anthropic python3 /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_gateway_endpoints.py
```
Replaces the stored value IN PLACE (same secret id, so every model definition stays linked) and must print
`rotated secret openai` and `rotated secret anthropic`; a name it could not rotate exits 1 `NOT ROTATED`. No restart.
Since B217 the `anthropic` secret is the Bifrost virtual key `BIFROST_MLFLOW_VK` (on `api_base`
`http://bifrost.weyland.svc.cluster.local:8080/anthropic/v1`); a secret whose stored base differs from the code's is
repointed in place on any run (`repointed secret …`).

## Verify after a rotation
Never trust "it applied": check each system authenticates with the new key (a model-list call through Bifrost, a call
through LiteLLM, the gateway's masked value changed in `/api/3.0/mlflow/gateway/secrets/list`), and that the old key
is revoked in the provider console.
