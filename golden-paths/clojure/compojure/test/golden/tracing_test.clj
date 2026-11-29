;; GENERATED from golden-paths-shared/clojure/test/golden/tracing_test.clj by scripts/sync-golden-shared.sh: edit the source, not this copy.
(ns golden.tracing-test
  "C11 (B263): with OTEL_EXPORTER_OTLP_ENDPOINT set, a request exports a server span over OTLP/HTTP to a receiver here;
  without it, no tracing. The body is OTLP protobuf, whose strings are plain UTF-8.

  SOURCE: golden-paths-shared/clojure/. Each path holds a synced copy (scripts/sync-golden-shared.sh)."
  (:require [clojure.string :as str]
            [clojure.test :refer [deftest is]]
            [golden.core :as core]
            [golden.v2 :as v2]
            [ring.mock.request :as mock])
  (:import (com.sun.net.httpserver HttpHandler HttpServer)
           (java.net InetSocketAddress)
           (java.nio.charset StandardCharsets)
           (java.util.concurrent CompletableFuture TimeUnit)
           (lab.weyland.golden.shared InMemoryItemStore Settings)))

(deftest no-endpoint-is-no-tracing
  (is (nil? (v2/tracing-from-env {} core/service))))

(deftest a-request-exports-a-server-span-over-otlp
  (let [exported (CompletableFuture.)
        receiver (HttpServer/create (InetSocketAddress. "127.0.0.1" 0) 0)]
    (.createContext receiver "/v1/traces"
                    (reify HttpHandler
                      (handle [_ ex]
                        (.complete exported (String. (.readAllBytes (.getRequestBody ex)) StandardCharsets/ISO_8859_1))
                        (.sendResponseHeaders ex 200 -1)
                        (.close ex))))
    (.start receiver)
    (let [otel (v2/tracing-from-env {"OTEL_EXPORTER_OTLP_ENDPOINT" (str "http://127.0.0.1:" (.getPort (.getAddress receiver)))} core/service)]
      (try
        (let [h (core/make-app {:settings (Settings/fromEnv {}) :store (InMemoryItemStore.) :ready (atom true)
                                :metrics (v2/new-metrics) :log (fn [_]) :tracing otel})]
          (is (= 200 (:status (h (mock/request :get "/health")))))
          (.join (.forceFlush (.getSdkTracerProvider otel)) 10 TimeUnit/SECONDS)
          (let [body (.get exported 20 TimeUnit/SECONDS)]
            (is (str/includes? body core/service) "the span carries the service name")
            (is (str/includes? body "GET /health") "a server span named for the route")))
        (finally
          (.close otel)
          (.stop receiver 0))))))
