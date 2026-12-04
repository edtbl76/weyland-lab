# Golden path — Frontend / Next.js

Blessed paved-road Next.js service (App Router, React SSR). **Runnable · ephemeral · extendable.** Meets the frontend
adaptation of the golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md)) and the
adapted deep contract v2 for clients ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B269: an item list, an item by `[id]` and a create form over the deep contract's `/items`, rendered on the server.

```
npm install && npm test                    # server and client paths over the recorded contract fixture (jest + testing-library)
npm run test:selfcheck                     # the deliberate failure (proves the lane propagates)
npm run build && GOLDEN_API_URL=http://<a deep-contract service> node .next/standalone/server.js   # serve on :8080
bash scripts/run-lang-tests.sh nextjs      # the CI lane runs this golden path
```

## The adapted v2

| Depth | Here |
|---|---|
| Routing | the App Router: `app/items/page.tsx` and `app/items/[id]/page.tsx` (`params`), `app/not-found.tsx` |
| Forms | a server action (`app/items/actions.ts`) through `useActionState`: a 422's field errors come back as state and show beside their fields; success redirects to the new item |
| Data | async **server components** fetch from `GOLDEN_API_URL` while rendering (`lib/server-api.ts`, per request, `no-store`); `loading.tsx` is the state Next streams first; failures render the v2 envelope |
| State | the server is the state: server components and the action; the form keeps the action's result with `useActionState` |
| Tests | jest + testing-library over the **recorded contract fixture** (`contract/items.json`, recorded from the python/fastapi reference): the SERVER path (the server components awaited and rendered, the action called with a `FormData`) and the CLIENT path (the form's `useActionState`); it tests the frontend's calls, never the backend |

The browser never calls the backend: the pages render on the server and the form posts to a server action, so this
path needs no `/api` proxy. The pages are `force-dynamic`, so `GOLDEN_API_URL` is a runtime setting, never baked in at
build. The original route handlers (`/health` `/ready` `/metrics` `/hello`) are unchanged.

**Smoke:** `sh smoke/frontend_smoke.sh ssr node server.js` serves the contract fixture as the backend and checks the
server's HTML for `/items` and `/items/1`: the rendered item element (`data-testid="item-1"`), not just the names,
which Next's serialised RSC payload carries too.

`contract/` and `smoke/` are synced copies of [golden-paths-shared/frontend/](../../../golden-paths-shared/frontend/)
(`scripts/sync-golden-shared.sh`).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../../python/fastapi/README.md](../../python/fastapi/README.md) and `scripts/run-golden-path-jobs.sh` (reads `.smoke`).
Scaffold: `scripts/new-service.sh frontend/nextjs <your-service>`.
