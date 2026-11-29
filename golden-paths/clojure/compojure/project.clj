(defproject golden-compojure "0.1.0"
  ;; Golden path — Clojure / Ring + Compojure (B160). The idiomatic Clojure web stack: the Compojure
  ;; routing DSL over Ring, served by Jetty. Contract: /health /ready /metrics /hello.
  :description "Golden path — Clojure / Ring + Compojure"
  :dependencies [[org.clojure/clojure "1.12.0"]
                 [ring/ring-core "1.12.2"]
                 [ring/ring-jetty-adapter "1.12.2"]
                 [compojure "1.7.1"]
                 [cheshire "5.13.0"]
                 ;; C5: real per-route metrics (owner-approved 2026-11-29; the http4s path uses the same client)
                 [io.prometheus/simpleclient "0.16.0"]
                 [io.prometheus/simpleclient_common "0.16.0"]
                 ;; C11: the OpenTelemetry Java SDK, by interop, sent over OTLP/HTTP
                 [io.opentelemetry/opentelemetry-sdk "1.68.0"]
                 [io.opentelemetry/opentelemetry-exporter-otlp "1.68.0"]]
  :main golden.core
  :aot [golden.core]
  :uberjar-name "golden-compojure-standalone.jar"
  ;; The shared JVM module (lab.weyland.golden.shared, synced into src/main/java) compiles with the project.
  :java-source-paths ["src/main/java"]
  ;; The integration tier's clients, for the shared Java adapters: the :provided profile is on the compile and test
  ;; classpaths but never in the uberjar (the image). A service that sets GOLDEN_DATABASE_URL moves the ones it uses
  ;; into :dependencies.
  :profiles {:provided {:dependencies [[org.postgresql/postgresql "42.7.14"]
                                       [io.lettuce/lettuce-core "6.9.0.RELEASE"]
                                       [org.apache.kafka/kafka-clients "4.3.2"]
                                       [software.amazon.awssdk/s3 "2.59.1"]
                                       [software.amazon.awssdk/url-connection-client "2.59.1"]]}
             :dev {:dependencies [[ring/ring-mock "0.4.0"]]}
             ;; the integration-jvm CI step: `lein with-profile +integration test2junit` runs ONLY ^:integration
             :integration {:test-selectors {:default :integration}}}
  ;; The deliberately-failing test carries ^:selfcheck; the :default selector excludes it, and the ^:integration
  ;; tests (real backends), from a normal `lein test`; `lein test :selfcheck` runs ONLY it. Metadata-based, so
  ;; fail-closed on a rename.
  :test-selectors {:default (complement (some-fn :selfcheck :integration))
                   :selfcheck :selfcheck
                   :integration :integration})
