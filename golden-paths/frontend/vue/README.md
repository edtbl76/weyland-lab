# Golden path — Frontend / Vue3 + Vite

Blessed paved-road Vue 3 + Vite SPA. **Runnable · ephemeral · extendable.** Meets the frontend adaptation of the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md)) and the adapted deep contract
v2 for clients ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B269:
an item list, an item by `:id` and a create form over the deep contract's `/items`.

```
npm install && npm test                    # component tests over the recorded contract fixture (vitest + @vue/test-utils)
npm run test:selfcheck                     # the deliberate failure (proves the lane propagates)
npm run build && GOLDEN_API_URL=http://<a deep-contract service> node server.mjs    # serve on $PORT (8080)
bash scripts/run-lang-tests.sh react       # a node lane discovers + runs this golden path
```

## The adapted v2

| Depth | Here |
|---|---|
| Routing | vue-router 4: `/items` and `/items/:id` (the param as a route prop), plus home and a not-found page |
| Forms | a create form; the backend validates, and a 422's field errors show beside their fields (`ApiError.field`) |
| Data | the shared client (`contract/api.ts`) over `fetch`; loading, empty and error states, the v2 error envelope rendered with its code and request id |
| State | a Pinia setup store (`stores/items.ts`); the client is injected with `provide`/`inject` (`ITEMS_API`), so a test provides the fixture |
| Tests | vitest + @vue/test-utils with the real router (memory history), against the **recorded contract fixture** (`contract/items.json`, recorded from the python/fastapi reference): it tests the frontend's calls, never the backend |

vue-router is on the 4.x line (owner, 2026-12-04): 5.x declares an optional peer of Vite 7.3+, and this path is on
Vite 6.

**Serving:** `server.mjs` (stdlib `http` + `prom-client`) serves `dist/` with an SPA fallback, answers `/health`
`/ready` `/metrics` `/hello`, and proxies `/api/*` to `GOLDEN_API_URL` (`server/api-proxy.mjs`). A missing or
unreachable backend answers the v2 envelope, so the page shows an error, never a raw page.

**Smoke:** `sh smoke/frontend_smoke.sh spa node server.mjs` serves the contract fixture as the backend and renders
`/items` and `/items/1` from the built bundle in jsdom (`smoke/render.mjs`; jsdom is a runtime dependency for this).
The `*.vue` shim in `src/vite-env.d.ts` lets the scan lane's plain `tsc` resolve SFC imports.

`contract/`, `server/api-proxy.mjs` and `smoke/` are synced copies of
[golden-paths-shared/frontend/](../../../golden-paths-shared/frontend/) (`scripts/sync-golden-shared.sh`).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../vite-react/README.md](../vite-react/README.md) and `scripts/run-golden-path-jobs.sh` (reads `.smoke`). Scaffold a
real service: `scripts/new-service.sh frontend/vue <your-service>`.
