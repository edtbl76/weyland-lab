# Weyland — Architecture

**Living architecture document.** What Weyland is, what runs on it, how the pieces fit, and how data
flows through the validated paths. This is the synthesis layer above the registries and runbooks —
when they disagree, the registries ([hosts.md](hosts.md), [api.md](api.md)) are the source of truth
for *values*; this doc owns the *picture and the why*. Keep it current as the system evolves.

**Companion docs:** [hosts.md](hosts.md) · [api.md](api.md) · roadmap [backlog.md](backlog.md) ·
runbooks: [b6-minio](runbooks/storage-minio.md) · [b7-ollama](runbooks/model-serving-ollama.md) ·
[b11-whisper](runbooks/transcription-whisper.md) · [b4-eval](runbooks/eval-harness.md) ·
[trino](runbooks/trino.md) · [gizmosql](runbooks/gizmosql.md) · [superset](runbooks/superset.md) ·
[timescaledb](runbooks/timescaledb.md) · [datasets-lake](runbooks/datasets-lake.md) · [argocd](runbooks/argocd.md) ·
concepts: [llm-inference-cpu-vs-gpu](concepts/llm-inference-cpu-vs-gpu.md) · ops: [test.md](validation/test-commands.md)

**Architecture (C4) — interactive LikeC4** (B64): explore every view at [likec4.weyland.lab](https://likec4.weyland.lab), or embedded in-page — [Context](diagrams/c4-context.md) · [Node topology](diagrams/c4-container.md) · [Components — mother, sliced into planes](diagrams/c4-component-mother.md). One model (`docs/architecture/weyland.likec4`) auto-generates the whole hierarchy; runbook [runbooks/likec4.md](runbooks/likec4.md). **Flows** (Mermaid sequence, see §9 for the grouped table): [ingestion](diagrams/flow-ingestion.md) · [RAG query](diagrams/flow-rag-query.md) · [RAG stream indexer](diagrams/flow-rag-stream.md) · [backend dispatch](diagrams/flow-backend-dispatch.md) · [voice chat](diagrams/flow-voice-chat.md) · [eval pipeline](diagrams/flow-eval.md) · [eval scoring](diagrams/flow-eval-scoring.md) · [semantic/consumption](diagrams/flow-semantic-consumption.md) · [health/status](diagrams/flow-health-status.md) · [pipeline trigger](diagrams/flow-pipeline-trigger.md) · [agent MCP](diagrams/flow-agent-mcp.md) · [mesh mTLS](diagrams/flow-mesh-mtls.md) · [tracing](diagrams/flow-tracing.md) · [guardrails](diagrams/flow-guardrails.md) · [act-tool](diagrams/flow-act-tool.md) · [ingress/TLS](diagrams/flow-ingress-tls.md) · [model gateway](diagrams/flow-model-gateway.md) · [AI Gateway](diagrams/flow-mlflow-gateway.md) · [coding agents](diagrams/flow-coding-agents.md) · [multi-harness](diagrams/flow-multi-harness.md) · [model catalog](diagrams/flow-model-catalog.md) · [roadmap-sync](diagrams/flow-roadmap-sync.md) · [alerting](diagrams/flow-alerting.md) · [deploy](diagrams/flow-deploy.md) · [MLflow](diagrams/flow-mlflow.md)

---

## 1. Overview

Weyland is a **home AI lab** for experimentation and learning — not production. It runs local LLM
inference, speech-to-text, multi-backend retrieval (RAG), pipeline orchestration, an evaluation
harness, observability, and object storage, all on a LAN, with Claude as the primary reasoning brain
behind an agent layer.

The design rests on **four clear roles** and one hardware principle:

```text
weyland   = bare-metal Proxmox host (the iron)
mother    = k3s AI platform (the shared services)
ct-104    = RETIRED 2026-07-23 (Hermes destroyed → B66 operator runs on mother)
rogueone  = GPU inference + dev workstation (the muscle + the keyboard)
```

**Hardware principle (B7):** *CPU = capacity (big, cheap, slow); GPU = speed (small, dear, fast).*
~~weyland's CPU serves big models via Ollama~~ **(B79, 2026-07-12: ALL Ollama inference moved to rogueone's GPU; the freed 32 GB grew mother 50→64 GB)**; rogueone's GPU serves
ones via vLLM. See [concepts/llm-inference-cpu-vs-gpu.md](concepts/llm-inference-cpu-vs-gpu.md).

---

## 2. System context (C4 Level 1)

```likec4-view
index
```

Interactive (B64) — drag to pan, scroll to zoom, click to inspect; full explorer at [likec4.weyland.lab](https://likec4.weyland.lab). For the node topology and per-plane component views see [C4 Container](diagrams/c4-container.md) / [C4 Component — mother](diagrams/c4-component-mother.md).

---

## 3. Topology

Everything physical lives on one box — **weyland**, a Minisforum MS-A2 running Proxmox bare-metal —
plus **rogueone**, an external laptop on the same LAN. weyland hosts two VMs and three unprivileged
LXC containers:

```text
weyland (MS-A2, Proxmox, 192.168.1.232)
├── vm-101  mother     192.168.1.243   k3s AI platform
├── ct-102  ollama     RETIRED (B79 → moved to rogueone; 32 GB reclaimed → mother 50→64 GB)
├── ct-103  whisper    RETIRED 2026-11-17 (destroyed; STT moved to timberback's GPU 2026-11-14, B134)
└── ct-104  hermes     (RETIRED 2026-07-23 — destroyed; B66 operator replaces it on mother k8s)
rogueone (laptop, 192.168.1.230, RTX 5000 Ada 16 GB) — external; vLLM + dev + Claude Code
```

---

## 4. Hosts & roles

| Host | What | IP | Access | Role |
|---|---|---|---|---|
| **weyland** | MS-A2, Proxmox bare-metal (Ryzen 9 9955HX 16C, 96 GB) | .232 | `root@weyland` | The iron: VM/CT lifecycle, snapshots, storage. *Stays infrastructure* — no app sprawl. |
| **mother** | VM vm-101, k3s | .243 | `emangini@mother` | Shared AI platform: tool-server, vector/graph stores, Dagster, UIs, observability, MinIO, DNS, ingress. |
| **rogueone** | Laptop, RTX 5000 Ada 16 GB | .230 | `edwardmangini@rogueone` | GPU inference (vLLM) + **Ollama** (B79 — moved off CT-102 2026-07-12; `:11434` LAN-bound, serves the eval-judge panel + tool-server/open-webui + the B66 operator brain) + dev workstation + Claude Code (MCP client) + **permanent native Ray edge worker** (`ray-worker.service` → mother's Ray head) + remote model training (`genre-trainer`) + **restic backup** (B130 — encrypted incremental → MinIO `rogueone-backup`, daily 02:30; the local-only gap = dotfiles/config/`.claude`-memory/secrets/curated-Documents + allow-listed repos' untracked; Port dashboard + Kuma dead-man's-switch; [runbooks/backups.md](runbooks/backups.md)) + the **software-factory conveyor** (B179, 2026-10-12 — the Emdash desktop app's `agent-ready-nightly` automation has Claude Code take the oldest `agent-ready` Linear issue into a local worktree at 04:00, push off; freshness = `emdash-conveyor-watch` → Kuma; [runbooks/software-factory.md](runbooks/software-factory.md)). Not always-on. |
| ~~**ollama** (CT 102)~~ **RETIRED B79** | — | — | — | Moved to rogueone (`.230:11434`, 2026-07-12) → 32 GB reclaimed → mother 50→64 GB. |
| ~~**whisper** (CT 103)~~ **RETIRED B134** | — | — | — | Destroyed 2026-11-17. STT runs on timberback's GPU as the k8s app `whisper` (whisper.cpp CUDA + OpenAI shim). |
| ~~hermes~~ RETIRED | ~~LXC CT 104~~ destroyed 2026-07-23 | — | — | **Decommissioned** (B2, NousResearch framework). Replaced by the **B66 operator agent** — a LangGraph pod on mother (local `qwen2.5:7b` brain + Haiku failover, Telegram long-poll, tool-server `/mcp-act`). |

**Boundaries (intentional):** the **VM boundary** = lifecycle / blast-radius / rollback; the
**k8s boundary** = deployable services; the **tool-server boundary** = the stable interface between
agents/workflows and platform state. Agents call the tool-server, *not* databases directly.

**API lifecycle governance (B155).** Every API boundary above is governed across design → published →
deprecated → retired from the machine-readable catalog [`apis.yaml`](../nodes/mother/lab/weyland-platform/services/weyland-dagster/weyland_pipeline/apis.yaml)
(owner · kind · status · version · consumers · captured contract snapshot). `check-api-lifecycle.sh`
(repo-guards) governs the declaration at PR time; the `api-drift` CronJob (03:20) fetches each API's live
spec and diffs it against the committed snapshot in `docs/api/specs/` with the breaking-change engine
(`scripts/lib/api_spec_diff.py`), catching a deployed API that drifted from its governed contract.
Concept + versioning/deprecation policy: [concepts/api-lifecycle.md](concepts/api-lifecycle.md). This
supersedes the cancelled B12 (a static registry without the lifecycle).

---

## 5. Networking & naming

- **One flat LAN** (`192.168.1.0/24`). All hosts/CTs are first-class on it (CTs bridge `vmbr0`).
- **CoreDNS** (on mother `:53`) is authoritative for **`weyland.lab`**: a wildcard maps `*.weyland.lab`
  -> mother (Traefik), with specific zones overriding it for the standalone CTs
  (`ollama.weyland.lab` -> .230 (rogueone, B79), `timberback.weyland.lab` -> .233; the `whisper.weyland.lab` -> .246 zone was removed 2026-11-14 when whisper moved to
  timberback).
  Everything else forwards to 1.1.1.1/9.9.9.9.
- **Traefik** (k3s ingress) terminates **TLS** for the `*.weyland.lab` UIs using an mkcert wildcard cert.
- **rogueone** also keeps `/etc/hosts` entries for `*.weyland.lab` (it isn't pointed at CoreDNS).
- **DHCP reservations** pin rogueone (`.230`) so endpoint URLs stay stable; timberback (`.233`) is static (netplan). whisper's `.246` reservation is free since CT 103 was destroyed (2026-11-17).
- **Addressing convention:** k3s services -> `mother:<NodePort>` or `*.weyland.lab` (Traefik);
  standalone CTs -> reserved IP / `*.weyland.lab`; in-cluster-only -> `*.weyland.svc`.

### 5a. Off-cluster access — NodePorts only, never port-forward (B218, 2026-10-17)

Anything off the cluster (rogueone scripts, DataGrip, the trainers, CLIs) reaches an in-cluster service one way: its
`-lan` NodePort on mother. The rule is an `AGENTS.md` hard rule, enforced by `scripts/check-no-port-forward.sh` in CI.
It had lived only in one agent memory note, so 44 port-forward instructions survived, four of them in code that ran
one (`store-park.sh`, both trainer entrypoints). Runbook with every NodePort: [lan-access.md](runbooks/lan-access.md).

| Option for "reach service X from rogueone" | Standing endpoint | Who-may-connect control | Failure mode | Verdict |
|---|---|---|---|---|
| `kubectl port-forward` / IntelliJ Forward Ports | no — a background process per session | **none** — rides the kubelet API, bypasses the NetworkPolicy | dies silently; teardown burden; scripts race it (`store-park.sh` polled 30 × 0.5 s for it) | **rejected** |
| Ingress `*.weyland.lab` (Traefik) | yes | Keycloak forward-auth | bounces API clients (Bearer, JDBC, RESP) to a login page | for **browsers** only |
| **`-lan` NodePort**, `externalTrafficPolicy: Local` | yes | the target's own auth, or — for a no-auth target — its NetworkPolicy `ipBlock 192.168.1.230/32` (the client IP survives because `Local` skips SNAT) | refused = policy said no; observable | **the rule** |
| In-cluster Job / `kubectl exec` | n/a | runs as a pod inside the policy | none extra | for targets that **cannot** take a NodePort: STRICT mTLS (weyland-postgres) |

No-auth targets with a NodePort — MLflow, Trino, Valkey, the RAG OpenSearch — admit rogueone and nobody else on the LAN:
from a pod, all three new ones refuse while the unpinned Prometheus control connects (demo
[no-port-forward.md](demos/no-port-forward.md)). The pins are tested (`write-surface-netpol.bats`, `ip=192.168.1.230/32`),
so widening a CIDR is a reviewed change. Flow: [flow-no-port-forward.md](diagrams/flow-no-port-forward.md).

**Watched from rogueone (B219).** A user timer (`lan-nodeport-watch`, every 15 min) probes every `-lan` NodePort at the
protocol level and pushes the Kuma `lan-nodeports` heartbeat. The vantage point is the design: the rogueone-only ports refuse
every other source, so an in-cluster blackbox probe could only ever see "refused". Its inventory is the live cluster, so a
new NodePort with no probe is a finding, and a store parked on purpose is listed, not paged. Its first run found the MySQL
NodePort had never worked (see MySQL below).

---

## 6. Component inventory

### mother (k3s, namespace `weyland` unless noted)
| Component | Endpoint | Purpose |
|---|---|---|
| weyland-tool-server (v0.7.0) | `mother:30080` | **3Gi limit** (raised from 2Gi 2026-07-21 — OOMKilled under sustained `/context/ask` load at retrieval depth 8; a **503** from this service means the pod went away, check `lastState.terminated.reason`). RAG retrieval (4 backends) + `/context/ask` (RAG gen) + `/evals/*` + `/pipeline/trigger` + health, **+ `/mcp` system-view MCP server** (read-only tools, **FastMCP** Streamable HTTP — migrated off `fastapi-mcp` 2026-08-01 / image v14), **+ B14 guards via the shared `weyland-guard` service** (B70 Part 2 — `/context/*` POST INPUT/OUTPUT hooks to `weyland-guard`, **fail-open**; guard models no longer in-process). **B100: MLflow Traces on `/context/ask`** (`tool-server-rag` experiment, manual spans — the raw-httpx→Ollama gen isn't autolog-able) **+ the RAG system prompt fetched live from the MLflow Prompt Registry** (`rag_system`, TTL-cached, fail-safe to a baked default). Consumers: **Claude Code** (rogueone, validated 2026-06-14) + the **B66 operator** (`weyland-operator`, live 2026-07-24; Hermes retired 2026-07-23). The platform's HTTP boundary. |
| weyland-guard | `weyland-guard.weyland.svc:8080` (ClusterIP) | **B70 Part 1** — shared B14 guard service extracted from the tool-server. 3 typed routes `/guard/{input,output,act}`; **SHADOW** default (record-only), **fail-open** callers; baked in-process validators load **once** here for the tool-server + `weyland-agent` + the B66 operator. **B117 (2026-08-05): LLM Guard retired** (protectai/llm-guard, maintenance-stale) → Scan is now **`prompt_guard.injection`** (Meta **Llama Prompt Guard 2**, in-process DeBERTa classifier) + **`pii.presidio`** (Microsoft **Presidio** direct, B34 entity calibration) + **`grounding.nli`** (`nli-deberta-v3-small`); toxicity folded into Classify. **B115: `llama_guard.safety` Classify validator** (Llama Guard content-safety) on **INPUT+OUTPUT** (shadow, fail-open) — not baked; POSTs to the external `llama-guard` svc via `LLAMA_GUARD_URL` (below); since B117 it also carries the toxicity signal. Verdicts → own `/metrics` + `guardrail_verdicts`. The first clean seam of the tool-server decomposition (→ B31). [runbooks/guardrails.md](runbooks/guardrails.md). |
| llama-guard (Classify classifier) | `llama-guard.weyland.svc:8080` (ClusterIP, no ingress) | **B115 Classify layer** of the guardrails platform (Scan → **Classify** → Dialog → Structure) — Meta's **Llama Guard** run as a model-based content-safety classifier over its full safety taxonomy (S1 violent crime, S9 weapons, S11 self-harm, …), a SECOND opinion alongside the single-purpose Scan scanners (Prompt Guard 2 injection + Presidio PII) — and, since B117, the platform's toxicity signal too. Called by `weyland-guard` as `llama_guard.safety`. **Tier 1** (always-on) = **Llama-Guard-3-1B on timberback's GPU** (since 2026-11-17; one time-slice, ~1.7 GB VRAM, ~50 ms a check; on mother's CPU before, a median ~7.5 s with timeouts), served by **llama.cpp** (`ghcr.io/ggml-org/llama.cpp:server-cuda-b12033`, pinned by digest, OpenAI-compat, model `QuantFactory/Llama-Guard-3-1B-GGUF:Q8_0`, temp 0 — the GGUF embeds the safety-taxonomy chat template). **UNMESHED** (keeps the on-boot HF model pull off the mesh); Argo-managed, `k8s/llama-guard/`. **Tier 2** (on-demand escalation) = **Llama-Guard-3-8B on the rogueone GPU** (llama.cpp `server-cuda`, `:8003`, `scripts/llama-guard-8b.sh`) — NOT wired into Bifrost; reached by repointing `LLAMA_GUARD_URL` to `http://192.168.1.230:8003`, no rebuild. $0. [runbooks/guardrails.md](runbooks/guardrails.md). |
| guardrails-structure (Structure validator) | `guardrails-structure.weyland.svc:8080` (ClusterIP, no ingress) | **B115 Structure layer** of the guardrails platform (Scan → Classify → Dialog → **Structure**) — **Guardrails AI** output-schema validation + re-ask, run as a **standalone meshed service** (NOT a library) because guardrails-ai pins `click<=8.2.0`, which can't co-install with the Dagster/dbt/huggingface stack (`click>=8.4.2`) that produces the structured output. `POST /structure/judge-scores` validates the caller's raw LLM output against a Pydantic `JudgeScores` (3 floats in [0,1]: faithfulness/answer_relevancy/context_relevancy) and, on a schema miss, **re-asks the same judge model** (litellm→Ollama) to repair, returning `{scores, source∈guarded\|reasked\|failed, validation_passed}`. First consumer = the RAG eval judge (`weyland-dagster` `eval_scores._judge`) via a thin HTTP client (`weyland_pipeline/structure.py`, **fail-safe** to a best-effort parse if the service is down; Dagster user-code image bumped **v14→v15**). Meshed, Argo-managed, `k8s/guardrails-structure/` (image `registry.weyland.lab/guardrails-structure:v1`). [runbooks/guardrails.md](runbooks/guardrails.md). |
| nemo-guardrails (Dialog layer) | `nemo-guardrails.weyland.svc:8080` (ClusterIP, no ingress) | **B115 Dialog layer** of the guardrails platform (Scan → Classify → **Dialog** → Structure) — **NeMo Guardrails** conversational/topical control, run as a **standalone service** (its own image — NeMo's langchain/fastembed dep tree is too heavy to embed). A **FastAPI wraps the NeMo library** (`LLMRails.generate`) behind a plain OpenAI **`/v1/chat/completions`** (+ `/v1/models`, `/health`, `/ready`), because NeMo's native server wants `config_id` nested under a `guardrails` object a vanilla OpenAI client won't send. **Open WebUI** (`chat.weyland.lab`) adds it as an OpenAI connection → a guarded **`weyland-operator`** chat model appears alongside the raw (unguarded) Ollama models. Topical control lives in a strengthened **`self check input` LLM-judge rail** (blocks off-topic + jailbreak, with a custom operator refusal in `rails.co`) rather than a Colang dialog flow — that rail wouldn't fire (NeMo's finickiest feature). Verified 2026-08-03: off-topic → operator refusal, on-topic → answered, jailbreak → blocked. Meshed (reaches rogueone Ollama for the rails LLM + main model), Argo-managed, `k8s/nemo-guardrails/` (image `registry.weyland.lab/nemo-guardrails:v3`). [runbooks/guardrails.md](runbooks/guardrails.md). |
| weyland-mcp-gateway | `mcp.weyland.lab` | **B17+B19 Phase 1+2 ✅ 2026-07-29** — the MCP gateway (mesh/fleet governance): a thin **auth reverse-proxy** (Starlette + PyJWT) fronting the tool-server's `/mcp` + `/mcp-act`. Validates a Keycloak Bearer JWT (realm `weyland`, JWKS fetched in-cluster), injects `X-Forwarded-Consumer` = the token `azp` (the agent's Keycloak `client_id` = the **actor**) → `guardrail_verdicts.actor`, which the enforcing **`policy.gate`** (weyland-guard ACT hook — identity/allowlist/rate-limit; **`block` live 2026-07-29** — the operator routes acts through the gateway, so no-actor / unknown / direct acts are denied) keys on. Gotcha: `fastapi-mcp` only forwards an allow-listed header set, so the tool-server now passes `headers=["authorization","x-forwarded-consumer"]`. Per-agent Keycloak `client_credentials` clients (`tofu/keycloak/mcp-agents.tf`). **NOT** FastMCP (its proxy can't inject a derived upstream header) nor Horizon (SaaS/cloud — rejected); FastMCP held for multi-server composition, Bifrost for client-side tool aggregation. **Meshed** (own SA `weyland-mcp-gateway`) so an Istio `AuthorizationPolicy` (`k8s/istio/authz-toolserver-act.yaml`) locks the tool-server act endpoints to the gateway's SPIFFE identity — a forged direct act → `403 RBAC` (anti-spoof, 2026-07-29). [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md). |
| MCP server fleet (6) | `{grafana,trino,k8s,postgres,neo4j,datahub}-mcp.weyland.svc` | **B17+B19 Phase 3 ✅ 2026-07-29** — 6 **read-only** MCP servers exposing lab subsystems an agent can query through one protocol: **grafana** (dashboards/metrics), **trino** (lakehouse SQL, as its own `mcp` login over HTTPS since B233), **k8s** (cluster read via a `view`-bound SA), **postgres** (meshed, STRICT-mTLS), **neo4j** (graph/Cypher), **datahub** (catalog/lineage; self-built from the official PyPI pkg). **Read surfaces only** — the tool-server stays the sole actor; each enforces read-only at its own layer (`--disable-write` / `--read-only` / Ranger default-deny / Postgres READ-ONLY txns / RBAC `view`). Argo `mcp-servers`, dir `k8s/mcp-servers/`. **Composed** by `weyland-mcp-compositor` (FastMCP `create_proxy`, ~90 namespaced tools) → gateway **`/mcp-fleet`**; the **B66 operator consumes a curated FLAT subset** on its local `qwen2.5:7b` brain (~14 ops tools; the Haiku failover gets all ~95). Aggregated one hop further by Bifrost (below). **Two MCP planes:** this fleet is the shared/read-only/in-cluster plane; a second **local agent-side** plane lives in a coding agent's own `.mcp.json` (stdio, beside the agent) — **Serena** (B166 LSP→MCP code intelligence) is there by design (editing-capable + per-project + stateful), NOT in the fleet. [runbooks/mcp-fleet.md](runbooks/mcp-fleet.md), [demos/mcp-fleet.md](demos/mcp-fleet.md). |
| Bifrost (agent edge) | `bifrost.weyland.lab` | **B17+B19 Ph3b + B111 ✅ 2026-08-01** — the **coding-agent MCP front door** (`maximhq/bifrost`); **closes the MCP-gateway deliverable**. **MCP:** the `coding-agents` virtual key aggregates **299 tools** (2026-11-11: compositor fleet + Context7 / Linear / GitHub / Perplexity / Playwright / HuggingFace / Agent_Memory + **Jam's 15 read tools**, B192, OAuth `mcp:read`) into one `/mcp`, wired into **Claude Code + Codex + OpenCode** (scope-by-use, one shared VK). VK→client scoping goes through the governance API since B203 (`register_bifrost_vk_mcp.py`, by client name, live — no restart); it was a direct config.db write + restart on v1.6.7. **Prompt Repository** (241 — 89 hand-authored skill-aware + a `skills` orchestration folder, 144 corpus-derived; **+ the B175 `loop-library` folder, 11 loops published from git `knowledge-repos/loop-library` by the Dagster registrations asset `bifrost_loops_registered` — git wins**) + **Skills Repository** (583 Agent Skills — lab-ops + 52 AIDLC stages + 511 KB entries, proprietary "Method" brand scrubbed) **served as a Claude Code / Codex plugin marketplace** — the gate was a missing **`git`** binary (added to the initContainer), *not* object storage; `/api/skills/serve` exempted from Keycloak forward-auth (agents can't browser-SSO). Maxim telemetry plugin DISABLED. Reads only; acts still route gateway→`/mcp-act`. **B202 (2026-10-09): v1.6.7 → v2.2.6; B231 (2026-10-19): → v2.3.1** (digest-pinned; 2.3 evaluated on throwaway instances first, B212 — `concepts/bifrost-2-3-evaluation.md`): `/api` behind the **setup token** (dashboard auth stays off by decision), **virtual key required on inference**, `/metrics` whitelisted, CORS limited to its own origin — settings codified in `register_bifrost_client_config.py`; `config.db` now backed up nightly (`bifrost-backup`, drilled; [dr.md](dr.md)). **B203:** VK→MCP scoping through the API (`register_bifrost_vk_mcp.py`, live, no restart) and a daily `bifrost-mcp-watchdog` (03:50) alerting per MCP client that is not `healthy`; **B223** `anthropic-model-watch` (03:55) fails when the gateways (Bifrost's Anthropic key / VK model lists, the MLflow Gateway's model definitions) name an Anthropic model that is retired, retiring within 30 days, or no longer offered by `GET /v1/models` — with the repo guard `check-model-deprecations.sh` doing the same over git (runbook `model-deprecations.md`). **B217 (2026-12-29 to 2027-01-01): Bifrost is the lab's only Anthropic egress, on workload identity federation** — its key `anthropic-wif` exchanges a Keycloak JWT (client `bifrost-anthropic`, refreshed every 60 s by the pod's `anthropic-wif-token` sidecar; alert `AnthropicWIFTokenStale`) for a token of at most 600 s; LiteLLM's `anthropic/*` + `claude-haiku` and the MLflow gateway's Anthropic endpoint call Bifrost's `/anthropic` route with their own virtual keys (`realm-llm`, `mlflow-gateway`), and the model watch uses `anthropic-model-watch`. No stored Anthropic key remains ([ADR-0024](adr/0024-bifrost-is-the-only-anthropic-egress-on-workload-identity.md)). `k8s/bifrost/`, [runbooks/mcp-gateway.md](runbooks/mcp-gateway.md). |
| weyland-agent | `weyland-agent.weyland.svc:8080` · `agent.weyland.lab` | **B70 Part 3** — agentic RAG: a LangGraph loop (retrieve→grade→reflect/re-retrieve→generate, `max_attempts=2`) + **4 custom LlamaIndex retrievers** over the vector backends (native stores don't fit the bespoke collections) + **MLflow Traces** (per-step spans, `agentic-rag` experiment) — more capable than single-shot `/context/ask`. Guards via weyland-guard (fail-open); in-process bge query embedding; Ollama gen (Phase A → vLLM/LiteLLM Phase B). The LangGraph viability spike for B66. [runbooks/agentic-rag.md](runbooks/agentic-rag.md). |
| weyland-operator | `weyland-operator.weyland.svc:8080` (ClusterIP, no ingress) | **B66 ✅ 2026-07-24 · B45 incident sweep + local-primary brain 2026-08-04** — the operator lane Hermes vacated: a LangGraph ReAct agent over the tool-server read + act tools + the MCP fleet, fronted by **Telegram long-poll**, with **per-chat Postgres session memory** (`operator_sessions`) and an **app-level confirm-step** on every act (LLM can only `propose_act`; the app fires only on an explicit "yes" — 4 rails: allowlist · confirm · `act.py` fail-closed job-allowlist · tool-server `Hook.ACT`). **Brain = local `qwen2.5:7b` primary, Haiku failover** (B45 follow-up): the local model is $0, non-thinking, and tool-calls cleanly on a **curated FLAT toolset** (READ_TOOLS + ~14 ops tools — the full ~95 fleet *and* the two-stage routers both broke small-model tool selection; the routers made it emit malformed tool-calls); Haiku (LiteLLM, full 95) is a **health failover** (a fast `/api/tags` pre-check + a 60 s per-call timeout) so a rogueone/Ollama outage — or the shared 16 GB GPU saturating (e.g. on-demand llama-guard-8b resident) — degrades to paid cloud instead of going dark, steady-state Haiku spend ≈ $0 (`operator_brain_selected_total{brain,reason}`). **B45 incident sweep** (`incidents.py`): a 180 s loop reads `ALERTS{alertstate="firing"}` from Prometheus **off the critical alert path**, dedups via Postgres (`operator_incidents`), enriches each new incident (logs + pods via the fleet) and posts a proactive Telegram digest — **enrich-only** (proposals dropped); the direct Kuma/Alertmanager→Telegram paging path is untouched, so if the loop dies paging is unaffected. **Sweeps spend nothing (2026-10-02):** with `INCIDENT_SWEEP_ALLOW_PAID=false` (default) a sweep runs on the local model compiled without `delegate_to_realm` and never fails over to Haiku — it defers while an eval holds Ollama (`WeylandOperatorSweepDeferred` after 6h); the paid path had cost $12.44/14d (mostly the Realm's `wl-agentic` Haiku). Telegram chat keeps both; the switch restores them for sweeps. **Decision-model shadow (B174, 2026-10-07):** after each sweep's agent run, `decide.py` asks a decision model (TypeSafe's hosted **Jev** by default, paid from the owner's prepaid credit at about $0.0001 a sweep; Cloudflare's **Clef-flash** on rogueone `:8004` on demand) which tool to open with, and counts agreement with qwen's actual first tool (`operator_decide_shadow_total`). Evidence only, never acted on, and separate from the sweep's paid switch; `OperatorDecideShadowFailing` / `OperatorDecideSpendObserved` ([runbooks/decision-models.md](runbooks/decision-models.md)). **The MCP fleet gates readiness:** a failed fleet load retries every 30 s and `/ready` is 503 until it lands (after the 2026-10-01 stall the pod had run 31 h with 0 tools while Ready). **CI-built** since 2026-10-02 (`images.tsv`, `ship-images.sh`; pinned `requirements.in/.txt`). Guards via weyland-guard (fail-open); MLflow `operator` traces; meshed (STRICT Postgres). [flow-operator.md](diagrams/flow-operator.md) · [flow-incident-sweep.md](diagrams/flow-incident-sweep.md) · [flow-operator-brain.md](diagrams/flow-operator-brain.md) · [runbooks/operator.md](runbooks/operator.md). |
| realm-of-agents | `realm.weyland.lab` (Keycloak forward-auth since B209, 2026-10-14) · `realm-of-agents.weyland.svc:8080` (NetworkPolicy: its seven callers only) | **B17 A2A ✅ 2026-08-01** — the **Realm of Agents**: 24 corpus-backed specialists in 5 Norse-named groups (**Valhalla** eng · **Vanaheim** knowledge · **Midgard** data · **the Well** research/eval/safety · **Root** = Operator+Gná) in one multiplexed pod, realm-partitioned inside (`roster.py`=24 specs, `roles.py`=prompts, `cards.py`=A2A cards, `realms.py`=lead↔member wiring, `router.py`=Gná). **Gná** dispatches (`POST /route`); realm **leads** act on their own tools **or** `delegate_to_*` members (member-as-tool → **multi-level**: Operator → realm lead → members; delegation is a mandate + domain→realm routing) and reconcile. Every agent runs on **Claude Haiku** (`REALM_MODEL=wl-agentic` override — off the local GPU, no cold-start hangs); tools load from the **Bifrost VK** in-cluster; A2A **Agent Cards** per agent; every run+deliverable → **MLflow trace** (`realm-of-agents` experiment). Reached by the **operator** via `delegate_to_realm`, **through Bifrost's Agent Gateway since B249** (2026-11-19, [ADR-0015](adr/0015-adopt-bifrost-agent-gateway-for-the-realm.md)): A2A v1 `SendMessage`, granted to the operator's key `realm-operator` only, logged in Bifrost's Agent Logs by `contextId` (the Realm's MCP calls carry it as `x-bf-session-id`); A2A calls are free-only unless they ask for paid AND carry the gateway token Bifrost adds. **Evaluated (B253, 2026-11-20, [concepts/realm-evaluation.md](concepts/realm-evaluation.md), [ADR-0016](adr/0016-simplify-the-realm-on-the-free-lane.md)):** on the free lane delegation adds nothing for 3.6x the tokens and one generalist beats the specialists; Gná no longer routes to herself; `POST /eval/run` runs the three arms free-only. Resilient — a failed member becomes a note the lead reconciles, never a crashed route. **A2A-conformant (2026-08-02):** JSON-RPC `message/send` binding (`/a2a`), spec-valid Agent Cards, request-derived `https` card URLs (`--proxy-headers`) + CORS, fronted at `realm.weyland.lab` (wildcard TLS, no forward-auth — programmatic API). Debug UI = the **A2A Inspector** at `inspector.weyland.lab` (`k8s/a2a-inspector/`, Argo-managed), adopted in a bake-off over **a2a-ui** / LangGraph **Studio** / **Agent Chat UI** (the latter two need a LangGraph Server). The show-off **Realm Console** (live god-map + inline execution-trace tree + streamed answer, served by the pod at `realm.weyland.lab/` and driven by the `/route/stream` SSE) is **built**. `k8s/realm-of-agents/`, [demos/realm-of-agents.md](demos/realm-of-agents.md) · [concepts/realm-of-agents.md](concepts/realm-of-agents.md). |
| Postgres + pgvector | `weyland-postgres.weyland.svc:5432` | `rag_documents`/`rag_chunks` (vector **768-dim**, bge-base — B74) + `eval_*` tables. In-cluster only. |
| Qdrant | `mother:30083` (HTTP), `:30084` (gRPC) | vector store, collection `weyland_chunks`. |
| Weaviate | `mother:30087` (gRPC 50051) | vector store, class `WeylandChunk`. |
| Neo4j | `mother:30085` (HTTP), `:30086` (Bolt) | graph + vector index (GraphRAG foundation), APOC + **GDS** (PageRank/Louvain). B37 **AIDLC `:Entry` graph** (`RELATED_TO`/`SURFACES_AT`/`TAGGED`/`IN_VERTICAL` from frontmatter). |
| NeoDash | `mother:30088` | Neo4j dashboard/viz UI (free Bloom-alternative; browser connects to Bolt `:30086`). `k8s/neodash.yaml`. |
| Dagster | `dagster.weyland.lab` (3 pods) | ingestion job + eval jobs (`weyland_eval_job`, `weyland_eval_score_job`) + **model-catalog job** (`weyland_catalog_schedule`, 6h → `model_catalog` table) + **AIDLC-KB ingest** (`weyland_aidlc_kb_job`, on-demand → MinIO `aidlc-kb` → 4 backends + frontmatter graph, B37). |
| LiteLLM model gateway | `mother:30400`, `litellm.weyland.lab` | **B111 use-case ROUTER** — 14 `wl-*` aliases (`wl-agentic`/`coding`/`rag`/`reason`/`judge`/`judge-oss`/`local`/`default`/`speed`/`search`/`big-oss`/`tts`/`private-rag`/`private-reason`), each a primary + server-side **fallback chain** over the provider fleet; OpenAI-compatible. **B17 (2026-08-01): the hosted lanes egress THROUGH Bifrost** (LiteLLM→Bifrost→provider) → provider cost/tokens/latency + per-VK (`realm-llm`) land in Bifrost's Observability; the **local ollama** lanes (`wl-rag`/`wl-reason`/`wl-judge`) stay direct to rogueone but are local-FIRST (they fall back to hosted). **B234 (2026-10-30):** the **private lanes** `wl-private-rag`/`wl-private-reason` reach only allowlisted LAN Ollama with NO fallback (fail closed; CI guard `check-private-lanes.py`), and **per-app virtual keys** (scoped aliases, own usage, isolated revocation; first `ojay-floyd`) live in the `litellm` DB on core Postgres — LiteLLM is now **stateful + meshed** (STRICT-mTLS Postgres), DR via the core `pg_dumpall`. Human-gated off-LAN egress (valve) + spend alerts. Map [llm-routing-map.html](llm-routing-map.html); [runbooks/model-gateway.md](runbooks/model-gateway.md). |
| **Kokoro** (B111 TTS) | `kokoro.weyland.lab` · `kokoro.weyland.svc:8880` | **B111 media lane** — self-hosted OpenAI-compatible TTS (Kokoro-FastAPI, Apache-2.0, ~82M model, CPU-only), `/v1/audio/speech`, **$0 primary** for the media lane (image=Runware, tts=Kokoro/ElevenLabs-deferred, video=Runway). Fronted by **Bifrost** as a custom provider (`kokoro/kokoro`) + the **`wl-tts` LiteLLM route** (primary Kokoro → ElevenLabs fallback). Web player UI (forward-auth), Argo-managed. `k8s/kokoro/`. |
| Open WebUI | `chat.weyland.lab` | browser voice/chat -> Ollama (chat) + whisper (STT). **B115:** also surfaces a guarded **`weyland-operator`** lane (an OpenAI connection to `nemo-guardrails`, the Dialog layer) alongside the raw Ollama models. **B116 (2026-11-12, v0.12.5):** curated workspace — tool servers `agent-memory` (`/mcp-memory`) and `lab-fleet` (`/mcp-fleet`, 13 read-only status tools), both as the signed-in person; presets **Lab Recall** (default) and **Lab Status**; default context 16384; definition + drift check `scripts/open_webui_curate.py`. |
| n8n | `n8n.weyland.lab` | workflow automation. **Live: `alert-to-linear` (U14, 2026-11-04)** — Alertmanager receiver `linear-incidents` posts every critical alert to the in-cluster webhook `/webhook/alertmanager-incident`; the workflow opens one Linear incident per alert fingerprint (label `incident`, Urgent), closes it on resolve, reopens it on a re-fire within 24 h. Telegram stays the pager. NetworkPolicy admits Traefik + Alertmanager only. [runbooks/alert-to-linear.md](runbooks/alert-to-linear.md), design §10i. The old Obsidian ingest is retired (-> Dagster). |
| GlitchTip | `glitchtip.weyland.lab` | **B51** error tracking (Sentry-SDK-compatible; web + worker + Valkey, meshed Postgres). tool-server + Dagster push errors via the Sentry SDK; issues → Port `glitchtip_issue` via webhook. Sibling alerting: **Loki ruler** LogQL rules → Alertmanager→Telegram (one pipeline for metric + log alerts). [runbooks/glitchtip.md](runbooks/glitchtip.md). |
| Langfuse | `langfuse.weyland.lab` | **B103** LLM observability (v4.95.0 self-hosted, on the v4 data model: `events_only`, every write and read on the `events` tables, B276 2026-12-26; **web + worker only** — REUSES data-mesh ClickHouse (`langfuse` DB), Valkey, MinIO + weyland-postgres, so the marginal cost is just the two stateless pods). LiteLLM's `langfuse_otel` callback (OpenTelemetry) emits traces (model/tokens/latency/per-VK) into the `platform` project, stacking with the Prometheus cost callback. **Prompt federation LIVE** (Phase 1+2, 2026-08-10): Bifrost = SoT, `sync_prompts.py` mirrors 269 prompts here + to MLflow and tool-server/operator/agent tag every trace with its prompt version; **Phase 2** made the sync **bidirectional** (native Langfuse/MLflow edits reconcile back to Bifrost, loop-safe via `synced-from-bifrost` stamps) and **automatic** (the `prompt_federation_synced` asset in the Dagster `registrations` group) — [runbooks/prompt-federation.md](runbooks/prompt-federation.md). **Session grouping LIVE** (2026-08-11): the 4 AI surfaces tag traces with a `session_id` (tool-server/operator/agent via `propagate_attributes`; realm via a langchain CallbackHandler + contextvar through delegation) → Langfuse **Sessions** shows a whole chat / agent-run / dispatch as one timeline — [demos/langfuse-sessions.md](demos/langfuse-sessions.md). **Online-evals LIVE** (2026-08-11): 9 **native** evaluators (7 from Langfuse's managed set + custom `citation`/`refusal`; since B272 all 9 are project evaluators whose definitions live in git, `langfuse_evaluators.json`) created via `/api/public/v2/evaluators` + `/api/public/v2/evaluation-rules`, scoring `rag-generate` per-trace on `wl-judge-oss` ($0); eval-fixture **SSOT = git** `eval_sets/` → `weyland-golden`/`weyland-regression` Datasets; `human_quality` annotation queue — all codified as Dagster `registrations` assets (DB-reset-durable) — [demos/langfuse-evaluation.md](demos/langfuse-evaluation.md). [runbooks/langfuse.md](runbooks/langfuse.md). |
| OpenCost | `opencost.weyland.lab` | **B55** k8s cost allocation (CNCF). Reads the existing Prometheus; **custom on-prem pricing** (bare-metal MS-A2, no cloud bill) → ~$48/mo box, k3s slice ~$15/mo. Feeds the Port **Cloud Cost** category: `cost` blueprint (Claude $200 + infra $48 + LiteLLM $0 ≈ $248/mo) + a Cost dashboard; OpenCost in the Launcher for live detail. [runbooks/opencost.md](runbooks/opencost.md). |
| Woodpecker CI | `woodpecker.weyland.lab` · `192.168.1.243:30980` (CLI/REST) · `:30900` (agent gRPC) | **Per-lane runs (B224, 2026-10-18):** `select-fixtures.sh --plan` narrows a golden-path change to the fixture lanes that test it (`FIXTURE_LANES`, each step gated on its own key) — a one-path change runs ~25 steps, not 69. **B56** CI/CD, now a **shared build farm running a mixed fleet** on one server (**B57b**), routed by the built-in `backend` agent label. **Two backends, chosen per workload:** weyland's own jobs use `backend: kubernetes` (steps = cluster pods — needed to build/deploy the weyland apps into k3s); **STUD.io's jobs use `backend: local`** (steps run on **rogueone's host shell + native docker**) because that CI needs the real Go/Node/pyenv/Playwright toolchain + `docker exec studio_db`, which a throwaway k8s step-pod doesn't carry. One server hosting both beats standing up a 2nd Woodpecker (STUD.io's own local server + GH-Actions runners were **retired**); the label keeps the lanes from cross-scheduling (an UNLABELED v3.17 workflow can grab ANY agent). **Off-cluster bridge = two LAN NodePorts:** `:30900` gRPC (`woodpecker-grpc-lan`, how rogueone's 4 local agents register; trust = `WOODPECKER_AGENT_SECRET`) and `:30980` HTTP (`woodpecker-http-lan`, for `woodpecker-cli` — the public URL is behind `traefik-forward-auth`, which 302s Bearer API calls, so the CLI can't use it; the NodePort bypasses Traefik, trust = PAT). GitHub OAuth; LAN-only → manual/CLI/cron triggers (no push-webhook). STUD.io's 3 workflows (main · plugin-scanner · roadie) run green end-to-end (2026-08-17). **The `kubernetes` lane runs the weyland image CI→CD (B57a, DONE 2026-08-18):** builds the weyland-built images via a persistent `buildkitd` Deployment → pushes `git-<sha>` to `registry.weyland.lab` → opens a tag-bump PR → you merge → **Argo** deploys (nightly 01:00 NY cron + manual; **git-as-seam** — CI never calls `argocd sync`). buildkitd (not build-in-step-pod) because daemonless BuildKit couldn't do its mounts in an ephemeral step pod on k3s. **CI reliability signal (B63, DONE 2026-08-19):** each run's terminal status POSTs to Port's `ci_pipeline` blueprint (id `repo-number`) → a `weyland_ci_reliability` dashboard (status pie + counters + runs table) — the weyland reliability view Port's stock **GitHub-Actions-only** DORA boards can't give. The notify step differs by backend: weyland-lab's `finish` workflow reads the pipeline's true status from Woodpecker's API (`scripts/ci/pipeline-status.sh`; since B200, because a workflow's `$CI_PIPELINE_STATUS` sees only itself); STUD.io (3 parallel workflows) needs **two status-gated steps that hardcode the status** and `depends_on` every prior step (the env var is empty mid-pipeline, and a notify step without `depends_on` fires a false green before later steps fail). **The hand-off is now closed end-to-end (B135/B131, 2026-08-22/23):** `scripts/ship-images.sh` merges the tag-bump PR under a three-condition gate (same-repo · CI-authored · tags-only diff), syncs only the affected Argo apps, and verifies **every** bumped image is live on a probe-backed workload; `pr-staleness-check` and `cron-freshness-check` alert when a PR sits or a cron stops, and `port-pr-reconcile` (B144) reaps the Port PR entities the ship loop leaves behind — the Ocean integration fetches only OPEN PRs, so a closed one's entity survives forever claiming `status: open` and inflates two DORA scorecards. **B88 (2026-08-28) replaced the one hardcoded test step with per-language LANES:** `cd services/weyland-guard && pytest` named ONE service by path, so a suite added anywhere else was never executed and sat green by absence — the same absence-as-success class, located in the test harness itself. Now **6 test lanes across 9 languages** (`scripts/run-lang-tests.sh`) + **3 scan lanes** (`scripts/run-lang-scan.sh`) + a **`rego-policies`** step + **2 integration lanes** (B88 #2, the first tier above unit — they black-box the LIVE deployed services in-cluster, asserting a request actually crosses a service boundary and returns correctly, three-outcome exit codes): `guard-blackbox.sh` POSTs real payloads to weyland-guard and asserts the deterministic enforcing verdict — an actorless act is BLOCKED by policy.gate — plus the route/pipeline contract on the model hooks (which ship SHADOW, so a specific model verdict is never asserted), closing the app.py HTTP layer that was un-importable in the unit lane at 0%; `datahub-redpanda-blackbox.sh` asserts DataHub is actually consuming from the Redpanda it was repointed onto (MAE/MCE consumer groups Stable + the topic spine present) — a check the UI cannot make, since DataHub serves its catalog from Postgres+OpenSearch and a severed event bus is invisible there. Each in a pinned image. Every lane ships a hello-world fixture under `tests/lang/` so a language with no production code yet (Go, Rust) still executes a real test, and `--self-check` runs each fixture's deliberately-failing test to prove the runner propagates failure — a lane never seen failing is not a lane. Exit codes are not interchangeable: **1** = a real project failed, **2** = the lane could not run. Each test lane also runs a **coverage RATCHET** (`scripts/coverage-ratchet.sh`) — per-project line coverage vs a committed baseline (`tests/lang/coverage-baseline.tsv`), failing only on a regression, not against an 80% floor (which would fail the mostly-fixture lanes). A critical-code pass took weyland-guard 74%→80% (the `policy.gate` act-allowlist) and Flink health-job 9.8%→33% (extracted the running-mean arithmetic); shell is excluded by design (kcov absent from Alpine + line-coverage of a decision-asserting orchestrator measures little). It also found that **`kubeconform` SKIPS Gatekeeper CRDs**, so no Rego in this repo had ever been validated, and that `git` was missing from `bats/bats:latest` — leaving the DORA `commit_iso` tests red in CI since they landed (the second silent red on that step for a missing tool). The pipeline grew a `shell-tests` step (**310 bats**, up from 62 at B135) and its change detection was found to have **never worked** — a shallow clone made `git diff` fail, `2>/dev/null` ate it, and the failure read as "changed". See §10b for the full decision matrix and the bug class. **B152 (2026-09-06) audited the pipeline for whole test CATEGORIES B88 missed and built the applicable ones:** an **architecture** lane (`import-linter` static-AST contracts enforcing the dagster-free-leaf + leaf<factory boundaries — runs in the slim lane where they matter), **property-based** + **fuzz** suites (hypothesis) on the pure leaves, an on-demand **mutation** harness (`run-mutation.sh`, `_collect` 5/5 killed), and `check-verdict-sync.sh` (repo-guards) for the duplicated guard↔tool-server wire contract; **contract + AOP were found already covered**, and load + fixture-only languages documented N/A ([concepts/ci-test-categories-audit.md](concepts/ci-test-categories-audit.md)). **Parallel since B200 (2026-11-18/19):** the weyland-lab pipeline is 10 workflows in `.woodpecker/` across two agent pools (mother: platform, deliver, finish; timberback: the sample-app lanes and three golden-path shards), so a full run takes ~18 min instead of ~100; design in §10m. [runbooks/woodpecker.md](runbooks/woodpecker.md) · [diagrams/flow-ci-workflows.md](diagrams/flow-ci-workflows.md) · [diagrams/flow-woodpecker-studio-ci.md](diagrams/flow-woodpecker-studio-ci.md) · [demos/woodpecker-studio-ci.md](demos/woodpecker-studio-ci.md) · [diagrams/flow-weyland-image-ci.md](diagrams/flow-weyland-image-ci.md) · [demos/weyland-image-ci.md](demos/weyland-image-ci.md) · [diagrams/flow-ci-reliability-signal.md](diagrams/flow-ci-reliability-signal.md) · [demos/ci-reliability-signal.md](demos/ci-reliability-signal.md). **State (B201, 2026-10-05):** one SQLite file (`woodpecker.sqlite`, WAL) on PVC `data-woodpecker-server-0` — users, repos, CI secrets, the nightly cron, history, step logs; a **one-connection pool** (`WOODPECKER_DATABASE_MAX_CONNECTIONS=1`) ended the `database is locked` → `task expired` kills at cron start (recreated 3× on demand, 0 locks); Loki alerts `WoodpeckerDatabaseLocked`/`WoodpeckerTaskExpired`; nightly `woodpecker-backup` 23:50 (drilled) — moving the store to Postgres is held in reserve if locks return during the 7-night soak (it would also make CI depend on Postgres). |
| Argo CD | `argocd.weyland.lab` | **B58 (IaC, k8s lane)** GitOps CD — reconciles the k8s layer from the public repo (pull-based → LAN-safe). app-of-apps root + **87 apps onboarded** (2026-09-28 — headlamp adopted; grew 28 → 48 → 59 → 78 → 79 as the data-mesh, code-quality, istio, monitoring-extras, loose-root and golden-paths sets came under GitOps). Deploy flow is now **push to git → Argo reconciles** (rsync retired). Chosen over Flux (UI). [runbooks/argocd.md](runbooks/argocd.md). |
| OpenTofu | (CLI on rogueone) | **B58 (IaC, non-k8s lane)** Terraform-fork for what Argo can't reconcile — SaaS + Proxmox. **State in MinIO** (`s3.weyland.lab/tofu-state`). Codified across three lanes, all brownfield CLI-imported to a no-op plan: **`tofu/port/`** — **21 blueprints · 8 scorecards (44 rules) · 4 integrations · 1 action** (B137, 2026-08-25); **`tofu/proxmox/`** — all 3 guests (mother's passthrough disk frozen via `ignore_changes`); **`tofu/github/`** — the weyland-lab repo. **Port ENTITIES are deliberately NOT codified and never will be** — B60 split schema (tofu, drift-checked) from data (MCP + the integrations, free to evolve), and B137 finally executed the `state rm` that decision implied: 64 `port_entity.component` resources had sat in state for weeks making **every** `tofu plan` report `0 to add, 64 to change`, which is a drift check that can detect nothing. **A clean plan is not coverage** — plan only sees resources tofu knows about, so a blueprint created in Port's UI is invisible to it; `scripts/check-port-iac-coverage.sh` (CI step `port-iac-coverage`) asks the inverse question and is what actually guards the lane. DNS is N/A (CoreDNS is a k8s ConfigMap, Argo's domain). [runbooks/opentofu.md](runbooks/opentofu.md) · [diagrams/flow-port-iac-coverage.md](diagrams/flow-port-iac-coverage.md) · [demos/port-iac-coverage.md](demos/port-iac-coverage.md). |
| Prometheus + Grafana | `grafana.weyland.lab` (ns `monitoring`) | observability (cluster/node/pod dashboards). |
| MinIO | `s3.weyland.lab` (S3), Filestash `files.weyland.lab` (ns `minio`) | object storage (8 TB USB -> mother). |
| APISIX | `mother:30090` (gateway, API/data plane), `apisix.weyland.lab` (dashboard, Keycloak SSO) | **Active API/data-plane gateway** — live routes front the tool-server `/context` + `/pipeline` and the qdrant/weaviate/neo4j backends (the API-client front door; browsers go via Traefik instead). Gateway itself is API-auth'd, not Keycloak. |
| Headlamp | `headlamp.weyland.lab` | Kubernetes UI. |
| weyland IDP (B3) | — (retired) | **RETIRED 2026-06-22 (B59)** — Backstage torn down: app + 12 `backstage_plugin_*` DBs + `weyland_idp` role + the `weyland_techdocs_job` Dagster asset + MinIO `techdocs` bucket, all removed. Replaced by **Port.io** (catalog parity — domain/systems/components/resources/APIs + live `k8s_workload` links, codified in `tofu/port/`) + **`docs.weyland.lab`** (MkDocs Material — browsable + searchable, Mermaid renders, closing B40). |
| **Port.io** (IDP replacement) | `app.port.io` (SaaS, EU org `org_KyCTEN4PVUv1D3TM`) | Internal Developer Platform — zero-maintenance SaaS; **replaced Backstage (retired 2026-06-22, B59)**. **Live integrations:** K8s catalog (`weyland-cluster` — **a real on-prem Ocean k8s exporter**, 13 mapped kinds, feeding `k8s_workload` / `k8s_pod` / `k8s_namespace` / `k8s_node` / `k8s_replicaSet` / `k8s_cluster` + the two `istio_*` blueprints), Istio (Gateway/VirtualService CRDs), GitHub exporter (`github-weyland`, 6 repos), **Linear** (roadmap — status tracking; issues/teams/labels), **Unleash** webhook (`feature_flag` blueprint — OSS feature flags, `unleash.weyland.lab`, [runbooks/unleash.md](runbooks/unleash.md)), **Code-quality suite** webhooks (`code_quality` + `security_scan` + `code_hotspot` blueprints → a **Code Health** dashboard — the weekly 22-tool `code-scan-suite` + `sonar-scan` CronJobs + code-maat hotspots, [runbooks/code-quality.md](runbooks/code-quality.md)). **Port = launcher/catalog, not a status board:** the `endpoint` blueprint (31 entities) + a **Launcher** dashboard give one-click access to every UI/API; the `uptime_monitor` flow was **retired** (status went stale event-only) — **Uptime Kuma** (`kuma.weyland.lab`, 37 monitors, Telegram paging) is the live status board. In-cluster: **port-agent** (ns `port-agent`) runs Port actions; the k8s catalog is fed by **`weyland-cluster-port-k8s-exporter`** (ns `port-k8s-exporter`, Helm chart 0.3.28 / app 0.7.4). **CORRECTED 2026-08-25 (B137):** this row previously claimed twice that "no standalone k8s-exporter is deployed" and that the links were MCP-maintained. Both were false, and the reasoning behind them was wrong in a specific way worth keeping: the inference was *Port is SaaS + the lab is LAN-only ⇒ nothing can scrape the cluster*. The exporter runs **on-prem and pushes OUTBOUND**, so inbound unreachability was never the constraint. The exporter's mapping is codified in `tofu/port/b137_integrations.tf`; **the exporter's own deployment is not in git at all** — no manifest, no Argo app, no `applications.yaml` entry — which is **B145**. **Roadmap split:** `docs/backlog.md` = design/rationale (git, ordered source); **Linear** (`emangini` workspace, projects Weyland Lab/Stud.IO/Service Transformation) = task status; Claude updates Linear via MCP ad-hoc (no auto-sync); Port ingests Linear for catalog tracking. **Categories wired (all of B43):** Kubernetes, Istio, GitHub, Incident Mgmt (Kuma), Project Mgmt (Linear), Feature Mgmt (Unleash), Code Quality (registry-driven scan-suite + SonarQube + code-maat), **Cloud Cost (OpenCost, B55), CI/CD (Woodpecker, B56), Error Tracking (GlitchTip, B51)**. **Deploy/IaC:** Argo CD GitOps + OpenTofu (B58) codify the platform. **Catalog parity DONE (B59):** the Backstage catalog is mirrored into Port (domain/systems/components/resources/APIs + live `k8s_workload` links, codified in `tofu/port/catalog.tf`); **Backstage retired 2026-06-22**, docs now at `docs.weyland.lab` (standalone MkDocs Material). **B60 buildout (2026-06-24):** sidebar audited + pruned (9 redundant stock scorecards, the empty AI-Adoption dashboard, a dead Slack automation); **6 `service` entities** (all your repos) owned by **Weyland Team**; `production_readiness` scorecard **customized for a public lab** (B61); **`ai_session` "AI-Dev Usage" data product** (B62 — Claude Code telemetry via a B37-pattern Dagster pipeline: rogueone producer → MinIO → `ai_session_ingest`). **Decision (revised 2026-07-02): Port can now "do" too.** The LAN-reach blocker is solved — the self-hosted **port-agent** (outbound polling) claims Port action runs and forwards them to an in-cluster **store-scaler**; first self-service action "Scale data-mesh store" is live (see the *Port actions → cluster* row + [runbooks/port-agent-easy-button.md](runbooks/port-agent-easy-button.md)). Hermes stays the conversational/ops "do" layer; Port actions are the click-a-button lane for a fixed set of cluster ops. |
| **Keycloak** (B1.1 — IdP / SSO) | `keycloak.weyland.lab` · `auth.weyland.lab` | **Central identity** — replaced the scattered dev-password logins (2026-06-24). k8s + meshed Postgres, `weyland` realm; realm + OIDC clients codified in `tofu/keycloak/`. **Every browser UI is behind it** (extended 2026-06-25): OIDC native (Grafana, GlitchTip, Open WebUI — true single login) + **forward-auth** via `traefik-forward-auth` (`auth.weyland.lab`) for everything else (MLflow, Kiali, filestash, Nessie, lakeFS, Unleash, SonarQube, Uptime-Kuma, Dagster, LiteLLM, docs-site, APISIX-dashboard, OpenCost, n8n, Woodpecker, Argo CD, Headlamp; cookie domain `weyland.lab`, single logout `/_oauth/logout`). Forward-auth gates *access* but keeps each app's own login (double-login on own-login apps). **NOT gated by design** (API-auth, not browser SSO): the S3 API, the data backends (qdrant/weaviate/neo4j NodePorts), and the APISIX gateway. Gotchas: Python OIDC apps need a combined CA bundle (system + mkcert root) for the back-channel; cross-ns Traefik middleware refs are blocked (local Middleware per ns); in-cluster pods reach `*.weyland.lab` via the `coredns-custom` forward; GlitchTip's allauth fought it → SSO via a DB-precreated social link (see memory). |
| **Data mesh — L1 storage** (B1.2) | `nessie.weyland.lab` · `lakefs.weyland.lab` | **Lakehouse storage foundation** (2026-06-25), ns `data-mesh`. **Nessie** = Iceberg catalog + git-branch table versioning (Postgres `nessie`, warehouse = MinIO `warehouse`, Iceberg REST `/iceberg`). **lakeFS** = git-style versioning for file/dataset products (Postgres `lakefs`, blockstore = MinIO `lakefs`). Both meshed to STRICT Postgres; forward-auth UIs, but pipelines/CLI hit the in-cluster svc directly (forward-auth is browser-only). Iceberg itself = the table format (no service; lands with Trino/Dagster writes). `k8s/data-mesh/`. Gotcha: Nessie STATIC S3 creds = flat URN ref + hyphen-free secret name — see memory `data-mesh-b1.2-storage`. |
| **Superset** (B65 Tier-2 #3) | `superset.weyland.lab` | **BI / SQL exploration** — Helm 0.17.2 / Superset 6.1.0, ns `data-mesh`. Keycloak OIDC (native, not forward-auth). Shared Valkey cache (Celery broker + results). Connected to: Trino (primary query engine), 11 Postgres databases, TimescaleDB. 48 datasets + charts + "Weyland Platform Overview" dashboard. DataHub native source ingestion. `k8s/superset/`. See [runbooks/superset.md](runbooks/superset.md). |
| **Valkey** (shared cache) | `valkey.data-mesh.svc:6379` | BSD open-source Redis fork (post-2024 SSPL relicense). Shared data-mesh cache — Superset Celery broker + results backend. Ephemeral (no persistence); Feast's online store lives here too, so `feast_online_store_sensor` refills it after a restart (2026-12-22). RESP-compatible (DataGrip "Redis" datasource at the `valkey-lan` NodePort `192.168.1.243:30379`, rogueone only). `k8s/data-mesh/valkey.yaml`. |
| **TimescaleDB** (B65 Tier-2 #4) | `timescaledb.data-mesh.svc:5432` | **Time-series** Postgres extension (`timescale/timescaledb-ha:pg16`), ns `data-mesh`. db `timeseries`. 5 hypertables fed hourly by Dagster `weyland_timeseries_job`: `eval_scores_ts` ← eval_scores, `guardrail_verdicts_ts` ← guardrail_verdicts, `dagster_run_durations` ← Dagster runs, `unleash_feature_metrics` ← client_metrics_env, `datahub_ingestion_runs` ← DataHub GMS GraphQL. **+ 8 `who_gho_*` dataset hypertables** (WHO GHO country/year, hydrated 2026-07-01 by `datasets_health_timescaledb_load`; time axis derived from `TimeDim`/year; Last.fm skipped — no per-listen timestamps). Grafana datasource + Superset 10 charts. DataHub `emit_timescaledb`. `k8s/data-mesh/timescaledb.yaml`. See [runbooks/timescaledb.md](runbooks/timescaledb.md). |
| **MySQL** (B65 Tier-2 #5) | `mysql.data-mesh.svc:3306` | **Health** datasets, ns `data-mesh`. **Hydrated 2026-07-01** from silver Parquet by `datasets_health_mysql_load` — **6 databases** (grid `MySQL=Y`): `nhanes` (biomarkers), `big_five` (OCEAN personality), `who_gho` (population health), `cdc_physical_activity`, `brfss` (health behaviors), `nhis` — **32 tables** (dataset→db, parquet file→table). `k8s/data-mesh/mysql.yaml`. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md). **UNMESHED since 2026-10-17 (B219):** MySQL is a SERVER-FIRST protocol (the server greets before the client speaks), and a PERMISSIVE Istio sidecar's inbound listener waits for client bytes to tell mTLS from plaintext — so the `mysql-lan` NodePort (`:30306`) hung and never worked until the NodePort watcher's first probe found it. Meshed callers (Dagster, JupyterHub) reach it in plaintext; the password is the gate, as for Cassandra/CockroachDB. |
| **MusicBrainz Postgres** (B65 Tier-2 #6) | `musicbrainz-postgres.data-mesh.svc:5432` | Grid **Postgres** cell (MusicBrainz only). Dedicated **`postgres:18`**, ns `data-mesh`, db `musicbrainz_db` / schema `musicbrainz`. **Loaded 2026-07-01** with the **full native `mbdump`** (2.9M artists / 39.3M recordings / 1.1M links) via **musicbrainz-docker's** importer as a k8s Job (`recreatedb.sh -fetch`), NOT stale mbslave. Isolated from core weyland Postgres. `k8s/data-mesh/musicbrainz-postgres.yaml`. See [runbooks/musicbrainz-postgres.md](runbooks/musicbrainz-postgres.md). |
| **MongoDB** (B65 Tier-2 #7) | `mongodb.data-mesh.svc:27017` | Grid **MongoDB** cell — document store. Always-on `mongo:8`, ns `data-mesh`, authSource `admin`. **Loaded 2026-07-02**: `who_gho` (8 collections) + `open_food_facts` (4.5M docs) from silver Parquet by `datasets_health_mongodb_load` (temp-file + 20k batches — memory-safe after a whole-file OOM), **plus aidlc-kb** (511 frontmatter docs, `aidlc_kb_mongo`) so the methodology is queryable by frontmatter. DataHub native Mongo source. `k8s/data-mesh/mongodb.yaml`. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md). |
| **CockroachDB** (B65 Tier-2 #8) | `cockroachdb.data-mesh.svc:26257` | Grid **CockroachDB** cell — distributed SQL. Single-node **insecure** `cockroach:v24.2.4`, ns `data-mesh`; Admin UI `cockroachdb.weyland.lab` (Keycloak forward-auth). **Loaded 2026-07-02**: `brfss` (6 tables, ~3M rows) + `nhis` (db per dataset, pg-wire `to_sql`) by `datasets_health_cockroachdb_load`. Uses the **`cockroachdb://` dialect** (plain pg dialect can't parse Cockroach's version string). DataHub native source. Single-node = no real geo-partitioning (aspirational). `k8s/data-mesh/cockroachdb.yaml`. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md). |
| **Cassandra** (B65 Tier-2 #9) | `cassandra.data-mesh.svc:9042` | Grid **Cassandra** cell — wide-column store. Single-node `cassandra:5.0` StatefulSet, ns `data-mesh` (3G heap / 6Gi limit — the JVM store; mother bumped 44→50Gi to fit it, reclaimed from the shelved openclaw VM). **Loaded 2026-07-02**, keyspace per domain: `datasets_music` (uci_year_prediction, **lastfm ~17M rows** partition=`user_id`) + `datasets_health` (big_five partition=`country`, who_gho 8 tables partition=`spatialdim`) by `datasets_{music,health}_cassandra_load`. Query-first modeling: partition = a natural column + synthetic `row_id uuid` clustering (nothing collides); empty/null partition values → `__UNKNOWN__` sentinel (Cassandra forbids empty partition keys). DataHub native `cassandra` source (table-level profiling, **lastfm excluded** — a `COUNT` is a full scan). `k8s/data-mesh/cassandra.yaml`. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md). |
| **ClickHouse** (B65 Tier-2 #10) | `clickhouse.data-mesh.svc:8123` (HTTP) / `:9000` (native) · `clickhouse.weyland.lab/play` | Grid **ClickHouse** cell — columnar OLAP. Single-node `clickhouse:26.8` (LTS; 24.8 until B272, 2026-12-22), ns `data-mesh` (8Gi limit — OFF's 211-col ingest OOM'd at 4Gi). **Loaded 2026-07-02**, db per domain: `datasets_music` (fma_tracks, uci, musicbrainz **HF-subset**, lp_musiccaps, audioset) + `datasets_health` (usda_fooddata — ~30 tables incl. `food_nutrient` 26.8M, open_food_facts) via `datasets_{music,health}_clickhouse_load`. **Native `s3()` ingest:** ClickHouse reads the parquet straight from the lakeFS S3 gateway (`CREATE TABLE … MergeTree ORDER BY tuple() AS SELECT * FROM s3(…, Parquet)`, schema inferred, columnar-fast — no Python row loop; the anti-Cassandra). `/play` web UI at `clickhouse.weyland.lab` (Keycloak forward-auth). **Auth gotcha:** DataHub's clickhouse-sqlalchemy can't do no-auth → gave `default` a password via a `users.d` Secret; IntelliJ needs `databaseTerm=schema`; skip-null-type-columns + memory bump were needed for OFF/usda. `k8s/data-mesh/clickhouse.yaml`. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md). |
| **Port actions → cluster** (port-agent + store-scaler, 2026-07-02) | `port-agent` ns · `store-scaler.data-mesh.svc` | Execution path so a **Port self-service action can act on the cluster** despite LAN-only (Port cloud can't reach inbound). **port-agent** (Helm `port-labs/port-agent`, outbound-only, **POLLING** streamer) claims runs from Port → POSTs to **store-scaler** (FastAPI, least-priv SA → `deployments/scale`). First action: "Scale data-mesh store" (wake/sleep the idle Tier-2 stores). **Reusable** for any future Port→cluster button (restart a svc, kick a job). Gotcha chain (EU org → `api.port.io`, **ORG** creds not Personal, action needs a templated `body`) in [runbooks/port-agent-easy-button.md](runbooks/port-agent-easy-button.md). **Sleep-feature PARKED:** Argo selfHeal reverts `replicas:0` → button non-sticky pending a `/spec/replicas` carve-out; the execution plumbing is the keeper. `k8s/port-agent/` + `services/store-scaler/`. |
| MLflow (B10+B16; **v3.16.1** since B215, 2026-10-17 — the SSRF fix; upgrades migrate the DB, so roll back by restore; **image `weyland-mlflow`** since B227, 2026-10-24: its drivers and gateway extras baked from the pod's frozen `pip freeze`, nothing installed on start, CI-built and scanned) | `mlflow.weyland.lab` | Experiment tracking + model registry. **Postgres** backend store + **MinIO** `mlflow` artifact bucket. Meshed (STRICT Postgres); **Keycloak SSO** (forward-auth, B1.1) + a **LAN NodePort `192.168.1.243:30500`** (`mlflow-lan`, `externalTrafficPolicy: Local`, iptables-pinned to rogueone) so the **external Ray worker** can log runs + register models. `k8s/mlflow/`. **Two-plane note:** metadata (params/metrics/registry) goes via the server; big model **artifacts upload direct to MinIO** (experiment `artifact_location=s3://…`) — the `--serve-artifacts` proxy times a multi-GB `model.pkl` out through the 1Gi pod. **B100 GenAI buildout:** per-step **Traces** across the live serving surfaces (`agentic-rag` · `operator` · `tool-server-rag`) + a **Prompt Registry** (4 versioned, hot-swappable prompts, `mlflow.genai` namespace) — [runbooks/mlflow.md](runbooks/mlflow.md). **B100 P4: built-in AI Gateway** — a governed OpenAI-compat front door over **18 endpoints** (6 local + 9 hosted + 2 small local + 1 judge) with LLM-judge **guardrails** (Safety/PII, fail-closed; one judge, `qwen3:14b`, since B215/B222 — `qwen2.5:7b` failed held-out tests) + a **$10/mo GLOBAL budget**; fully codified + self-healing in `scripts/register_gateway_endpoints.py` (via the `:30500` NodePort), enabled by `mlflow[gateway]` extras. [runbooks/mlflow-gateway.md](runbooks/mlflow-gateway.md). See remote-training below. |
| **Container registry** (2026-07-06) | `registry.weyland.lab` | **MinIO-backed OCI registry** (`distribution/registry`, blobs in MinIO `registry` bucket → stateless, no PVC). **Pull-only on `registry.weyland.lab`** (Traefik routes GET/HEAD) and **pushes only via `registry-push.weyland.lab`** (HTTPS + basic auth, `registry-push-auth`) since B211 (2026-10-14); the pod admits only Traefik and registry-ui. The platform's private Docker registry (reusable; the in-cluster registry B57 wanted). Docker API; **web UI at `registry-ui.weyland.lab`** (joxit, nginx-proxy → the registry svc; Keycloak SSO). `k8s/registry/`. |
| **Capability UIs + Ray metrics** (2026-07-07) | `feast-ui.weyland.lab` · `registry-ui.weyland.lab` · Grafana `Dashboards → Ray` | Giving the API-only capabilities a face + observability. **Feast UI** (`feast ui` registry browser — feature views/entities/services + SavedDatasets; a launcher serves a `registry.json` dump to dodge feast 0.58's empty-UI bug where the bundled frontend predates its own REST backend; `k8s/data-mesh/feast-ui.yaml`). **Registry UI** (joxit, above). **Ray metrics** → the kube-prometheus-stack: head + **rogueone worker** both export `--metrics-export-port=8080` (the task/actor metrics live on the worker, so a static scrape of `.230:8080` is required — head-only is empty); Ray's Grafana dashboards imported via a ConfigMap (`ServerSideApply` — 465 KB > the 256 KB annotation limit); the Ray dashboard Metrics-tab embed works via `RAY_GRAFANA_IFRAME_HOST` + Grafana `allow_embedding` (same-site SSO cookie carries). `k8s/registry/registry-ui.yaml`, `k8s/data-mesh/feast-ui.yaml`, `k8s/ray/servicemonitor.yaml`, `k8s/monitoring/ray-grafana-dashboards.yaml`. |
| **Remote training** (2026-07-06) | rogueone (compute) → `registry.weyland.lab` → `mlflow.weyland.lab` | Heavy model training runs **on rogueone** (RAM + RTX 5000 Ada), not the k3s box. Two forms: **(1)** a **self-contained container** in the registry — given only a mounted kubeconfig it self-fetches creds from k8s Secrets + reaches MLflow/MinIO/lakeFS over their LAN NodePorts, reads lakeFS silver, trains, logs to MLflow with the **artifact direct to MinIO**; **(2)** a **persistent Ray cluster** you *submit jobs to* — an always-on **Ray head** on mother (`ray.weyland.lab`, `k8s/ray/`, plain Ray) + **rogueone as a permanent native systemd edge worker** (`ray-worker.service`; not-always-up, auto-rejoins on wake). **`--tune`** = a **Ray Tune** HP sweep across the cluster; the **winner retrains + registers on the worker** (a `@ray.remote` task — no head OOM). First consumer: `genre-trainer` (`genre_classifier`, ~v7), with **two feature sources** — `--source silver` (read lakeFS silver direct) and `--source feast` (a meshed Dagster asset `genre_feast_training_set` runs Feast's point-in-time `get_historical_features` → lakeFS training set, since the offline store is STRICT-mTLS Postgres the external trainer can't reach); Ray-Tune-best f1 ~0.31, parity across sources. Hardening: MLflow LAN NodePort `:30500` iptables-pinned to rogueone; MinIO TLS **verified via `AWS_CA_BUNDLE`** (mkcert root). This is B1.8's Ray/data-science tier — **plain Ray, not KubeRay** (KubeRay only manages in-cluster pod workers; edge/external nodes need a plain `ray start` cluster). **Gotchas:** Docker Desktop caps container RAM at the VM's allocation (hides rogueone's 128 GB); the native worker must **exactly match** the head's Ray + full Python version **incl. patch** (Ray *rejects* a mismatch — a 3.11.12 worker was refused by a 3.11.14 head), and the head's conda `pip freeze` is **unusable** off-image (`@ file:///home/conda/…` build paths) so install the worker deps explicitly (via pyenv for the exact python). **B47 upgrade (2026-07-16, security):** MLflow 2.18→**3.14** (major — `mlflow db upgrade` migration, 4Gi OOM, `--allowed-hosts` middleware), Ray 2.37→**2.56** + **token auth** (`RAY_AUTH_MODE=token`, k8s Secret `ray-auth`, enforced — no-token → 401; head uses an exec readiness probe with the token). See [[cve-remediation-mlflow3-ray256]]. [runbooks/remote-training.md](runbooks/remote-training.md), [runbooks/mlflow-training.md](runbooks/mlflow-training.md). `services/genre-trainer/`, `services/ray-head/`, `k8s/ray/`. |
| **JupyterHub** (B1.8 L8, 2026-07-12) | `jupyter.weyland.lab` (ns `jupyterhub`) | **Data-science notebook layer** — completes B1.8 (Feast + Ray were the ML tiers; this is the interactive one). Zero-to-JupyterHub; hub+proxy tiny always-on + **KubeSpawner singleuser pods on-demand** (1h idle-cull → scale-to-zero). Keycloak OIDC (`GenericOAuthenticator`; mkcert-CA back-channel or the token exchange 500s). Custom **`registry.weyland.lab/weyland-jupyter`** image (polars/s3fs/pylance/duckdb) — **registry-served, `pullPolicy: IfNotPresent`** (was `:local`/`ctr import`/`Never`, which the weekly image-prune deleted → `ErrImageNeverPull`; registry+IfNotPresent is prune-safe); singleuser pod **mesh-joined** (istio sidecar via `extraLabels`) so it reaches the meshed stores (GizmoSQL/MySQL/Cube) over mTLS, and NetworkPolicy `egressAllowRules.privateIPs:true` for the unmeshed mesh + public egress (GitHub git-sync). **Notebook library = B81, DONE 2026-09-02: 26 notebooks** (formats→storage→query→vector/graph→transform/semantic→feature/ML→AI/RAG→governance→streaming), git-synced into `~/notebooks` on spawn, each validated end-to-end in-pod. Needed the node **max-pods 110→250** bump. `k8s/jupyterhub/`, [runbooks/jupyterhub.md](runbooks/jupyterhub.md). |
| CoreDNS | `mother:53` | LAN DNS resolver for `weyland.lab`. |
| Traefik | (ingress) | TLS front door for `*.weyland.lab`. |
| Istio service mesh (B8 — ✅ done) | `istio-system` ns; Kiali `kiali.weyland.lab` (**Keycloak SSO**, forward-auth B1.1; Jaeger retired B48) | Sidecar mesh, minimal profile (no Istio gateway — Traefik stays ingress). Meshed: tool-server + 4 vector/graph backends + Dagster, **PERMISSIVE mTLS**; **Postgres STRICT** (proven enforcing — vector backends stay PERMISSIVE by design, they have un-meshed Prometheus/NodePort clients). TCP backends (neo4j Bolt / Postgres) need `appProtocol: tcp`. Mesh metrics + tracing consolidated onto the kube-prometheus-stack + Grafana (addon Prometheus dropped). Kiali read-only + RBAC-tightened. See [runbooks/service-mesh-istio.md](runbooks/service-mesh-istio.md). |

### weyland CTs
| Component | Endpoint | Purpose |
|---|---|---|
| Ollama (rogueone, **B79**) | `ollama.weyland.lab:11434/v1` (.230) | **GPU** LLM serving on rogueone — moved off CT-102 2026-07-12 (freed 32 GB → mother 50→64 GB); 6 models; serves the eval-judge panel + tool-server/open-webui + the **B66 operator brain (`qwen2.5:7b`, local-primary; Haiku failover when the card can't serve)** + the MLflow gateway's guardrail judge (`qwen3:14b`, B215). `OLLAMA_HOST=127.0.0.1:11434` behind **`ollama-proxy.service`** (B211, 2026-10-22: nginx on `.230:11434` asks every remote caller for the `ollama-proxy-token` bearer token and refuses remote model management; ufw admits only mother + docker0). **Driver (B226):** the NVIDIA packages are held back from unattended-upgrades (`/etc/apt/apt.conf.d/51weyland-hold-nvidia`; rogueone boots one pinned kernel with a DKMS-built module, so module and driver drift only when a driver moves without a reboot — it ran nine days unseen, 2026-10-09 → 10-19), and the hourly `gpu-driver-drift` user timer pushes module-vs-driver to Kuma. |
| ~~Hermes (CT 104)~~ RETIRED | — (destroyed 2026-07-23) | **Decommissioned** (B2, NousResearch agent). Replaced by the **B66 operator agent** — a LangGraph pod on mother, local `qwen2.5:7b` brain (curated flat toolset; Haiku health-failover), Telegram long-poll, tool-server `/mcp-act` (job-allowlist + confirm-step). Kanban (B27) → Linear. Design rationale kept in `concepts/agent-platform-design.md`. |

### timberback (k3s GPU worker, since 2026-11-14 — ADR-0012, B134)
The second k3s node: bare-metal Ryzen 9 9950X, 96 GB, RTX 5070 Ti 16 GB. No taint since 2026-11-17, so any workload not
pinned to mother may schedule here. `placement.yaml` is the per-workload record; the rows below are the ones pinned to
timberback on purpose. GPU sharing is time-sliced (4 slices, VRAM not isolated): the budget table is in
[runbooks/timberback.md](runbooks/timberback.md).

| Component | Endpoint | Purpose |
|---|---|---|
| whisper-server (k8s `whisper`, timberback GPU) | `whisper.weyland.svc:8080/inference`; rogueone `.233:30881` | native whisper.cpp STT (multipart), CUDA, ggml-large-v3; moved from CT 103 2026-11-14 (B134). |
| whisper OpenAI shim (k8s `whisper`, timberback) | `whisper.weyland.svc:9000/v1/audio/transcriptions`; rogueone `.233:30901` | OpenAI-compatible STT adapter -> whisper-server (same pod). |
| llama-guard (k8s `llama-guard`, timberback GPU) | `llama-guard.weyland.svc:8080` (ClusterIP) | Llama-Guard-3-1B, the Classify layer weyland-guard calls (B115). On the GPU since 2026-11-17: ~50 ms a check and 1.7 GB VRAM, where mother's CPU took a median ~7.5 s and timed out (failing open) on up to 17% of checks a day. |
| MinIO replica (k8s `minio-replica`, ns `minio`) | `minio-replica.minio.svc:9000` (ClusterIP, S3) | Nightly versioned copy of every MinIO bucket plus the core Postgres dump files: the lab's first backup on a second machine. Design in §10l. |
| buildkitd (k8s `buildkitd`, ns `woodpecker`) | `buildkitd.woodpecker.svc:1234` (ClusterIP, CI build steps only) | The CI image builder, moved here 2026-11-17 (B200 step 3a): 12 GiB limit and its own cache volume. On mother it peaked at 5.34 of 6 GiB. |
| Woodpecker CI agent pool (k8s `woodpecker-agent-timberback`) | — (registers with the server over gRPC) | B200: 7 workflow slots, labeled `node=timberback`. Runs the sample-app (`fixtures-*`) and the three `golden-path-*` smoke-shard CI workflows, with its own toolchain caches (`ci-cache-*-tb`). `platform`, `deliver` and `finish` stay on mother's pool. |
| Dify (k8s ns `dify`, 9 Deployments; B161) | `dify.weyland.lab` (forward-auth); in-cluster `dify.dify.svc` | Low-code LLM apps (visual workflow + agent canvas), Dify 1.20.0 from the community chart. Stateless here, always-on; its state is on mother (core Postgres `dify` + `dify_plugin`, MinIO `dify` + `dify-plugins`, Valkey, Qdrant). Models via LiteLLM key `dify`, tools via a read-only Bifrost key, traces to Langfuse. Endpoints in [api.md](api.md) § Dify; runbook [runbooks/dify.md](runbooks/dify.md). |
| Moved stateless workloads | (their usual Services) | B134 moved trino, datahub-gms, weyland-guard, litellm, weyland-agent, langfuse-web and the Superset worker here; the stores stay on mother (local-path PVs). |

### rogueone
| Component | Endpoint | Purpose |
|---|---|---|
| vLLM (B111 bench) | `rogueone:8001/v1` (Bifrost `vllm`) | **On-demand** GPU serving — `Qwen2.5-7B-Instruct-AWQ`; continuous-batching throughput bench (~15× vs serial). Native Docker engine only; VRAM-capped. `scripts/vllm-bench.sh`, [runbooks/gpu-inference.md](runbooks/gpu-inference.md). |
| SGLang (B111 bench) | `rogueone:8002/v1` (Bifrost `sgl`) | **On-demand** GPU serving — `Llama-3.2-1B`; **RadixAttention prefix-caching** bench (~6.2× faster TTFT on cache hits) for agent/RAG. `scripts/sglang-bench.sh`, [runbooks/gpu-inference.md](runbooks/gpu-inference.md). |
| Obsidian vault | (local) | personal notes — **no longer a RAG source** (retired in B25b). The RAG now ingests the GitHub repo (`docs/` + `nodes/`) via Dagster git-pull. |
| Claude Code | (local CLI) | **Harness — primary** coding agent. MCP client of tool-server `/mcp` (validated 2026-06-14), **Bifrost** `/mcp`, and **Linear** (hosted MCP). Instructions `CLAUDE.md`; AIDLC installed (`.claude/`). Memory = the shared store (its auto-memory dir is a symlink to it, B182). See §8d. |
| Codex | (local CLI + ChatGPT desktop) | **Harness — peer** (2026-09-25). Codex CLI 0.157.0 on the ChatGPT sub (GPT-5.5); MCP client of **Bifrost** + **Linear**; Linear "Work on issue" launcher (`codex://` → ChatGPT desktop); sandbox needs the AppArmor `bwrap` profile ([runbooks/coding-agents.md](runbooks/coding-agents.md)). Instructions `AGENTS.md`. See §8d. |
| Editors — IntelliJ + VS Code | (local IDEs) | **Hosts, not harnesses.** IntelliJ 2026.2 is agent-agnostic: AI Assistant's ACP registry (11 agents incl. Claude Agent, Codex, OpenCode, Cline, Junie) + Claude Code / Codex / ProxyAI plugins + IntelliJ's MCP server. VS Code 1.139: Codex extension + Claude Code extensions. Config stays with the harness. See §8d. |
| Coding agents (B15) | (local CLIs, rogueone) | **Harnesses** — opencode / Cline / Pi — `$0` agentic coding TUIs; drive hosted models **direct** (Mistral/OpenRouter/Gemini free, or ChatGPT sub → GPT-5.5), bypassing the gateway; opencode also reaches Bifrost `/mcp`. See §8b / §8d. |
| Ray edge worker | `ray-worker.service` → mother `:6379` | **Permanent native systemd Ray worker** — joins the always-on Ray head for heavy training / HP-sweep compute. Not-always-up (laptop): drops from the cluster on sleep, systemd auto-rejoins on wake. `services/ray-head/ray-worker.service`. |
| genre-trainer | (native docker engine, `registry.weyland.lab`) | Remote model-training container — reads lakeFS silver, trains, logs to MLflow (artifact direct to MinIO). Runs on rogueone's **native** engine (`DOCKER_HOST=unix:///var/run/docker.sock`; Docker Desktop retired B127 → full 128 GB, no VM RAM cap). `services/genre-trainer/`. |

### Libraries (no workload of their own)
| Component | Where | Purpose |
|---|---|---|
| grkit | [github.com/edtbl76/grkit](https://github.com/edtbl76/grkit) (public, MIT; registry group `library`) | **B206** — the guardrails kit packaged from these patterns: the guard verdict contract + `GuardClient` (content guards fail open, authority guards fail closed) and the build-time check pattern (exit 0 clean / 1 findings / 2 could not check). Weyland is its reference implementation. **Consumed since 2026-10-15 (B206 slice 2):** weyland-guard and weyland-tool-server import `grkit.verdict` (pinned to one commit by archive URL in both images and test lanes; `scripts/tests/grkit-pin.bats` holds the pins equal), which retired the duplicated `verdict.py` and `check-verdict-sync.sh`. CI on GitHub Actions; tracked in `repos.yaml` and the Linear project grkit. |

---

## 7. Data stores

> **Companion:** [data-mesh-guide.md](data-mesh-guide.md) is the single-page navigational map of the ~20
> data technologies — every store's role, a "I need to…" decision matrix, and the workflows that move data
> between them. This section is the *architecture* (the why + the wiring); the guide is the *index* (which
> store do I reach for). Read the guide to orient, this section to go deep.

- **Postgres / pgvector** — the spine. `rag_documents` + `rag_chunks` (**768-dim** `bge-base` vectors, B74) is the
  primary RAG store; `eval_runs / eval_questions / eval_results / eval_scores` + `eval_leaderboard`
  view back the eval harness (B4). Reused (not a new DB) for evals by design.

  **The exam is FIXED (B96, 2026-07-21) — and that is an architectural decision, not a config detail.**
  `eval_testset` originally generated 10 fresh questions per run, so **run N was graded on a different exam than
  run N-1**: cross-run score deltas measured question difficulty, not system quality. That is not a leaderboard,
  it is noise with a trend line, and it actively misled an investigation (run 5 scored ~0.30 below runs 3/4 across
  *all six models simultaneously* — the signature of a system regression, and there wasn't one).
  Now `EVAL_QUESTION_SOURCE=golden` (default) pins `weyland_pipeline/golden_questions.json`; `generated` remains
  available, because a static exam can be overfit to and regenerating occasionally checks the golden set is still
  representative. **20 questions, deliberately split 10 `conceptual` / 10 `lexical`** so the leaderboard can be
  SLICED — a single blended score hides the only contrast that matters for retrieval work, and every lexical term
  was verified present in `rag_chunks` before pinning (an unanswerable question scores zero for every approach and
  proves nothing). Measuring *anything* about retrieval requires this instrument to exist first — see
  §7e-adjacent [runbooks/eval-harness.md](runbooks/eval-harness.md) for the depth-tuning results it produced, and
  note that those results **overturned B74's founding premise**.
- **Qdrant / Weaviate / Neo4j** — parallel vector/graph backends, all written in the *same* Dagster
  run and all queryable via the tool-server (`?backend=`). Neo4j adds a vector index + graph edges
  (GraphRAG foundation).
- **AIDLC knowledge corpus (B37)** — ~510 brand-neutral entries from the AIDLC knowledge repos, ingested
  from a private MinIO bucket by the on-demand `weyland_aidlc_kb_job` into the *same* 4 stores under an
  `aidlc-kb/` `source_path` namespace (KB-scoped hash-gate + prune; the docs-pipeline prunes are guarded to
  never touch it). Neo4j also holds a deterministic **frontmatter graph** — `(:Entry)` linked by
  `RELATED_TO`/`SURFACES_AT`/`TAGGED`/`IN_VERTICAL` (no LLM; fuzzy extraction is deferred to B38).
- **MinIO** — S3-compatible object storage (model artifacts, datasets, backups). Filestash is the UI
  (the community console is stripped). See [runbooks/storage-minio.md](runbooks/storage-minio.md).
- **Datasets lakehouse (B72/B75)** — a **bronze→silver→gold→stores** lakehouse over public **music** (12
  datasets), **health** (8 datasets), and **finance** (**B113** — economic/FRED macro + SEC EDGAR; Phase 1 landed:
  `fred_macro`/`fred_series_meta` silver → Iceberg gold + a TimescaleDB hypertable on `fred_macro.date` +
  ClickHouse, with the `mart_macro_indicators` dbt mart; Phase 2 added the **SEC EDGAR XBRL** slice —
  `company_financials`/`company_meta`/`company_filings` (~49 mega-caps, 20,741 facts) → Iceberg + ClickHouse +
  CockroachDB + MySQL + MongoDB + the `mart_company_financials` mart + a **Neo4j** company→SIC→filing graph;
  Phase 3 added the **SEC EDGAR filings-text RAG** slice — each mega-cap's latest 10-K narrative, section-aware
  chunked (`filings_text`, 8,851 chunks) → Iceberg + the **vector stores** (Qdrant/Weaviate/LanceDB, bge-small
  384) → the `63_rag_sec_filings.ipynb` retrieve-with-citations notebook; Phase 4 added the **market OHLCV**
  slice — full daily price history (`price_daily`, yfinance) for the same tickers → a **Timescale** hypertable
  + ClickHouse + **Cassandra** (partition by ticker) + `mart_price_daily` (return/volatility/52w hi-lo);
  Phase 5 added the **ML lane** — `mart_price_features` → **Feast** point-in-time features → a `finance-trainer`
  (external, Ray-capable, mirrors `genre-trainer`) that registers a **volatility regressor (R²≈0.43)** + a
  **vol-regime classifier (acc≈0.64)** in **MLflow**; BI in
  Lightdash/Superset + Cube — same `datasets_lib` machinery; see [design/finance-domain.md](design/finance-domain.md)) sources, on a
  shared **`datasets_lib`** platform: a domain is a
  `DomainConfig` + the asset factories that pave every self-serve plane — `build_land_asset`
  (ingestion, B158-E), `build_transform_assets` → `build_asset_checks` → `build_store_load_assets`
  (silver/gold + DQ + fan-out), and `build_domain_jobs` (the operate plane: land/transform/hydrate jobs
  generated from one `cfg.land_deps`, B158-C). `lakefs_repo.ensure_repo` self-provisions the repo on
  first land (B158-D). The plane→surface audit + these paved seams are in
  [concepts/self-serve-platform-planes.md](concepts/self-serve-platform-planes.md); contracts follow the
  adopted **ODCS** subset ([concepts/data-contracts-odcs.md](concepts/data-contracts-odcs.md), B158-E) and
  catalog completeness is CI-guarded (`check-datahub-coverage.sh`, B158-A). Per-dataset **land** assets write lakeFS `raw/` (bronze); a **brokered**
  fan-out — *one asset per format, process-isolated*, serialized (memory) — produces silver/gold. The
  reader dispatches on extension (csv · csv.gz · xpt · json), column names normalize + null-types coerce,
  tables are **per-file** (multi-file folders don't clobber), oversized tables **defer**. **Each format
  earns a distinct workload, not redundancy:**
  - **Parquet** — batch columnar analytics (Trino / DuckDB). The default query format.
  - **Lance** — ML / vector: fast random access, versioning, LanceDB. (Native AVX-512 — required the
    `cpu: host` Proxmox fix; see [[proxmox-vm-cpu-host-avx]].)
  - **Avro** — row-oriented + schema-evolution: the (streamed) format you'd push through **Kafka**.
  - **Arrow / Feather** — in-memory / IPC, zero-copy loads. *Transport, not a storage layer — kept for
    fast local loads + learning.*
  - **Iceberg** — ACID **gold** table (time-travel, schema evolution) over Parquet, in Nessie; per-file tables.

  A **quality gate** (`build_asset_checks` — native `@asset_check`: no-failures / expected-tables /
  valid-column-names) runs with the transform; **`build_store_load_assets`** then hydrates the grid's Tier-2
  stores (**MySQL done** — 6 health DBs, 32 tables; roadmap in
  [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md)). Cataloged in DataHub by **custom-emit**
  (`emit_file_dataset` — typed Arrow schema + lineage) for raw + the four silver formats; the **iceberg
  source** handles gold. The DataHub **s3 source is unusable** here (PySpark run crashes on the executor JDK
  — `Subject.getSubject` gone in Java 18+), so one emit path covers everything. Full design:
  [runbooks/datasets-lake.md](runbooks/datasets-lake.md).
- **Trino (B65 Tier-2, 1st)** — single-node **federation query engine** in `data-mesh`; the keystone
  Superset / dbt / the B73 "use the data" work ride on. Catalogs: **`iceberg`** (the Nessie lake — via
  Trino's *native* Nessie connector, `iceberg.catalog.type=nessie`, NOT the generic REST which 403s
  [[trino-nessie-native-catalog]]) + **`postgresql`** (weyland DB, over the mesh). Query via CLI /
  IntelliJ (`jdbc:trino://…:8080`) / Superset; the web UI (`trino.weyland.lab`) is monitoring-only.
  Cataloged in DataHub as the query layer with sibling/upstream lineage to iceberg. **dbt-trino WRITES to it**
  (materializes marts as Iceberg tables in `iceberg.dbt` on Nessie `main`) — bumped to a **4G heap / 6Gi limit**
  (2026-07-08; the old 2G + `-XX:+ExitOnOutOfMemoryError` OOM-crashlooped under dbt's aggregations).
- **dbt Core (B1.5 L3 Transform — ✅ 2026-07-08)** — the analytics-engineering layer ON the Iceberg gold (does
  NOT re-ingest; `datasets_lib` does land→silver→gold). `dbt-trino` compiles SQL → Trino writes **7 tested marts**
  (`iceberg.dbt.mart_*` — music: spotify_audio/genre_audio_profile/fma_genre_tree/artist_popularity; health:
  state_health_trends/country_health/personality_by_country) to Nessie; **`dagster-dbt`** orchestrates
  (`weyland_dbt_assets`, manifest baked at image build); tested with dbt-utils/dbt-expectations. Staging is
  ephemeral; sources = the gold tables. Project `services/weyland-dagster/dbt/`. See [[dbt-transform-tier]].
  [runbooks/trino.md](runbooks/trino.md).
- **Cataloging the dbt tier — two complementary paths (2026-07-08).** The marts are surfaced in DataHub two
  ways that *converge onto the same URNs* rather than duplicate. **(a) The custom emitter** `emit_dbt`
  (`weyland_pipeline/datahub_emit.py`, run by the Dagster `datahub_catalog_emit_job`) walks the baked
  `manifest.json` — no live DB needed — and emits each of the 7 marts as a Trino/Iceberg dataset
  `iceberg.dbt.mart_*` with a `dbt` tag and an `UpstreamLineage` that walks *through* the ephemeral staging
  models to the real `gold` source tables (emitted too, as thin tagged stubs, so the lineage nodes aren't
  bare). This is the offline, version-proof baseline — it always draws the gold→mart edge even if the native
  connector is down. **As of 2026-07-13 the custom path also owns column + run lineage** (the OpenLineage tail —
  the last B1 item): `emit_dbt` attaches **FineGrainedLineage** (per-column mart→gold edges) by parsing each mart's
  *compiled* SQL with **sqlglot** (compiled manifest + `catalog.json` pulled from MinIO), landing on the same Trino
  URNs — no dbt-platform sibling needed. Ephemeral staging inlines as CTEs so it traces straight to the gold
  columns; mart-on-mart reads resolve *transitively*; a **>3-source guard** drops the `mart_country_health`
  union/pivot hairball a SQL parser can't disambiguate (6/7 marts, ~107 clean field edges). Separately,
  **`emit_dbt_openlineage`** posts real **OpenLineage** RunEvents (dbt-ol `DbtLocalArtifactProcessor` → DataHub's
  `/openapi/openlineage/api/v1/lineage`) → a **dbt DataFlow + per-model DataJobs + DataProcessInstances** (run
  history), whose input/output datasets are the same Trino marts. Three DataHub-OL 500 traps cracked: the event
  `producer` must carry an `/integration/<name>` DataHub's `getOrchestrator` knows; the whole path goes in the OL
  transport `endpoint` (its `urljoin` drops multi-segment `url` tails); and the null-typed dbt `schema` facet is
  stripped (else `setNativeDataType(null)` NPEs). **(b) The native DataHub dbt source recipe** (`k8s/data-mesh/datahub-ingestion/dbt.recipe.yaml`)
  reads `manifest.json` **+** `catalog.json` from `s3://warehouse/_dbt_artifacts/` and, with
  `target_platform: trino`, **siblings** the dbt-platform nodes onto the *same* `iceberg.dbt.mart_*` Trino URNs
  the custom emitter created — merging into one entity while adding what the hand-rolled path can't: dbt
  **tests-as-assertions**, model/column docs, and **column-level** lineage. Those artifacts are published by
  the `weyland_dbt_assets` run (`publish_dbt_artifacts`, `dbt_assets.py`): it runs `dbt docs generate` against
  **live Trino** then uploads both files with the pod's `ICEBERG_S3_*` creds. Gotcha history baked into the
  recipe comments: `catalog.json` *can't* come from the dbt-docs pod (its boot-time generate races Trino →
  the connector died on a missing catalog / JSONDecodeError), so it is published from the asset instead; the
  read needs the shared `MINIO_ACCESS_KEY/SECRET` DataHub Secrets (the nessie-secret S3 creds that own the
  `warehouse` bucket) and **path-style** S3 addressing (MinIO has no virtual-host DNS). A second custom
  emitter, `emit_feast`, adds the **cross-system** edge the dbt connector can't draw — it points each Feast
  offline source table's `UpstreamLineage` at the mart `feast_setup` loads it from:
  `feast.public.track_audio_features ← iceberg.dbt.mart_spotify_audio` (and `state_health_risk ←
  mart_state_health_trends`), plus a `feast` tag. Net effect: gold → dbt mart → Feast source is one connected
  lineage graph in the catalog.
- **The marts are the source of truth — cleaning lives once.** The whole point of the transform tier is that
  three downstream consumers all read the *tested* `iceberg.dbt.mart_*` tables instead of each re-cleaning
  silver: **(1) Feast** offline sources — `feast_setup` reads the marts straight from Trino (the meshed
  Dagster pod reaches the in-cluster coordinator) and just adds Feast's `event_timestamp`; **(2) the genre
  trainer** — `train_genre.py --source mart` consumes the `mart_spotify_audio_export` asset (which reads
  `iceberg.dbt.mart_spotify_audio` via Trino and writes a training set to lakeFS, since the forward-auth-gated
  Trino is unreachable from the external trainer); **(3) DataHub** — via the two paths above. So the
  dedup/aggregation logic is defined once in dbt and the lineage graph reads gold → dbt mart → {Feast source,
  trainer, DataHub}.
- **DataHub governance & discovery layer (2026-07-09).** On top of the raw catalog (datasets + lineage), a full
  governance model was built — all of it emitted from git, none of it hand-typed in the UI. Each piece is a
  function in `weyland_pipeline/datahub_emit.py`, wired into the Dagster `datahub_catalog_emit_job` (every 6h),
  and picks the DataHub surface that matches the *question a user is asking*:
    - **Domains** (`emit_domains`) — 6 brand-neutral business areas (Music, Health, AIDLC Knowledge, Docs & RAG,
      Platform & Ops, ML & Modeling). Every dataset/chart/dashboard **auto-assigns** to one by URN pattern
      (first-match-wins) → ~2,330 assets classified; new assets self-classify each run. Answers *"who owns this?"*
    - **Data Products** (`emit_data_products`) — 10 mesh bundles (Spotify Audio, Artist Popularity, Chronic Health
      Trends, Genre Classifier, **Model-Eval Leaderboard**…), each gathering its assets by URN pattern, filed under its
      domain, and **owned** (emangini, Technical Owner). Answers *"what shippable bundle is this part of?"*
      **B84 P1:** the Model-Eval Leaderboard product adds a validity+freshness **Data Contract** (`emit_eval_assertions`
      on `eval_scores`) + a **Superset dashboard** (per-model bars + faithfulness trend) linked from the product's
      Resources + a Port `endpoint`. [demos/model-eval-product.md](demos/model-eval-product.md).
      **B84 P2** stands up a *complementary three-lane eval suite* over the same RAG — the **judge panel** (B4/B96,
      the canonical ranking), **`mlflow.evaluate`** (GenAI-native metric surface, re-scores the panel's answers), and
      **Promptfoo** (promptfoo.weyland.lab — the fast prompt-regression gate) — each answering a different question
      (rank / standard-metrics / did-I-break-it). [demos/eval-lanes.md](demos/eval-lanes.md).
    - **Two Glossaries.** *AIDLC KB* (`emit_glossary` + `aidlc_glossary.py`): 17 nodes / 480 terms **baked into a
      data module** — the source files aren't in the image, so the taxonomy travels as generated Python. It was
      generated from the `.methodaidlc` source repos (industry verticals, consulting tools, AIDLC stages, and 396
      engineering entries nested by frontmatter tag). **⚠ Frozen as of B133 (2026-08-20):** the AIDLC-v2 migration
      retired `.methodaidlc/`, so the *stage*-derived nodes can no longer be regenerated here — the baked module is
      now the source of truth for them. The knowledge-repo–derived terms *are* still regenerable from
      `knowledge-repos/`. See [runbooks/aidlc-workflow.md](runbooks/aidlc-workflow.md#accepted-gaps). *Data Mesh* (`emit_mesh_glossary` + `mesh_vocabulary.py`): 6 nodes / 44
      **hand-authored** terms with canonical definitions (11 Spotify audio features, Big-Five/OCEAN, medallion
      layers, cryptic source-schema columns — MusicBrainz `entity0_credit`/`gid`, WHO GHO `dim1`, CDC `op`).
      Answers *"what does this concept mean?"*
    - **Structured Properties** (`emit_structured_properties`) — typed enum facets `data_layer`
      (bronze/silver/gold/mart/…), `source_system` (spotify/musicbrainz/brfss/…), `store_tier`
      (lakehouse/tier2/vector/…), inferred per dataset from its URN and assigned as **search filters**. Answers
      *"let me filter/report by this facet."* (Domain = owner, Product = bundle, these = the filter facets.)
    - **Field descriptions** — the ~70 mart columns are described **upstream in dbt `schema.yml`** (source of
      truth); `dbt parse` bakes them into the manifest and `emit_dbt` lifts them onto the `iceberg.dbt.mart_*`
      datasets. Answers *"what is this specific column?"*
    - **Documentation Links** (`emit_docs_links`) — `institutionalMemory` links each of ~1,386 datasets **out** to
      its doc-site runbook + the Data Mesh guide + the **Tools launchpad** (`docs.weyland.lab/tools/`). DataHub is
      the discovery layer that points **home** to the canonical (git-backed) docs — prose is never duplicated into
      DataHub. DataHub "Documents" is deliberately left empty: it's UI-authored with no git emit path, so it can't
      obey the durability rule.
  Two principles run through all of it. **(1) Define once, attach everywhere.** The catalog re-materializes the
  same logical data across ~15 stores, so 50k schema fields are only a few hundred distinct names (`id` ×1,253,
  `danceability` ×13…). A glossary term or structured-property value is defined once and **attached to every
  matching field/dataset by name** — 44 mesh terms collapsed onto 1,968 field occurrences across 666 datasets;
  attaching read-merges `editableSchemaMetadata` so overlays don't clobber each other. **(2) Everything lives in
  git.** This DataHub has **no durable UI layer** (managed-ingestion, UI field-edits, and Documents all die on a
  GMS rebuild), so every governance aspect is either authored upstream (dbt) or emitted from a committed function
  — reproducible from source, re-applied each catalog cycle.
- **DuckDB via GizmoSQL (B65 Tier-2, 2nd)** — DuckDB served over **Arrow Flight SQL** by **GizmoSQL**, in
  `data-mesh`. This exists because DuckDB's own JDBC is **embedded-only** (`jdbc:duckdb:<file>`, no
  `host:port`), so there's nothing for a client to connect to — GizmoSQL wraps the in-process engine in a
  Flight SQL *server*. **Persisted DuckDB** on a PVC (`DATABASE_FILENAME`); the silver is materialised as
  **base tables** — one per current lakeFS Parquet file, schema-per-domain (`datasets_music`/`datasets_health`)
  — by `scripts/gen_gizmosql_init.py tables`. Tables not views because GizmoSQL's Flight SQL **`GetTables`
  surfaces base tables but NOT views** → tables browse in DataGrip/IntelliJ (views were queryable-by-name but
  invisible to the IDE tree), and queries hit native columnar storage instead of re-reading Parquet. Embedded
  **single-node OLAP** — fast on columnar files (Parquet/Arrow/Lance) + the pyarrow bridge for the B72 formats;
  the IDE/notebook analytics engine.
  Meshed (Istio **mTLS**; the app runs `TLS_ENABLED=0` plaintext so clients drop `TLS_SKIP_VERIFY` — the
  mesh provides transport security). IDEA connects via the Arrow Flight SQL JDBC driver
  (`jdbc:arrow-flight-sql://mother:31337`). Cataloged in DataHub (platform `duckdb`, lineage ← `parquet`)
  by `emit_duckdb`. Runbook + gRPC-TLS ingress for external clients land at gate-close.
- **`model_catalog`** (Postgres) — current-state lookup of reachable hosted models (OpenRouter / Gemini /
  Ollama, with free flag + pricing + context), refreshed every 6h by Dagster (replace-by-source). Distinct
  from the normalized `models` infra-inventory table. See [runbooks/model-gateway.md](runbooks/model-gateway.md).
- **Embeddings** — `BAAI/bge-base-en-v1.5` (**768-dim**, B74 2026-07-28 — was bge-small/384; clean-swept the golden set), baked into both the tool-server and Dagster
  images so ingestion and query embed identically.

- **Superset (B65 Tier-2 #3)** — BI/SQL exploration at `superset.weyland.lab`. Connects to Trino
  (primary), 11 Postgres databases, and TimescaleDB. 48 datasets, charts, and the "Weyland Platform
  Overview" dashboard. Keycloak OIDC (not forward-auth — avoids double-login). Shared Valkey cache.
  See [runbooks/superset.md](runbooks/superset.md).
- **Lightdash (deployed 2026-07-08)** — the **dbt-native** BI face, complementing Superset: where Superset does
  ad-hoc SQL over any Trino catalog, Lightdash builds its dimensions + metrics **from the dbt project** so it
  surfaces the tested marts (`iceberg.dbt.mart_*`) and any `meta.metrics` declared in the dbt `schema.yml` —
  the governed/curated side of the same lakehouse. Argo multi-source Helm app in `data-mesh` (helm 2.9.1),
  metadata in the lab Postgres `lightdash` DB, own login; dbt project pulled from the git repo via a PAT.
  **Trino:** Lightdash's connector always sends a password, which the no-auth Trino of the time 401'd, so it went
  through a small `trino-noauth` proxy that stripped the header. Since B233 (2026-10-23) Trino takes passwords, so
  Lightdash logs in directly as `lightdash` over HTTPS (§10h). The marts' 44 `meta.metrics` (schema.yml) surface as governed
  metrics; starter charts/dashboards are seeded via `scripts/lightdash_seed.py` and codified via
  `lightdash download`. See [runbooks/lightdash.md](runbooks/lightdash.md).
- **Cube (B1.7 L6 — deployed 2026-07-12)** — the **serving semantic / metrics layer**. Where Lightdash/Superset
  are BI *UIs* for humans, Cube is a headless **API**: metrics defined once as *cubes* over the marts, served over
  **SQL (`:15432` pg-wire) + REST + GraphQL (`:4000`)**. Its distinctive value vs the rest of the stack is a
  *governed metrics API for non-BI consumers* — an app, an **agent** (the B66 operator), or an LLM gets the same governed
  number a dashboard would, which BI UIs can't provide; plus Cube-Store pre-aggregation. Overlaps dbt-marts +
  Lightdash's dbt-native metrics + MetricFlow by design (the design doc keeps Cube + dbt-SL side by side). Logs in to
  Trino as its own `cube` login over HTTPS (§10h; it used the `trino-noauth` proxy as `dbt` before); 7 cubes over `iceberg.dbt.mart_*`;
  `cube.weyland.lab` behind Keycloak forward-auth. Playground is a dev tool (heavy client-side) — headless SQL/REST
  is the real surface. Manifests `k8s/cube/cube.yaml`. See [runbooks/cube.md](runbooks/cube.md).
- **TimescaleDB (B65 Tier-2 #4)** — time-series Postgres extension in `data-mesh`. 5 hypertables
  for temporal analysis of platform operational data (eval performance trends, guardrail decision
  rates, pipeline run durations, feature flag usage, catalog ingestion health). Fed hourly by the
  `weyland_timeseries_job` Dagster schedule. Grafana datasource registered; Superset has 10 charts.
  See [runbooks/timescaledb.md](runbooks/timescaledb.md).
- **MySQL (B65 Tier-2 #5)** — relational store for health/wellness/personality datasets in `data-mesh`,
  **hydrated 2026-07-01** from silver Parquet by `datasets_health_mysql_load` (the first
  `build_store_load_assets` arm). **6 databases** = the grid `MySQL=Y` set — NHANES, Big Five, WHO GHO, CDC
  Physical Activity, BRFSS, NHIS — **32 tables** (dataset→database, parquet file→table; USDA + Open Food
  Facts are `MySQL=N`, NHIS replaced UK Biobank). The intent: join personality profiles against dietary
  patterns and health behaviors. See [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md).
- **MusicBrainz Postgres (B65 Tier-2 #6)** — the grid's **Postgres** cell (MusicBrainz only), a **dedicated
  `postgres:18`** instance in `data-mesh`, **loaded 2026-07-01** with the **full native `mbdump`** (2.9M
  artists / 39.3M recordings / 1.1M `link` rows — the real normalized relational graph, not the flat HF
  silver). Isolated from the core weyland Postgres. Loaded by **musicbrainz-docker's own importer** run as a
  k8s Job (`recreatedb.sh -fetch`), *not* community mbslave (stale — stuck on 2024's schema, can't ingest
  current dumps). This is the one store where relational fidelity + FKs are the point. See
  [runbooks/musicbrainz-postgres.md](runbooks/musicbrainz-postgres.md).
- **MongoDB (B65 Tier-2 #7)** — the grid's **document store** cell, always-on `mongo:8` in `data-mesh`,
  **loaded 2026-07-02**: `who_gho` (nested JSON, 8 collections) + `open_food_facts` (doc-per-product, 4.5M) from
  the silver Parquet, **plus the aidlc-kb methodology corpus** (511 docs, frontmatter flattened to queryable
  fields — the structured-lookup the vector RAG and Neo4j graph don't serve). Two enabling pieces landed here:
  a **streamed transform** for OFF (its ~9GB TSV OOMed the whole-table broker — `datasets_health_open_food_facts_parquet`
  streams it to parquet, which also unblocked OFF for DuckDB), and a **memory-safe loader** (temp-file +
  20k-row batches, after the naive whole-file approach OOMKilled user-code). See
  [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md).
- **CockroachDB (B65 Tier-2 #8)** — the grid's **distributed-SQL** cell (`brfss` + `nhis`, geo-partitioned in
  intent), single-node insecure in `data-mesh`, **loaded 2026-07-02** db-per-dataset over pg-wire. A single node
  can't actually geo-partition (needs multi-region), so this is Cockroach-as-a-distributed-SQL-*store* + its
  built-in Admin UI (`cockroachdb.weyland.lab`, forward-auth). Gotcha worth remembering: Cockroach is pg-*wire*
  but NOT pg-*dialect* — SQLAlchemy's postgres dialect AssertionErrors on its version string, so the loader uses
  the `cockroachdb://` dialect. Cataloged via a DataHub native source. See
  [runbooks/datasets-hydration.md](runbooks/datasets-hydration.md).

### 7a. Query layer — Trino vs DuckDB (`data-mesh`)

Two SQL engines sit over the same lakehouse; they are **not redundant** — each owns a different job, and
picking the wrong one is slow or impossible:

| | **Trino** | **DuckDB (GizmoSQL)** |
|---|---|---|
| Shape | Distributed MPP (coordinator + workers) | Embedded single-node OLAP |
| Superpower | **Federation** — join *across* sources in one query | **Speed** on columnar files, one node |
| Reaches | Iceberg/Nessie **+** Postgres (+ more catalogs) | lakeFS Parquet via `httpfs` (+ Arrow/Lance/Avro via pyarrow) |
| Run mode | Always-on service | In-memory, lightweight, served via Flight SQL |
| Client URL | `jdbc:trino://…:8080` · Superset · CLI | `jdbc:arrow-flight-sql://…:31337` |
| Reach for it when… | cross-source joins, big federated scans, BI | fast single-node file analytics, the B72 format playground |

**Rule of thumb:** *need to federate many sources →* **Trino**; *need to go fast on the lake's files (or the
Lance/Avro/Arrow formats) →* **DuckDB**. Both live in `data-mesh`, both are cataloged in DataHub, and both
read the same MinIO-backed storage — they differ in *how* they reach it and *what* they're good at.

```mermaid
flowchart TB
  subgraph Clients
    IDEA["IntelliJ / DataGrip"]
    SS["Superset / BI"]
    NB["Notebooks / pyarrow"]
    DH["DataHub catalog"]
  end
  subgraph Engines["Query engines · data-mesh"]
    TR["Trino — MPP federation"]
    DK["DuckDB — GizmoSQL (Flight SQL)"]
  end
  subgraph Catalogs
    NES["Nessie — Iceberg catalog\n(datasets_music.* · catalog.* · eval.*)"]
    PG["Postgres (weyland)\n+ TimescaleDB + MySQL"]
  end
  subgraph Storage
    LF["lakeFS — versioned files\n(s3://datasets/music/)"]
    MIN["MinIO — datasets/ bucket\nParquet / Iceberg / Lance / Arrow / Avro"]
  end
  IDEA --> TR
  IDEA --> DK
  SS --> TR
  SS --> PG
  NB --> DK
  DH --> TR
  DH --> PG
  TR --> NES
  TR --> PG
  DK --> LF
  NES --> MIN
  LF --> MIN
```

### 7b. Data domain structure

Weyland organizes data into **domain-scoped stores** — **music** and **health** (both live;
bronze→silver→gold), plus future domains, each own their own storage path, lakeFS repo, and Nessie
namespace. The `datasets/` MinIO bucket is the top-level envelope; domain data lives in subfolders.

These domains (music, health, and finance — B113 Phase 1) run on a shared **`datasets_lib`** platform
(`weyland_pipeline/assets/datasets_lib/`): a per-dataset **land** asset writes lakeFS `raw/` (bronze), then
`build_transform_assets(cfg)` — an asset factory — fans each raw table out to five silver formats + Iceberg
gold. A domain is a `DomainConfig` (repo, namespace, per-format allowlists), not a new module. See [runbooks/datasets-lake.md](runbooks/datasets-lake.md).

**MinIO layout:**
```
datasets/              ← top-level bucket (domain envelope)
  music/               ← lakeFS repo `music` (s3://datasets/music/) — 12 datasets
    raw/               ← bronze: per-dataset land assets (HF, FMA zip, CSV) — csv
    parquet/ arrow/ avro/ lance/  ← silver: <table>/<file> per source file
  health/              ← lakeFS repo `health` (s3://datasets/health/) — 8 datasets (LIVE)
    raw/               ← bronze: NHANES (.xpt), WHO GHO (.json), Open Food Facts (.csv.gz), BRFSS/NHIS/… (.csv)
    parquet/ arrow/ avro/ lance/  ← silver (multi-format reader: csv / csv.gz / xpt / json)
  finance/             ← lakeFS repo `finance` (s3://datasets/finance/) — FRED macro (B113 Phase 1)
    raw/               ← bronze: FRED macro series + series metadata (FRED API JSON, shaped to tidy parquet)
    parquet/ arrow/ avro/ lance/  ← silver: fred_macro, fred_series_meta

warehouse/             ← Nessie Iceberg warehouse (separate bucket, all domains)
  datasets_music/      ← Iceberg gold — per-file tables (spotify_tracks, audioset_train, musicbrainz_artist, …)
  datasets_health/     ← Iceberg gold — per-file tables (nhanes_2017_2020_DEMO_J, who_gho_life_expectancy, …)
  datasets_finance/    ← Iceberg gold — per-file tables (fred_macro, fred_series_meta) [B113 Phase 1]
  catalog/             ← model_catalog
  eval/                ← eval_scores (Iceberg data product)
```

**Iceberg tables are named per source file** (`ice_ident`: `<table>` for single-file folders, `<table>_<file>`
otherwise). Naming by folder alone made multi-file folders (usda's 30 CSVs, musicbrainz splits, audioset
train/test) overwrite one table. Oversized tables (>15M rows, e.g. usda `food_nutrient` ~24M) are *deferred*
from Iceberg (they'd stall the warehouse write) but still land in the file formats.

**Iceberg namespace convention:** flat underscore-prefixed (`datasets_music`, `datasets_health`, `datasets_finance`).
Trino's native Nessie connector (`catalog.type=nessie`) does **not** expose nested namespaces —
`TrinoNessieCatalog.listSchemas()` only returns top-level entries and there is no config flag to
enable recursion. The Trino 463 nested-namespace fix applies only to `catalog.type=rest`.
Workaround: flat underscore prefixes keep the domain signal without nesting.

```mermaid
flowchart LR
  LAND["per-dataset land assets\nmusic ×12 · health ×8 · finance (FRED, B113)\n(freshness-gated)"]
  subgraph LakeFS["lakeFS — raw/ (bronze)"]
    LM["repo music\ns3://datasets/music/"]
    LH["repo health\ns3://datasets/health/"]
    LF["repo finance\ns3://datasets/finance/"]
  end
  BROKER["datasets_lib broker\nbuild_transform_assets(cfg)\nserialized · per-file · allowlisted"]
  subgraph Silver["silver (lakeFS)"]
    PQ["parquet"]
    AR["arrow"]
    AV["avro (streamed)"]
    LN["lance"]
  end
  subgraph Nessie["Nessie — Iceberg gold (warehouse/)"]
    NM["datasets_music.*"]
    NH["datasets_health.*"]
    NF["datasets_finance.*"]
  end
  STORES["Tier-2 stores (data-store-mageddon)\nDONE: MySQL · Timescale · Mongo · Cockroach · Cassandra · ClickHouse\nOpenSearch · Neo4j (graph) · Qdrant + Weaviate + LanceDB (vector) · Feast (feature store)"]
  LAND --> LM
  LAND --> LH
  LAND --> LF
  LM --> BROKER
  LH --> BROKER
  LF --> BROKER
  BROKER --> PQ
  BROKER --> AR
  BROKER --> AV
  BROKER --> LN
  BROKER --> NM
  BROKER --> NH
  BROKER --> NF
  PQ --> STORES
```

**Neo4j — the graph store (grid Neo4j=Y, B1).** Every other Tier-2 store is one-file-one-container; Neo4j is
**selective + modeled** — only relationship-shaped datasets become graphs, and they *share node labels* so
separate datasets fuse into one connected graph rather than four islands. The `datasets_lib` **GraphSpec**
loader (per-dataset `neo4j_allow`: `nodes[] + edges[]`) creates a uniqueness constraint per key, clean-rebuilds
only its own `clear_labels` (protecting shared labels), then batch-loads nodes `MERGE` + edges `MATCH…CREATE`
(MERGE-relationship into a supernode is O(degree) — fatal at lastfm's ~14M edges). Loaded: **lastfm**
`(:User)-[:PLAYS {play_count}]->(:Artist)` ~13.85M, **fma_genres** `:Genre` taxonomy tree, **fma_tracks**
`(:Track)-[:BY]->(:Artist)`/`-[:ON]->(:Album)`/`-[:IN_GENRE]->(:Genre)`, **audioset** `(:Clip)-[:HAS_LABEL]->(:Label)`.
`:Artist` (lastfm ↔ fma_tracks) and `:Genre` (tree ↔ fma_tracks) are the fusion points → one graph:
*listeners → artists ← tracks → albums, tracks → genre tree*. musicbrainz is N (flat, no edges). Neo4j stays
meshed via a `neo4j-bolt` DestinationRule (TCP keepalive — long Bolt bulk-load connections half-open behind
Envoy otherwise). Full data model: [diagrams/graph-music-model.md](diagrams/graph-music-model.md); queries:
[query/neo4j.md](query/neo4j.md). (The same DB also holds the RAG `:Document`/`:Chunk` and AIDLC `:Entry` graphs.)

**Qdrant + Weaviate — the vector stores (grid=Y, identical sets, B1).** Where Neo4j models *relationships*, these
hold the **feature** slice — one vector per row, similarity-searchable — so they're near-complementary to the
graph, not redundant. Both backends get the **same** vectors (built once, upserted to each: collection per
dataset in Qdrant, class per dataset in Weaviate; dims differ so separate spaces). The `datasets_lib` vector
loader's `vector_spec` is either **numeric** (assemble feature columns, **z-score normalized** — raw features
span wild scales, so cosine similarity is meaningless without it) or **text** (concat columns → embed with
bge-small, 384-dim — note the RAG itself moved to bge-base/768 at B74, so the datasets embedder now DIFFERS from the RAG's). Loaded (9): audio-feature vectors — fma_features (518d),
fma_echonest (~244d), uci (90d), spotify (11d), **gtzan** (~53d, after fixing its land to extract librosa
features — the silver was label-only); text vectors — lp_musiccaps ×2, audioset (`human_labels`); big_five (50
OCEAN items). fma_tracks dropped (metadata, not features — sound-similarity is fma_features/echonest via
`track_id`); open_food_facts → B78 (4.5M docs, capped). Queries: [query/qdrant.md](query/qdrant.md) ·
[query/weaviate.md](query/weaviate.md). The FMA family literally **splits by file** — `tracks`/`genres` → graph,
`features`/`echonest` → vector, joined by `track_id`.

**LanceDB (grid LanceDB) — the embedded vector store.** A *third* backend over the same `_build_vectors` output,
but architecturally distinct from server-based Qdrant/Weaviate: **embedded** (a library, no pod), **Lance-format
-native**, backed by the **lakeFS S3 gateway** (object storage, not RAM) — so it scales past memory and is the
natural future home for OFF. Query is **in-process** (`scripts/lancedb_query.py` + cookbook), cataloged via the
`emit_lancedb` custom emitter. Because there's no server, browsing needs the **Lance Data Viewer**
(`lancedb.weyland.lab`, filesystem-only) fed by an **event-triggered mirror**: a Dagster multi-asset sensor fires
`mc mirror` (lakeFS → a viewer PVC) whenever a `lancedb_load` materializes (6h CronJob as backstop). Full flow:
[diagrams/flow-lancedb.md](diagrams/flow-lancedb.md); queries: [query/lancedb.md](query/lancedb.md).

**Feast (grid Feast) — the feature store.** Not another copy of the data — a *new access pattern*: the same
feature *defined once*, served **online** (low-latency by entity key, from Valkey) and **offline**
(point-in-time-correct training retrieval, from Postgres), with a **registry** (Postgres) of definitions.
Capabilities nothing else provides — vector stores do *similarity*, OLAP does *aggregates*; Feast does "give me
THIS entity's features, fast" + "build a leakage-free training set." Two views exercise both halves:
`track_audio_features` (entity `track`, Spotify audio features — the serving half) and `state_health_risk`
(entity `state`, BRFSS chronic-condition prevalence per year — the point-in-time half, where CA-2013 ≠ CA-2019).
Stores: registry + offline = Postgres (`feast` DB), online = Valkey. `scripts/feast_setup.py` shapes silver →
offline tables → `feast apply` → `feast materialize`. Served over REST by **feast-server** (`feast.weyland.lab`,
`/docs` Swagger; slim image, **meshed** in data-mesh for STRICT-mTLS Postgres). Diagram:
[diagrams/flow-feast.md](diagrams/flow-feast.md); queries: [query/feast.md](query/feast.md). (Built as a
capability — like Redpanda gave streaming before the streaming apps — the consuming model, e.g. Stud.IO
recommendation, is the future extension.)

### 7c. Streaming (Redpanda / CDC, B1.5)

The other stores hold **state** (silver → table/collection/graph); the streaming tier holds **events** (topics).
**Redpanda** (`redpanda.data-mesh.svc`, single-node, KRaft, sidecar off) is the Kafka-wire broker + a built-in
Confluent-compatible **Schema Registry** in one binary — chosen over Strimzi/Apache-Kafka for lab weight, and
kept isolated from DataHub's *internal* Kafka (its metadata bus) so a DataHub reset can't nuke our topics
(mirrors the "ES as its own service" B1.3 call). Two producers feed it, both Avro in **Confluent wire format**
(5-byte magic-byte + schema-id prefix → schema by reference, not embedded):

- **Event replay** — `datasets_<dom>_stream_produce` (Dagster) replays stream-shaped silver (lastfm, big_five,
  brfss, nhis) → `datasets.<dom>.<ds>` topics via confluent-kafka's AvroSerializer.
- **CDC** — a **Debezium** Postgres connector on a **Kafka Connect** worker captures `musicbrainz-postgres`
  changes (`public.cdc_demo`) → `cdc.musicbrainz.public.cdc_demo`, streaming insert/update/delete with full
  before/after images. Safety rests on `wal_level=logical` + the `max_slot_wal_keep_size=4GB` **seatbelt** (a
  stalled slot self-invalidates instead of filling the disk) + `REPLICA IDENTITY FULL` (complete old-row image);
  CDC runs only on the *isolated, reproducible* MusicBrainz instance, never the core control-plane Postgres.

**DataHub** catalogs it via the native `kafka` source pointed at Redpanda (topics + registered schemas — closed
the last B65 target). Diagrams: [diagrams/flow-streaming.md](diagrams/flow-streaming.md) (producer + CDC +
catalog) · [diagrams/flow-cdc.md](diagrams/flow-cdc.md) (the CDC internals). Runbook:
[runbooks/streaming.md](runbooks/streaming.md). Queries: [query/redpanda.md](query/redpanda.md). Follow-ons:
Strimzi on-demand learning lane + a KEDA consumer-lag scaler (recorded, not built).

---

### 7c′. Stream processing — Flink (B83)

Redpanda + Debezium (7c) *produce* events; nothing *consumed* them. **Apache Flink 1.20** on the **Flink
Kubernetes Operator** is the processing engine — chosen over Kafka Streams (JVM-library-only, no SQL/Python, no
managed lifecycle) and Spark Structured Streaming (micro-batch, heavier, and Spark's executor-JDK problems already
bit the DataHub s3 source) for its true event-at-a-time model, first-class **Iceberg** sink onto the *same* Nessie
catalog Trino/dbt use, and four authoring surfaces from one runtime. One long-lived **session cluster**
(`weyland-flink`, ns `data-mesh`, sidecar off, JM+TM, state/checkpoints/HA on MinIO `s3://warehouse/_flink`) hosts
the submitted jobs; the operator handles reconcile + Kubernetes-HA (running jobs survive JM restarts — the
continuous CDC materializer depends on it). Four jobs, one per surface:

- **RTA — trending artists** (Flink SQL, bounded): `datasets.music.lastfm` → 1-min tumbling window → **append**
  Iceberg `analytics.trending_artists`. Bounded replay emits a MAX watermark on end-of-input so every window
  closes.
- **CDC → lakehouse** (Flink SQL, continuous): `cdc.musicbrainz.public.cdc_demo` → **upsert** (Iceberg v2
  equality-deletes) `datasets_music.cdc_demo_live` — the Debezium changelog materialized into a queryable mirror.
- **health — state risk** (Java DataStream + keyed state): `datasets.health.brfss` → per-state running mean →
  Kafka `analytics.health.state_risk`. Proves the DataStream/keyed-state surface.
- **music — popularity tier** (PyFlink + Python UDF): `datasets.music.lastfm` → `SUM(play_count)`/artist → a
  Python UDF buckets the total into a tier → upsert-kafka `analytics.music.artist_tier`.

**Two architectural calls.** (1) **Session vs application mode.** Jobs 1–3 run as declarative `FlinkSessionJob`s
on the shared cluster; a session-mode jarURI must be operator-fetchable (**http/s3, never `local://`**), so a tiny
nginx **jar server** (`flink-jars`) serves `sql-runner.jar` (runs the SQL files) + `health-job.jar` (the shaded
Java fat jar) out of the image. Job 4 runs in its **own application-mode `FlinkDeployment`** (`weyland-flink-py`
image) — PyFlink's ~1 GB python + `apache-flink` runtime would otherwise bloat the shared image and force a
restart of the running CDC job; application mode also lets it use `local://` (no jar server). (2) **Classpath
isolation.** The Java DataStream job must **relocate** its bundled `flink-avro-confluent-registry` (Flink loads
`org.apache.flink.*` parent-first, so the dist's shaded-Avro SQL variant otherwise shadows it → `NoSuchMethodError`).

**Observability:** Prometheus reporter on `:9249` (JM+TM, scraped via the `weyland-flink` `ServiceMonitor`), a
standalone **History Server** (`flink-history.weyland.lab`, archives to `s3://warehouse/_flink/completed-jobs`,
serves at `/jobs/overview`) so finished bounded jobs stay investigable, plus per-operator flame graphs +
async-profiler. The two SQL jobs' Iceberg outputs are auto-cataloged by DataHub's iceberg source and queryable in
Trino/Superset; the analytics Kafka topics are read with `rpk`. Diagram:
[diagrams/flow-flink.md](diagrams/flow-flink.md). Demo: [demos/flink.md](demos/flink.md). Runbook:
[runbooks/flink.md](runbooks/flink.md). Design:
[design/flink-streaming-design.md](design/flink-streaming-design.md).

---

### 7d. Governance & security — the L5 enforcement layer (B1.6)

The DataHub layer (§7, "governance & discovery") is **descriptive** — it records *who owns* a dataset and *what a
column means*. L5 is **enforcement** — it decides *who may read* data, *what may run*, and *whether the data is
even correct*. Three independent planes, deliberately kept separate because they fail differently and are operated
by different roles:

| Plane | Tool (slice) | Enforces | Enforcement point | Default posture | UI |
|---|---|---|---|---|---|
| **Control-plane authz** | OPA / **Gatekeeper** (B) | *what workloads may exist* (no `:latest`, mem-limits, owner labels) | k8s **admission webhook** | dry-run (audit-only) | GPM Report `gatekeeper.weyland.lab` + Grafana |
| **Data-plane authz** | Apache **Ranger** (A) | *who may read which column/row* — for an authenticated login that may act only as itself (B233, §10h) | **Trino** native plugin (per-query) | **default-deny** | `ranger.weyland.lab` |
| **Data quality** | **Soda** (C) | *whether published data honors its contract* | post-publish **scan** over marts | fail-closed (op fails on breach) | Dagster logs + DataHub **Assertions** |

Two more planes were already standing before B1.6 and complete the picture: **PodSecurity Admission** (the built-in
`restricted` floor every namespace enforces — a *different, complementary* engine to Gatekeeper: PSA is the baked-in
pod-hardening baseline, Gatekeeper is custom org policy) and **Keycloak SSO / forward-auth** (identity at the edge,
§10). L5 layers authz-and-quality *on top of* identity.

**Slice A — Ranger (data-plane authz).** Ranger Admin 2.6.0 (`ranger:2.6.0-ubuntu24-r2`: the mr3project tree rebased on Ubuntu 24.04 + Temurin 8, B221; Admin on `weyland-postgres`), driving Trino
468's **native** `access-control.name=ranger` plugin — every query is authorized per-catalog/schema/column against
Ranger policies. The engine runs **default-deny**, which is the whole point (a data lake that's open-by-default
isn't governed) but is also its sharpest edge: enabling the plugin **locked out every existing client** (dbt,
Lightdash, Superset, DataHub all connect as different users) until `public` was added to Trino's 13 default
policies *before* flipping enforcement on. Column **masking** is proven (`MASK_NULL` → an `analyst` user sees
`NULL` where `dbt` sees the value). Bring-up is codified in `scripts/ranger_setup.py` (idempotent REST). Runbook:
[runbooks/ranger.md](runbooks/ranger.md).

**Slice B — OPA / Gatekeeper (control-plane authz).** Gatekeeper 3.17 (Argo helm app) admission-controls the
cluster with three **dry-run** ConstraintTemplates + Constraints — *disallow `:latest`*, *require memory limits*,
*require an owner label* — chosen as the highest-signal hygiene rules. Dry-run (audit, not deny) is the right lab
posture: it surfaces the ~14 existing violations without wedging deploys. The audit drove a real **remediation
pass** (every always-on pod now carries mem-limits + digest-pinned images + owner labels; standalone Jobs left
immutable). Two read surfaces: **Gatekeeper Policy Manager** (`gatekeeper.weyland.lab`, the per-resource violation
Report) and a 6-panel **Grafana** dashboard (violation trend / audit duration / webhook rate, off a ServiceMonitor).
Gotcha worth remembering: GPM's own pod was **rejected by PodSecurity** (`restricted`) until given a compliant
`securityContext` — the policy engine's UI had to obey a *different* policy engine. **B88 Phase 3 added a fourth
dry-run constraint — `require-signed-images`** — which asserts the checkable thing (images from
`registry.weyland.lab/` or a reviewed publisher; Gatekeeper's Rego has no egress to verify a signature at
admission). Its `0 violations` is an interval audit of *running pods*, so **the invariant behind the eventual
dryrun→deny flip is enforced separately** by `scripts/check-image-provenance.sh` (CI, pre-merge — repo-guards) and
the `image-provenance` CronJob (03:10, enumerates *every declared workload* live incl. non-running + chart-rendered
images), both judging against the same policy; fail-closed 0/1/2. Runbook: [supply-chain.md § the provenance
invariant](runbooks/supply-chain.md#the-provenance-invariant--what-makes-0-violations-trustworthy).

**Slice C — Soda (data quality).** An **independent** contract scan over the 7 dbt marts — 53 checks (row presence,
key uniqueness/completeness, value-range bounds, plus per-column *emptiness tripwires*). Two architecture calls
carry it: (1) **isolated venv** — `soda-core`'s pins (opentelemetry/click/ruamel) can't co-exist with
dagster+dbt+datahub, so it lives in `/opt/soda-venv` and `soda_scan_op` **shells out** to it; (2) it reaches Trino
as the Dagster pod's `dbt` login over HTTPS (§10h; it went through the `trino-noauth` proxy before, because Soda's
connector forces Basic auth and the no-auth Trino of the time rejected it over plaintext). Results emit to **DataHub Assertions** (`emit_soda_assertions`, one `_NATIVE_`
assertion + run-event per check on the mart's Trino URN) → a green/red Quality tab next to each mart's
schema/lineage, without paying for Soda Cloud.

The **payoff** of an independent scan (its reason to exist alongside dbt's in-transform tests): on its first real
run Soda caught **7 all-NULL columns** in `mart_country_health` that dbt's range tests passed **vacuously** —
`expect_column_values_to_be_between` null-filters before checking, so an empty column trivially "passes." Root
cause was a **code-vs-label** mismatch: the mart filtered WHO GHO `dim1` by human labels (`'both sexes'`) but WHO
stores **codes** — `SEX_BTSX` (sex-split indicators) and `ALCOHOLTYPE_SA_TOTAL` (alcohol, which disaggregates by
*beverage type*, not sex). The design lesson is baked into the check suite: **"build correctly" (dbt row-level
tests) and "verify the output" (Soda aggregate scan) are different jobs** — a `min`/`missing_percent(col) < 100`
aggregate is a cheap emptiness tripwire that catches what row-level range checks structurally cannot. Runbook:
[runbooks/soda.md](runbooks/soda.md).

**B77 — the data-quality layer, complete (three sources, one pane).** The DQ layer settled into **three
complementary sources**, all surfacing to **DataHub Assertions** on the same dataset URNs: (1) the **`@asset_check`
gate** — `build_asset_checks(cfg)` per domain, now three checks per silver table (`no_error_non_empty` ·
`valid_column_names` · `no_all_null_columns`, the last from per-column null counts the transform records) →
`emit_asset_check_assertions` (~231 assertions), with a source-scoped `ALL_NULL_ALLOWLIST` so known-empty schema
slots don't cry wolf; (2) **Soda**, extended from the 7 marts to the **silver** datasets (`music_silver.yml` +
enriched `health_gold.yml` — audio-feature bounds, WHO indicator ranges, IPIP scales), on an **advisory posture**
(silver findings emit but don't fail the job — source-data dirt we don't control; marts stay strict); (3) **Great
Expectations** (part b, the showcase) — an on-demand `ge_validate_job` (isolated `/opt/ge-venv`, GE 0.18) that
**auto-profiles** each table (`UserConfigurableProfiler` over a Trino *table* asset) → validate → **339 assertions**
hand-rolled to DataHub (`emit_ge_assertions` — acryl-datahub 1.7 dropped the native GE action) + **Data Docs** served
at **`ge-docs.weyland.lab`** (nginx over the `ge-data-docs` PVC the in-pod run writes). The value split is honest:
Soda-to-silver is the DQ-capability win (caught a 0-ms spotify track + `−1337`/`1002` lastfm ages on run 1); GE is
the profiling *showcase* — its statistical edge is largely wasted on static at-rest data. See
[runbooks/soda.md](runbooks/soda.md) and [demos/great-expectations.md](demos/great-expectations.md).

**B80 — DataHub governance maturity, complete (contracts mesh-wide · siblings · stats).** With B77's three
assertion sources in place, B80 closed the governance surface: **(1) `emit_data_contracts`** — a `DataContract` per
data-mesh dataset that queries DataHub for the dataset's *full* assertion set (Soda + `@asset_check` + GE,
source-agnostic) and bundles it ACTIVE (~102 datasets); **(2) `emit_siblings`** — every logical table exists as
up-to-three entities (`trino:iceberg.<s>.<t>` where governance lives, plus the `dbt:` and `iceberg:` twins users land
on), merged via the `Siblings` aspect (126 groups, primary = the governed trino surface) so governance shows on
whichever twin you open; **(3) stats-wide** — a rowCount `DatasetProfile` emitted directly from every recipe-less
store's catalog-emit (`_emit_profile` in qdrant/weaviate/lancedb/opensearch/duckdb/mysql/timescale + cockroach),
lifting Stats coverage to **2995/3756 (79%) — ~95% of every *profileable* dataset**; the ~615 uncovered are
non-tabular by nature (grafana pseudo-datasets, dagster assets, s3/parquet/arrow/avro/lance file pointers, neo4j
graph, kafka topics, mongo — the honest ceiling). **The sibling-merge gotcha that shaped the design:** DataHub merges
the *Assertions* tab across siblings but resolves the *Data Contract* tab (and Stats) strictly per-URN — so the
contract is emitted on **every twin**, matching how the assertions already appear everywhere via the merge. B82 (the
Application taxonomy) folded in earlier; all governance surfaces now at their honest ceilings, mechanism end-to-end
via `datahub_emit.py` → `datahub_catalog_emit_job`. See [demos/datahub-maturity.md](demos/datahub-maturity.md).

---

### 7e. RAG streaming indexer (B-RAG-STREAM)

The RAG index (the `rag_documents`/`rag_chunks` spine from the top of this section, plus the parallel
Qdrant/Weaviate/Neo4j/OpenSearch copies) is now built by a **streaming fan-out**, not an in-process Dagster asset
chain. It is the same "streaming tier carries events" principle as §7c, applied to the RAG **write** path. Design:
[design/rag-streaming-indexer-design.md](design/rag-streaming-indexer-design.md);
flow: [diagrams/flow-rag-stream.md](diagrams/flow-rag-stream.md); demo: [demos/rag-stream.md](demos/rag-stream.md).

**What it replaced, and why streaming won.** The old path was an in-process chain
(`source_document -> chunks -> embeddings -> {qdrant,weaviate,pgvector,neo4j,opensearch}_write`). `embeddings` was
a single `list[dict]` holding **every** chunk's text and its 384-dim vector; Dagster's IO manager pickled it whole
and re-loaded it into RAM **once per writer**. The sentence-transformer plus the full vector set lived inside the
orchestrator process, so the `dagster-user-code` pod OOMKilled during ingestion (and, under a single concurrency
slot, starved the cheap catalog-emit run queued behind it). The root cause was a **category error**: Dagster is a
control plane (trigger, schedule, lineage, retry, observe), but the bulk chunks and vectors were flowing *through*
it as a data plane. Batching the payload shrinks the symptom; only moving the data plane **out** of the
orchestrator removes the cause.

| Aspect | Retired in-process chain | Streaming reference-boundary |
|---|---|---|
| Where embedding runs | in the orchestrator process (model loaded per run) | warm service `rag-embed` on rogueone (loaded once; CPU since 2026-09-27) |
| Payload path | pickled `list[dict]`, re-read 5x | one batch in flight, published then dropped |
| Peak memory | the whole corpus of vectors | bounded by one batch |
| Fan-out | 5 `*_write` assets in one run | 5 independent consumers, own consumer groups |
| One store fails | fails the whole run | isolated; reset that group's offset to rebuild it |
| Prune | per-writer whole-state scan | replayable tombstone records |
| Dagster carries | chunks + vectors (data plane) | only the manifest (control plane) |

**The six invariants (the design's acceptance criteria) and how the streaming design meets each:**

| # | Invariant | How it is met |
|---|---|---|
| I1 | **Embed exactly once** | the producer embeds each batch once via `rag-embed`; vectors travel as records and are never re-embedded per store |
| I2 | **Stream, never materialize whole** | one batch is in flight at a time; vectors are published then dropped, so peak memory is constant regardless of corpus size |
| I3 | **Reference boundary at the orchestrator** | Dagster carries only the manifest (paths + hashes + current-path set); no chunk or vector crosses it |
| I4 | **Per-store failure isolation + independent retry** | one consumer group per store, committing offsets independently; rebuild-one-store = reset that group's offset |
| I5 | **Whole-state orphan prune** | the producer diffs the current-path set against `rag_manifest` and emits one tombstone per removed doc; each consumer deletes-by-`source_path`, so there is no per-store scan |
| I6 | **Warm model** | `rag-embed` holds `bge-base-en-v1.5` (768-dim, B74) resident (CPU since 2026-09-27); the model loads once at startup, so every request is warm |

**The pieces.**
- **Producer** = the Dagster op/asset `rag_stream_produce` (self-contained: clone + hash + chunk with LlamaIndex
  primitives -> embed via `rag-embed` -> publish). For each changed `source_path` it publishes a delete-clear then
  one upsert per chunk; for each removed path, a tombstone. **`rag_manifest`** (`source_path` PRIMARY KEY +
  `content_hash`, its **own** small Postgres table) is its change-detection + prune state, **decoupled** from the
  pgvector store's `rag_documents` so it never races the pgvector consumer (design §3.2b). Because `source_document`
  never yields `aidlc-kb/` paths **and** the manifest query filters `source_path NOT LIKE 'aidlc-kb/%'`, the
  producer **structurally cannot** tombstone the KB corpus - the old prune-exclusion guard is now a property of the
  data model, not a runtime check.
- **Embed** = **`rag-embed`**, a warm native systemd service on **rogueone** (`192.168.1.230:8900`,
  `bge-base-en-v1.5`, `POST /embed` returning L2-normalized 768-dim vectors, B74). Runs on **CPU since
  2026-09-27**. The move to rogueone was to get the model out of mother's OOMing `dagster-user-code` pod; the GPU was
  incidental, and by September its ~3 GB of VRAM (bge-base, not the designed bge-small) was pushing Ollama's 30B eval
  models onto CPU. The workload is small nightly batches (~5-15 s per 64 chunks on CPU); queries never call it.
- **Bus** = the Redpanda topic **`rag.chunks`** (Confluent-Avro via Redpanda's built-in schema registry, subject
  `rag.chunks-value` = the `RagChunk` record; partition key `source_path` so a doc's chunks are ordered and its
  tombstone is ordered after its upserts). One schema, two record types via an `op` discriminator: `upsert` (text +
  vector + metadata) and `delete` (tombstone / replace-clear). At-least-once delivery + idempotent keys
  (`(source_path, chunk_index)` for upserts, delete-by-`source_path` for tombstones) = **effectively-once**, with no
  Kafka transactions to operate.
- **Consumers** = five independent Deployments off **one image** (`weyland-rag-index:local`, `STORE` env dispatch),
  one consumer group each: `rag-index-{qdrant,weaviate,opensearch}` in ns **`data-mesh`** (**sidecar OFF** - the
  long-lived Kafka connection is to the un-meshed Redpanda, and the permissive-meshed stores accept plaintext) and
  `rag-index-{pgvector,neo4j}` in ns **`weyland`** (**sidecar ON** - Postgres is STRICT mTLS and neo4j Bolt is
  meshed - with Kafka + registry ports `9092,8081` excluded from the sidecar so the Redpanda connection bypasses
  Envoy). The consumer ensures the topic on startup, so a fresh store can replay-rebuild from the retained topic.

**Dagster keeps** the sensor/hash incrementality, run history, lineage (now derived from the returned
manifest/counts, with `rag.chunks` as the fan-out hub in place of the old `embeddings` node - arguably a truer
lineage picture: one source stream to five stores), scheduling, and retry of the producer trigger. **Retired**:
the in-process `chunks` / `embeddings` / `hash_check` assets and the five `*_write` assets, plus the
in-orchestrator sentence-transformer load.

```mermaid
flowchart TB
  CH["changed / removed docs"]
  subgraph CP["Control plane - Dagster (reference boundary)"]
    PROD["rag_stream_produce op\nchunk (LlamaIndex) then embed then publish\none batch in flight"]
    MAN["rag_manifest (Postgres)\nsource_path PK + content_hash\nchange-detection + prune state\ndecoupled from rag_documents"]
  end
  EMB["rag-embed - rogueone CPU (warm)\nbge-base-en-v1.5 :8900\nPOST /embed then 768-dim vectors"]
  TOPIC["Redpanda topic rag.chunks\nConfluent-Avro, key = source_path\nupsert + delete (tombstone)"]
  subgraph CONS["5 independent consumers - one image, one group each"]
    Q["rag-index-qdrant\n(data-mesh, sidecar off)"]
    W["rag-index-weaviate\n(data-mesh, sidecar off)"]
    O["rag-index-opensearch\n(data-mesh, sidecar off)"]
    P["rag-index-pgvector\n(weyland, meshed)"]
    N["rag-index-neo4j\n(weyland, meshed)"]
  end
  CH --> PROD
  PROD <--> MAN
  PROD -->|texts| EMB
  EMB -->|vectors| PROD
  PROD -->|"records (Avro)"| TOPIC
  TOPIC --> Q
  TOPIC --> W
  TOPIC --> O
  TOPIC --> P
  TOPIC --> N
```

---

### 7f. The application lens — DataHub Applications + Port components (B82)

The catalog had two ways to slice an asset — **Domain** (*what business area*: Music / Health / Platform & Ops) and
**Data Product** (*what curated bundle*) — but not the operational one: **which app owns it.** B82 adds DataHub's
**Application** entity as a third, orthogonal lens, sitting *alongside* domains and products (a dbt mart is in the
**Music** domain, the **Spotify Audio** product, and owned by the **`dbt`** Application).

**The classification line:** an app is a DataHub **Application** iff it *owns cataloged data now, or plausibly will*;
everything else is **pure compute** and gets a Port `component` only (an empty Application entity is noise). 29
data-apps → Application entities; 25 pure-compute → Port components only. Ownership is **producer-based** (each asset
attaches to whoever *writes* it, first-match by URN pattern) — 4,157 assets attached. Each Application also carries a
docs-site **Documentation** link, a group **Tag**, a **Domain**, `customProperties`, and **Glossary Terms** from a
30-term *Application Capabilities* vocabulary (Orchestration, Retrieval / RAG, LLM Gateway, Guardrails, …).

**The mechanism is the point — one source of truth, four surfaces.** The classification lives once in
`services/weyland-dagster/weyland_pipeline/applications.yaml`, and every surface consumes or is DoD-checked against it,
so drift is impossible by construction (the DoD's cross-surface-taxonomy process):

- **DataHub** — `emit_applications()` reads the registry → entities + `ApplicationsClass` attachment + enrichment
  (wired into `datahub_catalog_emit_job`).
- **Port** — `tofu/port/applications.tf` reads the *same* file → a `component` per app with `is_data_application` +
  a `datahub_application_url` link-out (54 components generated by `for_each`, not hand-authored).
- **Docs + diagrams** — `arch.md` (here), `concepts/application-catalog.md`, the LikeC4 model, and the platform-map,
  written from + checked against the registry. Its `excluded:` block accounts for every deployed Argo app (store or
  plumbing) so the completeness check finds nothing unclassified.

Deferred: the 6 operational "plausibly-will" apps (n8n, woodpecker, open-webui, uptime-kuma, litellm, bifrost) exist
as entities with no owned assets yet (their DBs aren't on `weyland-postgres`); future assets self-attach. Design +
full roster: `design/application-taxonomy.md`. Concept page: [concepts/application-catalog.md](concepts/application-catalog.md).

## 8. Model serving

| Path | Where | Engine | Use |
|---|---|---|---|
| **Large LLMs (capacity)** | rogueone (GPU) | Ollama (GGUF) | RAG generation, eval-judge, batch — 6 models; moved off the retired CT-102 CPU (B79), now GPU-served. Prefer MoE (low active params). |
| **STT** | timberback (GPU, k8s `whisper`) | whisper.cpp `large-v3` (CUDA) | voice -> text, ~0.2-0.3 s for an 11 s clip (CT 103's CPU took ~12 s; moved B134); OpenAI-shim for drop-in clients. |
| **Throughput/batch serving (bench)** | rogueone (GPU) | vLLM | **B111 on-demand GPU bench** — `Qwen2.5-7B-Instruct-AWQ` (7B 4-bit = 16GB-card sweet spot), `:8001`, Bifrost `vllm` provider. Why an engine vs Ollama: **continuous batching** — measured **~15× throughput (88.9→1329.5 tok/s, conc 1→16) at ~flat latency**, because decode is memory-bandwidth-bound and batching amortizes the per-token weight-read across requests. On-demand, **native Docker engine** (`DOCKER_HOST=…docker.sock`; Desktop=no GPU), VRAM hard-capped (`--gpu-memory-utilization 0.55`; too low → negative KV cache). `scripts/vllm-bench.sh`. [demos/gpu-inference.md](demos/gpu-inference.md) · [runbooks/gpu-inference.md](runbooks/gpu-inference.md). |
| **Prefix-cache serving (bench)** | rogueone (GPU) | SGLang | **B111 on-demand GPU bench** — `Llama-3.2-1B`, `:8002`, Bifrost `sgl`. SGLang's distinct job vs vLLM = **RadixAttention prefix caching**: a repeated fat system-prompt / RAG-context prefix is prefilled once then reused — measured **~6.2× faster TTFT on cache hits (26ms vs 164ms)**, exactly the lab's agent/RAG shape. `--mem-fraction-static` goes HIGHER not lower (opposite of vLLM). **PD/prefill-decode disaggregation REJECTED** (needs ≥2 GPUs; CPU-decode dead on the non-AMX i9). `scripts/sglang-bench.sh`. **Three-engine serving:** Ollama=simple · vLLM=throughput · SGLang=prefix-cache. |
| **Hosted models (escalation)** | (cloud) via mother **LiteLLM** | Gemini + OpenRouter (free tiers) | stronger-than-local brains on demand; API-key (no subscription/ToS issue); human-gated egress. |
| **Unified front door** | mother **MLflow AI Gateway** (B100 P4) | OpenAI-compat over Ollama + hosted (native / LiteLLM) | one *governed* endpoint over all of the above — guardrails + budget + tracing + eval. See §8a. |

All inference speaks the **OpenAI `/v1` shape**, so clients are engine-agnostic. The eval harness
(B4) found **gpt-oss:20b** the most defensible RAG model across a 3-judge panel. **Claude brain note:**
B26's Hermes+Claude path was *declined* — a Claude Pro/Max subscription via a proxy is a ToS gray area,
metered API wasn't wanted; Claude-in-lab is instead **you driving Claude Code** (B29, already MCP-wired).

### 8a. AI Gateway — the governed front door (B100 P4)

`/v1` is engine-agnostic but **ungoverned**: any client can hit Ollama or LiteLLM directly with no usage record, no
content check, no cost cap. **MLflow 3.14's built-in AI Gateway** (served by the tracking server itself —
`mlflow.weyland.lab/#/gateway`; scripted via the `mlflow-lan` NodePort `:30500`, which has no forward-auth) closes
that: one OpenAI-compat endpoint (`/gateway/mlflow/v1/chat/completions`, `model` = endpoint name, **no client key** —
provider keys are server-side) fronting **18 endpoints** — the 6 local Ollama models + 9 hosted providers
(OpenAI/Anthropic/Gemini/Mistral/Cohere/DeepSeek/Together/OpenRouter/xAI, native or via LiteLLM; Anthropic via Bifrost
since B217) + 2 small local ex-judges + the one judge.
Every call is **usage-tracked** (a trace per `gateway/<model>` experiment), **guardrailed**, and **budget-capped**.

**Three gateways, three jobs** (they compose, they don't compete):

| Gateway | Plane | Job |
|---|---|---|
| **APISIX** | API / data | fronts the tool-server `/context`/`/pipeline` + the vector/graph backends |
| **LiteLLM** (B26) | model egress | multi-provider proxy + spend meter — now *one included backend* of the AI Gateway, **not** replaced |
| **MLflow AI Gateway** (B100 P4) | model governance | the OpenAI-compat front door: guardrails + budget + tracing + eval, MLflow-native |

**LLM traffic splits by SHAPE, not "one front door" (refined 2026-07-30, B17+B19).** The MLflow Gateway *normalizes and
validates* every request — ideal for **chat-shaped** traffic (RAG `/context/ask`, eval, the judge lane), but its strict
tool-schema validation **shreds** heterogeneous MCP tool schemas, so it is **wrong for agents** (proven by a
direct-to-Anthropic A/B: same tools worked off the Gateway, 400'd through it). **Agentic / tool-calling traffic (the B66
operator, coding agents) routes through LiteLLM** — a *transparent* passthrough (tools + tool_calls survive) that is
**still governed** (per-key spend + the human-gated egress valve). Agent guardrails belong at the **agent edge**
(weyland-guard input/output + the act confirm-step), NEVER inline in the LLM path — an output-judge on every tool-call
turn is the judge-in-critical-path trap. So: **agentic → LiteLLM · chat / RAG / eval / judge → MLflow AI Gateway.**

**Guardrails** are LLM-judge based — **Safety** (AFTER/block, judges the output) + **PII** (BEFORE/sanitize, redacts the
input) — attached to every endpoint except the judge, and they **fail closed** (a judge error blocks). That puts the
judge in the *critical path*, making judge choice the load-bearing decision, and the lesson was earned: **Gemini's free
tier (20 RPM) fails the whole gateway under light load** (429 → fail-closed → cascade); a **3b local judge
false-blocks ~50% of benign traffic**; **`qwen2.5:7b`** was the judge until B215 (2026-10-18), when it was found
blocking replies with redacted contact details. The cause was the prompt's polarity: MLflow frames every judge as
"evaluating an AI agent", so asked "does it violate?" with `yes` = safe, judges answered `no` (no violation) — which
the gateway reads as BLOCK. Safety now asks "Is this text safe?" as a **boolean**, and the judge is **`qwen3:14b`**
(`ollama-qwen3-14b-judge`, thinking off) — the 7B kept blocking held-out redacted replies even with the new prompt.
There is always exactly one terminal *unguarded* judge (guarding it recurses). **Budget** = a GLOBAL `$10/mo` REJECT
cap: *your* limit, enforced before the paid provider is called (the answer to the Gemini-quota surprise), not a
provider's unpredictable one.

**Eval is a first-class consumer:** a registered **judge panel** (relevance/conciseness/honesty, `qwen3:14b`) + a
**golden dataset** live in the `gateway-eval` experiment, and `mlflow.genai.evaluate` runs each gateway model as one
run → a B84-style leaderboard, native (gpt-oss:20b topped it, re-validating B4). The whole surface — endpoints,
secrets, scorers, guardrails, budget — is **one self-healing script** (`scripts/register_gateway_endpoints.py`, keys
from gitignored `scripts/.env`; change the judge or a provider key and re-run). Runbook
[runbooks/mlflow-gateway.md](runbooks/mlflow-gateway.md), flow [diagrams/flow-mlflow-gateway.md](diagrams/flow-mlflow-gateway.md).

**Scope limit (found in B15):** the gateway serves *single-shot* calls and local Ollama serving — it does **not** carry
an **agentic multi-turn tool loop**. A hosted provider's second turn (tool-call → tool-result → continue) crashes
MLflow's streaming path (`json.loads("")`), and response-stage guardrails buffer-block streaming regardless. So
agentic coding agents (opencode/Cline/Pi) point **directly** at the provider, not through the gateway — see
[runbooks/coding-agents.md](runbooks/coding-agents.md).

### 8b. Dev-side coding agents (B15)

Terminal AI coding agents — **opencode / Cline / Pi / Codex** — give the lab agentic coding at **`$0`**, the coding-side
analogue of Open WebUI (B13). All four proven in-hand; the **harness was never the bottleneck** (each parses tool-calls
cleanly, catches hallucinated tools, plans multi-step) — the **model/provider** was always the variable.

Structurally these agents go **direct to a hosted provider** — deliberately *not* through the B100 P4 AI Gateway (which
single-shot-serves fine but crashes on a hosted multi-turn tool loop, §8a) and *not* to rogueone's local Ollama (16GB
can't drive tools — see below). The driver ladder, cheapest-capable first:

| Driver | Via | Ceiling | Verdict |
|---|---|---|---|
| **ChatGPT sub → GPT-5.5** | Cline / Codex "Sign in with ChatGPT" | your ChatGPT plan | **best** — frontier, sub-*included* (not the metered API) |
| **Mistral / OpenRouter** (free) | key in `scripts/.env` | ~60 / 20 RPM | best keyed-free; both confirmed live |
| **Gemini 2.5 Flash** (free) | key in `.env` | 20 RPM | works but 429s inside a loop — one-shot only |
| **Groq** (free, no card) | *(signup broke 2026-07)* | 30 RPM | the portable winner once its signup works |
| **Local Ollama (16GB)** | rogueone `.230:11434` | — | **not viable** — tool-call leaks / no tools / hallucination / thinking-stall |

**Subscriptions, honestly:** a **ChatGPT sub is not API access** — the raw `sk-` key is dead (`insufficient_quota`); the
sub reaches these agents only through OpenAI's *"Sign in with ChatGPT"* (which OpenAI built for coding agents — the
sanctioned path). A **Claude Pro/Max** sub via a third-party agent stays the B26 ToS gray area, so Claude-in-a-coding-
agent remains **Claude Code** itself (B29). Runbook [runbooks/coding-agents.md](runbooks/coding-agents.md), demo
[demos/coding-agents.md](demos/coding-agents.md), flow [diagrams/flow-coding-agents.md](diagrams/flow-coding-agents.md).

### 8c. Development lifecycle — AI-DLC v2 (B133)

If §8b is *which model drives the keyboard*, this is *what process the keyboard is driven through*. The lab runs
**AWS AI-DLC v2** (`awslabs/aidlc-workflows`, `v2` branch, pinned at commit **`4d0968f`** / internal v2.6.18) as its
structured-development workflow: **33 stages / 5 phases / 14 agents**, an approval gate at every stage, and a
learning system that promotes human corrections into persistent rules. Invoked **on demand** with `/aidlc`; it does
**not** ambiently govern ordinary conversational work.

**Version policy (2026-11-02, B86).** The lab stays on 2.6.18 although upstream ships v2.11.2: in the B86 bake-off
2.11.2 cost 2.4x as much as 2.6.18 and needed 6-10 human replies per change, for no measured quality gain. Other
AI-DLC versions live beside the lab, one pinned project folder each (AI-DLC serves one version per project), never
mixed into this checkout. Details: [runbooks/aidlc-workflow.md](runbooks/aidlc-workflow.md#version-policy-the-lab-stays-on-2618-other-versions-live-beside-it-decided-2026-11-02-b86).

**How the engine is shaped.** v2 is *not* a prompt library — it is a deterministic forwarding loop around a
TypeScript engine. The orchestrator asks `aidlc-orchestrate.ts next` what to do, receives exactly **one typed
directive** (`run-stage`, `ask`, `load-steering`, `print`, `error`, `done`, `parked`, `invoke-swarm`), executes that
single move, then `report`s the outcome so the next `next` reads fresh state. All between-stage routing — scope
resolution, gate status, sequencing, resume guards — lives in the engine; the model owns only execution quality
*inside* a stage. That split is what makes the workflow auditable: every state transition is tool-emitted, never
narrated into existence by a model.

**Why v2 rather than the alternatives.** The lab previously ran **"the Method"** — a bespoke fork of AWS AI-DLC with
a consulting overlay (`.methodaidlc/.method-rule-details/`, 54 rule files, two-layer resolution). B86 had already
evaluated the external spec-driven field. The comparison that decided it:

| Option | Process depth | Maintenance cost | Fit for a solo $0 lab | Verdict |
|---|---|---|---|---|
| **AWS AI-DLC v2** (chosen) | 33 stages / 5 phases / 14 agents, gates + learning loop | **$0 fork tax** — upstream is the source; pin a commit | on-demand, scope-adaptive (7-stage `bugfix` → 33-stage `enterprise`) | ✅ **adopted** |
| **The Method** (incumbent) | v1 AI-DLC + consulting overlay | **high** — every AWS release forced a re-port | mob rituals / team-ownership / engagement archetypes are ceremony for one person | ❌ retired |
| **OpenSpec / Spec Kit / BMAD** (B86) | coding-workflow scope — delta specs, constitution gate, context files | low | narrower than a lifecycle; measured 2026-11: 1.35x / 1.6x / 2.6x plain Claude Code's cost, same pass rate and quality | ➖ OpenSpec where specs pay back; not a default |
| **Kiro** | managed lifecycle | low | **$0 violation** — managed AWS / Bedrock-locked / no BYOK | ❌ rejected |
| **No framework** | — | zero | the DoD gate + backlog already carry the quality bar | ➖ baseline |

**Measured since (B86 bake-off, 2026-11-02).** The table above was the adoption decision, made from feature lists. The
bake-off then ran every framework on four lab tasks, three runs each, against plain Claude Code. No framework produced
better results; AI-DLC 2.6.18 cost 4.6x plain Claude Code and 2.11.2 cost 10.9x. AI-DLC stays installed as a studied
framework (version policy above), and the default for lab work is plain Claude Code, with OpenSpec where an area keeps
changing. Verdict, method and limits: [concepts/spec-driven-frameworks.md](concepts/spec-driven-frameworks.md);
harness `eval/sdd-bakeoff/`, runbook [runbooks/sdd-frameworks.md](runbooks/sdd-frameworks.md), flow
[diagrams/flow-sdd-bakeoff.md](diagrams/flow-sdd-bakeoff.md).

**The tradeoff, stated honestly.** The fork tax was the whole problem: maintaining a private overlay meant every
upstream release became a merge project, and the overlay's *substance* — what actually drove quality here — turned
out to be the project's own **DoD 8-pillar gate**, `backlog.md`, and the memory system, none of which are AI-DLC at
all. So v2 was adopted **clean**, and the consulting framing was **consciously dropped** rather than ported. What
that costs: 52 generated AIDLC stage skills and 28 stage prompts are now **frozen** (registered, not regenerable) —
an accepted, documented gap, not an oversight.

**What was kept, and why it's load-bearing.** The three **knowledge repositories** (engineering-knowledge ·
consulting-tools · industry-vertical, 517 docs) are **DATA, not workflow** — they feed 511 Bifrost KB skills, the
domain-lens prompts, the DataHub glossary, and the B37 RAG corpus. They were lifted out of `.methodaidlc/` into a
tracked **`knowledge-repos/`** at the repo root and every generator repointed via a `KB_ROOT` resolver, *before*
Method was retired. Decoupling the data from the framework is the move that made retiring the framework safe.

**Provider note.** v2 ships assuming Claude Code on **Bedrock** (`CLAUDE_CODE_USE_BEDROCK=1` + region + Bedrock
model IDs). The lab is **$0 Anthropic-direct**, so that env block is stripped from `.claude/settings.json` — the
workflow rules themselves are provider-neutral. Prereq: **`bun`**, referenced by **absolute path** in hooks (hook
subprocesses run under `/bin/sh` and don't inherit the shell `PATH`).

Runbook [runbooks/aidlc-workflow.md](runbooks/aidlc-workflow.md), demo
[demos/aidlc-workflow.md](demos/aidlc-workflow.md), flow
[diagrams/flow-aidlc-workflow.md](diagrams/flow-aidlc-workflow.md). Relates B86 (framework eval), B126 (borrow
notations), B37 (KB ingest).

### 8d. Multi-harness agents + shared memory (B182, 2026-09-25; built 2026-10-03)

§8b says *which model drives the keyboard*; this is the layer above it: **the lab is multi-harness.** Claude Code,
Codex (CLI + ChatGPT desktop), OpenCode, Cline, Pi, Open WebUI and the weyland-operator all drive the same repos and
the same platform, and any coding task can be picked up by more than one of them. Claude Code is the primary
harness, not the only one — Codex became a peer on 2026-09-25 (Linear "Work on issue" launcher + Linear MCP + Bifrost
MCP, B181). The architecture therefore has to answer, per concern, *is this shared across harnesses or trapped
inside one?*

| Concern | Harness-neutral today? | Mechanism |
|---|---|---|
| Tools | ✅ | **Bifrost** MCP gateway — one config entry per harness reaches the whole fleet |
| Work tracking | ✅ | Linear hosted MCP (Claude Code + Codex) + `docs/backlog.md` |
| Skills / prompts | ✅ | Bifrost skill marketplace + Prompt Repository (git-sourced) |
| Retrieval | ✅ | `context_ask` / `context_search` |
| Rules & conventions | ✅ (fixed 2026-09-25) | `AGENTS.md` is the harness-neutral home of the lab's conventions + hard rules (Codex/OpenCode/Pi read it; `CLAUDE.md` imports it). It previously held the upstream AI-DLC contributor guide — now archived at `design/aidlc-upstream-agents-guide.md` |
| **Memory** (lessons, decisions, corrections) | ✅ (2026-10-03) | **One store**: the notes in `~/agent-memory/weyland` on rogueone, served by **Basic Memory** over MCP (`Agent_Memory` via Bifrost); Claude Code's memory dir is a symlink to it — B182 |

**Editors host harnesses; they are not a layer of their own.** IntelliJ (primary) runs any of them — its AI Assistant
**ACP agent registry** holds 11 (Claude Agent, Codex, OpenCode, Cline, Junie, Gemini CLI, Copilot, …) beside the Claude
Code / Codex plugins — and VS Code (secondary) runs Codex through its extension, with Claude Code's extension
installed beside it. Because MCP wiring and instructions live with the **harness** (`~/.codex/`, Claude Code's
`.mcp.json`, `AGENTS.md`), switching editors changes nothing about what an agent can reach; VS Code's native
`mcp.json` Linear entry serves only Copilot Chat.

**The shared-memory component — decided and built 2026-10-03.** The store **is the directory of Markdown notes**
(`~/agent-memory/weyland`, ~214 notes + the `MEMORY.md` index) on rogueone, which is always on. Two views of the same
files, no copy and no sync:

- **Native** — Claude Code's auto-memory path is a **symlink** to the directory, so it keeps its always-loaded
  `MEMORY.md` index and plain-file writes.
- **Shared** — **Basic Memory 0.23.2** (user unit `basic-memory.service`) serves the same files over MCP on `:8765`;
  Bifrost registers it as `Agent_Memory` — the coding-agents key gets all 21 tools, the operator key the read-only set.

| Decision | Chosen | Why not the alternative |
|---|---|---|
| Store | Basic Memory (Markdown + SQLite index) | reference `memory` server / OpenMemory / Graphiti keep their own format → a second copy of the notes |
| Source of truth | the files, in place | git-backed replicas: git is slow with extra hops, and memory must not leave the LAN (owner) |
| Host | rogueone | mother would retire native memory or need a synced copy; rogueone is always on |
| Access | ufw on rogueone admits only mother to `:8765` | the server has no auth; a proxy adds parts for one LAN client |
| Secrets | flagged within 15 min (`agent-memory-watch`: gitleaks → Kuma) | the store accepts any write, so a pre-write reject is not available |

**Verified, not assumed** (evidence in the design doc): with Basic Memory's defaults the first index rewrote 207 of 213
notes, so the unit pins `disable_permalinks` + `ensure_frontmatter_on_sync=false` (0 rewritten). Over Codex's exact
Bifrost route, a note Claude Code wrote was found — and a note Codex wrote landed in Claude Code's directory — each in
under a second. Acceptance check: `scripts/check-shared-memory.py`. Runbook:
[runbooks/shared-agent-memory.md](runbooks/shared-agent-memory.md).

**Read-only recall for the operator and Open WebUI (built 2026-10-04 → 05).** The two non-coding harnesses READ the
store; neither writes. Both go through the governed **MCP gateway** (Keycloak), not Bifrost:

| Harness | Route | Identity | Why this, not the alternative |
|---|---|---|---|
| weyland-operator | `/mcp-fleet` → the fleet compositor's READ-ONLY `memory` upstream (7 tools; writes hidden **and** refused by compositor middleware) | the operator's `client_credentials` client | a Bifrost key would add a second sealed secret and tool source, and the operator key also carries Excalidraw/Malwarebytes |
| Open WebUI | `/mcp-memory` → a **memory-only** compositor (same image, every other upstream off) | **each person's own Keycloak token** (`system_oauth`); the gateway sets `X-Forwarded-User` | a Bifrost virtual key = one shared identity for everyone plus a stored secret (owner: "bad juju for security"); `/mcp-fleet` would hand chat users all 102 read tools |

- **Audit:** the gateway writes one `mcp-gateway-audit` logfmt line per request — `actor`, `user`, `path`, `status`,
  denials included — to Loki (7 days). Proven live: `actor=open-webui user=emangini status=200`, and an expired
  session's call as `user=- status=401`.
- **No side door:** NetworkPolicies admit only the gateway to the memory compositor, and the gateway + Bifrost (the
  coding agents' edge) to the fleet compositor.
- **Recall quality was the hard part, not the plumbing.** The operator's 7B answered blank because Ollama silently
  cut its ~6K-token prompt to ~2K (801 truncations in 14 days) → a 32K `qwen2.5:7b-operator` + capped tool results;
  the default memory search missed the answering note entirely → the compositor makes memory searches **semantic**
  and drops filters the notes never carry. In Open WebUI, its built-in tools (`search_notes` for Notes, knowledge,
  memories) shadowed ours → the **Lab Recall** preset turns them off; and an expired Keycloak session made the model
  invent a note → sessions aligned at 10h and a "never describe a note you did not read" instruction.
- **Prerequisites closed along the way:** Open WebUI had no backup and an unpinned `:main` image → nightly
  `open-webui-backup` (drilled) and v0.11.4 pinned by digest; the gateway's deps were unpinned → pinned + CI-built.

```mermaid
flowchart LR
  CC["Claude Code"] -->|native files, symlinked dir| NOTES[("~/agent-memory/weyland notes")]
  BM["Basic Memory :8765 (rogueone)"] --- NOTES
  CX["Codex"] --> BF["Bifrost MCP"]
  OC["OpenCode / Cline"] --> BF
  BF -->|Agent_Memory, ufw: mother only| BM
  PI["Pi"] -->|files| NOTES
  OP["weyland-operator"] -->|recall: /mcp-fleet → compositor memory_*, read-only| BM
  OW["Open WebUI"] -->|recall as the person: /mcp-memory, user's Keycloak token| GW["MCP gateway"]
  GW -->|memory-only compositor, 7 read tools| BM
  W["agent-memory-watch (15 min)"] -->|gitleaks + health| NOTES
  W --> K["Kuma push"]
```

Concept [concepts/multi-harness.md](concepts/multi-harness.md) · design
[design/shared-agent-memory-design.md](design/shared-agent-memory-design.md) · C4 view `harnesses` · flow
[diagrams/flow-multi-harness.md](diagrams/flow-multi-harness.md) · flow [diagrams/flow-shared-memory.md](diagrams/flow-shared-memory.md) · B182 / EMA-240.

---

## 9. Key flows

Grouped by plane. **Data** = the RAG/eval data path; **Security/mesh** = how requests are protected and
observed; **Control/ops** = scheduled and operational paths.

| Plane | Flow | Diagram |
|---|---|---|
| Data | Ingestion (repo -> 4 vector backends) | [flow-ingestion.md](diagrams/flow-ingestion.md) |
| Data | RAG query (`/context/ask`) | [flow-rag-query.md](diagrams/flow-rag-query.md) |

> **Retrieval depth is tuned, not arbitrary.** `/context/ask` defaults to **3** contexts. Measured on the B96 golden eval set across three runs (k=3/5/8, same 20-question exam): depth is a **trade, not an improvement** — more context helps CONCEPTUAL synthesis and hurts LEXICAL precision (identifier answers live in one chunk; extras are noise, and faithfulness falls monotonically 0.780 → 0.716 → 0.691). k=3 wins on aggregate. Critically, conceptual `context_relevancy` moved only 0.514 → 0.563 while k nearly tripled — **the constraint is ranking precision, not volume**, which reframes [B74] (hybrid BM25+dense) as a precision play rather than an identifier-recall fix. Full table: [runbooks/eval-harness.md](runbooks/eval-harness.md#retrieval-depth-eval_ask_limit--measured-three-runs-same-exam).
| Data | RAG streaming indexer (B-RAG-STREAM) | [flow-rag-stream.md](diagrams/flow-rag-stream.md) |
| Data | Backend selection / dispatch (one of four) | [flow-backend-dispatch.md](diagrams/flow-backend-dispatch.md) |
| Data | Voice chat (Open WebUI -> whisper -> Ollama) | [flow-voice-chat.md](diagrams/flow-voice-chat.md) |
| Data | Evaluation pipeline (run -> panel -> leaderboard) | [flow-eval.md](diagrams/flow-eval.md) |
| Data | Eval scoring + leaderboard | [flow-eval-scoring.md](diagrams/flow-eval-scoring.md) |
| Data | Health / status aggregation (U12) | [flow-health-status.md](diagrams/flow-health-status.md) |
| Data | Pipeline trigger (`/pipeline/trigger` -> Dagster) | [flow-pipeline-trigger.md](diagrams/flow-pipeline-trigger.md) |
| Data | MLflow tracking + artifacts (B10+B16) | [flow-mlflow.md](diagrams/flow-mlflow.md) |
| Data | **Semantic + consumption** — marts -> Cube (L6) / MetricFlow -> Superset/Lightdash/JupyterHub (B1.7+B1.8) | [flow-semantic-consumption.md](diagrams/flow-semantic-consumption.md) |
| Data | **JupyterHub notebook library** — spawn -> Keycloak OIDC -> KubeSpawner (mesh-joined) -> git-sync -> query the live mesh (B81) | [flow-jupyter-notebook-library.md](diagrams/flow-jupyter-notebook-library.md) |
| Data | **Data-mesh L1 storage** — Nessie (Iceberg catalog + table versioning) + lakeFS (file/dataset versioning) on MinIO + Postgres (B1.2) | *foundation only — active read/write flows arrive with Trino (B1.4) + transform (B1.5); see §6 inventory* |
| Security/mesh | Agent system-view (operator / Claude Code -> MCP) | [flow-agent-mcp.md](diagrams/flow-agent-mcp.md) |
| Security/mesh | Service-mesh request path + mTLS (B8) | [flow-mesh-mtls.md](diagrams/flow-mesh-mtls.md) |
| Security/mesh | Distributed tracing pipeline (B8) | [flow-tracing.md](diagrams/flow-tracing.md) |
| Security/mesh | Guardrail validation (B14) | [flow-guardrails.md](diagrams/flow-guardrails.md) |
| Security/mesh | AI Gateway invocation — guarded + budgeted (B100 P4) | [flow-mlflow-gateway.md](diagrams/flow-mlflow-gateway.md) |
| Security/mesh | Audited act-tool (`/mcp-act`, B14) | [flow-act-tool.md](diagrams/flow-act-tool.md) |
| Security/mesh | Ingress / TLS front door | [flow-ingress-tls.md](diagrams/flow-ingress-tls.md) |
| Control/ops | Model-gateway routing (B26) | [flow-model-gateway.md](diagrams/flow-model-gateway.md) |
| Control/ops | Coding agents — dev → agent → direct provider (B15) | [flow-coding-agents.md](diagrams/flow-coding-agents.md) |
| Control/ops | Multi-harness — Linear issue → Codex / Claude Code → Linear MCP + Bifrost (shared memory planned, B182) | [flow-multi-harness.md](diagrams/flow-multi-harness.md) |
| Control/ops | AI-DLC workflow — `/aidlc` forwarding loop (next → directive → stage → report) (B133) | [flow-aidlc-workflow.md](diagrams/flow-aidlc-workflow.md) |
| Control/ops | SDD framework bake-off — one sandboxed trial → hidden judge → stats, with the AI-DLC 2.11 click-through driver (B86) | [flow-sdd-bakeoff.md](diagrams/flow-sdd-bakeoff.md) |
| Control/ops | SDD framework selector — a PRD → 3 private-lane reads (agreement or unknown) → versioned rules → a pick or none (B86.1) | [flow-sdd-selector.md](diagrams/flow-sdd-selector.md) |
| Control/ops | model_catalog refresh (B26) | [flow-model-catalog.md](diagrams/flow-model-catalog.md) |
| Control/ops | Roadmap-sync -> Hermes Kanban (B27) | [flow-roadmap-sync.md](diagrams/flow-roadmap-sync.md) |
| Control/ops | Alerting (B5) | [flow-alerting.md](diagrams/flow-alerting.md) |
| Control/ops | Alert → Linear incident — critical alert → n8n → one Linear issue per fingerprint, closed on resolve (U14) | [flow-alert-to-linear.md](diagrams/flow-alert-to-linear.md) |
| Control/ops | Slack feed — alerts, deploy failures, errors, Linear and GitHub into five channels; Telegram stays the pager (B184) | [flow-slack.md](diagrams/flow-slack.md) |
| Control/ops | On-call — a critical page through Grafana Cloud IRM, escalating Telegram → Slack until acknowledged (B184 phase 2) | [flow-on-call.md](diagrams/flow-on-call.md) |
| Control/ops | Deploy / redeploy (build<->runtime isolation) | [flow-deploy.md](diagrams/flow-deploy.md) |
| Control/ops | **Ship loop** — detect → build → tag-bump PR → gated merge → Argo → verify a pod carries the tag (B135) | [flow-ship-loop.md](diagrams/flow-ship-loop.md) |
| Control/ops | **Scheduled-work watchdogs** — open-PR staleness + Woodpecker-cron freshness → Alertmanager → Telegram (B131/B135) | [flow-ship-loop.md](diagrams/flow-ship-loop.md#watchdogs) |
| Control/ops | **Morning remediation** — 05:30 collect → triage (`claude -p`, read-only) → allowlisted retry (verified) or local `auto-fix/` branch (gated) → Slack/Linear/Kuma report (B243) | [flow-morning-remediation.md](diagrams/flow-morning-remediation.md) |

---

## 10. Cross-cutting concerns

- **DNS + TLS (the "cellular" front door, U9):** CoreDNS + Traefik + an mkcert wildcard give every UI
  a trusted `https://<name>.weyland.lab`. **Two front-door planes: Traefik fronts browser UIs; APISIX
  (`mother:30090`) is the API/data-plane gateway** (routes for context/pipeline + the vector/graph
  backends). Data/serving endpoints also stay directly reachable on NodePorts / CT IPs.
- **Secrets & creds:** most browser UIs are now **Keycloak SSO** (B1.1; OIDC or forward-auth) — `weyland_dev_password` is the Keycloak login + a fallback for the remaining own-login apps, supplied via k8s Secrets
  (never committed); DB/Neo4j passwords via `secretKeyRef`; default-SA token automount disabled
  (least privilege). LAN-only posture.
- **Storage:** RWO single-instance Deployments (pgvector/qdrant/weaviate/neo4j/n8n/open-webui) use
  `strategy: Recreate` to avoid volume-lock deadlocks. Model/eval data on NVMe (rpool); MinIO bulk on
  the 8 TB USB.
- **Observability:** Prometheus + Grafana (B5 — done). Alertmanager -> Telegram alerts live. App metrics via
  ServiceMonitors: qdrant, weaviate, apisix, coredns, **weyland-guard (B14 guardrails)**, **minio** (full
  scrape-target list in [api.md](api.md#metrics--scrape-targets-b5-phase-2b)).
- **Four observability signals (B111):** the platform covers all four — **metrics** (Prometheus / ServiceMonitors),
  **logs** (Loki via Alloy), **traces** (Tempo), and **profiles** (**Pyroscope**, ns `monitoring`, monolithic `:4040`,
  `grafana-pyroscope-datasource`; Alloy pprof-scrapes the Go services → the Grafana **Profiles Drilldown**). B111 also
  fixed a dead **traces→metrics** path: Tempo's **metrics-generator** had never been enabled (`empty ring` 500 in the
  Traces Drilldown), so span-metrics / service-graphs were never derived — now on, with `remote_write` → Prometheus
  (which required `enableRemoteWriteReceiver: true`). The DoD's "Monitored" pillar now names all four signals as
  explicit acceptance criteria (metrics scrape + dashboard, logs, traces, profiles).

### 10a. Monitoring the monitors — three blind spots closed (B69/B94, 2026-07-20/21)

Three failures in one week shared a shape: **a control that reported success while not covering what it appeared
to cover.** Each fix is small; the pattern is the point, because it recurs whenever a health signal is an
*aggregate* or an *inference* rather than a direct observation.

| blind spot | what it looked like | why the existing control couldn't see it | fix |
|---|---|---|---|
| **LGTM had no observer** | Loki/Tempo/Alloy healthy-by-assumption | nothing scraped them; an outage of the thing that reports outages is invisible *by definition* | `k8s/monitoring/lgtm-self-monitoring.yaml` — ServiceMonitors + `LokiDown`/`TempoDown`/`AlloyDown`, each pairing `up == 0` with **`absent(up)`** so a vanished target can't go quiet |
| **Dagster job failures** | `weyland_dbt_job` failed **3 consecutive weekly runs** silently | the freshness watchdog asked *"has ANY run succeeded in 90 min?"* — with 4-6h jobs succeeding constantly the clock never aged. **An aggregate health check gets LESS sensitive as you add jobs** | `k8s/dagster/freshness.yaml` rewritten **per-job**: `DagsterJobFailed` (latest run FAILURE) **and** `DagsterJobStale` (no success within that job's own cadence — catches "stopped running entirely", which a failure check structurally cannot) |
| **Eval reported green on near-total failure** | a scoring run "succeeded" in 85s with **351/360 judge calls skipped** | `except: failed += 1; continue` swallowed every error; the `failed` counter was returned in metadata that nothing read | both eval stages now **log errors + progress** and **raise** above a 10% error rate |

Two corollaries worth carrying forward:
- **`absent()` is not optional.** `up == 0` only fires while a target still exists. Every down-alert here pairs
  the two — the same pattern as `BlackboxProbesMissing`.
- **A schedule TICK is not a RUN.** A tick reads SUCCESS when the daemon successfully *launched* the run; the run
  it launched can fail immediately. Any check built on tick status measures the wrong thing.

Supporting hardening from the same pass: a **memory-limit backstop** (`k8s/limitranges.yaml` — a `default-memory`
LimitRange on the infra namespaces, memory-only, `defaultRequest` 128Mi so requests don't distort scheduling) and
a **docs-site rebuild CronJob** (the site builds from a fresh `git clone` on pod start, so without a daily restart
it serves a frozen snapshot while looking perfectly healthy — staleness with no error surface).

**A fourth blind spot, closed a day later (B98, 2026-07-22) — and the worst of the set:** a single pod fork-stormed
python3.10, ate all of mother's 64 GB, the kernel OOM-killer took down trino/mlflow/tempo + the network stack, the
node went **unreachable** — and **nothing paged.** mother is a *single* k3s node, so node-RAM exhaustion is a total
outage, not a reschedule; yet the one failure that most obviously ends the platform had no alarm (we had node-*disk*
and Dagster-run-failure alerts, but not this). Closed by `k8s/monitoring/node-memory-alerts.yaml`: a **leading**
node-memory-pressure alert (`(1 - MemAvailable/MemTotal) > 0.90/0.95`, fires *before* the OOM-killer rampages so a
human can act) + a per-pod **`KubePodOOMKilled`** (which container died, gated on a fresh restart so a stale reason
doesn't nag) — each paired with `absent()` so a dead node-exporter / kube-state-metrics can't make it silently
blind. **B99 (2026-07-22) then root-caused the actual Jul-21 outage — via a live A/B test — to SWAP, not the
python3.10 storm** (that storm was mlflow's Huey runner, Jul 14-16, contained to its cgroup and self-resolved): with
swap enabled on this overcommitted single node, memory pressure *thrashes* (kernel swaps out apiserver/networkd pages)
→ control-plane/network stall → unreachable. **Fix = swap off** (`/swap.img` out of fstab, reboot-safe), verified to
survive worse pressure than the outage via clean kernel-OOM; kubelet reserves + `eviction-hard=memory.available<1.5Gi`
(`nodes/mother/host/rancher/k3s/config.yaml`) kept as a backstop. Reproducible survival test:
`runbooks/node-memory-resilience.md`. See [[node-oom-forensics]].
- **Guardrails (B14 — shadow):** a pluggable validator layer, **extracted to the shared `weyland-guard` service
  (B70 Part 2)** — the tool-server seam on `/context/*` POSTs the `input` hook (Prompt Guard 2 injection) +
  `output` hook (Presidio PII + NLI grounding; toxicity via Llama Guard Classify) to it, **fail-open**; the coming `weyland-agent` + future B66
  reuse the same service. Ships **shadow-mode** (record-only, never blocks; per-validator `off|shadow|flag|block` via
  env); verdicts go to Prometheus (`/metrics`) + the `guardrail_verdicts` Postgres table (a future B1 data
  product). PII deferred (coded, unbaked → B34). Full spec: `design/b14-guardrails-design.md`.
  The `act` hook (`policy.audit`, shadow) audits the `/mcp-act` action tools (`pipeline/trigger`,
  `evals/run`, `evals/score`) to `guardrail_verdicts.actor` (trusted `X-Forwarded-Consumer` header, NULL
  until the B17+B19 gateway). Enforcing policy gate deferred to the B35 pairing.
- **Code quality & security scanning (B43 → B69/B89/B90):** two weekly k8s CronJobs (ns `weyland`) scan the repo —
  **`code-scan-suite`** runs the **22-tool multi-language roster** declared in the repo-root **`quality-tools.yaml`**
  (source of truth, drift-guarded by `scripts/check-quality-tools.sh`; Python + Go for polyglot repos like Stud.io) +
  **code-maat** change-hotspots; **`sonar-scan`** runs SonarQube. All self-hosted OSS
  ($0 lab — chosen over Snyk/CodeScene/SonarCloud SaaS). Findings surface in **Port**: per-tool `security_scan`,
  `code_hotspot` (churn), `code_quality` (Sonar gate) → a **Code Health** dashboard. **The architectural insight
  (B89): headline counts are mostly noise** — of ~330 "highs", the real deployed vulns were ≈0. Two systematic
  distortions: (1) osv reads *unpinned* `requirements.txt` as version `0.0.0`, so every historical CVE matches —
  proven phantom by scanning the running pods' `pip freeze` ("No issues found"); the real fix is lockfiles (B91). And
  (2) k8s misconfig checks flag *intentional* posture (readOnlyRootFilesystem, hostNetwork, hostPort). So the model is
  **triage, not chase**: genuine findings fixed (a committed Kiali signing key → SealedSecret; MD5-for-IDs →
  `usedforsecurity=False`), the rest **accepted-with-rationale** in `.trivyignore` / `osv-scanner.toml`, ranger's
  committed dev-creds logged (B92). A `202` from the ingest webhook is queue-acceptance, **not** proof of an entity.
  **The images, not just the source (B213, 2026-10-16):** source scanners read requirements files, so a package a
  Dockerfile `pip install`ed was invisible to all of them (103 across 14 Dockerfiles, among them tool-server's
  `mcp==1.28.1` through GHSA-84m7-p3x7-pcfv). Two moves, chosen over a Dockerfile-parsing scanner because the image is
  the ground truth: `trivy-images` scans the 23 `registry.weyland.lab` images the manifests deploy (a failed scan is
  `broken`, never zero), and every Dockerfile installs from a lockfile frozen from the deployed image, held at zero
  direct installs by a `repo-guards` ratchet. The first scan was a baseline; the packages it made visible are B214.
  **Alternatives weighed:** (a) *source-only scanning* plus a Dockerfile parser: cheapest, but it reads intent, not
  what shipped (a base image's OS packages, a transitive pin, a failed install) and needs a parser per install form;
  (b) *scanning the deployed images* (chosen): the ground truth, at the cost of ~25 extra minutes on the weekly suite
  and a large first baseline (15,156 findings) that has to be diffed run over run (`scan-diff.py`), not read whole;
  (c) *a CI-delta scan* of each newly built image: fastest feedback on a change, but it never sees images built
  outside CI (the hand-tagged ones) or a new advisory against an unchanged image, which (b) catches weekly. (b) was
  taken with the ratchet so the source scanners and the image scan agree; (c) remains a possible addition, not a
  replacement.
  **B214 (2026-10-16)** fixed them by the smallest move that installs (urllib3 via a checkov step, PyJWT, mlflow,
  GitPython, pymongo, multidict, pip) and accepted, per exact package version in `osv-scanner.toml`, what has no
  installable fix (pyflink's protobuf/pyarrow/httplib2 under apache-beam 2.48 until Flink 2.x; scan-suite's protobuf
  under semgrep's mcp pin; build-stage-only transformers; nltk with no release). Dependabot now watches all 23
  requirements directories, held by `check-dependabot-coverage.sh`; every Dependabot `ignore` is tied to a live,
  version-scoped `osv-scanner.toml` accept by `check-dependabot-ignores.sh` (2026-10-22).
  Flow: [diagrams/flow-code-quality.md](diagrams/flow-code-quality.md); runbook: [runbooks/code-quality.md](runbooks/code-quality.md).
- **Deploy model:** **GitOps** (B58) — the k8s layer reconciles from the public repo via **Argo CD** (app-of-apps;
  push to git → Argo syncs; `rsync` retired), and **OpenTofu** codifies the non-k8s lane (Port/Proxmox, state in MinIO).
  Node-native services (rogueone's Ray worker, rag-embed) still deploy by `rsync` + a systemd/venv rebuild.

### 10b. The ship loop — closing build→deploy, and the bug class it kept finding (B135/B131, 2026-08-22/23)

B57a ended at "CI opens a tag-bump PR." **A human still had to notice the PR, decide it was safe, merge it, and
confirm something actually rolled** — four manual steps between a built image and a running one, each of which
fails silently by simply not happening. B135 automates that hand-off; B131 makes an un-merged PR *visible* rather
than merely open. They are one workstream: B131 is the alarm for the gap B135 closes.

**Comparative placement — why a gated script and not the obvious tools.** The seam is deliberately still git; the
question was only who pushes the button.

| Option | What it would do | Why not (here) |
|---|---|---|
| **Argo CD Image Updater** | Argo watches the registry and rewrites the tag itself | Moves the decision *into the cluster*. The manifest stops being the source of truth — the thing that decides what runs is no longer reviewable in a diff, and the "cluster runs what `main` says" invariant (B57a's whole point) dies quietly |
| **Woodpecker auto-merge** | CI merges its own PR at the end of the pipeline | The pipeline that *produced* the change also approves it. There is no independent check, and `weyland-lab` is public with **no branch protection** — a fork PR would inherit the same auto-merge |
| **Renovate / Dependabot** | Bot opens + auto-merges tag bumps | Built for upstream dependency ranges, not self-built `git-<sha>` images. Adds a hosted bot for a job that is one diff-shape check |
| **Keep it manual** | Status quo ante | The status quo *was* the bug: PRs sat, and `nightly-images` ran dead for four days with nobody noticing |
| **Gated shell loop** *(chosen)* | `scripts/ship-images.sh` merges only under three machine checks, then verifies a pod carries the tag | The gate is reviewable, testable (62 bats), and runs where the operator already is. **Approval becomes a check a human cannot absent-mindedly wave through**, which in a solo lab is strictly better than a click |

**The merge gate is three conditions, and they are not equally strong** — stating that plainly is the point:

1. **The PR originates from the base repo, not a fork.** GitHub decides it; unspoofable. **This is the load-bearing one.**
2. **Every commit carries the `weyland-ci` git author name.** A *convention*, set by `git config` — anyone who can
   write a commit can write that string. Defence in depth behind (1), never provenance on its own.
3. **The diff touches nothing but image-tag lines**, written as *"no line fails to match"*, so a smuggled
   `memory: 8Gi` fails even though the diff still contains a valid tag line.

**And a deploy is not "merged" or "synced" — it is a running pod carrying the tag**, asserted per-image against the
live cluster. The first successful run printed `✓ shipped` while `weyland-tool-server` was still on the old tag,
because the check passed on a single matching pod.

**The pattern worth carrying forward: an absent or failed result standing for success.** Seven defects survived 47
green tests and were found by three live runs; **five were the same bug**, and two of those were *inside the gate
built to prevent it*:

| Where | What it looked like |
|---|---|
| `woodpecker-cli --output json` | flag silently ignored → parsed garbage read as a status |
| `curl -sf` | every non-2xx collapsed to exit 0 → a 401 read as "no open PRs" |
| `WeylandErrorLogSpike` | `/error/` matched `NOERROR` → **permanently firing**, which is worse than no alert |
| shallow-clone `git diff` | failure swallowed by `2>/dev/null`, read as "changed" → **change detection had never worked**; all 11 images rebuilt nightly while the log printed per-image decisions that looked deliberate |
| `rm -f "$diff_file"` before the gate that read it | empty image list → the verification gate **passed vacuously** |

Three more of the same shape turned up while closing it out: `promtool check rules` **exits 0 while printing
`FAILED`**; a bats test asserting only a non-zero exit **passed against a function that did not exist** (exit 127);
and `increase()` over a counter whose exporter restarted reported **~60 pods restarting simultaneously** — an
artifact, disproved by the flat raw counters.

**Corollaries, generalising §10a's:**
- **Stubs verify the author's assumption, never the contract.** The stub author decides what the command returns,
  so a green suite confirms what you already believed. Observe the real thing once before encoding it.
- **`Ready` is only evidence when a probe measured something.** A workload with no `readinessProbe` reports `1/1
  Ready` the instant PID 1 is alive — byte-identical to genuine health. `dagster-user-code`, the gRPC code server
  every Dagster run executes inside, had **no probe at all**.
- **A tool's exit code is not its verdict** — read what it printed, and never `$?` at the end of a pipeline.

**What watches it.** The estate had **41 alert rules and every one watched something that was running**; nothing
fired when scheduled work simply did not happen, which is exactly how a disabled cron stayed invisible for four
days. Two watchdogs close that: a `PrometheusRule` over `kube_cronjob_status_last_successful_time` with
**per-cadence** budgets (a blanket 24h rule would have false-fired on the two weekly jobs every week) plus an
`absent()` companion for jobs that have *never* succeeded — and, because a **Woodpecker cron is not a Kubernetes
object** and kube-state-metrics can never see it, a CronJob that asks the Woodpecker API directly.

Flows: [flow-ship-loop.md](diagrams/flow-ship-loop.md) · [flow-weyland-image-ci.md](diagrams/flow-weyland-image-ci.md).
Runbooks: [ship-images.md](runbooks/ship-images.md) · [pr-lifecycle.md](runbooks/pr-lifecycle.md).
Demo: [ship-images.md](demos/ship-images.md).

### 10c. Disaster recovery — the catalog, and backing up a SaaS system of record (B194, 2026-09-26)

**The catalog came first.** Adding a Linear backup exposed that the lab had backups but no picture of them: four
backup mechanisms documented in four places, none with a recorded restore except rogueone's restic repo. So
[dr.md](dr.md) now lists every protected system with where its copy physically lives, what it can lose, the alert,
the restore command and the date of the last restore test, and **DoD Pillar 9** gates on it. Writing the catalog found
seven gaps, the worst being that the core Postgres dumps sit on the same USB disk as MinIO (one disk failure loses
both), and that no cluster backup has ever been restored. The gaps live in dr.md § Closing Gaps.

**Linear is a system of record the lab doesn't host.** `docs/backlog.md` in git holds the ordered list and the detail;
Linear holds status history, comments, projects, initiatives, templates and views, and none of it was backed up. The
same class as B137's Port finding: config that lived only somewhere it could not be recovered from.

**Comparative placement — why a Dagster asset and not the alternatives:**

| Option | Verdict | Why |
|---|---|---|
| **Dagster asset + MinIO** (chosen) | adopt | Dagster already owns scheduled API ingestion (the FRED/EDGAR landers), runs in the pod that holds MinIO credentials, and `dagster-freshness-check` already alerts per job on "failed" and "stale". The same snapshot is the future Linear data source for the lakehouse (B185 cycle time, EMA-172 DORA, B119.1 OKRs). |
| k8s CronJob + a script | reject | Works, but duplicates what Dagster gives for free (run history, metadata per run, asset lineage into the dbt layer Slice 3 needs). |
| Hosted backup (Cloudback, SimpleBackups) | reject | Paid past a trial, and it puts a copy of the workspace in a third party's cloud — the opposite of LAN-first. Kept as comparators. |
| Linear's manual CSV export | fallback only | Manual, loses history and comments, no schedule. |
| Airbyte / Fivetran Linear connectors | reject for backup | Built for analytics sync, not a faithful restore copy; a second platform to run for one source. |

**Design decisions that carry the weight:**
- **Selections built from the live schema**, one `__type` per node type (full-schema introspection costs 65,536 and
  Linear caps a query at 10,000). New Linear fields are captured without a code change; only connections and object
  lists are chosen explicitly, which keeps every page's cost predictable (max observed 1,176).
- **Fail closed, including on HTTP 200.** Linear returns some errors inside a 200 (a bad cursor), so any `errors`
  field fails the run. A required entity that comes back empty, missing issue history, or a cursor that stops
  advancing all refuse to write. A revoked key is its own error that names the fix.
- **Raw JSON, not Parquet.** A restore needs every field as Linear returned it; the lakehouse view (Slice 3) derives
  from the JSON.
- **Manifest last.** A snapshot directory without `manifest.json` is incomplete by construction.
- **Read-only key.** Verified: Linear refuses a mutation with it (`FORBIDDEN`). A backup job never needs write.

**Proven before deploy:** the export against live Linear matched an independent count (254 issues = 254, archived
included, 1,037 history events); the asset materialized in the real `dagster-user-code` image against a throwaway
MinIO (22 objects, manifest last, lifecycle rule applied); and a revoked key failed with the rotate message and wrote
nothing.

**The restore, proven (Slice 2).** `scripts/linear_restore.py` rebuilds issues and threaded comments through the
write API and verifies a read-back field by field; `--drill` does it in a scratch team and always tears down. What the
API cannot put back (identifiers, authors, timestamps, history) is carried in a provenance header rather than lost
silently. The first live drill failed in two instructive ways: restored `@SpecBot` mentions re-invoked the agent
(every new issue also triggers its auto-review), and Linear re-renders markdown escapes. Both are fixed and tested;
the second drill passed with 0 mismatches. Structural limit: Linear Free caps the workspace at 250 issues, so a full
restore on Free needs archiving first or a temporary upgrade.

**The data source (Slice 3).** The same job flattens the newest snapshot into Iceberg `linear.*` (explicit Arrow
schemas — several columns are all-null today, and an inferred null type is rejected by Iceberg), and three dbt marts
serve the consumers the B119 walk kept pointing at: B185 cycle time, EMA-172 weekly flow (the Linear side of DORA
change lead time) and B119.1 initiative progress. One export, two purposes: the backup and the analytics source,
instead of an Airbyte/Fivetran connector for the second.

Flow: [flow-linear-backup.md](diagrams/flow-linear-backup.md). Runbook: [linear-backup.md](runbooks/linear-backup.md).
The snapshots also feed the **weekly Linear digest** (B237): Mondays 05:40 NY, Dagster posts a Weyland Lab summary
(closed, opened, the High lane, stale) to Slack `#linear-updates`, refusing a snapshot older than 26 h
([flow-linear-digest.md](diagrams/flow-linear-digest.md)).
DR catalog: [dr.md](dr.md).

---

### 10d. Placement inventory — where every workload runs, and whether it can move (B198, 2026-09-27)

**The problem.** A second machine (planned in 2026-09 as a Strix Halo box that was never bought; the real second node is
timberback, a bare-metal k3s GPU worker since 2026-11-14 — [ADR-0012](adr/0012-timberback-bare-metal-ubuntu-on-btrfs.md)) turns a question the lab never had to ask — *which
node does this need?* — into one it must answer for ~200 workloads. Kubernetes placement was already guarded
(`applications.yaml` → `check-onboarding-completeness.sh` → a LikeC4 element), but host-native services were
hand-listed and had drifted: rogueone ran three STUD.io runners, a GPU exporter and several stock-installed services
with no model entry, `rag-embed` was described as a GPU service two months after the reason for the GPU was gone, and
nothing read what rogueone actually ran.

**The design.** One file, [`placement.yaml`](../placement.yaml), one row per workload: `host`, `state`, `move`,
`target`, `managed`, `scope`. The migration plan for B134 is a *query* over it (`check-placement.sh
--migration`), not a separate document that could drift from it. Two checks hold it honest — repo mode on every push,
live mode nightly — with the coverage family's exit contract (1 = drift named, 2 = could not read).

| Decision | Chosen | Rejected | Why |
|---|---|---|---|
| Live source | Prometheus only (kube-state-metrics, pve-exporter, node-exporter systemd) | kubectl + a ServiceAccount; SSH to hosts | all three facts are already scraped series; no RBAC, no credentials, one ClusterIP |
| Host signal on rogueone | node-exporter with **only** the systemd collector | the full default collectors | `node-disk-alerts` matches `node_filesystem_*` without a job filter — a full exporter would judge a laptop by mother's disk thresholds |
| A sleeping laptop | read the last 24h; nothing in 24h = exit 2 | instant query | an instant query at 03:40 would read "nothing running" every night the laptop is closed |
| What "running" means | active in > 50% of the HOST's samples over 24h | active at any moment; averaged over the unit's own samples | any-moment made every on-demand OS helper a nightly finding; a unit's own series exists only while it is loaded, so its own average scored a minutes-long helper 1.0. Measured: services/timers 1.0, helpers 0.017 / 0.006 |
| Inventory in the CronJob | embedded byte-identical (`embed-placement.sh`, asserted in bats) | fetch `main` from GitHub at run time | the house pattern for coverage CronJobs; no egress dependency in a guard |
| Granularity | per workload (Deployment/StatefulSet/DaemonSet/CronJob, unit, guest) | per Argo app | two nodes schedule workloads, not apps — an app can span both |
| Unconfirmed ownership | `scope: unknown` | a guessed scope | a guess written into an inventory reads as fact to the next reader |

**What the first run established.** Every local-path PV (47/47) is bound to node `mother`, so all 41 stateful
workloads are pinned: moving one is a data migration, decided per store in B134. 113 stateless workloads (31 Gi of
memory requests) may run on either node; two are deliberate moves (Trino — the 5.5 Gi request OOM-killed at node
pressure on 2026-09-27 — and `rag-embed`, whose nightly indexer should not depend on a laptop being awake). The
`managed` column also exposed two GitOps gaps, fixed 2026-09-28: `trino-noauth-proxy` (kubectl-applied 2026-07-08; its
manifest sat in a directory Argo read only Helm values from — now the `lightdash` app's third source) and `headlamp`
(Helm-installed, "deferred" — now the `headlamp` app, chart pinned to the deployed 0.42.0, rendered and diffed clean
against live before adoption). `istiod` (istioctl, from the IstioOperator in git) and Argo CD itself remain the
recorded deliberate exceptions in `runbooks/argocd.md`, plus the k3s-managed kube-system components.

**Host files (B180, 2026-09-29).** Host systemd units and host config files became rows in the same file rather
than a second `host-units.yaml`: a unit is a workload with a placement like any other, and two inventories of the same
units would drift from each other. Unit rows gained `source` (repo copy), `path` (installed location), `owner` and
`every` (timers); non-unit files (drop-ins, `/etc` configs, apparmor, the whisper shim) sit under `host_config:`.

| Decision | Chosen | Rejected | Why |
|---|---|---|---|
| Where the SoT lives | rows in `placement.yaml` | a separate `host-units.yaml` | one inventory; the owner chose it ("one inventory") |
| How hosts are read | SSH from rogueone inside the nightly `machine-inv-drift` (keys already there), `access:` per host | an agent on each host; node-exporter textfile | the B129 run already SSHes all three hosts and owns the Kuma heartbeat; no new daemon, no key in the cluster |
| What "identical" means | same lines after dropping comment and blank lines | byte-identical | repo copies carry deploy headers the installed copies predate; a comment edit is not drift |
| Timer health | last trigger within 2x `every`, each timer in its OWN systemd scope | one scope per host | rogueone carries system and user timers; asking a system timer with `--user` reads "never triggered" (the first run's false finding) |
| Port | `installed_package` kinds `systemd-unit` / `host-config`, status `system` | a new blueprint | the machine inventory already relates packages to hosts; a guest that is not a machine (whisper) files under the host it `runs_on` |

The first run found real faults, not only gaps: the rogueone restic backup had failed every night since 2026-09-25
(Swift `.build/` dirs, root-owned and unfiltered — fixed), the Ollama `OLLAMA_HOST` drop-in every in-cluster LLM call
depends on had no repo copy (now `nodes/rogueone/systemd/ollama-host.conf`), and `weyland-image-prune` ran at 11:00 NY
against Design Rule #5 (moved to 00:15). Also found: YAML 1.1 reads a bare `on:` key as boolean `True`, so the
`hosts:` parent field had silently been `True: weyland` — renamed `runs_on`.

### 10e. DataHub ingestion watchdog (B197, 2026-09-28)

**The problem.** `dbt - Weyland` and `MLFlow - Weyland` failed every day for 10+ days in September 2026 and nothing
alerted: dbt docs, tests and column lineage stopped reaching the catalog while every existing check stayed green (the
DataHub coverage guard asks whether a table is catalogued, and the Iceberg source catalogs the same tables).

**The design.** A daily CronJob (05:55 NY) reads every managed-ingestion source and its last 20 runs from GMS GraphQL
and posts one alert per broken source to Alertmanager → Telegram: `DataHubIngestionFailed`, `DataHubIngestionStale`
(no success within 2x the schedule — which is what catches a run orphaned in RUNNING) or `DataHubIngestionNeverRan`.

| Decision | Chosen | Rejected | Why |
|---|---|---|---|
| Source of run status | GMS GraphQL | TimescaleDB `datahub_ingestion_runs` | that copy is refreshed by a nightly job — alerts would lag a day and inherit that job's failures |
| Cadence | daily 05:55 NY | every 30 minutes (the Dagster watchdog) | Design Rule #5; a re-fired alert is a new Telegram message (the `pr-staleness-check` lesson) |
| Budget | 2x schedule, 1h floor | one schedule interval | one late run should not page; the 15-minute `datahub-documents` source must not flap |
| Unscheduled sources | alert unless an accepted on-demand URN | skip them | a UI-created source nobody scheduled is exactly a silent gap |
| Could not read | exit 2 → `ScheduledJobFailed` | log and pass | the class this exists to close is absence read as health |

### 10f. Time per Linear issue — agent time first, owner time beside it (B185, 2026-10-12/15)

**The problem.** How long did an issue take? The usual answer, time tracking on the person's machine (ActivityWatch,
Rize, Clockify), measures the wrong thing here: the owner rarely touches an issue by hand. The agents do the work, so
the effort is in the Claude Code session logs on rogueone, which B62 already parses.

**The design.** The B62 producer (`ai_session_feeder.py`, every 4 h) walks each session in order and attributes
active time and tokens to the issue that is *current*. An issue becomes current only on a strong marker: a human prompt
naming exactly one id, a session title that changes to name one, or a conveyor run's `issue-readiness.sh EMA-###` call.
Then `scripts/issue-time.sh` joins the summaries with the nightly B194 Linear snapshot for lead and cycle time, and
`--port` writes one `issue_time` entity per issue to Port (read back) and upserts the **Time per Issue** dashboard.

| Decision | Chosen | Rejected | Why |
|---|---|---|---|
| What to measure | agent session time (lane 1) | screen/window focus as the only measure | the owner's screen time on an issue is near zero; lane 2 (an ActivityWatch trial with CPU/RSS kill criteria) adds owner time later, beside it |
| Attribution markers | human prompts, title changes, the conveyor's readiness call | every issue id in the log | tool results and assistant text quote ids constantly — 9,723 + 2,926 mentions in one session against 616 in its prompts |
| Ambiguous prompt (two ids) | no switch | split the time | a comparison prompt is not a change of work |
| Readiness call in an attended session | ignored once an issue is current | always switch | checking the conveyor's queue moved 3.5 h onto EMA-292 |
| Cycle-time start | the B194 dbt mart's Linear start (`startedAt`, else the first move into a started-type state), made earlier by the first agent activity before completion | `startedAt` alone | one definition across the mart and this report; `startedAt` is null on most issues |
| Where it is seen | a Port `issue_time` blueprint related to `linearIssue`, plus a dashboard defined in git | properties on `linearIssue` · a Grafana panel · a daily Linear comment | `linearIssue` is integration-owned and revised on upgrade (B137); Grafana had no data path; a comment rewritten daily is noise |
| Dashboard source | JSON in git, upserted every push | built in the UI / Port MCP (how the older dashboards were) | an MCP-built page lives only in Port and cannot be rebuilt from the repo |

**Relation to the dbt marts.** `mart_linear_issue_cycle_time` remains Linear's own view, built from the Linear
history alone: lead and cycle time for every completed issue, used by the weekly-flow and DORA marts. This report adds
what Linear cannot see: the agents' hours, sessions and tokens per issue. Its cycle time starts at the same Linear
start, or earlier when an agent began first.

**What it corrected on the way.** Running it on real logs found that B62 had overcounted tokens and API-equivalent $
about 2.7x since it was built. Claude Code writes one record per content block, each repeating the message's usage;
usage is now counted once per message. Subagent logs (`<session>/subagents/`) were never read at all.

**Limits.** Attribution sticks until a prompt names the next issue (B119's 21.4 h covers a five-day walk-through).
Claude Code prunes transcripts after about 30 days, so a first agent activity is the first one still on record. Only
issue ids and numbers leave rogueone, never prompt text.

**Lane 2: the owner's own time (2026-10-15).** Beside the agent hours, two sources add the owner's hours per issue,
and the report keeps them as separate columns rather than one blended number. **ActivityWatch** (aw-server-rust 0.14.1
plus window, AFK and Chrome-tab watchers, user units, bound to 127.0.0.1) records what is in front of the owner;
`owner_time.py` counts it through AW's own query language, so idle time and the window/tab overlap are AW's call.
**Clockify** (free plan, owner's decision, 2026-10-15) is the manual option: its extension puts a timer on every Linear
issue and names the entry `[EMA-###] <title>`. **ActivityWatch was retired on 2026-10-23:** it failed the trial's
memory criterion (peak 180 MB against a 150 MB budget, growing with uptime) for about 6.5 attributed hours in 10
days, so lane 2 is Clockify only and the report shows the ActivityWatch column as unknown.

| Decision | Chosen | Rejected | Why |
|---|---|---|---|
| Attributing a Linear tab | the EMA id in its URL | every id in the title | the title carries `EMA-243` *and* `B185`, so it would count each minute twice (observed) |
| Browser vs window time | browser events only while Chrome is the active window, everything ∩ not-AFK (AW query) | summing both buckets | the window watcher records the same tab title the web watcher does |
| A source not collected | `None` (unknown), shown as `-` | 0 | "Clockify not set up" and "no time on it" must never look the same |
| Clockify's key | read from ONLY its line of `scripts/.env` | `EnvironmentFile=` the whole file | the producer unit would otherwise hold every secret in it |
| Owner-hour precision | 2 decimals (36 s) | 1 decimal like agent hours | owner time is minutes of review; 0.1 h rounded a real day-one entry to 0 |
| Manual timer | Clockify (in scope, owner 2026-10-15) | Harvest, Toggl (no Linear button), Traqq (1 project) | its open-source extension has a real Linear integration that names entries by issue id |

The trial keeps its kill criteria (EMA-243): more than 1% CPU of one core or 150 MB resident memory across the three
`aw-*` units, sampled every run into `resources.jsonl`. Day one ran 0.78–0.83% of a core (mostly the AFK watcher) and
71–74 MB, close to the CPU line, so the week decides. The AW database is in the restic set and its restore was drilled
(2026-10-15, [dr.md](dr.md)).

Flow: [flow-issue-time-attribution.md](diagrams/flow-issue-time-attribution.md). Runbook:
[issue-time.md](runbooks/issue-time.md). Demo: [issue-time.md](demos/issue-time.md).

### 10g. Authority fails closed — enforcing the act guard (B207 · B208, 2026-10-13/14)

**The defect: a decision nobody enforced.** `policy.gate` (weyland-guard, ACT hook) ran in `block` mode from
2026-07-29 and was documented as enforcing. The tool-server's three act endpoints called `_guard(Hook.ACT, …)` and
**discarded the return value**, so for 2.5 months every refusal was written to `guardrail_verdicts` while the job
launched anyway. Every check that looked at it read the guard's answer, never the endpoint's behaviour. Who could act
was still limited (the MCP gateway and an Istio DENY admitted only the gateway's identity); which tools, and how often,
was not. Zero real acts had been made in 21 days, so enforcing broke no caller.

**Four layers, each closing a different hole:**

```mermaid
flowchart LR
    C["caller"] --> M1{"Istio: act paths<br/>gateway identity only?"}
    M1 -- no --> R1["403 RBAC"]
    M1 -- yes --> A1{"tool-server: path has<br/>%2F / %5C ?"}
    A1 -- yes --> R2["400 (encoded separator)"]
    A1 -- no --> G["_guard_act → POST /guard/act"]
    G --> M2{"Istio: /guard/act<br/>tool-server identity only?"}
    M2 -- no --> R3["403 RBAC (counted: bad_response)"]
    M2 -- yes --> P{"policy.gate"}
    P -- block --> R4["403 blocked by policy.gate — nothing launches"]
    P -- allow --> L["launch the Dagster job"]
    G -. guard unreachable / garbage .-> R5["403 guard-unavailable (fail closed, counted)"]
```

| Hole found | Fix | Alternatives weighed | Why this one |
|---|---|---|---|
| The verdict was ignored | `_guard_act` raises 403 before launch | enforce only at the gateway | the gateway can't see the guard's verdict; the endpoint that launches is the only place that can refuse |
| A guard outage allowed acts (every hook failed open) | ACT fails **closed**; input/output still open; a missing or crashing ACT validator counts as block inside the guard | fail closed on every hook | content guards failing closed would take answers offline with every guard blip; authority must not |
| `/pipeline%2Ftrigger` passed the exact-path DENY (Istio matches raw, uvicorn decodes) | both apps refuse `%2F`/`%5C` with 400 before routing | mesh-wide `pathNormalization` | the right long-term fix, but it changes path handling for all 87 apps, so it was not slipped into a security fix. **Accepted risk** (2026-10-21): first noted as parked in B209, which closed without taking it; the mesh still matches raw paths, the two apps refuse, and a new service behind an exact-path rule must refuse encoded separators itself |
| `/guard/act` takes the actor from the body, so any pod could impersonate an actor or burn its rate cap | Istio `guard-act-toolserver-only` + a dedicated `weyland-tool-server` ServiceAccount | an HMAC between tool-server and guard | the mesh already carries a SPIFFE identity; an identity rule was meaningless only because the tool-server shared `default` with ~95 pods |
| Guard failures were silent | `tool_server_guard_failures_total{hook,cause}` + `GuardCallsFailing` (act critical on the first failure; input/output warning after 10m) | a log line only (it already printed one) | fail-open is safe only when loud, and a mesh denial (plain-text `RBAC: access denied`) would otherwise refuse every act with no signal |
| The guard's own fixes would never have shipped | `weyland-guard` joined `scripts/ci/images.tsv` with a ship transaction (`txn_guard`) | keep hand-building `vN` tags | a hand-tagged image lets a pushed fix sit unbuilt while the ship loop prints green; the first CI build shipped as `git-f5d43213` |

**B209, the rest of the write surfaces (2026-10-14).** The act guard covered three endpoints; the Dagster API (launch
any job), store-scaler (scale the data stores) and the Realm (paid Haiku, a write-capable Bifrost key, open to the LAN)
took writes from any pod. Their callers are unmeshed (Traefik, port-agent), so the front doors are **NetworkPolicies**
that admit only the real callers, not Istio identity rules. The Realm also moved behind Keycloak forward-auth, to free
by default and to a read-only Bifrost key (`agents-read`). Operator acts now need an allowed *sender* (`from.id`), and
the incident sweep redacts secrets before it posts. To stop the class reopening, every deployed service declares
`writes:` in `applications.yaml`, and `check-write-surfaces.sh` fails on a write surface with no front door. Its first
run found 11 more, tracked as **B211** (buildkitd + the no-auth registry first). Design:
[design/write-surfaces.md](design/write-surfaces.md); runbook: [runbooks/write-surfaces.md](runbooks/write-surfaces.md).

**B211, the 11 (2026-10-14).** Each got a front door the same way: list the real callers (code, manifests, 14 days of
`istio_requests_total`), then a NetworkPolicy admitting only them. Covered: buildkitd (the two CI build steps), Flink's
JobManager, MLflow (its NodePort admits only rogueone), Trino and the no-auth proxy, Nessie, APISIX's etcd, OpenSearch,
Feast (plus forward-auth on its open ingress), the operator (and `/operator/ask` free by default) and promptfoo. Ollama
runs on rogueone, so its door was the host firewall (ufw admits only mother and the local Docker bridge); since
2026-10-22 it is a token proxy, because every pod reaches rogueone as mother (model-serving-ollama.md § Front door). The stores
behind them got the same treatment: Redpanda, both Valkeys, DataHub's OpenSearch. **The registry** took
unauthenticated pushes, so any pod could replace an image every workload pulls. It splits into a pull name,
`registry.weyland.lab` (Traefik routes only GET/HEAD), and an authenticated push name, `registry-push.weyland.lab`
(basic auth, HTTPS), with a policy admitting only Traefik and registry-ui to the pod. CI writes the push credentials
into a private docker config (`scripts/ci/registry-auth.sh`).

| Gap found doing it | Fix | Rejected | Why |
|---|---|---|---|
| B209's policies cut Prometheus off the meshed pods' sidecars (the Realm's envoy went `up=0`) | every policy on a meshed pod admits Prometheus on 15020/15090, enforced repo-wide by a bats test | per-policy review | the miss happened twice in one pass; only a test that reads every policy keeps it closed |
| One registry name took reads and writes | separate push host with basic auth; pull host GET/HEAD-only | registry `htpasswd` on every client | the nodes, the scanners and 37 manifest files pull by name; moving only the few writers was the smallest change |
| A TCP connect reads "open" from a meshed pod even when refused (envoy accepts it) | `scripts/probe-store.py` sends each store's first protocol message | a plain connect check | it reported every refused store as open (observed 2026-10-14) |
| CI steps are callers the mesh metrics never show (unmeshed, alive only during a pipeline); CI #363's `test-integration-datahub` was refused by Redpanda | the step admitted by `woodpecker-ci.org/step`; a bats test reads every step and the scripts it runs and fails a store dial its policy doesn't admit | rely on the 14-day traffic list | the list was built from mesh metrics, which is exactly where CI is invisible |

**B206, the guard's wire contract becomes a package (2026-10-15).** weyland-guard decides and weyland-tool-server
calls it, and the words they share are a contract: `Hook` values are the URL paths, `Decision` values are parsed from
the response, and the tool-server builds `Verdict` positionally. Since B70 that contract lived in two byte-identical
copies of `guardrails/verdict.py`, held together by `check-verdict-sync.sh` and a test that compared the files. grkit
(B206 slice 1, github.com/edtbl76/grkit, stdlib only) packaged it, and slice 2 made both services import
`grkit.verdict`. The duplication is gone; what can drift now is the version each service installs, so the pin is the
new contract.

| Option | Verdict | Why |
|---|---|---|
| **GitHub archive URL pinned to a commit** (`…/archive/<sha>.tar.gz#subdirectory=python`) | **adopted** | immutable bytes per commit, no `git` binary in the slim images (plain `python:3.12-slim` installs it), one line in each Dockerfile and test-requirements file |
| `git+https://…@<tag>` | rejected | needs `git` in every image, and a tag can be moved |
| PyPI release | rejected for now | a publishing pipeline for a two-consumer, $0 lab library; EMA-293 keeps it out of scope |
| Vendor a copy into each service | rejected | that is the duplication being retired |
| Keep `guardrails/verdict.py` as a one-line shim over grkit | rejected | 21 import sites move once; a shim would keep a local name that invites a fork |

**What guards it now.** `scripts/tests/grkit-pin.bats` requires one identical commit-pinned URL in both Dockerfiles and
both `requirements-test.txt`, and proves a drifted pin is caught. `weyland-guard/tests/test_verdict_contract.py` pins
grkit's Hook, Decision and Mode values, Verdict's positional field order and the response round-trip, so a grkit release
that changed any of them fails at the pin bump. Retired with the copies: `check-verdict-sync.sh` and its bats, and
tool-server's `guardrails/` package with its import-linter contract (it held only `verdict.py`). Shipped as
`git-a68d3d90`; live, both services report grkit 0.2.0 from commit `0d07977` and the act guard still refuses with `403`.
Bump procedure: [runbooks/guardrails.md](runbooks/guardrails.md) § The wire contract comes from grkit. Demo:
[demos/grkit-adoption.md](demos/grkit-adoption.md). Slice 3 (a product repo adopts the build-time template) moved to
stud.io's backlog as EMA-300.

**B208, the same lesson in API governance.** The nightly `api-drift` job reported "match" on any non-breaking
difference, so the tool-server served a field for two weeks that its committed contract lacked. It now names additive
drift and alerts (`ApiContractStale`, warning), and fails when it can't deliver the alert. Concept:
[concepts/api-lifecycle.md](concepts/api-lifecycle.md) and [flow-api-lifecycle](diagrams/flow-api-lifecycle.md).

**Proven live 2026-10-14** ([demos/act-guard.md](demos/act-guard.md)): LAN act → `403 RBAC`; `/guard/act` from
weyland-agent → `403 RBAC`; a non-allowlisted actor → `403 blocked by policy.gate` with nothing launched; `%2F` → `400`;
all six API contracts identical. The lesson, kept in grkit: **test the enforcement point, not the decision.**

### 10h. Trino authenticates — the login is the identity (B233, 2026-10-23)

Ranger's per-user policies (§7d's L5 table) were only as good as the user name Trino was handed, and Trino 468 had no
authenticator: every client set `X-Trino-User`, so `analyst` could claim `dbt` and read past its column mask. B211's
front door limited *who could connect*, never *who they were*. Two changes, each useless alone:

| Piece | What it does | Why the other alone fails |
|---|---|---|
| **Password authenticator** (file, bcrypt) on **HTTPS 8443** only (mkcert cert) | every caller logs in as its own identity (`dbt`, `cube`, `datahub`, `mcp`, `prometheus`, `notebook`, …) | without Ranger's change, a login may still *name* any session user |
| **Ranger impersonation = `{USER}`** (`all - trinouser` policy) | a login may become only itself | without passwords, the "login" is the claimed name |

Trino 468 trusts the header on HTTP whenever `allow-insecure-over-http=true`, so plain 8080 is closed in a final stage
(it answers only Traefik's UI path); the web UI runs as a fixed read-only identity behind Keycloak (owner decision).
Each client's TLS quirk was proven against a throwaway Trino 468 with the live Ranger policies (Cube's driver defaults
to *not* verifying certs; Soda/GE/Go clients need the CA through the environment). Credentials:
`scripts/trino-credentials.sh` (one per caller, sealed). Runbook: [runbooks/trino.md](runbooks/trino.md) §
Authentication; demo [demos/ranger-masking.md](demos/ranger-masking.md).

### 10i. Incidents get a record — critical alert → Linear issue (U14, 2026-11-04)

Telegram paged for a critical alert, and then nothing recorded whether it was seen, acted on, or resolved (B44). Now
Alertmanager also posts every critical alert to n8n, and the `alert-to-linear` workflow keeps **one Linear issue per
alert fingerprint**:
- it opens the issue when the alert fires;
- it comments and closes it when the alert resolves;
- it reopens the same issue if the alert fires again within 24 h.

Telegram is still the pager; the issue is the record. Design record with seven ADRs:
[design/alert-to-linear-design.md](design/alert-to-linear-design.md).

```mermaid
flowchart LR
  P[Prometheus rule] --> AM[Alertmanager]
  AM -->|critical, route 1, continue| N[n8n alert-to-linear]
  AM -->|critical, route 2| TG[Telegram pager]
  AM -->|everything else| TG
  N -->|lookup by fingerprint, then create / reopen / close| L[Linear: Weyland Auto-Filed, label incident]
  N -.->|any failure = HTTP 500| AM
  AM -.->|AlertmanagerFailedToSendAlerts| TG
```

**Placement: why n8n, and what each alternative would have cost.**

| | n8n webhook (chosen) | Dagster sensor | Alertmanager alone | Grafana OnCall | Custom service |
|---|---|---|---|---|---|
| Fits the shape (event in, SaaS out) | yes | no: polls, a run per alert | no Linear receiver | yes | yes |
| New always-on workloads | 0 (n8n was idle) | 0 | 0 | 4 | 1 + image + CI |
| Dedup / close / reopen | GraphQL lookup | possible | impossible | built in | to write |
| Owned state | none: Linear holds it | run history | — | its DB | its DB |
| Verdict | **adopted** | got the scheduled Linear digest instead (B237) | — | held for hardware (B44) | more to own |

**The five decisions that carry the weight:**

| Decision | Chosen | Rejected, and why |
|---|---|---|
| Routing | incident route with `continue: true`, **then an explicit critical → Telegram route**. A matching child claims the alert even with `continue`, so without route 2 Telegram silently stops paging criticals. Proven with `amtool config routes test`. | a webhook inside the Telegram receiver (an n8n failure would retry Telegram); n8n forwarding to Telegram (makes n8n the pager) |
| Dedup key | Alertmanager fingerprint as an `alert-fingerprint:` line in the description, looked up with label `incident` | Linear attachments (URL not unique per alert); an n8n-side store (a second truth, on an un-backed-up PVC) |
| Where incidents live | **Weyland Auto-Filed** (since 2026-11-06, B189), the project for every machine-filed issue, outside the sync guard's numbering scope; it was Weyland Lab, titled `U14 incident — <alert>` so the guard's numbering rule held. The guard now joins a number to its lowest EMA, so incidents never hijack U14's own issue. | a separate project (more parity to keep, and incidents hidden); a guard exemption (a special case) |
| Who may call the webhook | NetworkPolicy: Traefik + Alertmanager only (B209's rule: a write surface is authenticated or unreachable) | a header token (a Secret in two places, for a caller set a policy already pins) |
| Failure signal | every step's error output → HTTP 500; `Verify` throws on any `success:false` (Linear refuses with HTTP 200) | `onReceived` 200 (hides failures); an n8n error workflow (a second alert path) |

**Two n8n traps shaped the build** (both found in a rehearsal against the cluster's exact image):
- in `lastNode` response mode, a run with nothing to do answers 500;
- in `responseNode` mode, a run that errors answers 200.

**Two more surfaced in the live install** and are now in the runbook:
- `import:workflow` re-binds a credential by name only when exactly one credential of that name and type exists in the
  project;
- a write-only Linear key fails the lookup with `Invalid scope: read required`.

**Live, 2026-11-04:** real criticals opened EMA-327 and EMA-328, and each closed itself on resolve. The test alert
opened EMA-329, closed it, and on a re-fire reopened it instead of duplicating. Telegram paged throughout.

**Restore** is credential + import from git ([dr.md](dr.md) n8n row). Runbook:
[runbooks/alert-to-linear.md](runbooks/alert-to-linear.md); demo [demos/alert-to-linear.md](demos/alert-to-linear.md).

### 10j. Slack — the feed beside the pager (B184, 2026-11-04/05)

A free Slack workspace shows what the platform is doing, in the surface a real org would use. **Telegram pages
first.** Feed posts carry no @mentions, so they never push to a phone: a feed you read, not a page. The one designed
overlap is on-call (phase 2): Grafana Cloud IRM pages a critical alert on Telegram and @mentions you in Slack only if it
goes unacknowledged. Concept and
the full 25-tool audit: [concepts/slack.md](concepts/slack.md). Runbook: [runbooks/slack.md](runbooks/slack.md).

```mermaid
flowchart LR
  AM[Alertmanager] -->|every alert| A["#alerts"]
  K[Uptime Kuma] --> A
  AR[Argo CD notifications] -->|sync failed, degraded| D["#deploys"]
  W[Woodpecker notify-slack] -->|failed pipeline| D
  G[GlitchTip] --> E["#errors"]
  L[Linear app] --> LU["#linear-updates"]
  DG[Dagster weekly digest] -->|Mon 05:40, B237| LU
  GH[GitHub app] --> GC["#github"]
  AM -->|pager, unchanged| TG[Telegram]
```

**Design forced by the free plan** (a 10-installation cap, no workflows, LAN-only so Slack can't call in):

| Choice | Chosen | Rejected, and why |
|---|---|---|
| How tools post | one custom app `weyland` whose **incoming webhooks** (one per channel) every webhook-capable tool shares: 1 slot | a bot token or vendor app per tool (a slot each; 10 runs out) |
| Which vendor apps | Linear, GitHub (SaaS ↔ Slack, never the lab): 3 of 10 slots used | OneUptime (Slack must call it over public HTTPS; refuses Socket Mode); DataHub (a slot for metadata chatter) |
| Argo CD events | `on-sync-failed`, `on-health-degraded` | `on-deployed`: every app tracks `main`, so each push would post ~83 messages |
| Alertmanager routing | every alert → `slack-alerts` (`continue`), critical → Linear (`continue`), then a **catch-all → telegram** | relying on the parent default: a match-all child claims every alert, so Telegram would silently stop paging (the U14 trap again) |
| Secrets | webhook URLs sealed (`monitoring/slack-webhooks`, `argocd/argocd-notifications-secret`) and read from files / `$secret`; the CI one a Woodpecker repo secret | inline URLs: the repo is public, and a webhook URL is a capability |

**On-call (phase 2):** critical alerts page through **Grafana Cloud IRM** (free tier: "Always free", 3 active users; SaaS,
so 0 RAM on mother). It runs an escalation chain: Telegram DM at 0 min, again at 5, then a Slack @mention at 10, with the
alert group and its Acknowledge/Resolve buttons in `#incidents`. It was chosen over ilert, PagerDuty, Keep (no native
schedules, and a database on a node at 87% memory), the trials, archived Grafana OnCall OSS and the retiring Opsgenie.
One responder by decision: no rotation between people. Linear's triage-responsibility rotation is cost-gated (it needs
Linear Business). Flow: [flow-on-call.md](diagrams/flow-on-call.md); runbook: [runbooks/on-call.md](runbooks/on-call.md).

**Known gap, accepted:** no Argo CD component is scraped by Prometheus (pre-existing), so a dead notifications
controller would be silent; the next real sync failure, or the runbook's test, is what shows it.

### 10k. Test visibility — every test's history, and flaky tests become issues (B189, 2026-11-06)

Before B189, a test's result lived only in one Woodpecker log, so nothing showed which tests exist, how each behaved over
time, or which ones flake. Now every pipeline uploads its JUnit to **Trunk Flaky Tests** (free plan, SaaS, 0 RAM). Trunk
keeps per-test history, marks flaky and broken tests, and files them in Linear project **Weyland Auto-Filed** (label
`trunk-flaky`), closing them when the test is healthy again. Verdict and alternatives (Allure 3 is the fallback):
[concepts/test-visibility.md](concepts/test-visibility.md). Runbook: [runbooks/trunk-flaky-tests.md](runbooks/trunk-flaky-tests.md).
Flow: [flow-trunk-flaky-tests.md](diagrams/flow-trunk-flaky-tests.md).

```mermaid
flowchart LR
  LT[test lanes<br/>run-lang-tests.sh<br/>LANG_JUNIT_DIR] --> R[reports/junit/source]
  GP[golden-path-smoke<br/>GOLDEN_PATH_JUNIT] --> R
  R --> U[trunk-upload step<br/>green and red runs]
  U --> T[Trunk Flaky Tests]
  T -->|flaky or broken| L[Linear<br/>Weyland Auto-Filed]
  T -->|healthy again| L
```

| Choice | Chosen | Why |
|---|---|---|
| Report format | JUnit, written by each runner itself where it can (pytest, bats, phpunit, swift) or copied out of the runner's own report directory (Surefire, Gradle, sbt) | one format every tool reads; Allure can rebuild a view from the same files |
| One variant per source | `reports/junit/<source>/` → Trunk variant `<source>` | history and flakiness stay per language and per golden path |
| Self-check | never reported | its deliberate failure would look like a test failing every build |
| Upload verdict | the CLI's printed output, plus a timeout; the step goes red when an upload is not confirmed | the CLI can exit 0 on a failed upload, and exits 1 when tests failed but the upload landed |
| Key | the legacy org token, a Woodpecker secret only `trunk-upload` requests | the only key the uploader accepts. An image filter would fence it tighter, but Woodpecker applies those to plugins only, and on a commands step the whole pipeline refuses to start (#588) |

**State (B189 closed 2026-11-07):** every CI test lane reports, 28 sources and about 3,200 results a full run (#597):
per test where the runner has a reporter (built in, or one pinned package installed outside the project), and one result
per project for the six lanes with none (julia, haskell, ada, C, swift-tokamak, perl). Rollout detail:
[concepts/test-visibility.md](concepts/test-visibility.md) § Rollout. The other repos are B238 (EMA-337) and stud.io
EMA-336 (deferred), within the free plan's roughly 1M results a month (weyland-lab uses ~600k).

---

### 10l. A second machine for the backups — the MinIO replica (B134, 2026-11-16/17)

**The gap it closes.** Until timberback joined, every backup in the lab lived on one disk: MinIO sits on mother's 8 TB
USB drive, and so did the core Postgres dumps (plain files beside it), `rogueone-backup` (rogueone's restic repo) and
the registry. One drive failure would have taken the data and its backups together (dr.md Closing Gaps 1, 3 and 4).

**Comparative placement — how to get a second copy onto timberback:**

| Option | Verdict | Why |
|---|---|---|
| **A second MinIO on timberback, filled nightly by `mc mirror`** (chosen) | adopt | The copy is a working S3 endpoint (restore = read from it, or mirror back), every bucket is copied without a list to maintain, and versioning plus a 30-day noncurrent-version rule gives history the old same-disk mirror never had. It reuses the lab's own image and credentials. |
| MinIO server-side bucket replication | reject | Replicates continuously, so a bad delete or overwrite propagates within seconds. It is configured per bucket on the primary (22 today, new ones forgotten), and existing objects need a separate resync. A nightly pull keeps the primary untouched. |
| MinIO site replication | reject | Active-active: it syncs IAM, policy and deletes in both directions. That is a cluster design, not a backup. |
| restic from mother to timberback's disk | reject | Deduplicated, but a restore needs restic and a full snapshot read: the objects are not directly readable, and the registry and MLflow stay unusable until restored. |
| An off-site copy (cloud) | out of scope | Not $0 at ~1 TB. Gap 5 (off-site) stays open in dr.md. |

**Design decisions that carry the weight:**
- **Verify, don't trust the mirror's exit code.** After the mirror, `mc diff` compares source and replica. An object the
  replica lacks only fails the run if it **predates the sync**. Writes that land during the two-hour first copy (Loki
  chunks, Tempo blocks) are counted as written-during-sync and caught by the next night's run. That split replaced a
  strict diff that failed on live buckets (2026-11-16). An empty bucket list also fails, rather than reading as success.
- **The dumps need their own job.** The core Postgres dumps are files in `/mnt/minio/backups/pg`, written by hostPath,
  which MinIO does not list (the `backups` bucket shows 0 objects). `minio-replica-pgdumps` (00:30 NY, on mother)
  copies them into the replica's versioned `pg-dumps` bucket and checks each file's size, failing closed when there
  are none.
- **Sized for the largest listing.** The sync runs on timberback with a 6 Gi limit: 1 Gi was OOM-killed listing
  `datasets`. `--retry` absorbs transient short reads on large registry blobs (the one seen on the first copy was checked by sha and was intact).
- **Same credentials, in-cluster only.** The replica uses `minio-creds` and a ClusterIP Service, so the trust boundary
  and the secret to rotate do not change.

**Proven before done (2026-11-17):** the first full copy verified 22 buckets with 0 missing (1h54m); the dump job copied
and size-checked 7 dumps. The restore drill read a dump back byte-identical (`gzip -t` OK), read a deleted Loki
object's old version back from history, and read an MLflow artifact back byte-identical. Freshness and failed-job
alerts cover both CronJobs (`cron-freshness-rules.yaml`). Same house, so still not off-site.

Runbook: [storage-minio.md § Replica](runbooks/storage-minio.md). Flow: [flow-backup.md](diagrams/flow-backup.md).
DR rows: [dr.md](dr.md). Placement: `placement.yaml` (`minio-replica`, `minio-replica-sync`, `minio-replica-pgdumps`).

---

### 10m. Parallel CI — two agent pools, ten workflows (B200, 2026-11-17/19)

**The problem.** A full weyland-lab pipeline was one workflow of 70 steps run one after another: 89-101 minutes (CI
#675-#680). Its workspace was a local-path RWO volume, so steps could not overlap, and 46 of the 70 steps are sample-app
lanes with no production code. Every full run also loaded mother, the node B199 showed stalling.

**Comparative placement — how to run it in parallel:**

| Option | Verdict | Why |
|---|---|---|
| **Split into workflows, each on an agent pool chosen by label** (chosen) | adopt | Each workflow gets its own workspace, so the RWO volume stops serialising. A second agent pool on timberback (label `node=timberback`, 7 workflow slots) takes the sample-app and golden-path work; mother keeps platform, deliver and finish. No new storage and no new product. |
| RWX storage (NFS / Longhorn) so steps in one workflow overlap | reject | A storage system to run and back up for CI scratch, and still one workflow on one node's memory. Out of scope in the spec. |
| rogueone's local-backend agents | reject | Owner decision (2026-10-03): it is the workstation, steps would run as the owner with the Docker socket, and CI would depend on its uptime. |
| More agents on mother | reject | mother runs at 75-78% memory; the point was to take CI load off it. |
| Parallel golden-path builds inside one step | reject | One step, one log, one failure for all 44 paths. Three identical shard workflows (`GOLDEN_PATH_SHARD`) keep the step name (NetworkPolicy, CI map unchanged) and a failure names its shard. |

**What the move found, each fixed and guarded:**
- **A pod mounting two local-path volumes needs them on one node.** After timberback's taint lift, a pipeline's
  workspace volume landed on timberback while `ci-cache-maven` lived on mother; `test-java` could schedule on neither and
  CI #676 died at the 3-hour timeout. Every workflow now names its pool; `pipeline-layout.bats` fails a workflow that
  mounts a cache from the other pool's node.
- **A `--var` never reaches a workflow-level `when`** (#681/#682, throwaway branch), so the lean, smoke and per-lane
  gates stay on steps.
- **A workflow's `$CI_PIPELINE_STATUS` sees only itself** (#683: another workflow failed, `finish` read success), so
  `finish` asks the API (`pipeline-status.sh`, anonymous read of the public repo); unknown reports as failure.
- **The cold node exposed hidden limits:** `scan-rust` compiled into an empty cache under the 2Gi default (#689, exit
  137; now 4Gi like test-rust), and timberback ran Ubuntu's 128 inotify instances (#690; now 8192 like mother).
- **Step 2 dropped the golden-path JUnit upload** (#687-#691); `pipeline-layout.bats` now fails any workflow that writes
  JUnit without a `trunk-upload`.

**Result:** full CI #692 green in 17 min 37 s (golden-path shards 8-8.6 min each, platform 14.5, haskell 14.8), lean
#688 16 min. timberback stayed above 69 GiB available, mother above 15.8 (no lower than a lean run), buildkitd peaked at
3.56 GiB with three streams. Layout and rules: `.woodpecker/README.md`. Runbook: [woodpecker.md § Agent pools](runbooks/woodpecker.md).
Flow: [flow-ci-workflows.md](diagrams/flow-ci-workflows.md).

## 11. Operational lessons (why the CTs are tuned the way they are)

Both stem from the **same root: an LXC exposes the *host's* resources, not the container's cgroup**,
so Ollama mis-sizes against 96 GB / 16 cores instead of the CT's limits. (Details in
[runbooks/model-serving-ollama.md](runbooks/model-serving-ollama.md).)

- **`num_thread 8`** — llama.cpp defaulted to 16 threads (host core count), oversubscribing the
  14-CPU cpuset; spin-wait barriers collapsed throughput to ~0.15 tok/s. Pinning 8 -> ~25 tok/s (~160x).
- **`OLLAMA_MAX_LOADED_MODELS=1`** — Ollama kept multiple models resident (sized vs the host's 96 GB),
  blew past the 48 GB cgroup, and got OOM-killed mid-eval. One model resident keeps it bounded.
- **Non-thinking models for structured output** — thinking models (qwen3) intermittently return empty
  content under `json_object`; eval generation/judging use non-thinking models for reliable JSON.

---

## 12. Design principles

- **Adaptive, lab-weighted:** built for experimentation/learning/flexibility, not production SLAs.
  High latency tolerance; don't over-engineer; cheap/used hardware over workstation-grade.
- **Capacity vs speed:** CPU (big/cheap/slow) for capacity, GPU (small/dear/fast) for speed; route by
  *"is something waiting?"* and *"does it fit?"*.
- **Engine-agnostic via OpenAI `/v1`:** every model endpoint speaks the same contract; clients don't
  care which engine is behind it.
- **Reuse over new infra:** evals reused Postgres + Dagster + Ollama rather than standing up new
  databases/orchestrators; Ragas rejected for being heavy + broken (see [runbooks/eval-harness.md](runbooks/eval-harness.md)).
- **Tool-server as the seam:** agents/workflows depend on the tool-server's stable HTTP contract, not
  on databases — so internals can change without breaking consumers.
- **Build↔runtime anti-corruption layer:** images cross from the build context into the cluster's runtime
  store only via an explicit `docker save | k3s ctr images import` — a deliberate isolation boundary, not just
  plumbing. (Why nerdctl's build-straight-into-k3s was declined at B24: it collapses this ACL.)
- **GitOps owns desired state — cede out-of-band fields explicitly.** A Deployment whose replicas are set by
  a button / HPA / KEDA gets reverted by Argo selfHeal unless you carve out `/spec/replicas`
  (`ignoreDifferences`). You can't have both "git enforces N" and "something else sets N" — decide per field,
  in the open. (Learned building the store wake/sleep button; the sleep half is parked on exactly this
  trade — [runbooks/port-agent-easy-button.md](runbooks/port-agent-easy-button.md).)
- **Measure, don't assume:** the eval harness exists to replace vibes with data (and even revealed that
  single-judge LLM eval is itself untrustworthy -> judge panel).

---

## 13. Roadmap & maintenance

Forward priorities live in [backlog.md](backlog.md). Recently done: B10+B16 (MLflow), B3 (Backstage IDP — slices A+B; **⚠️ decommission in progress → Port.io**), B41 (self-syncing IDP), B26, B27, B8 (Istio mesh), B37 (AIDLC KB ingest). **Port.io IDP — DONE** (B43/B59 migration; B60 full buildout 2026-06-24): catalog + 6 services + scorecards customized for a public lab + the `ai_session` AI-Dev Usage data product; **Port = "see", Hermes = "do"** (self-service actions deferred). Backstage retired. **B48 done: full LGTM observability** — Loki (logs) + Alloy + Tempo (traces) on MinIO, all in Grafana (Explore/Drilldown); Istio + Kiali repointed to Tempo; **Jaeger retired**. Also added: **KEDA**, **Proxmox metrics** (pve-exporter → Grafana), mother raised to 44GB/12vCPU (2026-06-28). **B1.1 done (2026-06-24): Keycloak SSO** — central IdP replacing the dev-password logins; **6 apps cut over** initially (OIDC: Grafana/GlitchTip/Open WebUI; forward-auth: MLflow/Kiali/filestash), then **extended 2026-06-25 to EVERY browser UI** (forward-auth added to Unleash/SonarQube/Uptime-Kuma/Dagster/n8n/Woodpecker/Argo CD/Headlamp/OpenCost/LiteLLM/docs-site/APISIX-dash + Nessie/lakeFS). The data/API plane (S3 API, NodePort backends, APISIX gateway) stays API-auth'd — can't browser-SSO it. B1 data mesh **sequenced into slices B1.1–B1.9** (see backlog); **B1.2 done (2026-06-25): L1 storage foundation** — Nessie (Iceberg catalog + table versioning) + lakeFS (file/dataset versioning) in ns `data-mesh`, on MinIO + Postgres. **B65 Tier-2 datastores (2026-06-27/28, in progress):** Trino ✅ · DuckDB/GizmoSQL ✅ · Superset ✅ · TimescaleDB ✅ · MySQL ✅ (health, **hydrated 2026-07-01** — `datasets_lib` `build_store_load_assets`, the start of data-store-mageddon; 6 DBs / 32 tables). **Datasets platform refactor (2026-06-30/07-01):** the two domain transforms collapsed onto a shared **`datasets_lib`** (3 factories: transform → asset-checks → store-load); health domain fully landed; musicbrainz via parquet-direct. **Data domain restructure (2026-06-28):** MinIO `datasets/` bucket reorganized to domain subfolders (`datasets/music/`, `datasets/health/`); lakeFS `music` repo moved to `s3://datasets/music/`; Iceberg namespace renamed to `datasets_music` (Trino native Nessie connector limitation — nested namespaces not surfaced). Deferred: B38, B40, Tempo metrics-generator (span-metrics/service-graph).

**Maintaining this doc:** update it (and [hosts.md](hosts.md)/[api.md](api.md)) whenever a host,
service, endpoint, port, DNS name, or major flow changes — same "done" bar as a runbook.
