;; GENERATED from golden-paths-shared/clojure/test/golden/contract_test.clj by scripts/sync-golden-shared.sh: edit the source, not this copy.
(ns golden.contract-test
  "Deep contract v2 for a Clojure golden path (B263): the minimal contract and C1-C9, one test per row, through the
  path's own router (golden.core/make-app) with ring-mock requests. C11 is golden.tracing-test; C10 (OpenAPI) is
  skipped for Ring and Compojure: no native document (docs/concepts/golden-path-capabilities.md).

  SOURCE: golden-paths-shared/clojure/. Each path holds a synced copy (scripts/sync-golden-shared.sh)."
  (:require [clojure.string :as str]
            [clojure.test :refer [deftest is testing]]
            [golden.core :as core]
            [golden.v2 :as v2]
            [ring.mock.request :as mock])
  (:import (lab.weyland.golden.shared InMemoryItemStore Settings)))

(defn- app
  "A fresh app (its own store, log and metrics), ready as after startup. Returns [handler lines-atom deps]."
  [& {:keys [store settings] :or {store (InMemoryItemStore.) settings (Settings/fromEnv {})}}]
  (let [lines (atom [])
        d {:settings settings :store store :ready (atom true) :metrics (v2/new-metrics)
           :log #(swap! lines conj %) :test-routes true}]
    [(core/make-app d) lines d]))

(defn- body [resp] (let [b (:body resp)] (if (string? b) b (slurp b))))
(defn- json-post [handler payload]
  (handler (-> (mock/request :post "/items" payload) (mock/content-type "application/json"))))
(defn- get* [handler path & [rid]]
  (handler (cond-> (mock/request :get path) rid (mock/header "X-Request-ID" rid))))

;; ── the minimal contract ───────────────────────────────────────────────────────────────────────────────────────
(deftest health-is-ok
  (let [[h] (app) r (get* h "/health")]
    (is (= 200 (:status r)))
    (is (= "{\"status\":\"ok\"}" (body r)))))

(deftest hello-returns-the-known-payload
  (let [[h] (app)]
    (is (= (str "{\"service\":\"" core/service "\",\"message\":\"hello, weyland\"}") (body (get* h "/hello"))))))

(deftest metrics-exposes-prometheus
  (let [[h] (app)]
    (get* h "/hello")
    (is (str/includes? (body (get* h "/metrics")) "golden_hello_requests_total"))))

;; ── C1 routing ─────────────────────────────────────────────────────────────────────────────────────────────────
(deftest c1-create-get-and-list
  (let [[h] (app) made (json-post h "{\"name\":\"widget\",\"tags\":[\"a\"]}")]
    (is (= 201 (:status made)))
    (is (= "{\"id\":1,\"name\":\"widget\",\"tags\":[\"a\"]}" (body made)))
    (is (= (body made) (body (get* h "/items/1"))))
    (is (= "{\"items\":[{\"id\":1,\"name\":\"widget\",\"tags\":[\"a\"]}],\"limit\":20,\"offset\":0}" (body (get* h "/items"))))))

(deftest c1-limit-and-offset-page-the-list
  (let [[h] (app)]
    (doseq [n ["a" "b" "c"]] (json-post h (str "{\"name\":\"" n "\"}")))
    (is (= "{\"items\":[{\"id\":2,\"name\":\"b\",\"tags\":[]}],\"limit\":1,\"offset\":1}" (body (get* h "/items?limit=1&offset=1"))))))

;; ── C2 validation ──────────────────────────────────────────────────────────────────────────────────────────────
(deftest c2-an-invalid-body-is-422-naming-the-field
  (doseq [[payload field] [["{\"name\":\"\"}" "name"]
                           [(str "{\"name\":\"" (apply str (repeat 65 "x")) "\"}") "name"]
                           ["{\"tags\":[]}" "name"]
                           ["{\"name\":\"ok\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}" "tags"]
                           ["{\"name\":\"ok\",\"tags\":[1]}" "tags"]
                           ["{\"name\":\"ok\",\"tags\":\"not-a-list\"}" "tags"]]]
    (testing payload
      (let [[h] (app) r (json-post h payload) b (body r)]
        (is (= 422 (:status r)) b)
        (is (str/includes? b "\"code\":\"validation_failed\"") b)
        (is (str/includes? b (str "\"field\":\"" field "\"")) b)))))

(deftest c2-an-invalid-query-is-422
  (doseq [[q field] [["limit=0" "limit"] ["limit=101" "limit"] ["offset=-1" "offset"] ["limit=x" "limit"]]]
    (testing q
      (let [[h] (app) r (get* h (str "/items?" q))]
        (is (= 422 (:status r)))
        (is (str/includes? (body r) (str "\"field\":\"" field "\"")) (body r))))))

(deftest c2-a-non-integer-id-is-422
  (let [[h] (app) r (get* h "/items/abc")]
    (is (= 422 (:status r)))
    (is (str/includes? (body r) "\"field\":\"id\""))))

(deftest c2-malformed-json-is-422
  (let [[h] (app) r (json-post h "{\"name\":")]
    (is (= 422 (:status r)))
    (is (str/includes? (body r) "validation_failed"))))

;; ── C3 structured errors ───────────────────────────────────────────────────────────────────────────────────────
(deftest c3-an-unknown-id-is-a-404-envelope-carrying-the-request-id
  (let [[h] (app) r (get* h "/items/999" "rid-404")]
    (is (= 404 (:status r)))
    (is (= "{\"error\":{\"code\":\"not_found\",\"message\":\"item 999 not found\",\"request_id\":\"rid-404\"}}" (body r)))))

(deftest c3-an-unknown-route-is-a-404-envelope
  (let [[h] (app) r (get* h "/nope" "rid-nope")]
    (is (= 404 (:status r)))
    (is (and (str/includes? (body r) "\"code\":\"not_found\"") (str/includes? (body r) "rid-nope")) (body r))))

(deftest c3-an-unhandled-exception-is-a-500-envelope-that-hides-the-detail
  (let [[h lines] (app) r (get* h "/boom")]
    (is (= 500 (:status r)))
    (is (str/includes? (body r) "\"code\":\"internal\""))
    (is (not (str/includes? (body r) "secret detail")))
    (is (str/includes? (str/join "\n" @lines) "secret detail") "the detail goes to the log")))

;; ── C4 middleware ──────────────────────────────────────────────────────────────────────────────────────────────
(deftest c4-request-id-is-echoed-when-sent-and-generated-when-absent
  (let [[h] (app)]
    (is (= "abc-123" (get-in (get* h "/health" "abc-123") [:headers "X-Request-ID"])))
    (is (re-matches #"[0-9a-f]{32}" (get-in (get* h "/health") [:headers "X-Request-ID"])))))

(deftest c4-one-json-access-log-line-per-request
  (let [[h lines] (app)]
    (get* h "/items/42" "log-rid")
    (let [mine (filter #(str/includes? % "\"path\":\"/items/42\"") @lines)]
      (is (= 1 (count mine)) (pr-str mine))
      (is (re-matches #"\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+\}" (first mine))
          (first mine)))))

;; ── C5 metrics ─────────────────────────────────────────────────────────────────────────────────────────────────
(deftest c5-per-route-counter-and-latency-histogram-by-route-template
  (let [[h] (app)]
    (get* h "/items/12345")
    (let [text (body (get* h "/metrics"))]
      (is (re-find #"http_requests_total\{[^}]*route=\"/items/\{id\}\"[^}]*status=\"404\"[^}]*\} [1-9]" text) text)
      (is (str/includes? text "http_request_duration_seconds_bucket{") "a latency histogram")
      (is (not (str/includes? text "route=\"/items/12345\"")) "the template, never the raw path"))))

;; ── C6 config ──────────────────────────────────────────────────────────────────────────────────────────────────
(deftest c6-greeting-shapes-hello-and-an-empty-one-fails-startup
  (let [[h] (app :settings (Settings/fromEnv {"GOLDEN_GREETING" "hi there"}))]
    (is (str/includes? (body (get* h "/hello")) "hi there")))
  (is (thrown-with-msg? IllegalArgumentException #"GOLDEN_GREETING must not be empty" (Settings/fromEnv {"GOLDEN_GREETING" " "}))))

;; ── C7 DI ──────────────────────────────────────────────────────────────────────────────────────────────────────
(deftest c7-the-injected-store-serves-the-routes
  (let [store (InMemoryItemStore.)]
    (.create store "pre-seeded" ["di"])
    (let [[h] (app :store store)]
      (is (str/includes? (body (get* h "/items/1")) "\"name\":\"pre-seeded\"")))))

;; ── C8 lifecycle ───────────────────────────────────────────────────────────────────────────────────────────────
(deftest c8-ready-is-503-until-the-store-is-open-then-200
  (let [[h _ d] (app)]
    (is (= 200 (:status (get* h "/ready"))))
    (reset! (:ready d) false)
    (let [r (get* h "/ready")]
      (is (= 503 (:status r)))
      (is (str/includes? (body r) "\"code\":\"not_ready\"")))))
