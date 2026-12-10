# Adopt Dify as the low-code LLM-app front door, deployed thin

## Status

accepted

Date: 2026-12-09 (owner: "Yes")

## Context and Problem Statement

The lab already runs a full AI plane: the gateways (Bifrost, LiteLLM), code-first agents (LangGraph: the operator, the
Realm), a RAG stack (Qdrant, Weaviate, LanceDB, bge embeddings), eval (promptfoo, MLflow, the golden set), prompt
federation, and LLM tracing (Langfuse). Dify is an open-source LLM-app platform that bundles most of those planes
behind a visual canvas. B161 asked whether Dify replaces a hand-rolled piece, complements the estate, or duplicates
it, and then, if adopted, how to run it.

Phase 1 (2026-09-09) mapped each Dify capability onto the estate. Phase 2 was parked on mother's memory ceiling
(B134) until timberback landed ([ADR-0012](./0012-timberback-bare-metal-ubuntu-on-btrfs.md)), then built in
2026-12.

## Decision Drivers

* Admit a tool only for a capability the estate lacks; never a second copy of a plane that already works.
* $0, self-hosted, LAN-only, behind Keycloak forward-auth, GitOps through Argo CD, images pinned on
  `registry.weyland.lab`.
* A published Dify app runs with no person approving each call, so it must not be able to spend money or write.
* Memory on mother is the lab's binding constraint (B134).

## Considered Options

* **Adopt as a complement, deployed thin:** Dify owns only the canvas, and every other plane it bundles is wired to
  the estate's own service.
* **Adopt as a replacement** for part of the AI plane (its model management, knowledge base or tracing).
* **Skip it:** the canvas alone does not justify a multi-container runtime.

For running it (Phase 2):

* Packaging: the community Helm chart (`BorisPolonsky/dify-helm`), or manifests hand-written from Dify's
  Docker Compose file (Dify ships no official Kubernetes chart).
* Placement: always on, on timberback; or on demand, on mother.

## Decision Outcome

Chosen option: **adopt as a complement, deployed thin** (Phase 1 verdict, 2026-09-09; built 2026-12). Dify's one
real delta is a visual, non-code authoring surface for LLM apps, workflows and agents: LangGraph is code-first, and
n8n is a general automation canvas that is not LLM-native. Every other Dify plane overlaps one the estate runs
better, so each is wired out:

* **Models:** one OpenAI-compatible provider pointing at LiteLLM, with Dify's own key limited to the local Ollama
  lanes (`wl-local`, `wl-private-rag`, `wl-private-reason`, `wl-judge`; owner 2026-12-06). No vendor keys, no paid
  fallback.
* **Tools:** Bifrost's MCP endpoint, through a `dify` virtual key scoped to read-only tools (owner 2026-12-06).
* **Knowledge:** the existing Qdrant; Dify adds no vector store of its own.
* **Traces:** LiteLLM's Langfuse callback for every model call, and Dify's Langfuse exporter per app (project
  `dify`; owner 2026-12-07).
* **State:** the shared `weyland-postgres`, Valkey and MinIO, each with its own database, db index or bucket.

Replacing a plane was rejected because Dify's model management, knowledge base and tracing are each weaker than the
estate's. Skipping was rejected because nothing else offers the canvas.

For running it, the owner chose (EMA-218, 2026-12-05) **the community chart 0.40.0 (Dify 1.18.0), always on, on
timberback**, in its own meshed namespace `dify` (2026-12-06; the chart cannot label its pods for the `weyland`
namespace's opt-in injection). There is no squid SSRF proxy (no tag old enough for the 14-day rule); a NetworkPolicy
fences the code sandboxes instead. Hand-written manifests would have been nine Deployments to keep in step with
every upstream release; the chart keeps that in one version pin, at the cost of a placeholder-credential pattern
that `scripts/check-dify-values.py` guards.

### Consequences

* Good, because the lab gains a non-code way to build LLM apps without a second model, vector, tool or tracing plane.
* Good, because a published app cannot spend (local lanes only) and cannot write (read-only tools).
* Good, because the measured footprint is about 2.8 GiB across nine pods (2026-12-09), well under the 8 to 16 GiB
  Phase 1 estimated, and none of it on mother.
* Bad, because Dify 1.18 loses every step of a Chat, Agent or Completion app's trace (Langfuse rejects them); only
  Chatflow and Workflow apps trace fully until Dify 1.20 (eligible 2026-12-14). Langfuse v4 (B272) waits on that.
* Bad, because a community chart sits between Dify releases and the lab: a new Dify version arrives only when the
  chart publishes it.
* Bad, because Dify OSS has no per-user OIDC. Keycloak forward-auth guards the edge, and Dify keeps its own login
  inside.
* Neutral: apps, knowledge and provider settings live in Dify's database, not git, except the smoke-test app
  (`scripts/dify-apps/weyland-smoke.yml`). Backups and restore drills cover that state (`docs/dr.md`).

**Revisit when:** the estate gains another LLM-native canvas, Dify ships an official chart or OIDC in the open-source
edition, or Dify's runtime outgrows timberback.

## More Information

* Positioning and per-capability overlap: [docs/concepts/dify-evaluation.md](../concepts/dify-evaluation.md).
* Runbook: [docs/runbooks/dify.md](../runbooks/dify.md). Demo: [docs/demos/dify.md](../demos/dify.md).
* Backlog B161 (Linear EMA-218). Related: B134 (EMA-195, mother's memory), B272 (EMA-378, Langfuse v4),
  [ADR-0012](./0012-timberback-bare-metal-ubuntu-on-btrfs.md) (timberback).
