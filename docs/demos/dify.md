# Demo: Dify, the low-code LLM-app front door (B161)

Build and run an LLM app on Dify's canvas, then prove the whole stack end to end from the CLI. Dify owns only the
canvas: its models come from LiteLLM's local lanes, its tools from Bifrost's read-only MCP endpoint, its knowledge from
Qdrant, and its traces go to Langfuse ([ADR-0022](../adr/0022-adopt-dify-as-the-low-code-llm-app-front-door.md)).
Runbook: [dify.md](../runbooks/dify.md). The CLI walkthrough was run live on 2026-12-09; its output below is from that
run. The UI walkthrough was clicked through on Dify 1.20 on 2026-12-11: `wl-local` answered in the preview.

## Sequence diagram

The CLI path (the smoke test). A browser takes the same route from the nginx proxy on, after Keycloak forward-auth at
`dify.weyland.lab`.

```mermaid
sequenceDiagram
    actor Owner
    participant Wrap as dify-smoke.sh<br/>(rogueone)
    participant Api as dify-api pod<br/>(ns dify, timberback)
    participant Proxy as dify proxy<br/>(nginx, dify.dify.svc)
    participant PG as weyland-postgres<br/>(db dify)
    participant LLM as LiteLLM wl-local<br/>then Ollama
    participant S3 as MinIO<br/>(bucket dify)

    Owner->>Wrap: bash scripts/dify-smoke.sh
    Wrap->>Api: kubectl exec -i (credentials on stdin)
    Api->>Proxy: POST /console/api/login
    Proxy->>PG: check the admin account
    Proxy-->>Api: access + CSRF tokens
    Api->>Proxy: find app weyland-smoke, get its API key
    Api->>Proxy: POST /v1/chat-messages (blocking)
    Proxy->>LLM: Chatflow LLM node (temperature 0)
    LLM-->>Proxy: answer + token usage
    Proxy-->>Api: answer, tokens, conversation_id
    Api->>Proxy: POST /v1/files/upload, then read it back
    Proxy->>S3: store and fetch the file
    Api->>Proxy: DELETE /v1/conversations/{id}
    Api-->>Wrap: dify-smoke: OK ... or FAIL <step>
    Wrap-->>Owner: verdict line, exit 0 or 1
```

## Prerequisites

- Dify at `https://dify.weyland.lab`: sign in to Keycloak, then to Dify's own login (the admin account,
  `DIFY_ADMIN_EMAIL` in `scripts/.env`). Dify's open-source edition has no OIDC, so there are two sign-ins.
- The smoke-test app `weyland-smoke` exists. On a fresh or rebuilt Dify, create it once with
  `bash /home/edwardmangini/IdeaProjects/weyland/scripts/dify-smoke.sh --install`.
- The provider *OpenAI-API-compatible* is installed and points at LiteLLM (runbook § Wire it to the estate).

## UI walkthrough

1. Open `https://dify.weyland.lab`, and sign in to Keycloak and then to Dify. Dify 1.20 opens on **Home** (recent
   apps and templates); click **Studio** in the left sidebar for the app list and the create button.
2. Open **weyland-smoke**, the app the smoke test uses. The canvas shows its three nodes: **Start**, then **LLM**
   (model `wl-local`, temperature 0), then **Answer**. Look, but do not edit it here: its source is
   `scripts/dify-apps/weyland-smoke.yml`, and `--install` re-publishes from that file.
3. Build your own: **Create from Blank**, choose **Chatflow**, and name it `demo-canvas`. The new canvas already holds
   Start, LLM and Answer. Click the **LLM** node and pick the model `wl-local` (the only lanes Dify's LiteLLM key
   can call are `wl-local`, `wl-private-rag`, `wl-private-reason` and `wl-judge`).
4. Click **Preview** and ask a question, such as `Name three uses of a feature store.` The answer arrives in the
   preview pane. The first call after the model has been idle takes up to about 40 s while Ollama loads it.
5. Optional, tools: add a **Tools** node and choose one of the Bifrost MCP tools (the server is under Tools → MCP).
   Every tool there is read-only, so a published app cannot change anything.
6. Optional, traces: in Langfuse, project `platform` holds the model call, tagged with the key alias `dify`. For
   every step of the run, switch the app's tracing on (app → **Monitoring** → **Tracing** → Langfuse, runbook
   § Traces); the steps then appear in project `dify`.

## CLI walkthrough

One command proves the whole stack: login, the app, a real chat answer through LiteLLM and Ollama, a file round trip
through MinIO, and its own cleanup.

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/dify-smoke.sh
```

Run on 2026-12-09:

```
dify-smoke: OK app=78657993-824f-400d-9dc4-8c8c4176afb1 chat=2.4s tokens=38 file=round-trip (24 bytes) conversation=deleted
```

A failure names its step and stops. With a wrong admin password, the run printed (also 2026-12-09):

```
dify-smoke: FAIL login: console login answered HTTP 401
```

Each step and what it proves is in the runbook (§ Smoke test). The runtime itself is nine pods on timberback:

```
kubectl get pods -n dify -o wide
```

All nine show `2/2 Running` (the app container plus its Istio sidecar) on node `timberback`. On 2026-12-09 they used
about 2.8 GiB of memory together (`kubectl top pods -n dify`).

## Cleanup

- **CLI:** the smoke test deletes the conversation it made. Each run leaves one 24-byte uploaded file, because Dify's
  Service API cannot delete uploads; these are harmless. Keep the app `weyland-smoke`: the smoke test needs it.
- **UI:** delete `demo-canvas` (Studio → the app's menu → **Delete**). That removes its conversations and logs.
  Traces already sent to Langfuse stay there, under its retention.
