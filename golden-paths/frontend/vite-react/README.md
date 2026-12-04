# Golden path — Frontend / Vite+React

Blessed paved-road Vite + React SPA. **Runnable · ephemeral · extendable.** Meets the frontend adaptation of the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md)) and the adapted deep contract
v2 for clients ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B269:
an item list, an item by `:id` and a create form over the deep contract's `/items`.

```
npm install && npm test                    # component tests over the recorded contract fixture (jest + testing-library)
npm run test:selfcheck                     # the deliberate failure (proves the lane propagates)
npm run build && GOLDEN_API_URL=http://<a deep-contract service> node server.mjs    # serve on $PORT (8080)
bash scripts/run-lang-tests.sh react       # the CI lane runs this golden path
```

## The adapted v2

| Depth | Here |
|---|---|
| Routing | React Router (declarative): `/items` and `/items/:id` (`useParams`), plus home and a not-found page |
| Forms | a create form; the backend validates, and a 422's field errors show beside their fields (`ApiError.field`) |
| Data | the shared client (`contract/api.ts`) over `fetch`; loading, empty and error states, the v2 error envelope rendered with its code and request id |
| State | hooks (`useItems`, `useItem`); the client is injected through React context, so a test hands it the fixture |
| Tests | jest + testing-library + user-event, against the **recorded contract fixture** (`contract/items.json`, recorded from the python/fastapi reference by `scripts/record-frontend-contract-fixture.sh`): it tests the frontend's calls, never the backend |

**Serving:** a pure SPA has no server of its own, so `server.mjs` (stdlib `http` + `prom-client`) serves `dist/` with an
SPA fallback, answers `/health` `/ready` `/metrics` `/hello`, and proxies `/api/*` to `GOLDEN_API_URL`
(`server/api-proxy.mjs`): the browser calls its own origin, so there is no CORS and no build-time backend URL. A missing
or unreachable backend answers the v2 envelope, so the page shows an error, never a raw page.

**Smoke:** `sh smoke/frontend_smoke.sh spa node server.mjs` serves the contract fixture as the backend and renders
`/items` and `/items/1` from the built bundle in jsdom (`smoke/render.mjs`; jsdom is a runtime dependency for this), so
the smoke sees the rendered items, not an HTML shell.

**Jest and react-router 8:** react-router 8 ships ES modules only, so jest transforms it and its two dependencies
(`transformIgnorePatterns`), a ten-line Babel plugin (`test/import-meta.cjs`) turns its `import.meta.hot` into nothing,
and `jest.setup.js` provides `TextEncoder`, which Jest 29's jsdom lacks.

`contract/`, `server/api-proxy.mjs` and `smoke/` are synced copies of
[golden-paths-shared/frontend/](../../../golden-paths-shared/frontend/) (`scripts/sync-golden-shared.sh`).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../../python/fastapi/README.md](../../python/fastapi/README.md) and `scripts/run-golden-path-jobs.sh` (reads `.smoke`).
Scaffold: `scripts/new-service.sh frontend/vite-react <your-service>`.
