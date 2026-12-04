# Golden path — Frontend / Astro

Blessed paved-road Astro service (SSR via `@astrojs/node`). **Runnable · ephemeral · extendable.** Meets the frontend
adaptation of the golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md)) and the
adapted deep contract v2 for clients ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B269: an item list, an item by `[id]` and a create form over the deep contract's `/items`, rendered on the server with
one React island.

```
npm install && npm test                    # server and client paths over the recorded contract fixture (jest + testing-library)
npm run test:selfcheck                     # the deliberate failure (proves the lane propagates)
npm run build && GOLDEN_API_URL=http://<a deep-contract service> node ./dist/server/entry.mjs   # serve (HOST/PORT env)
bash scripts/run-lang-tests.sh react       # the CI lane runs this golden path
```

## The adapted v2

| Depth | Here |
|---|---|
| Routing | file pages: `pages/items/index.astro`, `pages/items/[id].astro` (`Astro.params`), `pages/404.astro` |
| Forms | the create form is a **React island** (`client:load`): it posts through the `/api` proxy endpoint (`pages/api/[...path].ts`), shows a 422's field errors beside their fields, and opens the new item |
| Data | the pages' frontmatter loads on the server (`lib/items.ts`, from `GOLDEN_API_URL`), returning the page or the v2 envelope as data |
| State | content-first: the server renders the state; the island keeps its own (React state) |
| Tests | jest over the **recorded contract fixture** (`contract/items.json`, recorded from the python/fastapi reference): the SERVER path (the loads and the `/api` proxy, in Node) and the CLIENT path (the island, with testing-library); it tests the frontend's calls, never the backend |

**Islands:** Astro's interactive parts are islands, and this path's framework island is **React** (`@astrojs/react`,
owner-approved). The views (`ItemsView`, `ItemView`) are React components too, rendered on the server with no client
directive, so no JavaScript ships for them; jest cannot transform `.astro`, so the pages stay thin glue and what they
render is tested through those views. **Loading state:** the list and detail render on the server, so a page load is the
browser's own; the island's loading state is its pending submit ("Saving…").

The original endpoints (`/health` `/ready` `/metrics` `/hello`) are unchanged.

**Smoke:** `sh smoke/frontend_smoke.sh ssr node ./dist/server/entry.mjs` serves the contract fixture as the backend and
checks the server's HTML for `/items` and `/items/1` (the rendered item element, `data-testid="item-1"`).

`contract/` and `smoke/` are synced copies of [golden-paths-shared/frontend/](../../../golden-paths-shared/frontend/)
(`scripts/sync-golden-shared.sh`).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../../python/fastapi/README.md](../../python/fastapi/README.md) and `scripts/run-golden-path-jobs.sh` (reads `.smoke`).
Scaffold: `scripts/new-service.sh frontend/astro <your-service>`.
