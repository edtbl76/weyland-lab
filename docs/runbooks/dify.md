# Dify — the low-code LLM-app front door (B161)

Dify (open-source, self-hosted) at `dify.weyland.lab`, behind Keycloak forward-auth. Its one job in the lab is the
**visual, non-code canvas** for LLM apps, workflows and agents; every other plane it bundles is wired to an estate
service instead (positioning: [concepts/dify-evaluation.md](../concepts/dify-evaluation.md)).

| Piece | Where |
|---|---|
| Chart | community `BorisPolonsky/dify-helm` **0.40.0** (Dify **1.18.0**); Dify ships no official chart |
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

Owner decisions (EMA-218, 2026-12-05): always-on on timberback; chart 0.40.0 / Dify 1.18.0 (0.41.0 / 1.20.0 becomes
eligible under the 14-day rule on 2026-12-14); no squid SSRF proxy (no eligible tag), a NetworkPolicy fences the code
sandboxes instead.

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
helm template dify dify --repo https://borispolonsky.github.io/dify-helm --version 0.40.0 -n dify -f /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/dify/values.yaml | python3 /home/edwardmangini/IdeaProjects/weyland/scripts/check-dify-values.py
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
- **Traces:** each app → Monitoring → Langfuse, with a Langfuse project's keys and `http://langfuse.weyland.svc:3000`.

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
