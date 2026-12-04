# Golden path — Frontend / React Router

Blessed paved-road React SSR service on **React Router 8 framework mode** + Vite. **Runnable · ephemeral ·
extendable.** Meets the frontend adaptation of the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md)) and the adapted deep contract v2 for clients
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B269: an item list, an
item by `:id` and a create form over the deep contract's `/items`, rendered on the server.

**Was Remix until 2026-10-27.** Remix v2 reached end of life and its successor is React Router framework mode; 11 of
the 22 advisories against the Remix packages had no fix on v2. The migration: `@remix-run/*` became `react-router` +
`@react-router/{node,serve,dev,fs-routes}`, React 18 → 19 (React Router 8 needs 19.2.7+), vite 6 → 8,
`app/routes.ts` (`flatRoutes()`, the same `app/routes/` file convention) and `react-router.config.ts` (SSR on) were
added, and Remix's `json()` helper became the standard `Response.json()`.

```
npm install && npm test                    # server and client paths over the recorded contract fixture (jest + testing-library)
npm run test:selfcheck                     # the deliberate failure (proves the lane propagates)
npm run build && GOLDEN_API_URL=http://<a deep-contract service> PORT=8080 npm start   # react-router build, then serve
bash scripts/run-lang-tests.sh react       # the CI lane runs this golden path
```

## The adapted v2

| Depth | Here |
|---|---|
| Routing | file routes: `items._index.tsx` (`/items`), `items.$id.tsx` (`/items/:id`), `$.tsx` (not found) |
| Forms | a `<Form method="post">` to the list route's **action**: it redirects to the new item, or returns a 422's field errors as data (`data(..., { status })`), shown beside their fields |
| Data | **loaders** fetch from `GOLDEN_API_URL` on the server (`app/lib/server-api.ts`), returning the page or the v2 envelope as data; `HydrateFallback` is the loading state |
| State | the router's: `useLoaderData`, `useActionData`, `useNavigation` (the pending submit) |
| Tests | jest over the **recorded contract fixture** (`contract/items.json`, recorded from the python/fastapi reference): the SERVER path (loaders and the action called with real `Request`s, in Node) and the CLIENT path (the route components in React Router's own `createRoutesStub`); it tests the frontend's calls, never the backend |

**Jest and react-router 8**, as in the Vite+React path: react-router and its two dependencies are transformed
(`transformIgnorePatterns`), and `test/import-meta.cjs` turns `import.meta.hot` into nothing. React Router's data
router builds Fetch-API `Request`s, which Jest 29's jsdom lacks, so the component tests run in
`test/jsdom-with-fetch.mjs`: jsdom plus Node's own `Request`, `Response`, `Headers` and `AbortController` (Node's Request
rejects another realm's AbortSignal).

The browser never calls the backend: loaders and the action run on the server, and client navigations fetch their data
from this server, so this path needs no `/api` proxy. The resource routes (`/health` `/ready` `/metrics` `/hello`) are
unchanged; `react-router typegen` writes route types to `.react-router/` (ignored by git, the image build and eslint).

**Smoke:** `sh smoke/frontend_smoke.sh ssr npm run start` serves the contract fixture as the backend and checks the
server's HTML for `/items` and `/items/1`: the rendered item element (`data-testid="item-1"`), not just the names, which
the serialised loader data carries too.

`contract/` and `smoke/` are synced copies of [golden-paths-shared/frontend/](../../../golden-paths-shared/frontend/)
(`scripts/sync-golden-shared.sh`).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference —
see [../../python/fastapi/README.md](../../python/fastapi/README.md) and `scripts/run-golden-path-jobs.sh`
(reads `.smoke`). Scaffold: `scripts/new-service.sh frontend/react-router <your-service>`.
