# Golden path — Frontend / Angular

Blessed paved-road Angular 22 SPA (22.2, TypeScript 6.0, jest 30 — moved from 20.3 on 2026-10-27: Angular 21's
build tooling still shipped vulnerable undici, and 22 needs TS 6 and jest 30 (build-angular's peer). `overrides`
pins `vite` to 8.3.5 because `@angular/build` 22.2.4 pins the vulnerable 8.3.0 exactly; drop it once Angular's own
pin moves past 8.3.2. Earlier: 19 → 20.3 on 2026-10-01, 19 got no security fixes). **Runnable · ephemeral ·
extendable.** Meets the frontend adaptation of the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md)) and the adapted deep contract v2 for clients
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B269: an item list,
an item by `:id` and a create form over the deep contract's `/items`.

```
npm install && npm test                    # component tests (TestBed under jest) over the recorded contract fixture
npm run test:selfcheck                     # the deliberate failure (proves the lane propagates)
npm run build && GOLDEN_API_URL=http://<a deep-contract service> node server.mjs    # serve on $PORT (8080)
bash scripts/run-lang-tests.sh react       # a node lane discovers + runs this golden path
```

## The adapted v2

| Depth | Here |
|---|---|
| Routing | the Angular router: `items` and `items/:id`, the param bound to the page's `id` input (`withComponentInputBinding`), plus home and a not-found page |
| Forms | a reactive form; the backend validates, and a 422's field errors show beside their fields (`ApiError.field`) |
| Data | `ItemsService` over `HttpClient` (the framework's HTTP and DI idiom), every failure mapped to the shared `ApiError`; loading, empty and error states, the v2 error envelope rendered with its code and request id |
| State | signals (`signal`, `computed`, an `effect` per `:id`) |
| Tests | Angular's TestBed under jest (jest-preset-angular, jsdom, zone.js): the real routes through `RouterTestingHarness`, each request answered from the **recorded contract fixture** (`contract/items.json`, recorded from the python/fastapi reference) through `HttpTestingController`; it tests the frontend's calls, never the backend |

**Type-checking:** the scan lane's `tsc --noEmit` reads `tsconfig.json`, which names the jest types (TypeScript 6 no
longer includes `@types/*` by default). `tsconfig.spec.json` is jest's transpile config: CommonJS with node resolution,
deprecated in TypeScript 6 and acknowledged there, to revisit with TypeScript 7 or jest's ESM mode.

**Serving:** `server.mjs` (stdlib `http` + `prom-client`) serves `dist/golden-frontend-angular/browser/` with an SPA
fallback, answers `/health` `/ready` `/metrics` `/hello`, and proxies `/api/*` to `GOLDEN_API_URL`
(`server/api-proxy.mjs`). A missing or unreachable backend answers the v2 envelope.

**Smoke:** `sh smoke/frontend_smoke.sh spa node server.mjs` serves the contract fixture as the backend and renders
`/items` and `/items/1` from the built bundle in jsdom (`smoke/render.mjs`, which runs Angular's ES-module bundle and
zone.js; jsdom is a runtime dependency for this).

`contract/`, `server/api-proxy.mjs` and `smoke/` are synced copies of
[golden-paths-shared/frontend/](../../../golden-paths-shared/frontend/) (`scripts/sync-golden-shared.sh`).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../vite-react/README.md](../vite-react/README.md) and `scripts/run-golden-path-jobs.sh` (reads `.smoke`). Scaffold a
real service: `scripts/new-service.sh frontend/angular <your-service>`.
