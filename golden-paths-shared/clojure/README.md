# golden-paths-shared/clojure — code both Clojure golden paths share (B263)

Ring and Compojure differ only in how they route, so everything else of deep contract v2 lives here once and is
synced into both (`;; GENERATED` headers, ADR-0020). Edit here, then run
`bash /home/edwardmangini/IdeaProjects/weyland/scripts/sync-golden-shared.sh`; `repo-guards` runs it with `--check`.

| File | What |
|---|---|
| `src/golden/v2.clj` | the Ring middleware (request id, access log + metrics, error envelope, tracing), the items handlers, the clojure.spec rules, the deps map and the Jetty lifecycle |
| `test/golden/contract_test.clj` | C1-C9, one test per row, through each path's own router (`golden.core/make-app`) |
| `test/golden/tracing_test.clj` | C11: a real server span over OTLP/HTTP |
| `test/golden/items_backends_it_test.clj`, `test/golden/api_postgres_it_test.clj` | `^:integration`: the shared Java adapters and the path's API against real backends |

The store, settings and backends themselves are the shared Java module,
[golden-paths-shared/java/](../java/README.md) (ADR-0021).
