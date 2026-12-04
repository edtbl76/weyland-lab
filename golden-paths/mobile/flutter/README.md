# Golden path — MOBILE Flutter client

The blessed paved-road **mobile Flutter client** of the deep-contract items service (adapted v2, B270).
**Runnable · ephemeral · extendable.**

## What it is

A mobile app is a **CLIENT, not an HTTP service.** It has no listening socket, so there are **no `/health` `/ready`
`/metrics` `/hello` endpoints, no Dockerfile, and no run-to-completion k8s Job**. It calls the deep-contract service
(`/items`, see [golden-path-capabilities](../../../docs/concepts/golden-path-capabilities.md)) and shows it:

| Part | Where | The idiom |
|---|---|---|
| Navigation | `lib/main.dart` | `Navigator` named routes: `/` (Home), `/items`, `/items/<id>`; a deep link opens its screen alone |
| Data fetching | `lib/api.dart` | `ItemsApi` over an injected `http.Client`; every failure (the v2 envelope, a network error, a non-envelope answer) is an `ApiError` |
| State | `lib/store.dart` | provider `ChangeNotifier` stores (`ItemsStore`, `ItemStore`) holding `Loading` / `Ready` / `Failed` |
| Screens | `lib/screens.dart` | the list with its loading, empty and error states (the envelope's message, code and request id); the detail; the create form |
| Form | `CreateItemForm` | a `Form` whose validator requires a name; the backend's 422 field errors show on their fields (`forceErrorText`) |

The service's URL is given at build time: `flutter build web --dart-define=GOLDEN_API_URL=http://...`.

## Tests: widget level, over the contract fixture

`test/items_test.dart` drives the real app (routes, stores, screens) against the **recorded contract fixture**,
`contract/items.json`: eight real answers recorded from the python/fastapi reference and synced from
`golden-paths-shared/frontend/contract/` by `scripts/sync-golden-shared.sh` (do not edit the copy).
`test/support/fixture.dart` turns it into an `http` `MockClient`. It covers navigation (Home to the list to an
item), the form's own validation and the recorded 422, and the loading, empty and error states. The fixture stands in
for the backend: what the contract answers, never backend coverage.

**No emulator or device runs, in CI or here.** These are widget tests on the Dart VM; no device test is claimed.

```
flutter test                               # 19 tests; the selfcheck is SKIPPED (exit 0)
flutter test --coverage                    # coverage/lcov.info; the CI ratchet holds lib/ at 100%
flutter test -t selfcheck --run-skipped    # the deliberate failure: runs and exits non-zero
flutter analyze                            # the scan lane
flutter build web                          # the smoke: build/web/
```

**selfcheck gotcha (package:test, as dart/shelf):** a `skip:` tag config makes a bare `flutter test -t selfcheck`
report "All tests skipped" (exit 0, a fail-open trap), and `exclude_tags` makes it report "No tests match" (the test
never runs). Only `--run-skipped` makes the skip-tagged selfcheck genuinely run and fail. See `dart_test.yaml`.

## Toolchain and packages

The lane image is **`ghcr.io/cirruslabs/flutter:3.44.0`** (Flutter 3.44, Dart 3.12). CirrusLabs stopped publishing
images in May 2026, so `stable` was already 3.44.0; the pin makes that explicit. Packages (owner-approved, B270):
`provider` 6.1.5+1 and `http` 1.6.0, pinned exactly in `pubspec.yaml`, with **`pubspec.lock` committed** so every
transitive version is pinned too (each at least 14 days old when locked).

## Lane isolation — keeping Flutter OFF the server-Dart lane

A Flutter app also carries `pubspec.yaml` and `*_test.dart`, so the `dart` lane would otherwise discover it and run
`dart test` (wrong: a Flutter package needs `flutter test`). `is_excluded()` in `scripts/run-lang-tests.sh` and
`scripts/run-lang-scan.sh` keeps `golden-paths/mobile/*` out of every other lane, and the Flutter pubspec's
`sdk: flutter` dependency and top-level `flutter:` key mark it in-tree.

## Scaffold a REAL app FROM this

```
scripts/new-service.sh mobile/flutter <your-app>
```

It copies the path (no build output), rewrites the `golden-flutter` token, makes the fixture copy the app's own,
and writes a client README. A client prints no service onboarding block: it is not deployed into the cluster, and
publishes no API. If the app is wanted in the catalog, declare it as a client (`deployed: false`, no `apis.yaml`
entry) and record the API it calls as a LikeC4 relationship.
