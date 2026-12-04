# Golden path — Swift / iOS (SwiftUI) · MOBILE ADAPTED contract

The blessed paved-road **Swift / iOS (SwiftUI)** client of the deep-contract items service (adapted v2, B270). A
**CLIENT app, not a server**: no HTTP endpoints, no Dockerfile, no k8s Job.

The lab is **$0 and Linux-only**: it has **no macOS/Xcode runner**, and SwiftUI and UIKit compile only under Xcode on
macOS (B168). So the app is **split** so the most is Linux-verifiable:

- **`Items`** (`Sources/Items/`): the adapted v2's client, navigation and state, **Foundation and Observation only**.
  `Contract.swift` is the `/items` client over an injected async transport (`urlSessionTransport()` in the app), with
  the v2 error envelope as `ApiError`. `Models.swift` is the `NavigationStack` path (`Router`, `Route`) and the
  `@Observable` models: `ItemsModel` and `ItemModel` (loading, ready, failed) and `CreateItemModel` (a name is
  required; the backend's 422 field errors land on their fields). **Built and tested on Linux with `swift test`.**
- **`Greeting`** (`Sources/Greeting/`): the home screen's greeting logic, Foundation only, tested on Linux.
- **`App`** (`Sources/App/`): the SwiftUI screens (`ItemsScreens.swift`: the list with `ProgressView`, the empty and
  error states, `NavigationLink`s by value, the form, the detail; `RootView` with `NavigationStack(path:)` and
  `onOpenURL` deep links) and the `@main` app. **Behind `#if canImport(SwiftUI)`: on Linux it reduces to nothing.**

## What is verified, and what is not

| Piece | Status | How |
|---|---|---|
| `Sources/Items` (client, navigation, models) | **Linux-verified** | `swift build` + `swift test` in `swift:6.4.1` (CI's `test-swift`); 100% of its lines |
| `Sources/Greeting` | **Linux-verified** | `swift test` |
| `Tests/AppTests` (24 tests, over the recorded contract fixture) | **Linux-verified** | `swift test`; four mutations shown Red |
| `Tests/SelfCheckTests` (deliberate fail) | **Linux-verified** | `GOLDEN_SELFCHECK=1 swift test --filter SelfCheckTests` exits non-zero |
| `Sources/App` (the SwiftUI screens, the `@main` app) | **NOT compiled anywhere in the lab** | needs macOS + Xcode (B168) |
| `.xcodeproj`, a simulator run, UI or snapshot tests | **NOT done** | no macOS runner; **no on-device or simulator test is claimed** |

The tests drive the `Items` module against the **recorded contract fixture**, `contract/items.json` (eight real
answers recorded from the python/fastapi reference, synced from `golden-paths-shared/frontend/contract/` by
`scripts/sync-golden-shared.sh`; do not edit the copy), through `Tests/AppTests/ContractFixture.swift`. The URLSession
transport is tested through a `URLProtocol` stub, no network. The fixture stands in for the backend: what the
contract answers, never backend coverage. The platforms are iOS 17 and macOS 14, for Observation and
`NavigationStack`'s typed path.

## Test it (the CI swift lane runs exactly this)

```
swift test                                              # 24 pass; SelfCheckTests skips
GOLDEN_SELFCHECK=1 swift test --filter SelfCheckTests   # the deliberate failure (proves the lane propagates)
```

```
docker run --rm -v "$PWD/golden-paths/mobile/swift-ios:/w" -w /w swift:6.4.1 swift test
```

The selfcheck lives in a second test target (`SelfCheckTests`), its `XCTFail` gated behind `GOLDEN_SELFCHECK=1`,
mirroring [`swift/vapor-app`](../../swift/vapor-app/README.md).

## Isolation from the server-side `swift/vapor-app` lane

Both packages sit under the one `swift` lane with the same marker (`Package.swift`) and test glob (`*Tests.swift`).
`run-lang-tests.sh` runs each in its own directory, so each just runs `swift test`; `vapor` is the lane fixture and
this package is discovered as an ordinary project. It has no external dependencies, so it builds offline.
`run-golden-path-jobs.sh` discovers by Dockerfile, so it never treats this client as a Job.

## Scaffold a REAL iOS app FROM this

```
scripts/new-service.sh mobile/swift-ios <your-app>
```

It copies the package (no `.build`), rewrites the `golden-swift-ios` token, makes the fixture copy the app's own, and
writes a client README. Then generate the `.xcodeproj` on a Mac (the part the lab cannot do), and set
`GOLDEN_API_URL` in the app's Info.plist. Keep the split: logic in the Foundation-only modules so it stays
Linux-CI-testable; SwiftUI behind `#if canImport(SwiftUI)`.
