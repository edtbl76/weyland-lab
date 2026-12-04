# Golden path — Mobile / React Native (Expo)

Blessed paved-road **Expo** (React Native) client of the deep-contract items service (adapted v2, B270).
**Buildable · testable · extendable.**

**Expo SDK 58** (React Native 0.88, React 19.3, jest 30, TypeScript 6.0) since 2026-10-27. Versions are the set
`npx expo install --check` expects. Keep it that way: bump `expo`, then align everything else with
`npx expo install --fix`, and if npm refuses, set the versions it lists by hand. TypeScript 6 no longer includes
`@types/*` automatically, so `tsconfig.json` names `jest` in `types`. Accepted findings: Expo's own CLI tree carries
`npm audit` findings (cross-spawn, minimatch, ws, zod); none is reachable from the app's navigation packages (see
`osv-scanner.toml` for zod).

## A mobile app is a CLIENT, not an HTTP service

There are **no `/health` `/ready` `/metrics` `/hello` endpoints, no Dockerfile, and no run-to-completion k8s Job**:
the app ships to a device, not to the cluster (`run-golden-path-jobs.sh` discovers by Dockerfile, so it skips this
path). It calls the deep-contract service directly (there is no same-origin server to proxy through) at
`EXPO_PUBLIC_API_URL`, which Expo inlines at build time.

| Part | Where | The idiom |
|---|---|---|
| Navigation | `src/navigation.tsx` | React Navigation's native stack: `Home`, `Items`, `Item` (with an `id` param) |
| Data fetching | `contract/api.ts` | the frontends' TypeScript client (synced from `golden-paths-shared/frontend/`), over an injected fetch |
| State | `src/hooks.ts`, `src/api-context.tsx` | hooks for a request's loading, ready and error states; the client provided by context |
| Screens | `src/screens.tsx` | the list with its loading, empty and error states (the envelope's message, code and request id); the detail |
| Form | `src/CreateItemForm.tsx` | controlled `TextInput`s; the backend's 422 field errors beside their fields; on success it opens the item |

Packages (owner-approved, B270): `@react-navigation/native` 7.5.2 and `@react-navigation/native-stack` 7.21.1, with
Expo 58's own expected `react-native-screens` 4.30.1 and `react-native-safe-area-context` 5.10.1.

## Tests: component level, over the contract fixture

`test/items.rn.test.tsx` renders the real navigator against the **recorded contract fixture**
(`contract/items.json` with `contract/fixture.ts`, both synced from the frontends' shared contract; do not edit the
copies): the list's loading, empty and error states, the detail by id, tapping an item, the 422's field errors, and a
create that opens the new item. `test/app.rn.test.tsx` covers the real `App` wiring. The fixture stands in for the
backend: what the contract answers, never backend coverage. **No emulator or device runs, in CI or here**; no device
test is claimed.

```
npm ci && npm test             # 16 tests (jest-expo + Testing Library); the CI ratchet holds 100% statements
npm run test:selfcheck         # the deliberate failure (proves the lane propagates): exits non-zero
npm run bundle                 # expo export --platform web -> dist/  (the headless bundle smoke)
npm run lint                   # eslint (the scan lane)
```

## Lane isolation

The web-node lanes share one repo-wide test glob (`*.test.{js,ts,jsx,tsx}` + a `package.json` root), so the RN tests
are named `*.rn.test.tsx` and `is_excluded()` keeps `golden-paths/mobile/*` out of the other lanes; the
`react-native` lane runs this path directly.

## Scaffold a REAL app FROM this

```
scripts/new-service.sh mobile/react-native <your-app>
```

It copies the path (no `node_modules`, no `selfcheck/`), rewrites the `golden-react-native` token (`SERVICE_NAME`,
`app.json`, the package name), makes the shared copies the app's own, and writes a client README. A client prints no
service onboarding block: it is not deployed into the cluster and publishes no API. If the app is wanted in the
catalog, declare it as a client (`deployed: false`, no `apis.yaml` entry) and model the API it calls as a LikeC4
relationship.
