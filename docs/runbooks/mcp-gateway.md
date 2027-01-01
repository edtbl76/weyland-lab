# MCP Gateway — `weyland-mcp-gateway` (mesh / fleet governance)

The governed front door for the lab's MCP servers. It authenticates MCP callers (Keycloak) and injects a **verified
caller identity** downstream, which is what turns the audit-only ACT hook into an **enforcing** act policy gate. Two
edges make up the mesh-governance layer:

- **`weyland-mcp-gateway` = the server edge (inbound)** — this doc. Fronts the tool-server's `/mcp` + `/mcp-act`.
- **Bifrost = the agent edge (outbound)** — client-side MCP-*tool* aggregation for the agents (a later phase; **not**
  an LLM gateway — LLM routing stays MLflow + LiteLLM).

## Why a bespoke proxy (not FastMCP, not Prefect Horizon)
- **Prefect Horizon** — the obvious MCP-gateway product — is **managed SaaS/cloud** (servers run on `*.fastmcp.app`,
  mandatory internet + GitHub, no self-host). It would force exposing the air-gapped tool-server to the internet →
  rejected. It clashes with LAN-only / $0 / self-hosted.
- **FastMCP** (the self-hosted library Horizon is built on) is the right tool for *composing/remixing multiple* MCP
  servers, but its proxy middleware **can't inject a derived upstream header** — and injecting `X-Forwarded-Consumer`
  from the validated claim is the whole job here. So Phase 1 is a **thin auth reverse-proxy**
  (Starlette + httpx + PyJWT). FastMCP is held for when there are multiple MCP servers to compose.

## What it does (Phase 1)
`services/weyland-mcp-gateway/app.py` — three things, nothing more:
1. **Authenticate** — require a Keycloak Bearer JWT, validated against the realm JWKS (`JWTVerifier` equivalent:
   PyJWT + `PyJWKClient`). Un-authed → **401**.
2. **Inject the actor** — set `X-Forwarded-Consumer` = the token's `azp` claim (the agent's Keycloak `client_id`),
   **stripping** any client-supplied value (anti-spoof). The tool-server already reads that header into
   `guardrail_verdicts.actor` (the B14 seam), so verified identity flows downstream with **zero tool-server change**.
3. **Pass through** — stream the raw MCP Streamable-HTTP (JSON-RPC / SSE) to the backend `/mcp` (read) + `/mcp-act`
   (act) mounts.

**`/mcp-memory` + per-user identity (B182, 2026-10-04).** A fourth route sends `/mcp-memory` to the memory-ONLY
compositor (`MEMORY_COMPOSITOR_URL` → `weyland-mcp-compositor-memory`, the shared agent memory's 7 read tools;
unset → **404**, never a fall-through to the tool-server). Built for Open WebUI, which forwards each signed-in
person's own Keycloak token (`system_oauth`). The gateway now sets two identity headers from the VALIDATED token,
stripping any client-supplied copy: `X-Forwarded-Consumer` = the client (`azp`, unchanged — `policy.gate` keys on it)
and `X-Forwarded-User` = the person (`preferred_username`; absent for a machine token, whose username is
`service-account-<client>`). Pure functions `identity()` + `target_url()`, tested in `tests/test_gateway.py`
(routing, identity, spoofed headers stripped, 401 without a token, 404 when unconfigured). Proven 2026-10-04 in local
containers with a real Keycloak token: 7 unprefixed tools, `write_note` refused, no/forged token → 401.

**Audit — one line per request (2026-10-05).** Every request, forwarded or denied, leaves exactly one structured
stdout line, same shape as `pr-lifecycle-audit` (a tag + logfmt), shipped to Loki by Alloy:
`mcp-gateway-audit method=POST path=/mcp-memory actor=open-webui user=edward status=200`. `actor`/`user` come only from
the VALIDATED token (`-` when there is none: a 401, or a machine with no person); a client-sent `X-Forwarded-User`
never reaches the record. Tested in `tests/test_gateway.py`. Who read the shared memory (Loki keeps **7 days**):
```
{namespace="weyland", container="weyland-mcp-gateway"} |= "mcp-gateway-audit" | logfmt | path="/mcp-memory"
```
Add `| user!="-"` for people only, `| status!="200"` for denials.
**Verified live 2026-10-05:** a Lab Recall question in Open WebUI logged `actor=open-webui user=emangini status=200` for
initialize / tools-list / the `search_notes` call / close; the same query showed the failure just before it —
`actor=- user=- status=401` — when Open WebUI's Keycloak refresh token had expired (`invalid_grant: Token is not
active`) and it called with no token. A no-token probe carrying a spoofed `X-Forwarded-User` logged `user=-`.

**The compositors behind it are locked to the gateway** (+ Bifrost for the fleet) — NetworkPolicies, see
mcp-fleet.md § Locked to the front doors. A call that skips the gateway is refused, so the audit trail has no side door.

**Gotcha — the header allowlist.** `fastapi-mcp` (0.4.0) forwards only an **allowlist** of headers from the MCP request
into each tool invocation (`FastApiMCP(app, headers=[...])`, default `['authorization']`). So the gateway-set
`x-forwarded-consumer` was silently dropped and `_actor` saw `None` (verdicts recorded NULL actor). Fix: both mounts
now pass `headers=["authorization", "x-forwarded-consumer"]` (`weyland-tool-server/main.py`).

## The enforcing act gate (Phase 2)
Now that a real `actor` arrives, the ACT hook gained `policy.gate` (`weyland-guard/guardrails/validators/policy.py`)
alongside the audit-only `policy.audit`. It **BLOCKs**:
- an act with **no actor** (a caller that bypassed the gateway),
- an actor **not in the allowlist**,
- a tool **not permitted** for that actor,
- an actor over its **per-minute rate cap**.

Policy is a small dict (`_DEFAULT_POLICY`, env-overridable JSON via `GUARD_ACT_POLICY`) — one entry per agent (per-agent
Keycloak clients → per-agent actors). **ENFORCING (`block`) live 2026-07-29** via `GUARDRAIL_MODE__policy__gate=block` on
the weyland-guard deployment — the operator now routes acts through the gateway (verified `weyland-operator` passes), so
unverified acts are denied for real. Toggle back to observe-only for a demo with the live `/admin/mode` toggle (Bearer)
rather than editing the manifest.

## Sequence (auth → actor → act gate)
```mermaid
sequenceDiagram
    participant A as Agent (operator)
    participant KC as Keycloak
    participant GW as MCP gateway
    participant TS as tool-server /mcp-act
    participant G as weyland-guard ACT hook
    A->>KC: client_credentials → token (azp = weyland-operator)
    A->>GW: MCP call + Authorization Bearer token
    GW->>GW: validate JWT (JWKS), extract azp
    GW->>TS: proxy + X-Forwarded-Consumer weyland-operator
    TS->>TS: fastapi-mcp forwards header → _actor
    TS->>G: POST /guard/act {tool, params, actor}
    G->>G: policy.gate — identity / allowlist / rate-limit
    G-->>TS: allow OR block
    TS-->>GW: tool result OR 403
    GW-->>A: result OR 403
```

## Deploy
- **Gateway** — **CI-built since 2026-10-04** (`scripts/ci/images.tsv`; ship with `scripts/ship-images.sh`, which moves the tag to `git-<sha>`). Its deps are pinned (`requirements.txt`, frozen from the running v4 + pip-audited; they were unpinned). Before that it was hand-built (`docker build -t registry.weyland.lab/weyland-mcp-gateway:vN …`, last `v4`). Manifests `k8s/mcp-gateway/mcp-gateway.yaml` (ServiceAccount `weyland-mcp-gateway` + Deployment + Service + Ingress `mcp.weyland.lab`, **meshed** — Istio sidecar + its own SA so the tool-server can authorize it by SPIFFE identity; stays PERMISSIVE so Traefik ingress still reaches it plaintext; gateway→tool-server + gateway→keycloak auto-mTLS); Argo app `mcp-gateway` in `subdir-apps.yaml`. Meshing was a **manifest-only** change (SA + `sidecar.istio.io/inject` label — no image rebuild).
- **Keycloak clients** (OpenTofu, `tofu/keycloak/mcp-agents.tf`) — one `service_accounts_enabled` (client_credentials) client per agent; `client_id` = the actor. Apply: `TF_VAR_operator_password=… tofu apply`. Secret via `tofu output -raw mcp_operator_client_secret`.
- **Act gate** rides the weyland-guard image (`policy.py` + the `x-forwarded-consumer` allowlist on the tool-server).
- **JWKS** is fetched from the in-cluster keycloak svc over HTTP (`http://keycloak.weyland.svc:8080/realms/weyland/…/certs`) — no CA trust needed; the token `iss` is still validated against `https://keycloak.weyland.lab/realms/weyland`.

## Verify
```
curl -sk https://mcp.weyland.lab/health                                   # ok
curl -sk -o /dev/null -w "%{http_code}\n" https://mcp.weyland.lab/mcp-act  # 401 (un-authed)
```
Mint an operator token (`client_credentials`) and drive a real MCP tool call through `mcp.weyland.lab/mcp` → confirm
the fresh verdicts carry `actor = weyland-operator`:
```
SELECT actor, validator, count(*) FROM guardrail_verdicts WHERE actor='weyland-operator' GROUP BY 1,2;
```
Act-gate enforcement (**live** via `GUARDRAIL_MODE__policy__gate=block` on the guard deployment; toggle to observe-only
for a demo via `/admin/mode`, Bearer `GUARD_ADMIN_TOKEN`): operator act → allow; NULL-actor → block
("no actor…"); unknown actor → block ("not in the act allowlist").

## Anti-spoof — the act endpoints are gateway-only (Istio, 2026-07-29)
`policy.gate` blocks acts with no/unknown actor, but the tool-server trusts `X-Forwarded-Consumer` from any caller — so
a direct in-cluster POST to `/pipeline/trigger` with a forged `X-Forwarded-Consumer: weyland-operator` would still fire.
Closed by an Istio **`AuthorizationPolicy`** (`k8s/istio/authz-toolserver-act.yaml`, Argo app `istio-config` —
**auto-sync with selfHeal since 2026-09-28**, `prune: false`): a DENY rule scoped to the act paths (`/mcp-act*`, `/pipeline/trigger`, `/evals/run`, `/evals/score`), keyed on
`notPrincipals: [cluster.local/ns/weyland/sa/weyland-mcp-gateway]`. Any source that isn't the gateway SA — **including a
plaintext caller with no principal** — is denied at L7 before the app runs; read paths stay open. Requires the gateway
**meshed with its own SA** (both ends meshed → auto-mTLS carries the SPIFFE identity).

**Exact-path rules and encoded slashes (B207, 2026-10-14).** The DENY matches the raw path, and Istio does not decode
`%2F`, but uvicorn does: `GET /pipeline%2Ftrigger` from a non-gateway pod reached FastAPI (a `405`, not `403 RBAC`).
Both the tool-server and weyland-guard now refuse any path containing `%2F`/`%5C` with `400` before routing. Mesh-wide
`pathNormalization` would fix this class for every service, but it touches all 87 apps. **Accepted risk (recorded
2026-10-21, B207 DoD re-audit):** this was first noted as "parked in B209", but B209 closed without taking it, so the
mesh still matches raw paths. The refusal lives in the two apps only. That covers every act path, which the
`/guard/act` identity rule also protects. Any NEW service that relies on an exact-path Istio rule must refuse encoded
separators itself, or this decision is reopened.

**The guard's own act route is tool-server-only (B207).** `/guard/act` takes the actor from the request body, so any pod
reaching it could impersonate an actor or burn its rate cap. `k8s/istio/authz-guard-act.yaml` denies `/guard/act` to every
principal except `cluster.local/ns/weyland/sa/weyland-tool-server`. The tool-server now runs as its own ServiceAccount;
until 2026-10-13 it ran as `default`, shared with about 95 pods, which made any identity rule meaningless. A refused call
gets Istio's plain-text `RBAC: access denied`, which the tool-server counts as `bad_response` and answers by refusing the
act. The **`GuardCallsFailing`** alert (critical on the act hook) is what tells you the identity broke.

**Decided is not enforced (B207).** From 2026-07-29 to 2026-10-13 the act endpoints called the guard and ignored its
answer: `policy.gate` recorded `block` while the job launched. The enforcement point is now `_guard_act` in the
tool-server (403 before launch; guard unreachable → refused). Test it with the drill in
[demos/act-guard.md](../demos/act-guard.md), not by reading `guardrail_verdicts`, which only shows the decision.

**Ordering:** mesh the gateway FIRST (auto-sync `mcp-gateway`), confirm it's up, THEN push the policy change —
`istio-config` now auto-syncs, so the ordering is enforced by **commit order**, not a manual sync. If the policy lands
while the gateway is un-meshed (no principal) the gateway's own acts get denied too.

Verify (mother) — a forged direct act from a non-gateway pod is denied at L7 (`403 RBAC`), while the operator via the
gateway still `pass`es its `policy.gate`:
```
kubectl -n weyland exec deploy/weyland-guard -- python -c 'import httpx; print(httpx.post("http://weyland-tool-server.weyland.svc.cluster.local:8080/pipeline/trigger",json={"job_name":"weyland_eval_job"},headers={"X-Forwarded-Consumer":"weyland-operator"}).status_code)'   # 403 RBAC: access denied
```

## Bifrost — the agent edge (Phase 3b, `bifrost.weyland.lab`)
The **coding-agent** front door (`maximhq/bifrost`, `k8s/bifrost/`, Argo app `bifrost`). It connects to the compositor
as an upstream MCP server and re-exposes **all 95 fleet tools through one `/mcp`** endpoint — so a coding agent (Cline /
Cursor / Claude Code) points a single URL at the whole read-only lab. Reads only; **acts still go gateway → tool-server
`/mcp-act`** (Bifrost never touches the act lane). Two Traefik routers on the one host: `/` (UI) = Keycloak forward-auth;
`/mcp` = **not** forward-auth (MCP clients can't browser-SSO — the longer path outranks the UI router so agents skip SSO;
Bifrost's own virtual-key auth guards it, none enforced in-cluster = fine for LAN).

**Point a coding agent at it:** MCP endpoint `https://bifrost.weyland.lab/mcp` (streamable-HTTP). Mint a virtual key in
the UI (Virtual Keys) and grant it the `weyland_fleet` server for per-client tool scoping; the UI's **Connect agent**
button emits ready-to-paste client config.

**Re-add the upstream after a PVC loss** (config is currently UI-managed in the PVC — GitOps codification is `TODO(B111)`):
UI → **MCP Gateway → MCP Catalog → New MCP Server** → Name `weyland_fleet`, Connection Type **HTTP (Streamable)**,
Connection URL `http://weyland-mcp-compositor.weyland.svc.cluster.local:8000/mcp`, Auth Type **None** → Save. State goes
green and **Enabled Tools = 102/102** (2026-10-04: the 6 servers + `context_*` + 7 read-only `memory_*`; it was 95 before B182).

**Verify** the aggregated endpoint (external path through Traefik — proves the `/mcp` router bypasses forward-auth):
```
curl -sk -o /dev/null -w '%{http_code}\n' -X POST https://bifrost.weyland.lab/mcp -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"s","version":"0"}}}'   # 200 (not a 302/307 to Keycloak)
```
**B111** = adopt Bifrost's full agentic-gateway feature set (virtual keys, budgets, governance) — bake-off vs LiteLLM; that
work also does the config-as-GitOps (init-seed `config.json` + SealedSecret'd virtual keys, since the repo is public).

## Bifrost 2.3 — evaluated, upgrade ready (B212, 2026-10-19)

Tested on throwaway instances (verdicts + evidence: [concepts/bifrost-2-3-evaluation.md](../concepts/bifrost-2-3-evaluation.md)).
**2.3.1 does not cut off our private MCP targets:** the setup token counts as authentication, so clients registered
with it get `require_public_target = 0` and keep reaching Agent_Memory and the compositor. Skip v2.3.0 (A2A goroutine
leak). The Agent Gateway could not proxy the Realm then (A2A 0.3.0 cards; it takes A2A v1 only; since B249 it does, § Bifrost Agent Gateway). **Upgraded 2026-10-19 (B231)**, and 2.3.1 **does recover a stranded MCP session by itself**: a Basic Memory restart
that left 2.2.6 failing (`Missing session ID`, ~10 h after the morning reboot) reconnected on 2.3.1 within 20 s with no
Bifrost restart. A compositor rollout confirmed the fleet path too (2026-10-22: both compositors restarted, Bifrost left running on its
10-19 pod, `bifrost-fleet-txn.py` → `TXN_OK`), so a compositor ship no longer needs a Bifrost restart; the restart below
stays only as the fix if the transaction ever fails. Rollback: revert the digest pin in git and restore backup `20261019T190603Z` (§ Bifrost backup + restore). It is **pinned outside the rotation** at `/backup/bifrost-pinned/20261019T190603Z` on PVC `bifrost-backup` (copied 2026-10-21, SHA-256 equal to the original, integrity ok); the copy in `/backup/bifrost/` ages out with the 7-day rotation.

## Bifrost Agent Gateway — the Realm behind it (B249, 2026-11-19)

On v2.5.1 Bifrost proxies one A2A agent: `realm` (the Realm of Agents), granted to the operator's virtual key
`realm-operator` only. The client endpoint is `/agents/a2a/realm/json-rpc` with `x-bf-vk`. The gateway needs two
`client_config` fields, both set by `register_bifrost_client_config.py`: `a2a_private_allowlist` (the Realm's in-cluster
host; without it Bifrost refuses a private destination) and `a2a_external_client_url` (unset means every A2A call gets
a 503). Bifrost sends `X-Realm-Gateway-Token` from its env (`REALM_GATEWAY_TOKEN`, Secret `realm-gateway-token`) on
every call it forwards, which is what lets the Realm honour a paid request. The registration lives only in `config.db`
(and in the nightly backup); `register_bifrost_realm_agent.py` rebuilds it. Setup, verification and symptoms:
[realm-of-agents.md § Through Bifrost's Agent Gateway](realm-of-agents.md#through-bifrosts-agent-gateway-b249-2026-11-19).
Decision: [ADR-0015](../adr/0015-adopt-bifrost-agent-gateway-for-the-realm.md). Relays are not used (ADR-0014's
reasoning, kept by ADR-0015).

## Bifrost's `ollama` provider — retired (B211, 2026-10-22)

rogueone's Ollama sits behind a token front door since 2026-10-22 (`model-serving-ollama.md` § Front door). Bifrost's
`ollama` provider could not follow it there: on a throwaway Bifrost 2.3.1 (the production digest, every header captured),
an Ollama key set to `env.OLLAMA_API_KEY` sent **no** `Authorization` header (after an API update and after a restart);
only a plain-text value was sent, which B111 forbids in `config.db` (and every `bifrost-backup` copy). The provider had
no use: no virtual key allowed it (all 6 have `allow_all_providers=False`), and its whole history was 7 keyless test
requests, the last on 2026-10-09. Local models route through LiteLLM. So it was deleted:
```
kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- python -c "import os,httpx; c=httpx.Client(base_url='http://bifrost.weyland.svc.cluster.local:8080',headers={'X-Bifrost-Setup-Token':os.environ['BIFROST_SETUP_TOKEN']},timeout=30); print('delete', c.delete('/api/providers/ollama').status_code); print('after', c.get('/api/providers/ollama').status_code)"
```
Expect `delete 200` and `after 404`. Backups from then on hold 21 providers; a restore from an older backup brings it
back, and its model-list refresh then shows up as `401 … fasthttp` in the proxy log: run the command again.

 — budgets + key-sealing (B111 on v1.6.7; re-verified on v2.2.6, B202)

**Per-provider budget caps** (`scripts/register_bifrost_governance.py`, idempotent). Budgets are on a
**model-config** `(provider, model_name:"*", scope:"global")` via `POST /api/governance/model-configs` with nested
`budgets:[{max_limit, reset_duration:"1M"}]` — NOT on VKs. That was the only working mechanism on v1.6.7 (the VK-budget
field in the getbifrost docs was then unreleased); it survived the v2.2.6 migration unchanged, and the lab has not
adopted VK budgets. `POST /api/governance/budgets` = 405 (read-only). Anthropic $20, others $10/mo; **25 model-configs,
all with budgets** (2026-10-09, after the v2.2.6 roll; the script re-ran clean). Verify: UI → Budgets & Limits, or
`GET /api/governance/model-configs` (with `X-Bifrost-Setup-Token` from v2.2.6 — § Bifrost setup token).

**Key-sealing** — provider keys never sit as plaintext in the PVC. Flow:
```
scripts/seal_bifrost_keys.sh          # .env -> Secret (in memory) -> kubeseal -> writes the SealedSecret manifest
kubectl apply -f k8s/sealed-secrets/sealed/weyland__bifrost-provider-keys.yaml   # controller writes Secret bifrost-provider-keys
kubectl apply -f k8s/bifrost/bifrost.yaml                                        # adds envFrom
kubectl -n weyland rollout restart deploy/bifrost                               # REQUIRED — envFrom alone doesn't auto-roll
kubectl -n weyland exec -i deploy/weyland-guard -- python - < scripts/register_bifrost_providers.py            # add env.VAR keys
# ... smoke a few providers ...
kubectl -n weyland exec -i deploy/weyland-guard -- python - < scripts/register_bifrost_providers.py --purge    # drop plaintext
```
Result: every provider key is `type=env` (resolves from the SealedSecret'd pod env), **0 plaintext in the PVC**, API
shows keys redacted. Self-hosted (ollama/vllm/sgl) use dummy keys — not sealed. **GOTCHAS:** (1) adding `envFrom` did not
roll the pod → `rollout restart`. (2) env keys read back `type=env` + redacted value (not the literal `env.VAR`). (3)
**PUSH `bifrost.yaml` + the SealedSecret to git** — Argo selfHeal reverts a local-only envFrom → env empties → outage.
Restore-from-scratch: apply SealedSecret → restart → run `register_bifrost_providers.py`.

**Use-case routing does NOT live in Bifrost — it moved to LiteLLM (2026-07-31).** Bifrost OSS can't route/fail-over
well: **`chain_rule` is NOT on-failure fallback** (verified — a rule → down provider, vLLM off `502 connection refused`
= the documented trigger, with `chain_rule:true` + a second same-CEL rung did **not** cascade), and **adaptive
load-balancing** (weighted targets + capacity/error-aware failover) is **Enterprise-locked** (only static routing is OSS).
VK `provider_configs` auto-fallback IS OSS + transparent but can't resolve self-hosted (vllm/ollama) keys in v1.6.7 (not re-tested on v2.2.6; routing stays in LiteLLM by decision).
So the 9 `wl-*` use-case aliases + fallback chains live in **LiteLLM** — see [runbooks/model-gateway.md](model-gateway.md)
(§ Use-case router). Bifrost keeps what it's good at OSS: the MCP agent edge, provider egress, budgets, key vault,
observability. `scripts/register_bifrost_routing.py` is **obsolete** (removed).

## Bifrost MCP library — durability + in-pod stdio runtime (B111)

The MCP clients Bifrost aggregates (`weyland_fleet` = the compositor, plus installed library servers) live in the **PVC**
(UI/API-added) — a wipe loses them. Codified for GitOps in **`scripts/register_bifrost_mcp_clients.py`** (idempotent) —
the durable source of truth. By auth type:
- **HTTP no-auth** — `weyland_fleet`, Context7, Excalidraw, Malwarebytes → reproduce fully (public URLs, no secrets).
- **HTTP OAuth** — Hugging Face, Linear, Jam → the script registers each client with its `oauth_config` (Bifrost v2
  rejects an OAuth client without one: 400 "OAuth configuration is required when auth_type is 'oauth'"; Linear and
  Hugging Face had none in git until 2026-11-11, so a restore would have failed for both). The grant is interactive:
  a create prints an `authorize:` URL — open it, approve, then POST the printed `complete-oauth` path (below). They use
  dynamic client registration, so no app to pre-create; **GitHub's** remote MCP has none and needs its OAuth app's
  client id in `GITHUB_MCP_OAUTH_CLIENT_ID` (the script refuses to create it without one). **Jam** (B192, runbook
  [jam.md](jam.md)) is requested with scope `mcp:read` only. The script exits 1 if any create fails.
- **stdio** — Perplexity (`@perplexity-ai/mcp-server`), Playwright (`@playwright/mcp`) → run **in the Bifrost pod**.

**In-pod stdio runtime:** Bifrost is a Go binary on **Alpine, non-root, read-only `/usr`** — no node/npx/chromium, and a
runtime `apk add` is impossible. The **`mcp-runtime` initContainer** (`bifrost.yaml`) apk-installs node + chromium into a
shared `emptyDir`; Bifrost spawns the stdio servers off `PATH`/`LD_LIBRARY_PATH`. Same-Alpine-version chromium is
**musl-ABI compatible**, so Playwright drives the **system** chromium (`--executable-path /runtime/bin/chromium --no-sandbox`),
not its unsupported glibc download. Mem raised 512Mi→1.5Gi for headless chromium. The initContainer is **best-effort
(always exit 0)** so a failed apk/npm can't block Bifrost from booting. Perplexity inherits `PERPLEXITY_API_KEY` from the
pod env (`bifrost-provider-keys`).

**VK -> client scoping (durable; through the API since B203, 2026-10-09):** a VK only serves the tools of the MCP clients
*granted* to it. Codified in **`scripts/register_bifrost_vk_mcp.py`** (`SCOPING`: coding-agents -> fleet / Context7 / HF /
Linear / Perplexity / Playwright / GitHub / Jam **read tools only** (`JAM_READ`, B192); operator -> Excalidraw / Malwarebytes;
chat-eval -> none; **dify** (B161) -> fleet / Context7 / GitHub **read tools** (Dify's canvas; no write, no paid tool); **agents-read** (B209) -> fleet / Context7 / Perplexity / GitHub **read tools** / Hugging Face read
(no key holds Agent_Memory since B256, 2026-11-23: memory only through `/mcp-memory`): the key for UNATTENDED agents (the Realm), with no Playwright, Linear or any write; any
other key, e.g. `realm-llm`, is never touched). The interactive harnesses keep `coding-agents`, where a person approves
each call. It uses v2's `PUT /api/governance/virtual-keys/{id}`
with `mcp_configs: [{mcp_client_name, tools_to_execute}]`: the client is resolved by NAME, the PUT carries the key's WHOLE
set (Bifrost replaces it), and the key reloads in memory, so **no restart** — proven 2026-10-09 (`/mcp` 0 → 4 → 2 tools on a
throwaway key as grants changed). Idempotent (compares first, writes only a difference, reads back); exits 1 on a missing
key, an unregistered client (it never drops a grant silently) or a read-back mismatch:
```
kubectl -n weyland exec -i deploy/weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_vk_mcp.py
```
Expect `<key>: unchanged (N client(s))` per key, or `updated → …`.

**Create a new key** (B161, 2026-12-06: until then there was no command, only the UI). Created empty (no providers, no
tools), its value written straight to `scripts/.env` and never printed; then add its row to `SCOPING` (with a test in
`scripts/tests/test_register_bifrost_vk_mcp.py`) and run the scoping command above, which grants its tools. Replace
`dify` / `DIFY_BIFROST_VK` / the description:

[rogueone]
```
V="$(kubectl -n weyland exec deploy/weyland-guard -- python -c 'import os,json,urllib.request as u; h={"X-Bifrost-Setup-Token":os.environ.get("BIFROST_SETUP_TOKEN",""),"Content-Type":"application/json"}; b={"name":"dify","description":"B161: Dify tools only (read-only MCP)","is_active":True,"allow_all_providers":False}; r=json.load(u.urlopen(u.Request("http://bifrost.weyland.svc.cluster.local:8080/api/governance/virtual-keys",data=json.dumps(b).encode(),headers=h,method="POST"))); print((r.get("virtual_key") or r)["value"])')" && [ -n "$V" ] && printf 'DIFY_BIFROST_VK=%s\n' "$V" >> /home/edwardmangini/IdeaProjects/weyland/scripts/.env; unset V
```

Keys created this way: `dify` (B161: fleet reads, Context7, GitHub reads; `DIFY_BIFROST_VK`). **History:** until B203 this was
`attach_bifrost_vk_mcp.py`, a direct `config.db` write plus a mandatory `rollout restart`, because v1.6.7's API could not
attach runtime-registered clients ("failed to get MCP client: not found"). Retired 2026-10-09.

**Restore-from-scratch (order matters):**
1. apply `bifrost.yaml` (initContainer stages the runtime)
1a. `kubectl -n weyland exec -i deploy/weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_client_config.py`  (the owned `client_config`: `/metrics` public under the setup lock, CORS origins, inference auth — § Bifrost setup token)
2. `kubectl -n weyland exec -i deploy/weyland-guard -- python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_mcp_clients.py`  (create clients)
3. `kubectl -n weyland exec -i deploy/weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_vk_mcp.py`  (scope VKs — applies live, no restart since B203)
4. (no step — the restart the old `attach_bifrost_vk_mcp.py` needed is gone)
5. authorize each OAuth client (Hugging_Face, Linear, Jam): open the `authorize:` URL step 2 printed, approve, then
   complete it (the `then POST` path step 2 printed, here `<id>`):
   `kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- python -c "import os,httpx; c=httpx.Client(base_url='http://bifrost.weyland.svc.cluster.local:8080',headers={'X-Bifrost-Setup-Token':os.environ.get('BIFROST_SETUP_TOKEN','')},timeout=60); r=c.post('/api/mcp/client/<id>/complete-oauth'); print(r.status_code, r.text[:300])"`
   Expect `200 … "MCP client connected successfully with OAuth"`. Step 1a must have run first (`mcp_external_client_url`),
   or the callback is the in-cluster address and the sign-in cannot finish.
6. `kubectl -n weyland exec -i deploy/weyland-guard -- python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/services/weyland-dagster/scripts/register_bifrost_prompts.py`  (Prompt Repository; its last line is the count — 2026-10-21: `101 prompts across 12 folders`, all unchanged)
7. `kubectl -n weyland exec -i deploy/weyland-guard -- python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/services/weyland-dagster/scripts/register_bifrost_skills.py`  (Skills Repository, lab/generic Agent Skills; 2026-11-02: `1 created, 1 updated, 24 unchanged, 0 failed. 26 skills total.` (B86.1 added `select-sdd-framework`); 2026-10-21: `0 created, 0 updated, 25 unchanged, 0 failed. 25 skills total.`)
8. ~~`python3 scripts/register_aidlc_skills.py | …`~~ — ⛔ **RETIRED (B133, 2026-08-20). Do not run.** It read the
   Method rule tree (`.methodaidlc/.method-rule-details/`), which the AIDLC-v2 migration removed, so it now exits
   without emitting a loader. Its 52 AIDLC stage/ritual/extension procedures **remain registered** in Bifrost from
   the last successful run — they are **frozen, not regenerable** from weyland. To rebuild them you would first have
   to restore the Method source (`~/methodaidlc-retired/` or `~/IdeaProjects/method-aidlc`) or re-derive the
   procedures from the v2 stage files in `.claude/aidlc-common/stages/`. See
   [aidlc-workflow.md](aidlc-workflow.md#accepted-gaps).
9. `python3 /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_aidlc_kb_skills.py | kubectl -n weyland exec -i deploy/weyland-guard -- python -`  (511 knowledge-base entries: 395 engineering-knowledge + 60 consulting-tools + 56 industry-vertical)

**Skills Repository (B111 2026-08-01):** the lab's Agent Skills (25 on 2026-10-21; Anthropic-style: frontmatter cols + `skill_md_body`) codified in
**`scripts/register_bifrost_skills.py`** (idempotent; B204: a skill whose description / body / category changed in git
gets a new version via `PUT /api/skills/{id}`, one patch above `latest_version`; an equal one is untouched) — lab-ops skills from our runbooks (deploy-via-argo, dagster-redeploy,
bifrost-restore, diagnose-pod-oom, k8s-rwo-recreate, wake-sleep-store, swap-embedding-model, run-eval-suite, use-model-gateway,
remote-training-rogueone, weyland-conventions, …) + generic dev skills. API: `POST /api/skills {name (kebab), version (semver),
description, skill_md_body, compatibility, allowed_tools, license, metadata}`. Bifrost SERVES them as a Claude Code / Codex
plugin marketplace (`/api/skills/serve/claude-code/.claude-plugin/marketplace.json`; Codex: `/api/skills/serve/codex`).
**It needs `skills_external_client_url`** (the owned `client_config`, § Bifrost setup token): from the v2 upgrade
(2026-10-09) to 2026-11-08 it was unset and every marketplace route answered
`503 skills marketplace disabled: configure skills_external_client_url` (B241 found and fixed it; on v1 the same routes
404'd until `git` was installed). Refresh the agents' copies after a skill changes:
`claude plugin marketplace update bifrost-skills && claude plugin update bifrost-weyland-conventions@bifrost-skills`
and `codex plugin marketplace upgrade bifrost-skills`. `weyland-capabilities` is published here too, but agents load
it as a user skill file instead ([weyland-capabilities.md](weyland-capabilities.md)); do not install its plugin as
well. `download.zip` works from the DB
regardless.

**Prompt Repository (B111 2026-08-01):** model-agnostic, reusable prompts (`register_bifrost_prompts.py`'s own: 101 across 12 folders on 2026-10-21; the repository's total, ~280, includes the other registrars') (system-prompts, coding,
rag-retrieval, data-analytics, eval-judge, agentic-operator, search-web, guardrails-safety, content-ops, meta-prompt-eng)
codified in **`scripts/register_bifrost_prompts.py`** (idempotent, source of truth). **Since 2026-10-10 an edit in git reaches Bifrost:** a prompt whose git messages differ from its live latest version gets a new version — but only when that latest version is the registrar's own (`commit_message` `lane: …`); a version written by anyone else (prompt federation's `reconciled-from-<source>:…` for a native Langfuse / MLflow edit, a UI edit) is reported as a CONFLICT and never overwritten. Summary line: `N created, U updated, S unchanged, C conflict, F failed`. To make git win after a native edit, apply the edit to git, or remove the native version in the UI. Suggested `wl-*` lane per prompt is
in each version's `commit_message`; provider/model left empty so any caller picks the lane. API: `POST /api/prompt-repo/
folders` + `/prompts` + `/prompts/{id}/versions` (`messages:[{role,content}]`; `{{var}}` auto-extracted — do NOT send a
`variables` field, it 400s). Distinct from the MLflow Prompt Registry, which holds the app-integrated prompts
(`rag_system`, `operator_system`, via `scripts/register_prompts.py`).

**GITHUB (parked):** remote MCP has no DCR → make a GitHub App (read-only) → paste its `client_id` + Bifrost's OAuth callback URL.

## Bifrost setup token (B202, from v2.2.6)

From **v2.2.6**, while Bifrost's dashboard auth is off (the lab's setting, `auth_config.is_enabled = false`), every
non-public `/api` call needs the **setup token**: header `X-Bifrost-Setup-Token`, or the `bifrost_setup_session` cookie
the dashboard gets from `POST /api/session/setup`. Without it, 401; with a wrong token, 403. `/health`, `/api/version`,
inference (`/v1`) and `/mcp` are not affected by the lock (they use virtual keys). **`/metrics` IS affected** (found
2026-10-09 after the upgrade: Prometheus got 401, `up{job="bifrost"}` = 0, `bifrost_cost_total` gone, so
`BifrostSpendObserved` was blind).

**The `client_config` settings the lab owns** live only in `config.db`, so `scripts/register_bifrost_client_config.py`
(idempotent) sets them and restores them after a rebuild:

| Setting | Value | Why |
|---|---|---|
| `whitelisted_routes` | includes `/metrics` | exempts the scrape from the setup lock (exact match, or a trailing `*` for a prefix) |
| `allowed_origins` | includes `https://bifrost.weyland.lab` | CORS. Empty already means localhost-only; this makes it explicit (the dashboard's "Restrict CORS origins") |
| `enforce_auth_on_inference` | `true` | every inference call needs a virtual key; dashboard credentials do not count. All callers already send one (LiteLLM `realm-llm`; Claude Code, Codex, OpenCode `x-bf-vk` on `/mcp`; the Realm), checked 2026-10-09 against 30 days of `logs.db` |
| `skills_external_client_url` | `https://bifrost.weyland.lab` | the Skills marketplace's public base URL (B241). Unset, every marketplace route answers `503 skills marketplace disabled`; Bifrost never derives it from Host headers. Unset from the v2 upgrade (2026-10-09) to 2026-11-08 |
| `mcp_external_client_url` | `https://bifrost.weyland.lab` | the base of the OAuth `redirect_uri` Bifrost registers with an MCP server (dynamic client registration; B192, 2026-11-11). Unset, Bifrost uses the request Host header, and `register_bifrost_mcp_clients.py` runs in-cluster, so Jam was first registered with a `bifrost.weyland.svc.cluster.local` callback no browser can reach. A DCR client registered under a wrong base needs `POST /api/mcp/client/{id}/reregister` (dashboard: "Reauthorize with a new client") |

It round-trips the FULL `client_config` because `PUT /api/config` resets fields a partial body leaves out, sends
`enforce_auth_on_inference` explicitly (an omitted key keeps the stored value), then reads it back:
```
kubectl -n weyland exec -i deploy/weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_client_config.py
```
Expect `updated: …` (or `unchanged: client_config already as owned` on a re-run). A changed `allowed_origins` makes
Bifrost flag "restart required" (CORS itself swaps live), so restart once after a change:
`kubectl -n weyland rollout restart deploy/bifrost`. Verify:
- `up{job="bifrost"}` = 1 in Prometheus within a scrape interval;
- inference auth: no key → `401`, the `realm-llm` key → `200` (`GET /v1/models` costs nothing; the key is read inside
  the LiteLLM pod and never printed):
```
kubectl -n weyland exec deploy/litellm -- python -c "import os,urllib.request as u,urllib.error as e
def c(h):
  try: return u.urlopen(u.Request('http://bifrost.weyland.svc.cluster.local:8080/v1/models',headers=h),timeout=15).status
  except e.HTTPError as x: return x.code
print('no key:',c({}),'| realm-llm key:',c({'x-bf-vk':os.environ['BIFROST_REALM_VK']}))"
```
**Undo** a setting: change it in the script (`LIST_FIELDS` / `FLAG_FIELDS`) and re-run; to turn inference auth off,
set the flag to `False`. **The dashboard's setup checklist** (v2.2.6): CORS and inference auth are done here; "Set up
dashboard auth" stays off by decision (the setup token, B202, 2026-10-08), so "I accept the risk - hide for everyone".

| Piece | Where |
|---|---|
| The token | `BIFROST_SETUP_TOKEN` in `scripts/.env` (64 chars, generated 2026-10-08), sealed as `weyland/bifrost-setup-token` |
| Bifrost | env `BIFROST_SETUP_TOKEN` on the `bifrost` container (`k8s/bifrost/bifrost.yaml`, with the v2.5.1 digest pin since B249, 2026-11-19) |
| Callers | env `BIFROST_SETUP_TOKEN` on `dagster-user-code` (registrations, `sync_prompts.py`), `realm-of-agents` (live role-prompt reads) and `weyland-guard` (the pod the register scripts are piped into); each sends `X-Bifrost-Setup-Token` when the variable is set |
| Guard | `scripts/tests/test_bifrost_setup_token.py` finds every Python file that calls a Bifrost `/api` path and fails if one does not send the header |

**First-time setup.** Each step runs on rogueone. **1. Create the Secret** from `scripts/.env`, without printing it:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && kubectl -n weyland create secret generic bifrost-setup-token --from-literal=BIFROST_SETUP_TOKEN="$BIFROST_SETUP_TOKEN" --dry-run=client -o yaml | kubectl -n weyland apply -f -
```

**2. Check the STORED value.** It must print `64`:
```
kubectl -n weyland get secret bifrost-setup-token -o jsonpath='{.data.BIFROST_SETUP_TOKEN}' | base64 -d | wc -c
```

**3. Seal it into the repo** ([secrets.md](secrets.md) § Rotate / re-seal):

[rogueone]
```
kubectl -n weyland annotate secret bifrost-setup-token sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n weyland get secret bifrost-setup-token -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/weyland__bifrost-setup-token.yaml
```

**The dashboard** (`bifrost.weyland.lab`) asks for the token once per browser session on v2.2.6+. Paste the
`BIFROST_SETUP_TOKEN` value from `scripts/.env`. Enabling dashboard auth instead would lift the lock, but it also turns
inference auth on for the first admin, and B202 chose the token (owner, 2026-10-08).

**Rotate:** generate a new value in `scripts/.env`, repeat steps 1-3, push, and roll `bifrost`, `dagster-user-code`,
`realm-of-agents` and `weyland-guard` (env from a Secret is read at start).

## Bifrost backup + restore — `bifrost-backup` (B202 Closing Gaps, 2026-10-08)

Until 2026-10-08 Bifrost's `config.db` had NO backup, though it holds the 22 provider keys, the 6 virtual keys and their
governance (budgets, model configs, pricing), 10 MCP clients and their OAuth configs, the Prompt Repository (~280) and
the Skills Repository (~589). The register scripts rebuild only part of that. `k8s/bifrost/bifrost-backup.yaml`
(deployed by the `bifrost` Argo app) runs a CronJob at **23:55 NY**: `scripts/sqlite_backup.py --db config.db --require
config_providers --require governance_virtual_keys --require prompts --require skills` (the script shared with
`open-webui-backup` and `woodpecker-backup`, embedded by `scripts/embed-sqlite-backup.sh`), **as uid 10001**, Bifrost's
own user. It writes a consistent snapshot plus `manifest.json` to PVC `bifrost-backup` (mother NVMe) and keeps 7. It
fails closed → `ScheduledBackupFailed` (critical); `ScheduledJobStale` after 26h. `logs.db` (request logs, ~370 MB) is
not backed up: observability history, recreated empty. **The copy holds the provider keys in the clear**, the same
boundary as the live PVC. The data PVC `bifrost-data` requests 1 GiB, but `local-path` does not enforce that: it lives on mother's disk (404 GB
free on 2026-10-09, 454 MB used).

Run one now (and **before any Bifrost upgrade**):
```
kubectl -n weyland create job --from=cronjob/bifrost-backup bifrost-backup-manual-$(date +%s)
```
Expect `sqlite-backup OK (config.db): /backup/bifrost/<ts> — counts={'config_providers': 21, 'governance_virtual_keys': 6, 'prompts': …, 'skills': …, 'config_mcp_clients': 10, 'prompt_versions': …} files=['config.db']`.

**Restore drill (non-destructive)** — opens the newest backup in a throwaway pod (copied to `/tmp`, never written back)
and prints integrity, the manifest counts and the same tables' counts read from the copy:
```
kubectl -n weyland run bifrost-restore-drill --restart=Never --image=python:3.12-alpine --overrides='{"metadata":{"labels":{"sidecar.istio.io/inject":"false"}},"spec":{"automountServiceAccountToken":false,"securityContext":{"runAsUser":10001,"runAsGroup":10001,"runAsNonRoot":true},"containers":[{"name":"drill","image":"python:3.12-alpine","command":["python3","-c","import glob,json,os,shutil,sqlite3; d=sorted(glob.glob(\"/backup/bifrost/2*\"))[-1]; m=json.load(open(d+\"/manifest.json\")); shutil.copy(d+\"/config.db\",\"/tmp/r.db\"); c=sqlite3.connect(\"/tmp/r.db\"); q=lambda s: c.execute(s).fetchone()[0]; print(\"backup\",os.path.basename(d),\"integrity\",q(\"pragma integrity_check\"),\"manifest\",m[\"counts\"]); print(\"live-shape counts:\",{t:q(\"select count(*) from \"+t) for t in [\"config_providers\",\"governance_virtual_keys\",\"config_mcp_clients\",\"prompts\",\"skills\"]})"],"volumeMounts":[{"name":"b","mountPath":"/backup","readOnly":true}]}],"volumes":[{"name":"b","persistentVolumeClaim":{"claimName":"bifrost-backup"}}]}}' >/dev/null && kubectl -n weyland wait --for=jsonpath='{.status.phase}'=Succeeded pod/bifrost-restore-drill --timeout=180s >/dev/null; kubectl -n weyland logs bifrost-restore-drill; kubectl -n weyland delete pod bifrost-restore-drill
```
Pass = `integrity ok` and the counts matching the manifest. Record the date in `docs/dr.md`. It runs detached and reads the
pod's log: `kubectl run -i --rm` lost the output of this fast-exiting pod (2026-10-08). **Latest drill 2026-10-22** on the
manual backup taken just after the `ollama` provider was retired, `20261022T201105Z`: integrity ok; providers **21**,
virtual keys 6, MCP clients 10, prompts 280, skills 589, all matching the manifest. **Drill 2026-10-21** on
the post-2.3.1 backup `20261021T035501Z`: integrity ok; providers 22, virtual keys 6, MCP clients 10, prompts 280,
skills 589, all matching the manifest. **First drill 2026-10-08** on
`20261008T200346Z`: integrity ok; providers 22, virtual keys 4, MCP clients 10, prompts 280, skills 589, all matching the
manifest.

**Pinned backups (kept outside the rotation).** `sqlite_backup.py --keep 7` prunes everything in `/backup/bifrost/`, so a
backup that must outlive a week (an upgrade's rollback point) is copied to `/backup/bifrost-pinned/<ts>` on the same PVC,
which the rotation never reads. Pinned now: `20261119T220453Z`, the Bifrost 2.3.1 state before the 2.5.1 upgrade
(B249, pinned 2026-11-19), and `20261019T190603Z`, the 2.2.6 state before the 2.3.1 upgrade (B231), which can go once
2.5.1 has run a while. Delete a pin when its upgrade is no longer a rollback candidate. To restore from a pin, use its path in the
destructive restore below.

**Pin a backup** (written 2026-11-19, B249: no command existed). Set `TS` to the backup's timestamp. A one-off pod
(uid 10001, no sidecar) copies `/backup/bifrost/$TS` to `/backup/bifrost-pinned/$TS` and fails unless the copy's
`config.db` has the same SHA-256 and passes `pragma integrity_check`:
```
TS=20261119T220453Z && kubectl -n weyland run bifrost-pin --restart=Never --image=python:3.12-alpine --overrides='{"metadata":{"labels":{"sidecar.istio.io/inject":"false"}},"spec":{"automountServiceAccountToken":false,"securityContext":{"runAsUser":10001,"runAsGroup":10001,"runAsNonRoot":true},"containers":[{"name":"pin","image":"python:3.12-alpine","command":["python3","-c","import hashlib,os,shutil,sqlite3,sys; ts=sys.argv[1]; src=\"/backup/bifrost/\"+ts; dst=\"/backup/bifrost-pinned/\"+ts; os.makedirs(\"/backup/bifrost-pinned\",exist_ok=True); shutil.copytree(src,dst,dirs_exist_ok=True); h=lambda f: hashlib.sha256(open(f,\"rb\").read()).hexdigest(); same=h(src+\"/config.db\")==h(dst+\"/config.db\"); ok=sqlite3.connect(dst+\"/config.db\").execute(\"pragma integrity_check\").fetchone()[0]; print(\"pinned\",dst,\"sha256-equal\",same,\"integrity\",ok); sys.exit(0 if same and ok==\"ok\" else 1)","'"$TS"'"],"volumeMounts":[{"name":"b","mountPath":"/backup"}]}],"volumes":[{"name":"b","persistentVolumeClaim":{"claimName":"bifrost-backup"}}]}}' >/dev/null && kubectl -n weyland wait --for=jsonpath='{.status.phase}'=Succeeded pod/bifrost-pin --timeout=180s >/dev/null; kubectl -n weyland logs bifrost-pin; kubectl -n weyland delete pod bifrost-pin
```
Pass = `pinned /backup/bifrost-pinned/<ts> sha256-equal True integrity ok`.

**Restore (destructive).** Argo selfHeal reverts a scale-down, so pause the `bifrost` app first:
`argocd app set bifrost --sync-policy none --grpc-web` → `kubectl -n weyland scale deploy/bifrost --replicas=0` → a
one-off pod (uid 10001, no sidecar) mounting `bifrost-data` (rw) + `bifrost-backup` (ro) copies the chosen `config.db`
over `/data/config.db` and DELETES `config.db-wal` / `config.db-shm` → scale back to 1 → `argocd app set bifrost
--sync-policy automated --self-heal --auto-prune --grpc-web`. Verify the Prompt and Skills counts in the UI and run one
`wl-default` call through LiteLLM.


**Application-level rehearsal (B273, first run 2026-12-12).** The drill above proves the FILE; this proves the APP runs on
it ([dr.md](../dr.md) App-level restore):

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/sqlite-restore-rehearsal.sh bifrost
```

It restores the newest `config.db` into a throwaway pod on mother and starts the live image (by digest) with all traffic
denied, so it can call no provider and reach no MCP server, then lists its providers, virtual keys and MCP clients with
the setup token (from the `bifrost-setup-token` Secret; live is read inside `weyland-guard`) and compares every name with
live. `--break` empties `config_providers` and must print `REHEARSAL FAIL facts`. An EMPTY `config.db` does not start at
all offline: Bifrost's pricing data lives in the database, so a restore must bring `config.db` back, never start fresh. Expect `REHEARSAL OK app=bifrost backup=<ts> …` and exit 0; `REHEARSAL FAIL <step>: …` is exit 1, and exit 2
means it could not run. The pod, ConfigMap and NetworkPolicy are deleted on exit.

### After a cluster rebuild: `bifrost-realm-vk`

LiteLLM's hosted lanes egress through Bifrost with the `realm-llm` virtual key, from Secret `bifrost-realm-vk`
(ns `weyland`, key `BIFROST_REALM_VK`; not in git, listed in [cluster-bootstrap.md](../cluster-bootstrap.md)). The key
itself lives in Bifrost's `config.db`, so restore that first (above), then copy it into the Secret. It is never printed
(checked 2026-12-14: the live Secret holds exactly `realm-llm`'s value):

[rogueone]
```
V="$(kubectl -n weyland exec deploy/weyland-guard -c weyland-guard -- python -c 'import os,json,urllib.request as u; h={"X-Bifrost-Setup-Token":os.environ.get("BIFROST_SETUP_TOKEN","")}; r=json.load(u.urlopen(u.Request("http://bifrost.weyland.svc.cluster.local:8080/api/governance/virtual-keys",headers=h))); print([k["value"] for k in r["virtual_keys"] if k["name"]=="realm-llm"][0], end="")')" && [ -n "$V" ] && kubectl -n weyland create secret generic bifrost-realm-vk --from-literal=BIFROST_REALM_VK="$V" --dry-run=client -o yaml | kubectl apply -f - ; unset V
```

Then `kubectl -n weyland rollout restart deploy/litellm` so LiteLLM reads it.

## MCP watchdog — `bifrost-mcp-watchdog` (B203, 2026-10-09)

A Bifrost MCP client that drops keeps its tools advertised on `/mcp`; the failure only shows when an agent calls one
(Linear sat disconnected before the B202 upgrade with nothing noticing), and Bifrost exports no client-state metric.
`k8s/bifrost/bifrost-mcp-watchdog.yaml` (deployed by the `bifrost` Argo app) runs daily at **03:50 NY**: it reads
`GET /api/mcp/clients` with the setup token and posts one **`BifrostMCPClientUnhealthy`** alert per enabled client whose
`state` is not `healthy` (v2.1's `last_failure` goes into the message) to Alertmanager → Telegram. A client disabled in
Bifrost is skipped. Exit 2 (no token, the API locked or unreachable, an empty or partial list) or exit 1 (an alert not
delivered) fails the Job → `ScheduledJobFailed`; no success in 26h → `ScheduledJobStale`. The logic is
`scripts/bifrost_mcp_health_check.py`, embedded byte-identical (`scripts/embed-bifrost-mcp-watchdog.sh`; the
`bifrost-mcp-watchdog.bats` drift test).

**Run it now** (expect `checked 10 MCP client(s): 0 alert(s) fired`):
```
kubectl -n weyland create job bifrost-mcp-watchdog-now --from=cronjob/bifrost-mcp-watchdog && kubectl -n weyland wait --for=condition=complete job/bifrost-mcp-watchdog-now --timeout=180s; kubectl -n weyland logs job/bifrost-mcp-watchdog-now; kubectl -n weyland delete job bifrost-mcp-watchdog-now
```

**Drill** — one labelled alert (`drill="true"`, summary starting `DRILL`) for a healthy client, to prove the path to
Telegram:
```
kubectl -n weyland create job bifrost-mcp-watchdog-drill --from=cronjob/bifrost-mcp-watchdog --dry-run=client -o json | python3 -c "import json,sys;j=json.load(sys.stdin);c=j['spec']['template']['spec']['containers'][0];c['env']+=[{'name':'DRILL_CLIENT','value':'Context7'}];print(json.dumps(j))" | kubectl create -f - && kubectl -n weyland wait --for=condition=complete job/bifrost-mcp-watchdog-drill --timeout=180s; kubectl -n weyland logs job/bifrost-mcp-watchdog-drill; kubectl -n weyland delete job bifrost-mcp-watchdog-drill
```

**When it fires:** open the client in `https://bifrost.weyland.lab` (MCP catalog). An OAuth client (`Hugging_Face`,
`Linear`) usually needs re-authorizing there; a backing server that crashed and recovered is only re-discovered after
`kubectl -n weyland rollout restart deploy/bifrost` (§ Fleet server reliability, rule 3). The alert repeats each morning
while the client stays unhealthy.

## Anthropic workload identity — no stored Anthropic key (B217, 2026-12-29)

Bifrost reaches Anthropic with short-lived tokens instead of a stored API key. Its Anthropic key `anthropic-wif` carries
`anthropic_key_config.workload_identity`: Bifrost exchanges a Keycloak JWT at `https://api.anthropic.com/v1/oauth/token`
for an `sk-ant-oat01` token (at most 600 s), caches it, and re-exchanges 120 s before it expires, sending it as
`Authorization: Bearer` (Anthropic refuses these tokens as `x-api-key`, measured: 401). The pieces:

| Piece | Where | What |
|---|---|---|
| Keycloak client `bifrost-anthropic` | `tofu/keycloak/anthropic-wif.tf` | client_credentials, audience `https://api.anthropic.com` |
| Console issuer `weyland-keycloak` | Claude Console → Workload identity | issuer `https://keycloak.weyland.lab/realms/weyland`, the realm's RS256 key pasted **inline** (Keycloak is LAN-only) |
| Console rule `bifrost-anthropic` + service account `bifrost` | same | `workspace:inference`, 600 s, sub = the client's service-account user, `claims.azp == 'bifrost-anthropic'` |
| Token writer sidecar `anthropic-wif-token` | `k8s/bifrost/bifrost.yaml` + `anthropic-wif-writer.yaml` (= `scripts/anthropic_wif_token_writer.py`) | writes a fresh JWT to `/var/run/secrets/anthropic-wif/token` (memory volume) every 60 s |
| Secret `bifrost-anthropic-wif` | `seal_bifrost_anthropic_wif.sh` | the client secret and the four Anthropic IDs (`ANTHROPIC_WIF_*`, read by Bifrost as `env.` references) |
| Bifrost key `anthropic-wif` | `register_bifrost_anthropic_wif.py` | the key's definition (it lives only in `config.db`) |
| Alert `AnthropicWIFTokenStale` | `k8s/bifrost/prometheusrule.yaml` | the writer's metrics (`:9464`) show a stale, unwritten, misconfigured or missing token for 5 min |

**Why a fresh JWT every minute:** Anthropic refuses a JWT whose `jti` it has already exchanged, and Bifrost re-reads
the file before each exchange, waiting for it to change. **Why the sidecar has no probes:** a sidecar that crash-loops
or fails a probe marks the whole pod not ready and takes Bifrost out of its Service; it keeps running even when
misconfigured and reports through its metrics instead.

**Check** (expect `OK: anthropic-wif as owned, ...; consumer keys mlflow-gateway, anthropic-model-watch scoped to
Anthropic only`):

[rogueone]
```
kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - check < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_anthropic_wif.py
```

Writer state (expect a line `wrote token, expires in 2xx s` within the last minute):
```
kubectl -n weyland logs deploy/bifrost -c anthropic-wif-token --tail=5
```

Other modes, same command with the mode swapped: `add` (create or repair the key; after a rebuild), `purge-static`
(delete the static `anthropic-env` key; refuses unless `check` passes), `remove` (rollback before the purge: delete
`anthropic-wif`, refusing if it is the only Anthropic key).

**Seal the Secret** after changing a value in `scripts/.env` (`BIFROST_ANTHROPIC_KC_CLIENT_SECRET` from
`tofu output -raw bifrost_anthropic_client_secret`, and `ANTHROPIC_WIF_RULE_ID`, `_ORG_ID`, `_SERVICE_ACCOUNT_ID`,
`_WORKSPACE_ID` from the Console), then push the file it writes and restart Bifrost:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/seal_bifrost_anthropic_wif.sh
```

**When `AnthropicWIFTokenStale` fires**, read the writer's last lines (above):
- `FAIL fetch: keycloak answered HTTP 401`: the client secret changed; re-seal it.
- `FAIL token refused ... kid '...' is not registered with Anthropic`: Keycloak rotated its signing key. Paste the
  realm's new signing key into the Console issuer `weyland-keycloak` (inline JWKS, `use: sig` keys only, from
  `https://keycloak.weyland.lab/realms/weyland/protocol/openid-connect/certs`), then add its `kid` to `EXPECTED_KIDS` in
  `bifrost.yaml` (comma list while both keys are live) and push.
- `FAIL bad configuration`: the Secret is missing a key; re-seal it.
- No metrics at all: the sidecar is gone; check the pod spec synced.

A failed exchange at Anthropic answers only "Authentication failed"; the reason is in the Console under
`https://platform.claude.com/keys/workload-identity?tab=history`.

### Every Anthropic caller goes through Bifrost (phase 2, 2026-12-30)

Bifrost is the lab's only Anthropic egress. The static `anthropic-env` key was deleted (`purge-static`, after a 4-round
refresh soak: 36/36 calls, every round a fresh exchange), and the other callers reach Anthropic through Bifrost's native
`/anthropic` route with their own Bifrost virtual key, sent as `x-api-key`. The three static Anthropic keys were
disabled in the Console on 2026-12-30, archived on 2026-12-31, and removed from `.env` and both Secrets on 2027-01-01
(secrets-map.md), so no stored Anthropic key is left to fall back on:

| Caller | Route | Virtual key | Guard |
|---|---|---|---|
| LiteLLM `anthropic/*`, `claude-haiku` | `api_base: http://bifrost.weyland.svc.cluster.local:8080/anthropic` (LiteLLM appends `/v1/messages`) | `realm-llm` (`BIFROST_REALM_VK`; its Anthropic budget, $5/day, now covers this lane too — 0 LiteLLM Anthropic requests in the 30 days before) | `scripts/tests/litellm-routes.bats` |
| MLflow gateway secret `anthropic` | `auth_config.api_base: .../anthropic/v1` (MLflow appends `/messages`) | `mlflow-gateway` (`BIFROST_MLFLOW_VK`) | `test_register_gateway_endpoints.py` |
| `anthropic-model-watch` CronJob | `GET /v1/models?provider=anthropic` (fails closed unless every key in `key_statuses` succeeded) | `anthropic-model-watch` (`BIFROST_MODEL_WATCH_VK`, Secret `bifrost-anthropic-wif`) | `test_model_lifecycle.py` |

The two consumer keys are scoped to Anthropic only and open to every Anthropic key (a POST stores `allow_all_keys`
false; `ensure-vk` then PUTs the config with `key_ids: ["*"]`). Measured on both: Anthropic 200, OpenAI 403. `check`
reports either key missing or scoped wrongly. Create or recover one — the value goes straight into `.env`, never shown:

[rogueone]
```
kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - ensure-vk mlflow-gateway < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_anthropic_wif.py >> /home/edwardmangini/IdeaProjects/weyland/scripts/.env
```

(`ensure-vk anthropic-model-watch` the same way, then re-seal with the command above. Delete a stale line from `.env`
first: the command appends.) Then for MLflow, `register_gateway_endpoints.py` repoints the `anthropic` secret in place.

**Never re-add Anthropic to `register_bifrost_providers.py`.** It would re-create the static key, and its `--purge`
deletes every `plain_text` key — which includes `anthropic-wif` (an empty value is stored as `plain_text`).
`scripts/tests/test_register_bifrost_providers.py` guards it.

## Ship transaction key (`ship-txn`, 2026-10-16)

The ship's compositor transaction (`scripts/bifrost-fleet-txn.py`, called by `ship-images.sh`) makes one real fleet call
through Bifrost from rogueone. It authenticates with its own virtual key, **`ship-txn`**, scoped in
`register_bifrost_vk_mcp.py` `SCOPING` to exactly `weyland_fleet` → `k8s_namespaces_list` and no providers, so the copy
in rogueone's `scripts/.env` (`BIFROST_SHIP_TXN_VK`) can list namespaces and nothing else. The transaction fails if the
key ever sees more than that one tool.

**Run it by hand** (expect `TXN_OK`):
```
python3 /home/edwardmangini/IdeaProjects/weyland/scripts/bifrost-fleet-txn.py --env-file /home/edwardmangini/IdeaProjects/weyland/scripts/.env
```
**When it fails after a compositor ship** with `session terminated (404)` or `Missing session ID`: Bifrost still holds
the old pod's MCP session and does not re-initialize by itself (rule 3 below). Restart Bifrost, then re-run the line
above and the watchdog (§ MCP watchdog):
```
kubectl -n weyland rollout restart deploy/bifrost && kubectl -n weyland rollout status deploy/bifrost --timeout=180s
```
**Recreate the key** (after a Bifrost rebuild): create it through the API with the setup token, writing its value into
`scripts/.env` without printing it, then scope it:
```
kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- python -c "import os,json,httpx; c=httpx.Client(base_url='http://bifrost.weyland.svc.cluster.local:8080',headers={'X-Bifrost-Setup-Token':os.environ['BIFROST_SETUP_TOKEN']},timeout=30); r=c.post('/api/governance/virtual-keys',json={'name':'ship-txn','description':'ship-images.sh MCP transaction','is_active':True,'allow_all_providers':False}); r.raise_for_status(); print(next(v['value'] for v in c.get('/api/governance/virtual-keys',params={'limit':1000}).json()['virtual_keys'] if v['name']=='ship-txn'))" | python3 -c "import sys; v=sys.stdin.read().strip(); open('/home/edwardmangini/IdeaProjects/weyland/scripts/.env','a').write('\nBIFROST_SHIP_TXN_VK='+v+'\n'); print('written, length', len(v))"
kubectl -n weyland exec -i deploy/weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/register_bifrost_vk_mcp.py
```
Delete any stale `BIFROST_SHIP_TXN_VK` line from `scripts/.env` first, so only the new value remains.

## Fleet server reliability — pin images, verify the RUNTIME (2026-09-22)

Two fleet servers were crashlooping for weeks/months, both the same class — an **unpinned image that drifted into
a changed CLI/config**, invisible because the pod stayed in the aggregate while its backing server was dead:

- **`k8s-mcp`** (`kubernetes-mcp-server`, backs `weyland_fleet-k8s_*`) — `image: …:latest` drifted onto a build that
  **dropped `--read-only`/`--port` for a TOML config**; the binary rejected the old flags → usage + exit 1, 270
  restarts. Fix: a `k8s-mcp-config` ConfigMap (`port`/`bind_address`/`read_only`) + `args: ["--config", …]`, image
  **pinned by digest**.
- **`datahub-mcp`** (`mcp-server-datahub`) — `:0.1` froze `mcp 1.29.0`, whose streamable-http server let a
  client-disconnect `ClosedResourceError` crash the whole serving TaskGroup → 946 restarts (amplified by the
  compositor's reconnect storm — one bug, two symptoms). Fix: pin `mcp-server-datahub==0.6.0` + `mcp==1.30.0`
  (1.30 isolates session crashes; 0.6.0 keeps `--transport http`, which 0.7.x dropped), rebuilt `:0.3`.

**Transferable rules (grafana/trino/neo4j/postgres-mcp can drift the same way):**
1. **Pin MCP-server images by digest or a fixed version, never `:latest`** — `:latest` silently pulls a binary
   whose CLI/config changed.
2. **Verify the RUNTIME after any bump** — run the container's real entrypoint, confirm it starts/serves; a version
   check + `kubectl --dry-run` are NOT enough (both bugs passed those and failed at startup). See memory
   `feedback-verify-runtime-not-version`.
3. A crashlooping backing server does NOT remove its tools from `weyland_fleet` — bifrost still advertises them, so
   they fail at *execution* ("not available or not permitted"), and bifrost only re-discovers a recovered server on
   a **rollout restart**.

## Current state + loose ends
- Phase 1 (gateway + auth + actor) ✅ and Phase 2 (enforcing act gate) ✅ — both **proven + LIVE**; `policy.gate` is
  **enforcing (`block`)** as of 2026-07-29 (no-actor / unknown-actor / direct acts denied; `weyland-operator` via the gateway passes).
- ✅ **Operator wired** (2026-07-29) — `weyland-operator` mints a Keycloak `client_credentials` token and routes acts
  through the gateway (`act.py`; `OPERATOR_CLIENT_SECRET`), falling back to the direct path only if no secret is wired.
- ✅ **Anti-spoof** (2026-07-29) — tool-server act endpoints locked to the gateway SA via an Istio `AuthorizationPolicy`;
  a forged direct act → `403 RBAC`. Gateway is now meshed with its own SA (see above).
- ✅ **DNS:** `mcp.weyland.lab` resolves via the LAN DNS **wildcard** (`weyland.lab → 192.168.1.243`, `k8s/coredns-lan.yaml`)
  — proven `dig +short mcp.weyland.lab @192.168.1.243 → 192.168.1.243`, identical to every Traefik-fronted subdomain
  (grafana/mlflow/…). No mcp-specific record is needed (it's on mother/Traefik, not a distinct IP like ollama/whisper).
  The `/etc/hosts` line on rogueone is that workstation's mechanism for **all** `*.weyland.lab` (its resolver is the FiOS
  router, not the LAN DNS) — not an mcp-specific stopgap ([[coredns-cluster-lan-resolution]]).
- ✅ **Bifrost agent edge** (Phase 3b, 2026-07-30) — `bifrost.weyland.lab` re-exposes all **95/95** fleet tools through
  one `/mcp`; external path verified `200`. Coding agents (Cline/Cursor/Claude Code) point one URL at the whole read-only
  lab. Image pinned to the multi-arch index digest (2026-07-30). Loose end: codify the MCP-upstream config as GitOps (`TODO(B111)`).

Related: [runbooks/guardrails.md](guardrails.md) (the guard service + act gate), [runbooks/keycloak.md](keycloak.md),
[[keycloak-sso-b1.1]]. Design: `../design/mcp-gateway-design.md`.
