# JVM golden paths share one Java module

## Status

proposed

Date: 2026-11-29 (decided 2026-11-28, owner: "One shared Java module (Recommended)"; to be accepted when B263 closes)

## Context and Problem Statement

B163 gives every golden path an integration tier per language ECOSYSTEM, not per framework
([concepts/golden-path-capabilities.md](../concepts/golden-path-capabilities.md)), and ADR-0020 shares an ecosystem's
framework-neutral code as one source with synced copies. The JVM ecosystem is seven paths in four languages on four
build tools: Java (Spring Boot, Quarkus, Micronaut; Maven), Kotlin (Ktor; Gradle), Scala (http4s; sbt) and Clojure (Ring,
Compojure; Leiningen). The capability catalog suggested a different persistence client for Scala (Doobie) and Clojure
(next.jdbc). Is the JVM one ecosystem with one shared module, or one per language?

## Decision Drivers

* One integration module per ecosystem (B163's principle): integration cost grows with ecosystems, not frameworks.
* Every build tool involved compiles Java source natively (Maven, Gradle's java plugin, sbt from `src/main/java`,
  Leiningen with `:java-source-paths`), so a Java module needs no extra tooling anywhere.
* The idiom a golden path teaches is the FRAMEWORK's (C1-C11), not the persistence client's.
* Fewer dependencies to approve, pin and keep current; less code to drift.

## Considered Options

* **One shared Java module** for all seven paths: `golden-paths-shared/java/` (the `ItemStore`, settings, pgjdbc /
  Lettuce / kafka-clients / AWS SDK v2 adapters, the v2 smoke, the adapter tests), synced into each path; Kotlin, Scala
  and Clojure call it by ordinary interop.
* **Java shared, Scala and Clojure their own:** Doobie for http4s and next.jdbc for the Clojure paths, as the catalog
  suggested: three modules for one ecosystem, more dependencies, more CI time.
* **One module per language:** the most idiomatic clients, and the most code and drift.

## Decision Outcome

Chosen option: **one shared Java module** (owner, 2026-11-28: "One shared Java module (Recommended)").

* The source is `golden-paths-shared/java/`; it depends on the JDK and the four clients only (no JSON library: the
  adapters cache a hash in Valkey and write the one JSON event with a small escaper). Each path's framework code does
  C1-C11 in that framework's idiom.
* The clients are `provided`-scope dependencies: compiled against and on the test classpath, never in an image. Each
  Dockerfile fails the build if one is packaged (Spring Boot's repackager bundles `provided` by design, so Spring
  excludes their groups explicitly; Quarkus and Micronaut leave them out).
* Each path exposes its integration tests the same way, `mvn verify -Pintegration` (Failsafe, `*IT`), so the
  `integration-jvm` CI step calls every path identically.
* The catalog row is updated to match; Kotlin, Scala and Clojure join in B263's second batch.

**Proved by B263's Java batch** (2026-11-29): Spring Boot, Quarkus and Micronaut share the module; each passes its unit
tier (31/31/30 tests), its image smoke, and the integration tier against real Postgres, Valkey, Redpanda and MinIO
(`golden-integration: jvm OK (3 path(s))`, 6/6 each).

**Proved by B263's second batch** (2026-11-29): Kotlin/Ktor, Scala/http4s and Clojure Ring + Compojure compile and use
the same module through Gradle, sbt and Leiningen; each passes its unit tier (21/29/20/20), its image smoke, and the
integration tier against real backends (`golden-integration: kotlin OK (1 path(s))`, `scala OK (1)`, `clojure OK (2)`,
6/6 each). Scala and Clojure skip the shared JUnit test (the marker's skip list) and cover the same cases in munit and
clojure.test; the two Clojure paths also share a Clojure layer (`golden-paths-shared/clojure/`), since they differ only
in routing.

### Consequences

* Good, because one set of adapters is fixed once and proven once per path against real backends.
* Good, because Scala and Clojure need no extra persistence library or approval.
* Bad, because the Scala and Clojure paths show the JVM-wide client, not their language's preferred one (Doobie,
  next.jdbc); a service that wants those adds them.
* Neutral: `sync-golden-shared.sh` syncs `java/` into the Java, Kotlin, Scala and Clojure paths (an ecosystem's
  target languages), and a path's marker can skip files its test framework cannot run.

**Revisit when:** a JVM framework's own persistence integration is the idiom being taught (the module stays available).

## More Information

* Design: [docs/concepts/golden-path-capabilities.md](../concepts/golden-path-capabilities.md); the shared-code pattern:
  [ADR-0020](./0020-golden-path-shared-code-one-source-synced-copies.md). Backlog: B263 (Linear EMA-366), parent B163
  (EMA-220).
