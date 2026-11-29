;; GENERATED from golden-paths-shared/clojure/src/golden/v2.clj by scripts/sync-golden-shared.sh: edit the source, not this copy.
(ns golden.v2
  "Deep contract v2 for the Clojure golden paths (B263), everything but the routing: Ring middleware (X-Request-ID, the
  JSON access log, per-route metrics, the error envelope, tracing), the items handlers, clojure.spec validation, and
  the server lifecycle. The store, settings and backends are the shared Java module (lab.weyland.golden.shared).
  Ring and Compojure differ only in how they route; each path's golden.core does that and calls this namespace.

  SOURCE: golden-paths-shared/clojure/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source."
  (:require [cheshire.core :as json]
            [clojure.spec.alpha :as s]
            [clojure.string :as str]
            [ring.adapter.jetty :refer [run-jetty]])
  (:import (io.opentelemetry.api.common AttributeKey Attributes)
           (io.opentelemetry.api.trace SpanKind)
           (io.opentelemetry.exporter.otlp.http.trace OtlpHttpSpanExporter)
           (io.opentelemetry.sdk OpenTelemetrySdk)
           (io.opentelemetry.sdk.resources Resource)
           (io.opentelemetry.sdk.trace SdkTracerProvider)
           (io.opentelemetry.sdk.trace.export BatchSpanProcessor)
           (io.prometheus.client CollectorRegistry Counter Histogram)
           (io.prometheus.client.exporter.common TextFormat)
           (java.io StringWriter)
           (java.util UUID)
           (lab.weyland.golden.shared Backends Item ItemStore Json Settings)
           (org.eclipse.jetty.server Server)
           (org.eclipse.jetty.server.handler StatisticsHandler)))

;; ── C2 the typed body (clojure.spec) ───────────────────────────────────────────────────────────────────────────
(s/def ::name (s/and string? #(<= 1 (count %) 64)))
(s/def ::tags (s/coll-of string? :kind sequential? :max-count 5))
(s/def ::item-in (s/keys :req-un [::name] :opt-un [::tags]))

;; ── C3 errors ──────────────────────────────────────────────────────────────────────────────────────────────────
(defn api-error
  "An ex-info the envelope middleware answers as-is."
  ([status code message] (api-error status code message nil))
  ([status code message fields] (ex-info message {::api {:status status :code code :message message :fields fields}})))

(defn- invalid [& fields] (api-error 422 "validation_failed" "the request is invalid" (vec fields)))

(defn- field [name message] {:field name :message message})

(defn json-response
  ([data] (json-response 200 data))
  ([status data] {:status status :headers {"Content-Type" "application/json"} :body (json/generate-string data)}))

(defn- spec-fields
  "Per-field errors from clojure.spec: the key a problem is IN, or the key a `contains?` predicate wanted."
  [explained]
  (vec (distinct
        (for [{:keys [in pred]} (::s/problems explained)]
          (let [missing (when (seq? pred) (some #(when (keyword? %) %) (flatten pred)))]
            (field (name (or (first in) missing :body)) "missing or invalid"))))))

(defn item->map [^Item i] {:id (.id i) :name (.name i) :tags (vec (.tags i))})

;; ── C1 the items handlers (each path routes to these) ──────────────────────────────────────────────────────────
(defn- int-param [req name default lo hi]
  (if-let [raw (get-in req [:query-params name] (some-> (:query-string req) (->> (re-find (re-pattern (str "(?:^|&)" name "=([^&]*)")))) second))]
    (let [v (parse-long raw)]
      (cond (nil? v) (throw (invalid (field name "must be an integer")))
            (or (< v lo) (> v hi)) (throw (invalid (field name (str "must be between " lo " and " hi))))
            :else (int v)))
    default))

(defn list-items [^ItemStore store req]
  (let [limit (int-param req "limit" 20 1 100)
        offset (int-param req "offset" 0 0 Integer/MAX_VALUE)]
    (json-response {:items (mapv item->map (.list store limit offset)) :limit limit :offset offset})))

(defn get-item [^ItemStore store raw-id]
  (let [id (some-> raw-id parse-long)]
    (when-not (and id (pos? id)) (throw (invalid (field "id" "must be a positive integer"))))
    (let [found (.get store (long id))]
      (if (.isPresent found)
        (json-response (item->map (.get found)))
        (throw (api-error 404 "not_found" (str "item " id " not found")))))))

(defn create-item [^ItemStore store req]
  (let [text (slurp (:body req))
        body (try (json/parse-string text true)
                  (catch Exception _ (throw (invalid (field "body" "malformed JSON")))))]
    (when-not (map? body) (throw (invalid (field "body" "must be a JSON object"))))
    (when-not (s/valid? ::item-in body) (throw (apply invalid (spec-fields (s/explain-data ::item-in body)))))
    (json-response 201 (item->map (.create store (:name body) (vec (:tags body [])))))))

;; ── C5 metrics ─────────────────────────────────────────────────────────────────────────────────────────────────
(defn new-metrics
  "A registry per app (tests build many; the default registry is global) with the contract's meters."
  []
  (let [registry (CollectorRegistry.)]
    {:registry registry
     :hello (.register (-> (Counter/build) (.name "golden_hello_requests") (.help "Calls to the demo /hello endpoint")) registry)
     :requests (.register (-> (Counter/build) (.name "http_requests") (.help "HTTP requests by route template and status")
                              (.labelNames (into-array String ["route" "status"]))) registry)
     :latency (.register (-> (Histogram/build) (.name "http_request_duration_seconds") (.help "HTTP request latency by route template")
                             (.labelNames (into-array String ["route"]))) registry)}))

(defn metrics-response [{:keys [^CollectorRegistry registry]}]
  (let [w (StringWriter.)]
    (TextFormat/write004 w (.metricFamilySamples registry))
    {:status 200 :headers {"Content-Type" TextFormat/CONTENT_TYPE_004} :body (str w)}))

(defn hello [{:keys [^Counter hello]} ^Settings settings service]
  (.inc hello)
  (json-response {:service service :message (.greeting settings)}))

(defn ready [ready?]
  (if @ready?
    (json-response {:status "ready"})
    (throw (api-error 503 "not_ready" "the service is starting"))))

;; ── C5 the matched route template ──────────────────────────────────────────────────────────────────────────────
(defn matched!
  "The router names the route template it matched, BEFORE handling: a handler that throws (a 404 for an unknown id)
  still counts under its route, not as unmatched."
  [req template]
  (some-> (:golden/route-cell req) (vreset! template))
  req)

(defn- route-of [req] (or (some-> (:golden/route-cell req) deref) "unmatched"))

(defn wrap-route-cell
  "Outermost: a fresh cell per request for the router to fill and the access log and tracing to read."
  [handler]
  (fn [req] (handler (assoc req :golden/route-cell (volatile! nil)))))

;; ── C3 + C4 + C5 middleware ────────────────────────────────────────────────────────────────────────────────────
(defn wrap-envelope
  "C3: every error as the envelope; an unknown route (nil from the router) a 404; an unhandled one logged, not shown."
  [handler log]
  (fn [req]
    (let [rid (::request-id req)
          send (fn [{:keys [status code message fields]}]
                 (json-response status {:error (cond-> {:code code :message message :request_id rid} (seq fields) (assoc :fields fields))}))]
      (try
        (or (handler req)
            (send {:status 404 :code "not_found" :message (str "no route for " (str/upper-case (name (:request-method req))) " " (:uri req))}))
        (catch clojure.lang.ExceptionInfo e
          (if-let [api (::api (ex-data e))]
            (send api)
            (throw e)))
        (catch Throwable e
          (log (str "{\"event\":\"unhandled_error\",\"request_id\":" (Json/string (str rid)) ",\"error\":" (Json/string (str e)) "}"))
          (send {:status 500 :code "internal" :message "internal error"}))))))

(defn wrap-access-log
  "C4 + C5: one JSON line and the per-route metrics per request, by the template the router matched (matched!)."
  [handler {:keys [^Counter requests ^Histogram latency]} log]
  (fn [req]
    (let [started (System/nanoTime)
          resp (handler req)
          nanos (- (System/nanoTime) started)
          route (route-of req)
          status (:status resp)]
      (.inc (.labels requests (into-array String [route (str status)])))
      (.observe (.labels latency (into-array String [route])) (/ nanos 1e9))
      (log (str "{\"method\":" (Json/string (str/upper-case (name (:request-method req)))) ",\"path\":" (Json/string (:uri req))
                ",\"status\":" status ",\"request_id\":" (Json/string (str (::request-id req)))
                ",\"duration_ms\":" (/ (Math/round (/ nanos 1e3)) 1e3) "}"))
      resp)))

(defn wrap-request-id
  "C4: X-Request-ID echoed or generated (32 hex), on the request for everything inside and on every response."
  [handler]
  (fn [req]
    (let [sent (get-in req [:headers "x-request-id"])
          rid (if (str/blank? sent) (str/replace (str (UUID/randomUUID)) "-" "") sent)]
      (some-> (handler (assoc req ::request-id rid)) (assoc-in [:headers "X-Request-ID"] rid)))))

;; ── C11 tracing ────────────────────────────────────────────────────────────────────────────────────────────────
(defn tracing-from-env
  "An OpenTelemetry SDK exporting over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set; nil (no tracing) otherwise."
  ^OpenTelemetrySdk [env service]
  (when-let [endpoint (not-empty (get env "OTEL_EXPORTER_OTLP_ENDPOINT"))]
    (let [exporter (-> (OtlpHttpSpanExporter/builder) (.setEndpoint (str (str/replace endpoint #"/$" "") "/v1/traces")) (.build))
          provider (-> (SdkTracerProvider/builder)
                       (.setResource (.merge (Resource/getDefault) (Resource/create (Attributes/of (AttributeKey/stringKey "service.name") service))))
                       (.addSpanProcessor (.build (BatchSpanProcessor/builder exporter)))
                       (.build))]
      (-> (OpenTelemetrySdk/builder) (.setTracerProvider provider) (.build)))))

(defn wrap-tracing
  "C11: a server span per request, named for the method and route template."
  [handler ^OpenTelemetrySdk otel]
  (let [tracer (.getTracer otel "golden-clojure")]
    (fn [req]
      (let [span (-> (.spanBuilder tracer (str/upper-case (name (:request-method req)))) (.setSpanKind SpanKind/SERVER) (.startSpan))]
        (try
          (let [resp (handler req)]
            (doto span
              (.updateName (str (str/upper-case (name (:request-method req))) " " (route-of req)))
              (.setAttribute "http.response.status_code" (long (:status resp 0))))
            resp)
          (finally (.end span)))))))

;; ── C6 + C7 + C8 the app and its lifecycle ─────────────────────────────────────────────────────────────────────
(defn wrap-v2
  "The contract's middleware stack around a path's router, outermost first: the route cell, tracing, request id,
  access log + metrics, the error envelope."
  [router {:keys [metrics log tracing]}]
  (wrap-route-cell
   (cond-> (-> router (wrap-envelope log) (wrap-access-log metrics log) wrap-request-id)
     tracing (wrap-tracing tracing))))

(defn deps
  "The app's dependencies (C7: a plain map). settings validates GOLDEN_GREETING now (C6); the store is in-memory unless
  GOLDEN_DATABASE_URL is set."
  [{:keys [env] :or {env (System/getenv)}}]
  {:settings (Settings/fromEnv ^java.util.Map env)
   :store (Backends/fromEnv ^java.util.Map env)
   :ready (atom false)
   :metrics (new-metrics)
   :log println})

(defn serve!
  "C8: start Jetty (so /ready answers 503 while the store opens), open the store, flip /ready. On SIGTERM: stop being
  ready, let Jetty drain in-flight requests (a StatisticsHandler and a 20 s stop timeout), then close the store."
  [make-app service]
  (let [{:keys [^ItemStore store ready log] :as d} (assoc (deps {}) :tracing (tracing-from-env (System/getenv) service))
        port (Integer/parseInt (or (System/getenv "PORT") "8080"))
        ^Server server (run-jetty (make-app d)
                                  {:port port :join? false
                                   :configurator (fn [^Server s]
                                                   (let [stats (StatisticsHandler.)]
                                                     (.setHandler stats (.getHandler s))
                                                     (.setHandler s stats)
                                                     (.setStopTimeout s 20000)
                                                     (.setStopAtShutdown s false)))})]
    (.open store)
    (reset! ready true)
    (log (str "{\"event\":\"started\",\"service\":\"" service "\",\"port\":" port "}"))
    (.addShutdownHook (Runtime/getRuntime)
                      (Thread. ^Runnable (fn []
                                           (reset! ready false)
                                           (.stop server)
                                           (.close store)
                                           (some-> ^OpenTelemetrySdk (:tracing d) (.close)))))
    (.join server)))
