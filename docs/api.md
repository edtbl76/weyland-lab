# Weyland — API & Endpoint Inventory

Live **human-readable** inventory of every API/endpoint in the lab. Keep this updated as endpoints are
added/changed (see [[feedback-keep-api-hosts-updated]]).

> **Governance lives in the machine-readable catalog** (B155, supersedes the cancelled B12): the API
> lifecycle — owner · version · status (design→published→deprecated→retired) · consumers · captured
> contract snapshots · breaking-change detection — is governed in
> [`apis.yaml`](../nodes/mother/lab/weyland-platform/services/weyland-dagster/weyland_pipeline/apis.yaml)
> by `check-api-lifecycle.sh` (PR-time) + the `api-drift` CronJob (nightly, live). Concept +
> conventions: [concepts/api-lifecycle.md](concepts/api-lifecycle.md). This page is the endpoint
> reference; that catalog is the source of truth for governance.

Hosts & access users: [hosts.md](hosts.md). `mother` = 192.168.1.243, CTs by IP (or the new
`*.weyland.lab` names once CoreDNS picks them up).

`✅ OpenAI /v1` = speaks the OpenAI API shape (the endpoints a future portal/agent can drop into).

## Model serving (inference / STT)

| Service | Host | Endpoint | OpenAI? | Notes |
|---|---|---|---|---|
| **Ollama** (LLM, **B79 → rogueone**) | rogueone (GPU) | `http://ollama.weyland.lab:11434/v1` (`192.168.1.230`) | ✅ | **Moved off CT-102 2026-07-12** (freed 32 GB → mother 50→64 GB); 6 models on the RTX 5000 Ada; Ollama binds `127.0.0.1`; `ollama-proxy.service` serves `:11434` and wants `Authorization: Bearer <ollama-proxy-token>` from every remote caller, refusing remote model management (B211, 2026-10-22). See [runbooks/model-serving-ollama.md](runbooks/model-serving-ollama.md). |
| **whisper shim** (STT) | k8s app `whisper` on timberback (GPU) | in-cluster `http://whisper.weyland.svc.cluster.local:9000/v1/audio/transcriptions`; rogueone `http://192.168.1.233:30901/v1/...` (NodePort `whisper-lan`) | ✅ | OpenAI-compatible adapter → whisper.cpp (CUDA, moved from CT 103 2026-11-14, B134). No auth: NetworkPolicy admits Open WebUI, Kuma, rogueone. See [runbooks/transcription-whisper.md](runbooks/transcription-whisper.md). |
| **whisper-server** (STT, native) | k8s app `whisper` on timberback (GPU) | in-cluster `http://whisper.weyland.svc.cluster.local:8080/inference`; rogueone `http://192.168.1.233:30881/inference` | ✗ | Raw whisper.cpp multipart endpoint. |
| **vLLM** (LLM, GPU — **B111 bench**) | rogueone | `http://192.168.1.230:8001/v1` (Bifrost `vllm`) | ✅ (on-demand) | On-demand throughput/continuous-batching bench — `Qwen2.5-7B-Instruct-AWQ`; **native Docker engine only** (`DOCKER_HOST=…docker.sock`) + VRAM-capped. `scripts/vllm-bench.sh`. See [runbooks/gpu-inference.md](runbooks/gpu-inference.md) + [demos/gpu-inference.md](demos/gpu-inference.md). |
| **SGLang** (LLM, GPU — **B111 bench**) | rogueone | `http://192.168.1.230:8002/v1` (Bifrost `sgl`) | ✅ (on-demand) | On-demand **prefix-caching** bench — `Llama-3.2-1B`, **RadixAttention** (~6.2× faster TTFT on cache hits) for agent/RAG. Native Docker engine only; `--mem-fraction-static` goes HIGHER not lower. `scripts/sglang-bench.sh`. See [runbooks/gpu-inference.md](runbooks/gpu-inference.md). |
| **Clef-flash** (decision model, GPU, **B174**) | rogueone | `http://192.168.1.230:8004/v1/systemone` · `GET /health` | ✅ (on-demand) | Cloudflare's Apache-2.0 decision model behind the **Jev / SystemOne API**: `POST {"model","state","questions"}` returns `{"answers","usage"}`, one probability per allowed option. No auth (LAN, like :8001-8003). It holds about 8.5 GB of the card, so it is never left running beside the operator's qwen. `scripts/clef-flash.sh`. Used by the operator's decision-model shadow; the default backend is TypeSafe's hosted Jev (`https://api.typesafe.ai/v1/systemone`, key `weyland/typesafe-api`). See [runbooks/decision-models.md](runbooks/decision-models.md). |
| **rag-embed** (embeddings, CPU) | rogueone (CPU) | `http://192.168.1.230:8900` | ✗ | **B-RAG-STREAM** warm embedding service - native systemd unit `rag-embed.service` holding `bge-base-en-v1.5` (768-dim, B74) resident in RAM on rogueone's CPU (moved off the GPU 2026-09-27 — its ~3 GB of VRAM was pushing Ollama's eval models onto CPU; the GPU was never a requirement). `GET /health` → `{status,model,dim,device}`; `POST /embed {"texts":[str,...]}` → `{"vectors":[[float,...],...],"dim":768,"model":"BAAI/bge-base-en-v1.5"}` (L2-normalized, cosine-ready). Sole client = the Dagster `rag_stream_produce` producer. LAN-only. See [diagrams/flow-rag-stream.md](diagrams/flow-rag-stream.md), [demos/rag-stream.md](demos/rag-stream.md). |
| **Shared agent memory** (Basic Memory MCP, **B182**) | rogueone (user unit `basic-memory.service`) | `http://192.168.1.230:8765/mcp` (streamable HTTP) | ✗ (LAN) | The store every coding agent shares: Basic Memory 0.23.2 over the notes in `~/agent-memory/weyland`. **No auth on the server — rogueone ufw admits only mother (Bifrost) to :8765**; agents use it as `Agent_Memory-*` via Bifrost `/mcp`, or `127.0.0.1:8765` on rogueone. Runbook: [runbooks/shared-agent-memory.md](runbooks/shared-agent-memory.md). |
| **ActivityWatch** (owner time, **B185 lane 2**) — **RETIRED 2026-10-23** (failed its memory trial; the endpoint no longer exists) | rogueone (was user unit `aw-server.service`) | was `http://127.0.0.1:5600/api/0/` — **localhost only** | ✗ | aw-server-rust 0.14.1: the window, AFK and Chrome-tab watchers write here; `owner_time.py` reads it through `POST /api/0/query/` (AW's query language). No auth, so it binds 127.0.0.1. Runbook [issue-time.md](runbooks/issue-time.md) § Owner time. |
| **Clockify API** (SaaS, **B185 lane 2**) | clockify.me | `https://api.clockify.me/api/v1/` (`X-Api-Key`) | ✗ | Free plan, 30 requests/hour: `owner_time.py` reads `/user` and the user's time entries (~2 requests a run). Key `CLOCKIFY_API_KEY` in `scripts/.env`. |
| **LiteLLM gateway** (hosted models) | mother (NodePort 30400) | `http://mother:30400/v1` (`192.168.1.243`) | ✅ | Fronts the hosted-model fleet **and is the use-case ROUTER (B111)**: 14 `wl-*` aliases (`wl-agentic`/`coding`/`rag`/`reason`/`judge`/`judge-oss`/`local`/`default`/`speed`/`search`/`big-oss`/`tts`/`private-rag`/`private-reason`), each a primary + server-side **fallback chain** (network/5xx/429/timeout). **Private lanes (B234, 2026-10-29):** `wl-private-rag`/`wl-private-reason` reach only self-hosted Ollama on an allowlisted LAN host with NO fallback (fail closed; CI guard `scripts/check-private-lanes.py`); `wl-rag` is local-first and NOT private. Providers via `envFrom bifrost-provider-keys` (no Anthropic key since B217, 2027-01-01: `anthropic/*` and `claude-haiku` call Bifrost's `/anthropic` route with the `realm-llm` VK; groq/gemini/openrouter/perplexity/opencode-zen/deepseek/cerebras/openai/xai + ollama-local). Wildcards `gemini/*`·`openrouter/*`·`anthropic/*` + aliases `gemini-flash`/`gemini-pro`/`claude-haiku`. Bearer = `LITELLM_MASTER_KEY`. Egress valve + spend alerts. **B17 (2026-08-01): the hosted lanes now egress THROUGH Bifrost** (LiteLLM→Bifrost→provider — `api_base` at the in-cluster Bifrost `/v1` + the `realm-llm` VK, model ids are Bifrost's e.g. `anthropic/claude-haiku-4-5`) so provider cost/tokens/latency + per-VK attribution land in Bifrost's Observability. **Per-app keys (B234, 2026-10-30):** LiteLLM now has a database (`litellm` on core Postgres, SealedSecret `litellm-db`; meshed for STRICT mTLS) and issues **virtual keys** — each scoped to its aliases, with its own usage log and revocation (`/key/generate` · `/key/info` · `/key/block` · `/key/unblock`, master key only; a key reads its own `/key/info`). First: `ojay-floyd`, private lanes only. A DB outage keeps the gateway Ready (readinessProbe `/health/liveliness`) and alerts `LiteLLMDatabaseDisconnected`. Runbook § 1d. Local ollama lanes (`wl-rag`/`wl-reason`/`wl-judge`) stay direct. Map [llm-routing-map.html](llm-routing-map.html); runbook [model-gateway.md](runbooks/model-gateway.md). |

> **B-RAG-STREAM has no other HTTP surface.** `rag-embed` (above) is the only served API. The **producer** is a
> Dagster op/asset (`rag_stream_produce`) triggered via Dagster, not an HTTP endpoint; the **five consumers**
> (`rag-index-{qdrant,weaviate,opensearch}` in ns `data-mesh`, `rag-index-{pgvector,neo4j}` in ns `weyland`) are
> headless Kafka consumers of the Redpanda topic `rag.chunks` (no listening port). See [arch.md §7e](arch.md) +
> [demos/rag-stream.md](demos/rag-stream.md).

## Tool server (platform service boundary)

`mother`, NodePort **30080** → `http://mother:30080` (FastAPI: `/docs`, `/openapi.json`).

**Encoded path separators are refused** (B207, 2026-10-14): a path carrying `%2F` or `%5C` gets `400 encoded path
separators are not accepted` before routing. Istio matches the raw path while uvicorn decodes it, so `/pipeline%2Ftrigger`
slipped past the exact-path act DENY rule. weyland-guard refuses them the same way.

| Route | Method | Purpose |
|---|---|---|
| `/health` `/ready` `/status` | GET | liveness / readiness / consolidated status (incl. `llm`) |
| `/metrics` | GET | Prometheus exposition (default process/GC collectors; **B70 Part 2** — guardrail verdicts moved to `weyland-guard`). **B207:** `tool_server_guard_failures_total{hook,cause}`, guard calls that got no usable answer (scraped again; alert `GuardCallsFailing`) |
| `/context/search?backend=<pgvector\|qdrant\|weaviate\|neo4j>` | POST | vector retrieval (B14 `input` hook → `weyland-guard`, fail-open). **Adaptive depth (B247):** a comparison question ("difference between X and Y", "X versus Y", "how do X and Y differ") is searched at 2 x `limit`, so it can return up to twice the requested results; `/context/ask` retrieves the same way. The B38/B247 experimental modes are retired (`docs/concepts/graph-aware-retrieval.md`) |
| `/context/ask` | POST | **RAG** — retrieve → local LLM answer (per-request `model`); B14 `input` + `output` hooks → `weyland-guard` (fail-open). **B100:** emits MLflow Traces (`tool-server-rag`) + the system prompt is fetched live from the MLflow Prompt Registry (`rag_system`, fail-safe) |
| `/models` | GET | list selectable Ollama models |
| `/pgvector/health` `/qdrant/health` `/weaviate/health` `/neo4j/health` `/ollama/health` | GET | per-backend health |
| `/pipeline/trigger` | POST | fire Dagster `launchRun` (B14 `act` hook: **enforced** — 403 if `policy.gate` refuses or the guard is unreachable, B207; exposed via `/mcp-act`) |
| `/evals/run` · `/evals/score` | POST | B4: trigger eval matrix / judge-panel scoring (`act` hook **enforced**, as above; exposed via `/mcp-act`) |
| `/evals/runs` · `/evals/leaderboard` | GET | B4: list eval runs / panel-averaged leaderboard (`?run_id=`) |
| `/mcp` | MCP | **B2 system-view MCP server** (Streamable HTTP via **FastMCP** — migrated off `fastapi-mcp` 2026-08-01 / image **v14** [B111 "Option C"]; fastapi-mcp 0.4.0 hung under starlette 1.x, `await request.body()` → ClientDisconnect) — read-only tools: `status`, `context_search`, `context_ask`, `list_models`. Consumers: the **weyland-mcp-compositor** `context` upstream (→ Bifrost fleet, 95 tools) + **Claude Code** (`http://192.168.1.243:30080/mcp`) + the **B66 operator**. (Hermes retired 2026-07-23.) |
| `/mcp-act` | MCP | **B14 read+act** act-tool surface (separate mount): `pipeline/trigger`, `evals/run`, `evals/score` — **403** when the act guard refuses or is unreachable (B207, 2026-10-13; before that the verdict was ignored). Every call audited by the `act` hook → `weyland-guard` (`policy.audit`, shadow) → `guardrail_verdicts`. **Consumer: the B66 operator agent** (`weyland-operator`, live 2026-07-24 — posts here on confirmed acts; since 2026-07-29 it routes through the MCP gateway with a Keycloak token → verified `actor=weyland-operator`, self-set `operator:telegram:<chat_id>` only on the no-secret fallback; Hermes retired 2026-07-23); **Claude Code stays read-only on `/mcp`** (builder lane). Gateway (B17+B19) fronts it with auth (`X-Forwarded-Consumer` → `actor`), and the enforcing `policy.gate` now **denies** any act that doesn't arrive with a verified actor. |

## MCP gateway (`weyland-mcp-gateway` — B17+B19)
`https://mcp.weyland.lab` — the Keycloak-authed front door for the tool-server's MCP mounts. Validates a Keycloak Bearer
JWT (realm `weyland`, JWKS), injects `X-Forwarded-Consumer` = the token `azp` (the agent's `client_id` = the **actor**),
and stream-proxies to the tool-server or a compositor. For a person's token it also sets `X-Forwarded-User` (the
`preferred_username`). Every request leaves one `mcp-gateway-audit` logfmt line in Loki (actor, user, path, status).
Un-authed → **401**. Runbook: [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md).

| Route | Method | Purpose |
|---|---|---|
| `/health` | GET | liveness (no auth) |
| `/mcp-fleet` | MCP | the read-only fleet compositor (102 tools, incl. 7 read-only `memory_*`) — the B66 operator's tools; since B116 (2026-11-12) also Open WebUI's `lab-fleet` tool server (`system_oauth`, a 13-tool allowlist), audited as the signed-in person |
| `/mcp-memory` | MCP | **B182 (2026-10-04):** the memory-ONLY compositor (7 read tools, unprefixed) — Open WebUI's per-user recall (`system_oauth` = each person's Keycloak token); unconfigured → 404. Both compositors admit only this gateway (+ Bifrost for the fleet) — NetworkPolicy **B256 (2026-11-23):** plus `governed_write_note` (create / append / replace with the SHA-256 read; layers project root, `task/<item>`, `person/<name>`; rights from the validated identity; provenance stamped; refusals name the rule) and `governed_read_note` (raw text + SHA-256; the person layer only for its person and their agents). One `mcp-memory-write` log line per attempt ([design/shared-context-design.md](design/shared-context-design.md)) |
| `/mcp` · `/mcp-act` | MCP | authed proxy of the tool-server's read / act MCP mounts; forwards the verified actor → `guardrail_verdicts.actor`, which the enforcing `policy.gate` (weyland-guard ACT hook) keys on. The tool-server **act** endpoints (`/mcp-act`, `/pipeline/trigger`, `/evals/*`) are locked to this gateway's SPIFFE identity by an Istio `AuthorizationPolicy` — a direct/forged act → `403 RBAC` |

Agents authenticate via Keycloak `client_credentials` (per-agent clients, `tofu/keycloak/mcp-agents.tf`); `client_id` = the actor.

## MCP server fleet (B17+B19 Phase 3)

Internal only (ClusterIP, no ingress) — 6 **read-only** MCP servers, one per lab subsystem. To be composed behind the
gateway (FastMCP). All speak MCP streamable-http on the path shown (postgres = SSE). Runbook: [runbooks/mcp-fleet.md](runbooks/mcp-fleet.md).

| Server | In-cluster endpoint | Surface |
|---|---|---|
| grafana-mcp | `http://grafana-mcp.weyland.svc:8000/mcp` | dashboards / Prometheus / alerts |
| trino-mcp | `http://trino-mcp.weyland.svc:8080/mcp` | lakehouse SQL (`iceberg.*`, dbt marts) |
| k8s-mcp | `http://k8s-mcp.weyland.svc:8080/mcp` | cluster read (pods/events/nodes) |
| postgres-mcp | `http://postgres-mcp.weyland.svc:8000/sse` (SSE) | Postgres (operational + app cells) |
| neo4j-mcp | `http://neo4j-mcp.weyland.svc:8000/mcp/` | graph / Cypher |
| datahub-mcp | `http://datahub-mcp.weyland.svc:8000/mcp` | catalog search + lineage |

All read-only (enforced per-server: flag / RBAC / Ranger / Postgres READ-ONLY txn); the tool-server stays the only actor.

**Composed** by `weyland-mcp-compositor` (`http://weyland-mcp-compositor.weyland.svc:8000/mcp`, FastMCP) into one endpoint
with per-server tool prefixes; reached through the **gateway at `mcp.weyland.lab/mcp-fleet`** (Keycloak-authed). The B66
operator consumes `/mcp-fleet` with Haiku via **LiteLLM** (agentic lane — NOT the MLflow Gateway, which mangles MCP tool
schemas). List them live: `kubectl -n weyland exec -i deploy/weyland-mcp-gateway -c weyland-mcp-gateway -- python - < /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/scripts/list_mcp_fleet.py`.
Demo: [demos/mcp-fleet.md](demos/mcp-fleet.md).

## Bifrost — agent-edge MCP front door (B17+B19 Phase 3b)

`https://bifrost.weyland.lab` — the **coding-agent** front door (self-hosted `maximhq/bifrost`). Aggregates the compositor
(the 95 fleet tools) and re-exposes them through **one `/mcp` endpoint**, so a coding agent (Cline / Cursor / Claude Code)
points a single URL at the whole read-only lab. Verified 2026-07-30: Bifrost `/mcp` returns all **95/95** tools end-to-end.

Two Traefik routers on the one host (MCP clients can't browser-SSO, so the paths are split):

| Path | Auth | Purpose |
|---|---|---|
| `/` (UI) | **Keycloak** forward-auth, then the **setup token** once per browser session (v2.2.6+) | Bifrost admin — MCP catalog, virtual keys, observability |
| `/mcp` | Bifrost virtual key (`x-bf-vk`) | aggregated MCP endpoint the coding agents point at |

In-cluster (`bifrost.weyland.svc.cluster.local:8080`, Bifrost **v2.5.1** since 2026-11-19, B249 — v2.3.1 from 2026-10-19, B231; v2.2.6 from 2026-10-09, B202):

| Path | Auth | Callers |
|---|---|---|
| `/v1/*` (inference) | **virtual key required** (`enforce_auth_on_inference`, 2026-10-09); none → 401 | LiteLLM's hosted lanes (`realm-llm`); `anthropic-model-watch` (`GET /v1/models?provider=anthropic`, VK `anthropic-model-watch`, B217) |
| `/anthropic/*` (native Anthropic API) | virtual key as `x-api-key` (B217, 2026-12-30) | LiteLLM `anthropic/*` + `claude-haiku` (VK `realm-llm`), the MLflow gateway's `anthropic` secret (VK `mlflow-gateway`, Anthropic only). **Bifrost is the lab's only Anthropic egress:** its key `anthropic-wif` exchanges a Keycloak JWT (client `bifrost-anthropic`) at `https://api.anthropic.com/v1/oauth/token` for a token of at most 600 s; no stored Anthropic key exists ([ADR-0024](adr/0024-bifrost-is-the-only-anthropic-egress-on-workload-identity.md), [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md) § Anthropic workload identity) |
| `/api/*` (management) | `X-Bifrost-Setup-Token` (dashboard auth off); none → 401, wrong → 403 | the register scripts (incl. `register_bifrost_vk_mcp.py` — VK→MCP scoping via `PUT /api/governance/virtual-keys/{id}`, B203), Dagster `registrations`, the Realm's role-prompt reads, the daily `bifrost-mcp-watchdog` (`GET /api/mcp/clients`), the daily `anthropic-model-watch` (B223: `GET /api/providers/anthropic/keys` + `/api/governance/virtual-keys`, model lists only) |
| `/metrics` | public (`client_config.whitelisted_routes`) | Prometheus |
| `/health`, `/api/version` | public | probes |

The owned settings and the token: [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md) § Bifrost setup token.

Reads only — the compositor fleet is read-only, and **acts still go gateway → tool-server `/mcp-act`** (Bifrost never
touches the act lane). The longer `/mcp` path outranks the forward-auth'd `/` router in Traefik, so agent requests skip
the browser SSO. Runbook: [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md). (B111 = adopt Bifrost's full agentic-gateway
feature set — bake-off vs LiteLLM.)

## Media lane (Bifrost — B111)

`https://bifrost.weyland.lab` — the non-chat generation lane (image / tts / video), OpenAI-style shapes through Bifrost.
See [bifrost-provider-loadout.md](design/bifrost-provider-loadout.md).

| Media | Endpoint | Model | Notes |
|---|---|---|---|
| **Image** | `POST /v1/images/generations` | `runware:100@1` | Runware (FLUX.1 schnell), OpenAI-style `model`+`prompt`+`size`+`n` → image URL, ~1.5s. Cheap/free-credit. |
| **TTS** | `POST /v1/audio/speech` | `kokoro/kokoro` | **Kokoro** self-hosted (`kokoro.weyland.svc:8880`), $0/no-quota, voices `af_bella`/`am_adam`/`bf_emma`. Or via LiteLLM alias **`wl-tts`** (`http://mother:30400/v1/audio/speech`), primary Kokoro → **ElevenLabs deferred** fallback (free tier blocks library voices via API). |
| **Video** | `POST /v1/videos` | `gen4_turbo` | Runway image-to-video, **async**: `→ status:queued` + task id, poll `GET /v1/videos/{id}` until `status:completed` (`.mp4` URL), ~30-90s. Bifrost tries Replicate first (paywalled) → falls back to Runway. |

## Guard service (`weyland-guard` — B70 Part 1)

Internal only — `http://weyland-guard.weyland.svc.cluster.local:8080` (ClusterIP, no ingress). The shared B14 guard
layer; the tool-server (and the coming `weyland-agent`) POST here instead of running validator models in-process.

| Route | Method | Purpose |
|---|---|---|
| `/guard/input` | POST | `{request_id, query, actor?}` → `prompt_guard.injection` + `llama_guard.safety`. Returns `{decision: allow\|block, verdict?}` |
| `/guard/output` | POST | `{request_id, answer, sources:[{content}], actor?}` → `pii.presidio` + `grounding.nli` + `llama_guard.safety` (safety = toxicity, B117) |
| `/guard/act` | POST | `{request_id, tool, params?, actor?}` → `policy.audit` (audit) + `policy.gate` (**enforcing `block` live 2026-07-29**: identity / allowlist / rate-limit — no-actor / unknown / direct acts denied; see [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md)). **Callable only by the tool-server** (B207, 2026-10-14): Istio `guard-act-toolserver-only` denies every other identity (`403 RBAC: access denied`), since the actor comes from the body. A missing or crashing ACT validator counts as **block** (authority fails closed) |
| `/health` `/ready` | GET | liveness / readiness (503 until the 3 models load) |
| `/metrics` | GET | `guardrail_verdicts_total` + `guardrail_validator_latency_ms` |

All validators **SHADOW** by default (record-only; flip one with `GUARDRAIL_MODE__<validator>=block`). Callers
**fail open** (a guard outage → allow, never "no answer"). See [runbooks/guardrails.md](runbooks/guardrails.md).

## Agent service (`weyland-agent` — B70 Part 3)

`agent.weyland.lab` (Keycloak forward-auth) · `weyland-agent.weyland.svc:8080` (ClusterIP). Agentic RAG — a LangGraph
retrieve→grade→reflect→generate loop over the 4 backends, traced per-step in MLflow (`agentic-rag` experiment).

| Route | Method | Purpose |
|---|---|---|
| `/agent/ask` | POST | `{query, backend?=pgvector, max_attempts?=2}` → `{answer, sources, attempts, backend_used, backend_history}`. INPUT+OUTPUT guards via weyland-guard (fail-open) |
| `/health` `/ready` | GET | liveness / readiness (503 until bge + graph load) |
| `/metrics` | GET | `agent_requests_total`, `agent_attempts`, `agent_request_seconds` |

See [runbooks/agentic-rag.md](runbooks/agentic-rag.md).

## Operator agent (`weyland-operator` — B66)

`weyland-operator.weyland.svc:8080` (ClusterIP, **no ingress** — the interface is **Telegram** long-poll). A LangGraph
ReAct agent (local `qwen2.5:7b-operator`, Haiku fallback for people only) over the tool-server read + act tools, with Postgres session memory and an app-level
confirm-step on acts. Traced per-message in MLflow (`operator` experiment).

| Route | Method | Purpose |
|---|---|---|
| *(Telegram DM)* | — | primary interface: allowlisted DMs → read tools freely; state-changing acts require a **yes/no confirm** (LLM proposes, the app fires) |
| `/operator/ask` | POST | `{message, allow_paid?}` → `{message, reply}`. **Stateless** test/probe surface (no session, never fires acts — surfaces a proposal instead). INPUT+OUTPUT guards via weyland-guard (fail-open). `allow_paid` **defaults to false since B211** (2026-10-14; it was true) = **free-only**: the unpaid local brain, no Haiku fallback or Realm; a down local brain is `503`. Send `true` to allow the paid fallback. In-cluster callers are limited by `k8s/weyland-operator/netpol.yaml` (dagster-user-code, Prometheus, api-drift). Errors: `403` guard block · `502` run failed · `503` free-only and local brain down |
| `/health` `/ready` | GET | liveness / readiness |
| `/metrics` | GET | `operator_requests_total`, `operator_request_seconds`, `operator_telegram_messages_total{outcome}` |

See [runbooks/operator.md](runbooks/operator.md).

## Realm of Agents (`realm-of-agents` — B17 A2A)

Front door **`realm.weyland.lab`** (wildcard TLS, **Keycloak forward-auth since B209, 2026-10-14**; it was open to the
LAN) · `realm-of-agents.weyland.svc:8080` in-cluster, admitted by a NetworkPolicy to the operator, `dagster-user-code`,
the a2a-inspector, Bifrost (its Agent Gateway, B249), Traefik, Prometheus and the api-drift job
(`k8s/realm-of-agents/netpol.yaml`). CORS admits only
`https://realm.weyland.lab`. It is a **conformant A2A server**: a JSON-RPC `message/send`
binding (`/a2a`), spec-valid Agent Cards (`protocolVersion` + `preferredTransport` + `provider{organization,url}`),
**request-derived `https` card URLs** (uvicorn `--proxy-headers`, so cards advertise whatever host reached them). One multiplexed pod hosting 24 corpus-backed specialists in 5 Norse-named groups.
**Gná** routes a task to the best agent;
realm **leads** act on their own tools or delegate to their members and reconcile. Every agent runs on **Claude Haiku**
(`REALM_MODEL=wl-agentic` override via LiteLLM); tools via the **Bifrost VK**; every run is an **MLflow trace**
(`realm-of-agents` experiment). The **operator** reaches it via its `delegate_to_realm` tool, **through Bifrost's
Agent Gateway since B249** (2026-11-19): `POST http://bifrost.weyland.svc.cluster.local:8080/agents/a2a/realm/json-rpc`
with `x-bf-vk` (key `realm-operator`, the only key granted) and `A2A-Version: 1.0`. Bifrost forwards it to `/a2a` with
`X-Realm-Gateway-Token`. Runbook: [realm-of-agents.md § Through Bifrost's Agent Gateway](runbooks/realm-of-agents.md).

| Route | Method | Purpose |
|---|---|---|
| `/.well-known/agent-card.json` | GET | root A2A Agent Card — discover the whole Realm |
| `/agents` | GET | every agent's card + a realm index |
| `/agents/{key}/card` (or `/agents/{key}/.well-known/agent-card.json`) | GET | one agent's A2A card |
| `/agents/{key}/message` | POST | `{message, history?}` → run a specific agent (a lead delegates; a plain agent answers) |
| `/route` | POST | `{message, history?, allow_paid?}` → Gná classifies and runs the best-fit agent; returns `{routed_to, god, role, realm, answer}`. `allow_paid` **defaults to false since B209** (2026-10-14; it was true): **free-only** unless the caller sends `true` (the operator's `delegate_to_realm` does). Free-only = the whole dispatch runs on the free local `wl-local` lane (`REALM_FREE_MODEL`; `wl-judge` until B222, 2026-10-22) with LiteLLM fallbacks disabled, never Haiku. Used by the ship-images Realm transaction. `502` = dispatch failed (also when the free brain is down) |
| `/a2a` | POST | **A2A JSON-RPC**, two versions. **v1 `SendMessage`** (B249): `params.message {messageId, contextId?, role: "ROLE_USER", parts: [{text}], metadata?}` → `{"message": {messageId, contextId, role: "ROLE_AGENT", parts, metadata {routed_to, god, role, realm}}}`; the `contextId` (minted if absent) is the dispatch session. **0.3 `message/send`** (parts `{kind: "text"}`, kept for the a2a-inspector) → an A2A `Message`. Both are **free-only**; v1 runs paid only when `metadata.allow_paid` is `true` AND the request carries `X-Realm-Gateway-Token` equal to `REALM_GATEWAY_TOKEN` (Bifrost adds it). This is the root card's `url`, and its v1 `supportedInterfaces` entry. |
| `/a2a/{key}` | POST | the same, to one specific agent (a per-agent card's `url`) |
| `/eval/run` | POST | **B253 evaluation** (2026-11-20): `{task, arm}` with arm `realm` (Gná + delegation) · `routed` (Gná, then the chosen agent alone) · `single` (one agent with every tool); **B255 trial arms** (2026-11-21/22): `single-rt` (the top 8 tools retrieved for the task) · `single-rs` (those 8 plus `find_tools`, which adds tools mid-run) · `single-ce` (stale tool results cleared past 4k tokens) → `{arm, routed_to, answer, seconds, input_tokens, output_tokens, llm_calls, tool_calls, delegations, tools_used, delegated_to, cleared_tool_results}`, plus `retrieved` (single-rt, single-rs) and `found` (single-rs). **Always free-only** (no `allow_paid` field; free-only also drops paid tools such as Perplexity). `400` unknown arm · `502` the run failed. Driver: `scripts/realm-eval.sh` ([runbook](runbooks/realm-of-agents.md) § Evaluation) |
| `/route/stream` | POST | `{message, history?}` → **SSE** live execution stream (route · delegate hops · tool + LLM events · answer tokens) — powers the Console |
| `/` | GET | the **Realm Console** — the show-off UI (live map + inline trace tree + streamed answer) |
| `/health` `/ready` | GET | liveness / readiness |
| `/metrics` | GET | `realm_requests_total{agent,outcome}`, `realm_request_seconds{agent}` |

Agent keys: `odin·mimir·brokkr·forseti·hermodr·heimdall·huginn·muninn` (Valhalla) · `kvasir·njordr·freyja·bragi`
(Vanaheim) · `verdandi·vor·saga·yggdrasil·fulla` (Midgard) · `tyr·odroerir·ratatoskr·snotra·syn` (the Well) · `gna`
(dispatch). See [demos/realm-of-agents.md](demos/realm-of-agents.md) · [concepts/realm-of-agents.md](concepts/realm-of-agents.md).

**Debug UI:** the [A2A Inspector](https://github.com/a2aproject/a2a-inspector) runs at **`inspector.weyland.lab`**
(Keycloak forward-auth, `k8s/a2a-inspector/`) — point it at the Realm card to validate the surface and chat through Gná.
Adopted in a bake-off over **a2a-ui** (client-side; lost) and rejected **LangGraph Studio** / **Agent Chat UI** (both
require reshaping the Realm into a LangGraph Server). **Console:** the show-off UI — a live god-map + inline execution-trace
tree + streamed answer — is served by the Realm itself at **`realm.weyland.lab/`** (`GET /`, driven by `/route/stream`
SSE; Uncial-Antiqua title, black-and-white chrome with realm color-coding).

## Data backends (mother, NodePort)

| Service | Endpoint | Notes |
|---|---|---|
| Qdrant HTTP | `http://mother:30083` | collection `weyland_chunks` |
| Qdrant gRPC | `mother:30084` | |
| Weaviate | `http://mother:30087` | gRPC 50051; class `WeylandChunk` |
| Neo4j HTTP | `http://mother:30085` | browser/REST |
| Neo4j Bolt | `neo4j://mother:30086` | APOC + GDS enabled |
| NeoDash | `http://mother:30088` | Neo4j dashboard/viz UI (connect to Bolt `:30086`); see [runbooks/aidlc-kb-ingest.md](runbooks/aidlc-kb-ingest.md) |
| Postgres/pgvector | `weyland-postgres.weyland.svc:5432` | **in-cluster only** (no NodePort) |
| Trino (federation query) | `https://trino.data-mesh.svc.cluster.local:8443` (in-cluster, TLS — the lab mkcert CA); UI `trino.weyland.lab` | **B65 Tier-2** — native-Nessie `iceberg` + `postgresql` catalogs. **Authenticated since B233 (2026-10-23):** every caller logs in with its own password, accepted only over HTTPS on 8443, and Ranger lets a login act only as itself; plain HTTP 8080 answers only Traefik's UI path (stage 3). IntelliJ (Database tool) at the `trino-lan` NodePort `jdbc:trino://192.168.1.233:30843?SSL=true&SSLVerification=FULL` (login `emangini`; admitted for rogueone only); web UI is monitoring-only, a fixed identity behind Keycloak. See [runbooks/trino.md](runbooks/trino.md). |
| GizmoSQL (DuckDB Flight SQL) | `jdbc:arrow-flight-sql://mother:31337?useEncryption=false` (NodePort — IDEA via the Arrow Flight SQL JDBC driver); `grpc+tcp://gizmosql.data-mesh.svc:31337` (in-cluster — `emit_duckdb`) | **B65 Tier-2 #2** — DuckDB single-node OLAP over the lakeFS Parquet; user `weyland` / dev password (URL params); meshed (mTLS in-cluster, plaintext app). DuckDB JDBC is embedded-only → Flight SQL gives a real host:port. See [runbooks/gizmosql.md](runbooks/gizmosql.md). |
| Superset (BI) | `https://superset.weyland.lab` (UI + API); `http://superset.data-mesh.svc:8088` (in-cluster) | **B65 Tier-2 #3** — BI/SQL exploration over Trino + Postgres. Keycloak OIDC login. Shared Valkey cache. DataHub native source ingestion. See [runbooks/superset.md](runbooks/superset.md). |
| dbt docs (marts DAG/lineage) | `https://dbt-docs.weyland.lab` (forward-auth) | **B1.5** — the dbt model DAG, lineage, and test-coverage UI over the 7 marts (`iceberg.dbt.*`). Reuses the dagster image, meshed → Trino. Refresh = rollout restart. See [query/dbt-marts.md](query/dbt-marts.md), [[dbt-transform-tier]]. |
| Lightdash (dbt-native BI) | `https://lightdash.weyland.lab` (own login) | dbt-native BI: metrics/explores from the dbt project over the marts. Logs in to Trino as `lightdash` over HTTPS (B233; it used the `trino-noauth` auth-strip proxy while Trino took no passwords). See [runbooks/lightdash.md](runbooks/lightdash.md). |
| **Cube** (semantic/metrics layer, **B1.7 L6**) | SQL `postgresql://cube:…@cube.data-mesh.svc:15432/cube` · REST/GraphQL `https://cube.weyland.lab` (`:4000`) | Headless **semantic API** over the 7 marts (Trino as its own `cube` login over HTTPS, B233). ⚠️ **SQL API requires `MEASURE(measure)`** — plain `AVG()` is rejected; Superset consumes it via `MEASURE()` **virtual datasets**. Keycloak forward-auth on the UI (dev-mode Playground; run headless in prod). See [runbooks/cube.md](runbooks/cube.md), [query/cube.md](query/cube.md). |
| **MetricFlow** (dbt Semantic Layer, **B1.7**) | CLI `mf query` (in the dagster image) | Metrics defined in `dbt/models/semantic_models.yml` compile to Trino, spined by `metricflow_time_spine`; e.g. `mf query --metrics life_expectancy --group-by metric_time__year`. Fits the time-shaped marts. See [query/cube.md](query/cube.md). |
| Valkey (shared cache) | `valkey.data-mesh.svc:6379` (in-cluster only) | Shared data-mesh cache (BSD Redis fork). Used by Superset (cache + Celery). DataGrip "Redis" data source at the `valkey-lan` NodePort `192.168.1.243:30379` (rogueone only — no auth). |
| ClickHouse (columnar OLAP) | `clickhouse.data-mesh.svc:8123` HTTP / `:9000` native (in-cluster) · `192.168.1.243:30123` (NodePort `clickhouse-lan`, HTTP) | **B65 Tier-2** — columnar OLAP over silver; user `default` / dev password; meshed (native `istio-proxy` sidecar, observed 2026-10-21; corrected from UNMESHED). Native client `clickhouse-connect` (HTTP 8123). See [[clickhouse-tier2-hydration]]. |
| Cassandra (wide-column) | `cassandra.data-mesh.svc:9042` CQL (in-cluster) · `192.168.1.243:30942` (NodePort `cassandra-lan`) | **B65 Tier-2** — wide-column store; **parked by default (`replicas: 0`, B199): wake with `scripts/store-park.sh up cassandra` (commit + push + wait, B232)**; **AllowAllAuthenticator (no auth)**; UNMESHED. Client `cassandra-driver`. Empty partition keys map to `__UNKNOWN__`; table names are long. See [[cassandra-tier2-hydration]]. |
| MongoDB (document) | `mongodb.data-mesh.svc:27017` (in-cluster) · `192.168.1.243:30017` (NodePort `mongodb-lan`) | **B65 Tier-2** — document store; **parked by default (`replicas: 0`, B199): wake with `scripts/store-park.sh up mongodb` (commit + push + wait, B232)**; user `weyland` / dev password; meshed (no sidecar opt-out in `mongodb.yaml`; corrected 2026-10-21 from UNMESHED). Client `pymongo`. |
| CockroachDB (distributed SQL) | `cockroachdb.data-mesh.svc:26257` pg-wire (in-cluster) · `192.168.1.243:30257` (NodePort `cockroachdb-lan`); Admin UI `cockroachdb.weyland.lab` | **B65 Tier-2** — distributed SQL, **parked by default (`replicas: 0`, B199): wake with `scripts/store-park.sh up cockroachdb` (commit + push + wait, B232)**; **insecure dev mode** (user `root`, no password, `sslmode=disable`); meshed (no sidecar opt-out in `cockroachdb.yaml`; corrected 2026-10-21 from UNMESHED, unverified live while parked). pg-WIRE, NOT a Postgres dialect — see [[cockroachdb-pg-wire-not-dialect]]. Client `psycopg`. |
| TimescaleDB (time-series) | `timescaledb.data-mesh.svc:5432` (in-cluster) · `192.168.1.243:30543` (NodePort `timescaledb-lan`, DataGrip/clients) | **B65 Tier-2 #4** — Postgres extension for time-series; 5 hypertables (eval_scores_ts, guardrail_verdicts_ts, dagster_run_durations, unleash_feature_metrics, datahub_ingestion_runs); db `timeseries`, user `weyland` / dev password. See [runbooks/timescaledb.md](runbooks/timescaledb.md). |
| MySQL (health/wellness) | `mysql.data-mesh.svc:3306` (in-cluster) · `192.168.1.243:30306` (NodePort `mysql-lan`, DataGrip/clients) | **B65 Tier-2 #5** — health datasets, hydrated from silver Parquet (data-store-mageddon, 2026-07-01). 6 databases = the grid `MySQL=Y` set: NHANES, Big Five, WHO GHO, CDC Physical Activity, BRFSS, NHIS (USDA + Open Food Facts are `MySQL=N`; NHIS replaced UK Biobank). 32 tables (dataset→db, parquet file→table). user `weyland` / dev password. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md). |
| musicbrainz-postgres (relational graph) | `musicbrainz-postgres.data-mesh.svc:5432` (in-cluster, db `musicbrainz_db`) · `192.168.1.243:30544` (NodePort `musicbrainz-postgres-lan`, DataGrip/clients; added B218, 2026-10-17) | The storage grid's **Postgres cell** — the full native MusicBrainz `mbdump` (artists / recordings / `link` rows) in a dedicated `postgres:18`. Password from SealedSecret `data-mesh/musicbrainz-postgres-secret`. Reach from rogueone by the NodePort only ([lan-access.md](runbooks/lan-access.md)). |
| llama-guard (Classify classifier) | `llama-guard.weyland.svc:8080` (ClusterIP, no ingress) | **B115 Classify layer** — Llama Guard content-safety classifier `weyland-guard` calls as `llama_guard.safety` (INPUT+OUTPUT, shadow, fail-open). **Tier 1** (always-on) = Llama-Guard-3-1B on timberback's GPU (since 2026-11-17, ~50 ms a check), llama.cpp OpenAI-compat (`server-cuda-b12033`), model `QuantFactory/Llama-Guard-3-1B-GGUF:Q8_0`; `k8s/llama-guard/`, UNMESHED. **Tier 2** (on-demand) = Llama-Guard-3-8B on the rogueone GPU at `http://192.168.1.230:8003` (`scripts/llama-guard-8b.sh`) — repoint `LLAMA_GUARD_URL` to escalate. See [runbooks/guardrails.md](runbooks/guardrails.md). |
| guardrails-structure (Structure validator) | `guardrails-structure.weyland.svc:8080` (ClusterIP, no ingress) | **B115 Structure layer** — **Guardrails AI** output-schema validation + re-ask, run as a **standalone meshed service** (image `registry.weyland.lab/guardrails-structure:v1`, `k8s/guardrails-structure/`) because guardrails-ai pins `click<=8.2.0`, which can't co-install with the Dagster/dbt/huggingface stack (`click>=8.4.2`) that produces the output. **`POST /structure/judge-scores`** `{raw, model, api_base?, num_reasks?}` validates the judge's raw output against a Pydantic `JudgeScores` (3 floats in [0,1]: faithfulness/answer_relevancy/context_relevancy) and, on a schema miss, **re-asks the same judge model** (litellm→Ollama) to repair → `{scores, source∈guarded\|reasked\|failed, validation_passed}`; `/health` `/ready`. Called by the Dagster RAG eval judge (`eval_scores._judge`, fail-safe to a best-effort parse if down). Argo-managed. See [runbooks/guardrails.md](runbooks/guardrails.md). |
| nemo-guardrails (Dialog layer) | `nemo-guardrails.weyland.svc:8080` (ClusterIP, no ingress, meshed) | **B115 Dialog layer** — **NeMo Guardrails** conversational/topical control, run as a **standalone service** (image `registry.weyland.lab/nemo-guardrails:v3`, `k8s/nemo-guardrails/`, Argo) because NeMo's dep tree (langchain, fastembed) is too heavy to embed. A **FastAPI wraps the NeMo library** (`LLMRails.generate`) behind a plain OpenAI **`POST /v1/chat/completions`** (+ `GET /v1/models`, `/health`, `/ready`) — NeMo's native server wants `config_id` nested under a `guardrails` object a vanilla OpenAI client won't send. **Consumed by Open WebUI** (`chat.weyland.lab`) as an OpenAI connection → the guarded **`weyland-operator`** chat model appears alongside the raw (unguarded) Ollama models. Rails = input safety + **topical control via a strengthened `self check input` LLM-judge rail** (blocks off-topic + jailbreak with a custom operator refusal; the Colang dialog rail wouldn't fire). See [runbooks/guardrails.md](runbooks/guardrails.md). |

> **Not behind Traefik, not Keycloak-gated** — these are databases/APIs reached by code (the tool-server, clients), not browsers. They're exposed via **NodePort + the APISIX gateway**, auth'd at the API/DB layer (Neo4j login, Qdrant/Weaviate keys/network). Keycloak SSO gates browser UIs only.

## STUD.io consolidation (B127 — external product on weyland's data plane)

STUD.io (rogueone) uses weyland's **central** MinIO + SonarQube instead of per-product local instances (B127, Docker Desktop → native migration). These LAN endpoints are token/key-auth'd, not forward-auth (machines can't browser-SSO); the browser UIs stay forward-auth'd.

| Service | Endpoint | Notes |
|---|---|---|
| MinIO S3 (studio) | `http://192.168.1.243:30990` (`minio-s3-lan`, ns `minio`) | weyland MinIO S3 API on the LAN. Scoped **`studio-svc`** user (policy `studio-scope` = `s3:*` on `studio-*` only). Buckets `studio-photos` (gear photos) / `studio-downloads` (public artifacts) / `studio-backups`. Console stays forward-auth (`minio.weyland.lab`). Keys: rogueone `~/.config/studio/minio.env`. |
| SonarQube API (studio) | `http://192.168.1.243:30969` (`sonarqube-api-lan`, ns `weyland`) | weyland Sonar API on the LAN for STUD.io's external scanner. Project **`controlroom`**; `controlroom-ci` PROJECT_ANALYSIS_TOKEN in rogueone `~/.config/studio/sonar-token`. Admin pw = `SONAR_ADMIN_PW` in weyland `scripts/.env`. Also the read path for `scripts/sonar_api.py` (`gate` = why the weyland-lab quality gate failed; 2026-10-02). Browser UI stays forward-auth (`sonarqube.weyland.lab`). |

**STUD.io masterdb backup** (production durability): nightly `pg_dump -Fc masterdb` (rogueone `studio_db`) → `wl/studio-backups/masterdb/` via the `studio-masterdb-backup.timer` system unit (daily + `Persistent`; script `~/Documents/Studio/STUD.io/scripts/backup-masterdb.sh`). 180-day retention (MinIO ILM). masterdb stays local (hot-path/CI-heavy); this is its off-laptop copy → chain rogueone → weyland MinIO → root-disk mirror. Full plan: `design/b127-desktop-to-native-migration.md`.

## Gateways

| Service | Endpoint | Notes |
|---|---|---|
| APISIX gateway | `http://mother:30090` | **API gateway, deployed but unused** — five routes front the tool-server `/context` + `/pipeline` and its qdrant/weaviate/neo4j health routes; zero requests in the 7 days to 2026-11-08, since every caller uses the tool-server and the NodePorts directly ([runbooks/apisix.md](runbooks/apisix.md)). **Not Keycloak-gated** — API-client front door, auth at the gateway/API layer, not browser SSO. |
| APISIX dashboard | `https://apisix.weyland.lab` | via Traefik TLS |
| **MLflow AI Gateway** (B100 P4) | `http://192.168.1.243:30500/gateway/mlflow/v1/chat/completions` (invoke) · `mlflow.weyland.lab/#/gateway` (UI) | **Governed OpenAI-compat front door** over **18 endpoints** (6 local Ollama + 9 hosted + 2 small local + the judge `ollama-qwen3-14b-judge`); `model` = endpoint name, **no key** (provider keys held server-side). LLM-judge **guardrails** (Safety AFTER/block + PII BEFORE/sanitize, local `qwen3:14b` judge since B215, fail-closed) + a **$10/mo GLOBAL budget** (REJECT). Admin API under `/api/3.0/mlflow/gateway/…`; fully codified/self-healing in `scripts/register_gateway_endpoints.py` (keys from gitignored `scripts/.env`). Use the **`:30500` NodePort** for scripts — the `mlflow.weyland.lab` ingress bounces API calls to Keycloak. Fronts LiteLLM (B26) as one *included* option; does not replace it. Its Anthropic endpoint reaches Anthropic through Bifrost's `/anthropic/v1` with the virtual key `mlflow-gateway` (B217, 2026-12-30), not a stored Anthropic key. Its Anthropic model definitions are read nightly by `anthropic-model-watch` (B223, `GET /api/3.0/mlflow/gateway/model-definitions/list`; MLflow's front-door policy admits `app: anthropic-model-watch`). See [runbooks/mlflow-gateway.md](runbooks/mlflow-gateway.md), [diagrams/flow-mlflow-gateway.md](diagrams/flow-mlflow-gateway.md). |

## Identity / SSO (Keycloak — B1.1, 2026-06-24)

Central IdP for the lab — replaced the scattered dev-password / per-app logins. **Keycloak** (`keycloak.weyland.lab`, `weyland` realm, k8s + meshed Postgres) is the OIDC provider; realm + clients codified in `tofu/keycloak/`. Apps fall into three buckets:
- **OIDC (native, true single login):** Grafana, GlitchTip, Open WebUI — hold a Keycloak client + speak OIDC directly. (MinIO's console is OIDC-capable but its community build is stripped → not used.)
- **Forward-auth (Keycloak gate in front) — EVERY other browser UI** (extended 2026-06-25): MLflow, Kiali, filestash, Nessie, lakeFS, Unleash, SonarQube, Uptime-Kuma, Dagster, LiteLLM-UI, docs-site, APISIX-dashboard, OpenCost, n8n, Woodpecker, Argo CD, Headlamp, Bifrost (**UI only** — its `/mcp` path is deliberately NOT gated; MCP clients can't browser-SSO). `traefik-forward-auth` (`auth.weyland.lab`) gates the ingress; one Keycloak session covers all (`COOKIE_DOMAIN=weyland.lab`). Cross-ns middleware refs are blocked, so each protected ns gets a local `traefik-forward-auth` Middleware. **Caveat:** forward-auth gates *access* — it does NOT replace an app's own login, so own-login apps (Unleash, SonarQube, n8n, Woodpecker…) are **double-login** (Keycloak *then* their login); apps with no own login (Dagster, OpenCost, filestash) are clean single-login.
- **NOT Keycloak-gated by design** (API/DB clients, not browsers — you can't browser-SSO a database/API call): the **S3 API** (`s3.weyland.lab`), the **data backends** (qdrant/weaviate/neo4j NodePorts), and the **APISIX gateway** (`mother:30090`). These auth at the API/DB layer. Keycloak itself + `auth.weyland.lab` stay open too (they *are* the gate). Woodpecker keeps its GitHub-forge login *behind* the new Keycloak gate.

| Service | URL | Notes |
|---|---|---|
| **Keycloak** (IdP) | `https://keycloak.weyland.lab` | `weyland` realm; bootstrap admin `admin`. End-session: `/realms/weyland/protocol/openid-connect/logout` |
| **traefik-forward-auth** (forward-auth gate) | `https://auth.weyland.lab` | Gates MLflow/Kiali/filestash. **Single logout** for all forward-auth apps: `https://auth.weyland.lab/_oauth/logout` (clears the forward-auth cookie *and* ends the KC session) |

> **Login:** `emangini` / `weyland_dev_password` (the operator user; Google email `ed@timberbacklabs.com`). A *new* `*.weyland.lab` subdomain (e.g. `auth.weyland.lab`) needs an `/etc/hosts` line on the workstation until it's pointed at the wildcard LAN DNS — the browser resolves per-host, not via the wildcard.

## Web UIs (Traefik TLS, `*.weyland.lab` → mother `192.168.1.243`)

mkcert wildcard cert; resolve from rogueone (`/etc/hosts`) or via CoreDNS. **Most UIs are now Keycloak SSO** (see *Identity / SSO* above) — the old shared dev-password logins are retired for those apps.

| UI | URL |
|---|---|
| **Open WebUI** (voice/chat → Ollama + whisper) — **Keycloak SSO** (OIDC) | `https://chat.weyland.lab` |
| **JupyterHub** (B1.8 L8 data-science notebooks; on-demand JupyterLab pods) — **Keycloak SSO** (OIDC) | `https://jupyter.weyland.lab` |
| **Cube** (B1.7 L6 semantic layer — Playground/API) — **Keycloak** forward-auth | `https://cube.weyland.lab` |
| **LiteLLM** (model gateway admin UI / `/ui`) | `https://litellm.weyland.lab` |
| **Kiali** (Istio mesh graph + mTLS, **read-only**; traces from Tempo) — **Keycloak SSO** (forward-auth) | `https://kiali.weyland.lab` |
| Grafana (metrics + logs (Loki) + traces (Tempo) + alerts (Alertmanager, incl. **Loki-ruler log alerts**) — Explore/Drilldown) — **Keycloak SSO** (OIDC, CA-verified back-channel) | `https://grafana.weyland.lab` |
| **GlitchTip** (error tracking — Sentry-SDK-compatible) — **Keycloak SSO** (OIDC; via a DB-precreated social link — see [[glitchtip-allauth-sso-link]]) | `https://glitchtip.weyland.lab` |
| **Langfuse** (LLM observability — traces / scores / prompts / online evals) — **Keycloak forward-auth** (UI only; SDK ingestion uses the in-cluster svc + pk/sk keys, not the ingress) | `https://langfuse.weyland.lab` |
| **Dify** (B161 — low-code LLM apps: visual workflow + agent canvas; Dify 1.20.0) — **Keycloak forward-auth**, then Dify's own login. Details: *Dify* below | `https://dify.weyland.lab` |
| **OpenCost** (k8s cost allocation — custom on-prem pricing; LAN-only) | `https://opencost.weyland.lab` |
| **Woodpecker CI** (CI/CD — GitHub OAuth login; **mixed fleet**: `kubernetes` backend for weyland jobs + `local`-backend agents on rogueone for STUD.io CI, B57b; manual/cron triggers) — **Keycloak forward-auth** on the UI + **two LAN NodePorts** (`192.168.1.243:30980` HTTP = `woodpecker-cli`/REST, bypasses forward-auth which 302s Bearer calls to login; `192.168.1.243:30900` gRPC `woodpecker-grpc-lan` = off-cluster local agents register). CLI: `woodpecker-cli pipeline create edtbl76/stud.io --branch main`. | `https://woodpecker.weyland.lab` · `http://192.168.1.243:30980` (CLI/REST) · `192.168.1.243:30900` (agent gRPC) |
| **Argo CD** (GitOps CD — local admin; app-of-apps, **87 apps** as of 2026-09-28) — **Keycloak forward-auth** on the UI + a **LAN NodePort** (`mother:30880` HTTP = the `argocd` CLI, bypasses forward-auth, which answers a CLI's `POST /session.SessionService/Create` with **400** because it cannot browser-SSO; `k8s/argocd/argocd-lan.yaml`, hand-applied — Argo does not manage itself). Login: `argocd login mother:30880 --insecure --grpc-web`. Consumed by `scripts/ship-images.sh` for targeted `argocd app sync`, never `--all` (B134), and by `scripts/store-park.sh up|down` (B232) for one `argocd app sync <app> --async` after its push — with the CLI session, or the scoped `store-park` account's API token (get + sync on `data-mesh` / `superset` only, `ARGOCD_STORE_PARK_TOKEN` in `scripts/.env`; never the admin password, since this port is plain HTTP; best effort). Accounts and RBAC: `argocd-values.yaml`, `argocd.md` § The `store-park` account. | `https://argocd.weyland.lab` · `http://mother:30880` (CLI) |
| **Bifrost** (B17+B19 Ph3b agent-edge MCP front door — admin UI **forward-auth**; the `/mcp` agent endpoint is un-gated) | `https://bifrost.weyland.lab` (UI) · `https://bifrost.weyland.lab/mcp` (agents) |
| **Realm of Agents** (B17 A2A — the Realm Console + A2A API; 24 agents) — **Keycloak forward-auth since B209** (2026-10-14; it was open to the LAN). In-cluster callers are limited by `k8s/realm-of-agents/netpol.yaml` | `https://realm.weyland.lab` (Console + `/a2a`, `/route`, cards) |
| **A2A Inspector** (debug/validation UI for the Realm's A2A surface) — **Keycloak forward-auth**; since B209 its Service admits only Traefik (`k8s/a2a-inspector/netpol.yaml`) | `https://inspector.weyland.lab` |
| **Platform Docs** (MkDocs Material — runbooks/architecture/concepts; browsable+searchable, Mermaid; B59, replaced Backstage TechDocs) | `https://docs.weyland.lab` |
| Dagster | `https://dagster.weyland.lab` |
| n8n — **Keycloak forward-auth** on the UI; since U14 (2026-11-04) its Service admits only Traefik and Alertmanager (`k8s/n8n/netpol.yaml`). In-cluster webhook `POST http://n8n.n8n.svc.cluster.local:5678/webhook/alertmanager-incident` = the `alert-to-linear` workflow (Alertmanager payload in; 200 = applied or nothing to do, 500 = failed, Alertmanager retries) | `https://n8n.weyland.lab` |
| Headlamp (k8s UI) | `https://headlamp.weyland.lab` |
| Filestash (MinIO browser — replaces the stripped community console) — **Keycloak SSO** (forward-auth; auto-connects to S3 behind the gate) | `https://files.weyland.lab` |
| ~~weyland IDP (Backstage, `idp.weyland.lab`)~~ — **RETIRED 2026-06-22 (B59)**; replaced by **Port.io** catalog + **`docs.weyland.lab`** | — |
| **Port.io** (IDP — SaaS; **launcher/catalog**, not status board) | `https://app.port.io` — EU org; **Launcher** dashboard (`endpoint` bp). Integrations: K8s, Istio, GitHub, Linear, Unleash (`feature_flag`), code-quality suite (weekly 22-tool `code-scan-suite` + `sonar-scan` → `code_quality` / `security_scan` / `code_hotspot`; Code Health dashboard) |
| **MLflow** (experiment tracking + model registry; B10+B16, **v3.16.1** since B215; image `weyland-mlflow`, B227) — **Keycloak SSO** (forward-auth) + **LAN NodePort** (`mlflow-lan`, unauth, `externalTrafficPolicy: Local` so the client IP is kept; **since B211 a NetworkPolicy admits only rogueone `192.168.1.230`** on it, plus the in-cluster callers in `k8s/mlflow/netpol.yaml` — lets the external Ray worker log runs + register models; artifacts two-plane → direct to MinIO) | `https://mlflow.weyland.lab` · `http://192.168.1.243:30500` |
| **Container registry** (MinIO-backed OCI registry; remote-training capability) — **pull: no auth; push: `registry-push.weyland.lab`, basic auth (B211, 2026-10-14)**; see [runbooks/write-surfaces.md](runbooks/write-surfaces.md) § Registry | `https://registry.weyland.lab` — Docker API (browse `/v2/_catalog`; **web UI → `registry-ui.weyland.lab`**). Blobs in MinIO `registry` bucket. See [runbooks/remote-training.md](runbooks/remote-training.md) |
| **Registry UI** (joxit/docker-registry-ui — browse images/tags; nginx-proxy → the in-cluster registry svc, no CORS) — **Keycloak SSO** (forward-auth) | `https://registry-ui.weyland.lab` — `k8s/registry/registry-ui.yaml` |
| **Feast UI** (feast registry browser — feature views / entities / services + SavedDatasets, read-only) — **Keycloak SSO** (forward-auth) | `https://feast-ui.weyland.lab` — `feast ui` + a registry.json-dump launcher (works around feast 0.58's empty-UI bug); `k8s/data-mesh/feast-ui.yaml`. See [diagrams/flow-feast.md](diagrams/flow-feast.md) |
| **Ray head** (persistent Ray cluster — dashboard + Jobs API; submit training / HP-sweep jobs) — **Keycloak SSO** (forward-auth) **+ Ray token auth (B47)** | `https://ray.weyland.lab` — GCS `mother:6379` (edge workers dial this); in-cluster Jobs API `ray-head.weyland.svc:8265`. rogueone joins as a native worker (Python 3.11.14 exact match). **Token auth on (Ray 2.56):** paste the token at the dashboard prompt (30-day cookie); the Jobs API requires it (401 without) — `kubectl -n weyland get secret ray-auth -o jsonpath='{.data.token}' \| base64 -d`. **Metrics** → Prometheus (head + worker `:8080`), Grafana `Dashboards → Ray`. See [runbooks/remote-training.md](runbooks/remote-training.md) |
| **Uptime Kuma** (live status board — own auth; **37 monitors**, Telegram paging; Port webhook retired) | `https://kuma.weyland.lab` · API `http://192.168.1.243:30301` (NodePort `uptime-kuma-lan`, bypasses forward-auth; Kuma's own login) |
| **Linear** (roadmap/task board — SaaS; Claude via MCP, Port ingests for status) | `https://linear.app/emangini` — projects: Weyland Lab / Stud.IO / Service Transformation |
| **Unleash** (feature flags; OSS self-hosted; → Port `feature_flag` webhook) — **Keycloak SSO** (forward-auth; own login behind = double) | `https://unleash.weyland.lab` — Python SDK for the tool-server; see [runbooks/unleash.md](runbooks/unleash.md) |
| **SonarQube** (code quality / static analysis; → Port `code_quality` webhook) — **Keycloak SSO** (forward-auth; own login behind = double; native OIDC possible later) | `https://sonarqube.weyland.lab` — meshed Postgres backend; fed by the weekly `sonar-scan` CronJob (part of the 22-tool scan-suite → Port). See [runbooks/code-quality.md](runbooks/code-quality.md) |
| **Sourcebot** (B166 — code search/nav: Zoekt-backed search + web UI + MCP + NL Q&A for agents; the $0 Sourcegraph replacement) — **Keycloak forward-auth** (own first-user-is-owner login behind) | `https://sourcebot.weyland.lab` — reuses `weyland-postgres` (`sourcebot` DB) + `valkey`; Sourcebot indexes continuously. See [runbooks/code-intelligence.md](runbooks/code-intelligence.md) |
| **Zoekt** (B166 — standalone trigram code-search engine; the lightweight programmatic search endpoint for scripts/agents) — **NO forward-auth** (by design — the open JSON API) | `https://zoekt.weyland.lab` — search API `GET /search?q=<term>&num=N&format=json`; daily 03:35 NY index cron of `weyland-lab`. See [runbooks/code-intelligence.md](runbooks/code-intelligence.md) |
| **Nessie** (data-mesh **B1.2** — Iceberg catalog + table versioning) — **Keycloak SSO** (forward-auth) | `https://nessie.weyland.lab` — UI + Iceberg REST `/iceberg` + API `/api/v2`. Programmatic: `nessie.data-mesh.svc.cluster.local:19120` (in-cluster, no gate) |
| **lakeFS** (data-mesh **B1.2** — file/dataset versioning) — **Keycloak SSO** (forward-auth; own access-key auth behind) | `https://lakefs.weyland.lab` — Programmatic: `lakefs.data-mesh.svc.cluster.local:8000` (in-cluster, no gate — forward-auth is browser-only, so CLI/pipelines use the svc directly) + **LAN NodePort** `mother:30800` (`lakefs-lan`) |
| **DataHub** (data catalog / discovery / lineage / governance UI — B1) — **Keycloak forward-auth** | `https://datahub.weyland.lab` — GMS `datahub-datahub-gms.data-mesh.svc:8080` (in-cluster; the fleet datahub-mcp + coverage guards read it) · `http://192.168.1.233:30818` (NodePort `datahub-gms-lan`, token-gated; `store-park.sh`) |
| **OpenSearch Dashboards** (RAG `opensearch` backend browser — one of the 5 RAG index stores) — **Keycloak forward-auth** | `https://opensearch.weyland.lab` — `k8s/opensearch/dashboards-ingress.yaml` · REST `http://192.168.1.243:30920` (NodePort `opensearch-lan`, no auth — admitted for rogueone only) |
| **Flink** (data-mesh **B83** stream-processing — JobManager UI: live jobs/slots, checkpoints, backpressure, per-operator flame graphs) — **Keycloak SSO** (forward-auth) | `https://flink.weyland.lab` — REST/UI `weyland-flink-rest.data-mesh.svc:8081` (in-cluster). Jobs 1–3 submit as `FlinkSessionJob`s (jars served by `flink-jars` nginx); job 4 (PyFlink) is app-mode `weyland-flink-py`. See [demos/flink.md](demos/flink.md) · [runbooks/flink.md](runbooks/flink.md) |
| **Flink History Server** (**B83** — finished/archived jobs, survives JM restarts) — **Keycloak SSO** (forward-auth) | `https://flink-history.weyland.lab` — job list at `/jobs/overview` (root `/overview` 404s); archives in MinIO `s3://warehouse/_flink/completed-jobs` |

> **Headlamp login** uses a Kubernetes **ServiceAccount bearer token**, *not* the shared dev password.
> A persistent token is stored in a Secret — retrieve and decode it (on mother):
> ```
> kubectl get secret -A | grep -i headlamp        # find the secret + namespace
> kubectl get secret <name> -n <ns> -o jsonpath='{.data.token}' | base64 -d ; echo
> ```
> Paste the decoded JWT into Headlamp's token login. (Persistent = doesn't expire like
> `kubectl create token`; same command always returns it until the SA/Secret is rotated.)

## Dify — low-code LLM apps (B161, 2026-12-08)

Runs on timberback (namespace `dify`); its state is on mother's shared servers. Runbook: [runbooks/dify.md](runbooks/dify.md).
One ingress host, `dify.weyland.lab`, behind Keycloak forward-auth for **every** path, so a script on rogueone cannot
call it without a browser session. There is no NodePort: callers in the cluster use the Service.

| Surface | Address | Auth |
|---|---|---|
| Web UI (studio, app runner) | `https://dify.weyland.lab` | forward-auth, then Dify's login (admin: `DIFY_ADMIN_EMAIL` / `DIFY_ADMIN_PASSWORD` in `scripts/.env`) |
| Console API (what the UI calls: apps, workflows, model providers, tracing config) | `https://dify.weyland.lab/console/api/...` | `POST /console/api/login` (`{email, password: base64, remember_me}`) sets `access_token` + `csrf_token` cookies; send `Authorization: Bearer <access_token>` and `X-CSRF-Token` |
| Service API (run a published app) | in-cluster `http://dify.dify.svc/v1/...` (meshed); `https://dify.weyland.lab/v1/...` behind forward-auth | per-app API key, `Authorization: Bearer app-...` (made in the app's *API Access* page) |
| Internal only (ClusterIP) | `dify-api:5001`, `dify-web:3000`, `dify-plugin-daemon:5002`, `dify-agent-backend:5050`, `dify-sandbox:8194`, `dify-local-sandbox:5004` | the chart's internal keys (`dify-secrets`); the sandboxes are fenced by NetworkPolicy |

What Dify calls (each with its own credential, none of them a vendor key):

| Dependency | Address | Credential |
|---|---|---|
| Models | LiteLLM, `wl-local`, `wl-private-*`, `wl-judge` | LiteLLM virtual key `dify` (`DIFY_LITELLM_KEY`) |
| Tools for the canvas | Bifrost `/mcp` | read-only virtual key `dify` (`DIFY_BIFROST_VK`): fleet reads, Context7, GitHub reads |
| Traces | Langfuse project `dify` | `LANGFUSE_DIFY_PUBLIC_KEY` / `LANGFUSE_DIFY_SECRET_KEY`; every app type, over OpenTelemetry since Dify 1.20 (runbook § Wire it to the estate) |
| State | core Postgres (`dify`, `dify_plugin`), MinIO (`dify`, `dify-plugins`), Valkey db 4-6, Qdrant | `dify-secrets` |

## Object storage (MinIO)

| Service | Endpoint | Notes |
|---|---|---|
| MinIO S3 API | `https://s3.weyland.lab` | S3-compatible; mc on rogueone. See [runbooks/storage-minio.md](runbooks/storage-minio.md). |
| MinIO console | `https://minio.weyland.lab` | community console stripped — use Filestash instead |
| MinIO replica S3 API (B134) | `http://minio-replica.minio.svc.cluster.local:9000` (ClusterIP, in-cluster only; no ingress or LAN port) | The nightly versioned copy of every bucket plus `pg-dumps`, on timberback. Same `minio-creds` as the primary. Read it for restores: [runbooks/storage-minio.md § Replica](runbooks/storage-minio.md). |

## Infrastructure

| Service | Endpoint | Notes |
|---|---|---|
| CoreDNS (LAN resolver) | `mother:53` | authoritative for `weyland.lab`; forwards else to 1.1.1.1/9.9.9.9 |

## Metrics / scrape targets (B5 Phase 2b)

Prometheus-format `/metrics` endpoints. Scraped **in-cluster** by Prometheus (ns `monitoring`) over the
ClusterIP path below — the human-facing view is **Grafana** (`grafana.weyland.lab`). The raw endpoints are
not meant for direct browsing. ServiceMonitors: `k8s/monitoring/servicemonitors.yaml`.

| Emitter | In-cluster scrape target | Path | Direct LAN access |
|---|---|---|---|
| Qdrant | `qdrant.weyland.svc:6333` | `/metrics` | `http://mother:30083/metrics` (NodePort) |
| CoreDNS | `weyland-lan-dns.weyland.svc:9153` | `/metrics` | `http://mother:9153/metrics` (LoadBalancer) |
| Weaviate | `weaviate.weyland.svc:2112` | `/metrics` | NodePort auto-assigned (no fixed port) |
| APISIX | `weyland-apisix.weyland.svc:9091` | `/apisix/prometheus/metrics` | NodePort auto-assigned (no fixed port) |
| weyland-guard (B14 guardrails) | `weyland-guard.weyland.svc:8080` | `/metrics` | in-cluster only (ClusterIP) |
| weyland-tool-server (B207 guard-failure counter) | `weyland-tool-server.weyland.svc:8080` | `/metrics` | `mother:30080/metrics` (NodePort) |
| Flink (B83 JM+TM) | `weyland-flink-metrics.data-mesh.svc:9249` (headless → each JM/TM pod) | `/metrics` | via ServiceMonitor `weyland-flink` (`k8s/data-mesh/flink-metrics.yaml`); `flink_jobmanager_*` / `flink_taskmanager_*` |
| LiteLLM gateway | `litellm.weyland.svc:4000` | `/metrics` | `http://mother:30400/metrics` (NodePort) |
| MinIO | `minio.minio.svc:9000` | `/minio/v2/metrics/cluster` | in-cluster only (`MINIO_PROMETHEUS_AUTH_TYPE=public`, no token) |
| Proxmox VE (pve-exporter) | `pve-exporter.monitoring.svc:9221` | `/pve?target=192.168.1.232` | per-node/VM/CT metrics; read-only PVEAuditor token. Grafana dashboard #10347. See [runbooks/observability.md](runbooks/observability.md) |
| rogueone GPU (dcgm-exporter) | `192.168.1.230:9400` (EXTERNAL, on rogueone) | `/metrics` | B128 — `DCGM_FI_DEV_*` (util/VRAM/temp/power/clocks/Xid); static `dcgm-exporter-rogueone` scrape (off-cluster, no ServiceMonitor); flaps down on laptop sleep (expected). Grafana **rogueone GPU (DCGM)**. See [runbooks/observability.md](runbooks/observability.md) |
| rogueone systemd units (node-exporter) | `192.168.1.230:9100` (EXTERNAL, on rogueone) | `/metrics` | B198 — node-exporter with ONLY the systemd collector (`--collector.disable-defaults --collector.systemd`, services + timers): `node_systemd_unit_state`, `node_systemd_system_running`. Scraped as job `systemd-rogueone`; read by the nightly `placement-coverage` CronJob. No filesystem/memory series by design (they would trip mother's node alerts). Config: `nodes/rogueone/systemd/prometheus-node-exporter.default`. |

Stack-internal targets (Prometheus, Alertmanager, Grafana, node-exporter, kube-state-metrics, kubelet,
cAdvisor) are scraped by the chart's own ServiceMonitors — not listed here.

> **`weyland-guard` `/metrics` (B14):** emits `guardrail_verdicts_total` + `guardrail_validator_latency_ms`.
> Its ServiceMonitor (`weyland-guard`) is in `k8s/weyland-guard/servicemonitor.yaml`. (B70 Part 2 retired the old
> `weyland-tool-server` guardrail ServiceMonitor — the verdicts moved here. B207 restored a tool-server ServiceMonitor for
> `tool_server_guard_failures_total`, in `k8s/weyland-tool-server.yaml`.) The `guardrail_verdicts` Postgres table
> is the durable record (and the basis for the future B1 data product); `/metrics` is the live counter view.

> **Prometheus UI is not ingressed** — view targets/PromQL via
> the `prometheus-lan` NodePort `http://192.168.1.243:30909` (read-only API, admin API off). Only Grafana is TLS-fronted.

---
**Conventions:** standalone CTs (ollama/whisper) use their reserved IPs or `*.weyland.lab` names
(added to CoreDNS). k3s services use `mother:<NodePort>` or `*.weyland.lab` (Traefik). Internal-only
services use cluster DNS (`*.weyland.svc`).
