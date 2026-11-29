# golden-paths-shared/java — code every JVM golden path shares (B263)

The SOURCE of the framework-neutral parts of deep contract v2 for the JVM paths. Owner decision 2026-11-28: one shared
Java module for the whole JVM ecosystem (Java, Kotlin, Scala, Clojure, which all compile Java source natively), not a
module per language. It syncs into every Java, Kotlin, Scala and Clojure path holding a `.golden-shared` marker,
each copy headed `// GENERATED ...` (ADR-0020). A marker may list paths to skip, one per line: Scala (munit) and
Clojure (clojure.test) skip `src/test/java/` and test the same adapters in their own framework. Edit here, then run `bash /home/edwardmangini/IdeaProjects/weyland/scripts/sync-golden-shared.sh`; the
`repo-guards` CI step runs it with `--check` and fails on a drifted or orphaned copy.

| File (`src/main/java/lab/weyland/golden/shared/`) | What |
|---|---|
| `Item.java`, `ItemStore.java`, `InMemoryItemStore.java` | the item, the `ItemStore` interface and the in-memory default (C7) |
| `Settings.java` | `GOLDEN_GREETING`, validated at startup (C6) |
| `PostgresItemStore.java`, `CachedItemStore.java`, `EventingItemStore.java`, `AttachmentStore.java`, `Backends.java` | pgjdbc, Lettuce, kafka-clients and AWS SDK v2 adapters, composed from the env |
| `Json.java` | the one JSON string escaper the adapters need (the shared code depends on the JDK and the four clients only) |
| `V2Smoke.java` | the v2 smoke each path's `.smoke` runs; JDK-only, compiled on its own in the Dockerfile |
| `src/test/java/.../ItemsBackendsIT.java` | the adapters against real backends; the `integration-jvm` CI step runs it |

The clients are each path's `provided` dependencies: compiled against and on the test classpath, never in an image. A
service that sets `GOLDEN_DATABASE_URL` moves the clients it uses into the runtime scope. Design:
`docs/concepts/golden-path-capabilities.md`.
