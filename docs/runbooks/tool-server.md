# weyland-tool-server — runbook

The lab's platform service boundary: RAG retrieval and answers (`/context/*`), per-backend health, the eval
triggers, Dagster launches, and the two MCP mounts agents use (`/mcp` to read, `/mcp-act` to act). Every agent action
in the lab goes through `/mcp-act` here. Routes and their contracts: [api.md § Tool server](../api.md). Written by
B239 (2026-11-08), which found no runbook for operating it.

## How it is built

- **Deployment** `weyland-tool-server` (ns `weyland`, 1 replica, Istio sidecar), manifest
  `k8s/weyland-tool-server.yaml`, code `services/weyland-tool-server/`. FastAPI on port 8080; NodePort **30080**
  (`http://192.168.1.243:30080`). There is no NetworkPolicy, so the read routes answer anywhere on the LAN. The act
  routes (`/mcp-act`, `/pipeline/trigger`, `/evals/run`, `/evals/score`) are denied to every caller except the MCP
  gateway's service account, by the Istio policy `toolserver-act-gateway-only` (`k8s/istio/authz-toolserver-act.yaml`).
  So an act from a laptop or the NodePort is refused before the guard is even asked.
- **Depends on:** core Postgres + pgvector, Qdrant, Weaviate, Neo4j (retrieval backends); Ollama on rogueone through
  its token-checked front door (`OLLAMA_API_KEY` from Secret `ollama-proxy-token`); `weyland-guard` for the
  input/output/act hooks ([guardrails.md](guardrails.md)); the Dagster webserver for `/pipeline/trigger`; MLflow for
  traces.
- **The act path fails closed:** `/pipeline/trigger`, `/evals/run` and `/evals/score` return **403** when the guard
  refuses or cannot be reached. The read path fails open: retrieval still answers if the guard is down, and the miss
  is counted.
- **Front doors for agents:** `https://mcp.weyland.lab` (Keycloak-authed, [mcp-gateway.md](mcp-gateway.md)) proxies
  `/mcp` and `/mcp-act`; Bifrost aggregates the read tools.
- **Image:** `registry.weyland.lab/weyland-tool-server:git-<sha>`, set by CI and shipped with
  `scripts/ship-images.sh` ([ship-images.md](ship-images.md)). Do not hand-edit the tag.

## Is it healthy?

```bash
kubectl -n weyland get deploy weyland-tool-server
```

One call reports the service, the query embedder, the LLM and every retrieval backend:

```bash
curl -s http://192.168.1.243:30080/status | python3 -c "import json,sys; d=json.load(sys.stdin); print('status', d['status'], '| llm', d['llm']['status'], '| embedder loaded', d['model']['loaded']); print({k: v.get('status') for k, v in d.get('backends', {}).items()})"
```

Expected (2026-11-08): `status ok | llm ok | embedder loaded True` and `{'pgvector': 'ok', 'qdrant': 'ok',
'weaviate': 'ok', 'neo4j': 'ok'}`. Per-backend detail: `/pgvector/health`, `/qdrant/health`, `/weaviate/health`,
`/neo4j/health`, `/ollama/health`. The pod's probes use `/health` (liveness) and `/ready` (readiness).

**Does retrieval actually work?** One read-only search (it changes nothing):

```bash
curl -s -X POST 'http://192.168.1.243:30080/context/search?backend=pgvector' -H 'Content-Type: application/json' -d '{"query":"woodpecker-cli pipeline create","limit":3}' | python3 -c "import json,sys; print([(r.get('source'), round(r.get('similarity',0),2)) for r in json.load(sys.stdin).get('results',[])])"
```

Expected: a non-empty list led by `woodpecker.md` / `weyland-image-ci.md` (similarity ~0.78).

**Are the guard hooks failing?**

```bash
curl -s http://192.168.1.243:30080/metrics | grep '^tool_server_guard_failures_total'
```

All zero is healthy. A rising `hook="act"` counter means agent actions are being refused (critical
`GuardCallsFailing`); `input`/`output` means retrieval runs unguarded (warning `GuardCallsFailing`).

## What broke? Symptom to cause

| Symptom | Likely cause | Check and fix |
|---|---|---|
| act tools / `/pipeline/trigger` return **403** | `weyland-guard` refused it (policy) or is down | the guard counter above; `kubectl -n weyland get deploy weyland-guard`; [guardrails.md](guardrails.md). A refusal by policy is correct behaviour |
| `/context/ask` errors or hangs, `llm` not ok in `/status` | Ollama on rogueone down, or the front-door token rejected | `/ollama/health`; [model-serving-ollama.md](model-serving-ollama.md) |
| one backend not `ok` in `/status` | that store is down or unreachable | the store's own runbook ([datasets-hydration.md](datasets-hydration.md), [service-mesh-istio.md](service-mesh-istio.md) for mTLS resets) |
| `400 encoded path separators are not accepted` | a path with `%2F` / `%5C` | by design (B207): Istio and uvicorn read such paths differently, so they are refused |
| pod restarting, `OOMKilled` | memory limit 3Gi | logs and `describe`, below |
| right documents exist but a natural-language question does not find them | retrieval precision, not a fault (B74) | search with the docs' own wording; for "how do I …" use `lab-ask` ([research-scratch-vault.md § Shortcuts](research-scratch-vault.md#shortcuts)) |

## Logs

```bash
kubectl -n weyland logs deploy/weyland-tool-server -c weyland-tool-server --tail=200
```

After a crash or restart (the reason, then the previous container's output):

```bash
kubectl -n weyland describe pod -l app=weyland-tool-server | grep -A3 -iE 'last state|reason'; kubectl -n weyland logs deploy/weyland-tool-server -c weyland-tool-server --previous --tail=200
```

Errors also reach GlitchTip (project via `SENTRY_DSN`, [glitchtip.md](glitchtip.md)); RAG calls leave MLflow traces
(experiment `tool-server-rag`).

## Restart

```bash
kubectl -n weyland rollout restart deploy/weyland-tool-server && kubectl -n weyland rollout status deploy/weyland-tool-server --timeout=180s
```

While it restarts, agents' MCP calls fail and act tools are unavailable. A restart does not pick up a new image:
that is `ship-images.sh`, and Argo reverts any hand edit (`selfHeal`).

## Monitoring

- Scraped by Prometheus (`up{job="weyland-tool-server"}`), with dashboard panels in the app-services dashboard.
- `GuardCallsFailing`: critical for the act hook, warning for input/output (`k8s/weyland-tool-server.yaml`).
- `ToolServerDown` (critical, B239, 2026-11-08): the scrape has failed, or the target has vanished, for 5 minutes.
  Critical opens a Linear incident (U14) and pages through on-call. Tested with `promtool test rules`
  (`scripts/tests/fixtures/alert-rules/tool-server-down.test.yaml`: down pages, vanished pages, healthy and a 2-minute
  blip stay silent). Before it, only the generic `TargetDown` and `KubePodNotReady` warnings covered an outage.

## Backup and restore — application-level rehearsal of the weyland database (B273, first run 2026-12-13)

The tool server is the app that reads the `weyland` database back (core Postgres, in the nightly `pg_dumpall`;
[dr.md](../dr.md) row "Postgres — weyland core"): the RAG chunks behind `/context/search?backend=pgvector` and the eval
history behind `/evals/runs` and `/evals/leaderboard`. This proves the live image serves a restored copy:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh weyland
```

A throwaway pod on mother restores `weyland` from the newest dump into **live's own Postgres image**
(`pgvector/pgvector:0.8.2-pg16`: the tables need the `vector` extension, which `postgres:17-alpine` lacks), and starts
the live tool-server image (by digest) on it with all traffic denied. A fixed question must return its full 5 hits from
the restored chunks (embedded by the model baked into the image; the content guard fails open), and the latest eval run
and its leaderboard must equal the restored rows. Expect `REHEARSAL OK app=weyland dump=<file> search_hits=5 …` and
exit 0; exit 1 is `REHEARSAL FAIL <step>: …`, exit 2 means it could not run. `--break` empties `rag_chunks` and must
print `REHEARSAL FAIL facts: search_hits=0 of search_limit=5`. About 6 minutes. Not covered: `guardrail_verdicts` (the
guard's audit) has no app that reads it back, so it rests on the row-level restore.

Found on the first runs (2026-12-13), each true of a real restore too:
- **The server will not start unless it can reach Weaviate.** Its startup connects to Weaviate eagerly (Qdrant and
  Neo4j connect lazily), although `/ready` gates only on the embedding model and pgvector. After a disaster, bring
  Weaviate up before the tool server. The rehearsal runs an empty Weaviate beside it.
- **It refuses to start without `NEO4J_PASSWORD`** (and `WEYLAND_DB_PASSWORD`), even when Neo4j is never used.
- **Restoring the dump into live's Postgres 16 prints `unrecognized configuration parameter "transaction_timeout"`
  once per database**: the nightly dump is written by a Postgres 17 client. It is harmless (the dump sets it to 0, the
  default); the rehearsal sidecar drops exactly that line.

## Related

- Routes: [api.md § Tool server](../api.md). Guard: [guardrails.md](guardrails.md). MCP front door:
  [mcp-gateway.md](mcp-gateway.md). Load baseline: [perf-baseline.md](perf-baseline.md).
- Restore: stateless; its data lives in the stores it reads (see `docs/dr.md`).
