(ns golden.core
  "Golden path — Clojure / Ring (B160; deep contract v2, B263). The lean baseline: a bare Ring handler that dispatches
  on the method and :uri itself, no routing library. Runnable, ephemeral, extendable.

  The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
  (docs/concepts/golden-path-capabilities.md): this namespace is the ROUTING (C1); everything else is Ring middleware
  and handlers in golden.v2 (shared with the Compojure path): C2 clojure.spec, C3 the envelope middleware, C4 the
  request-id and access-log middleware, C5 per-route metrics, C6 Settings, C7 the deps map, C8 the Jetty lifecycle,
  C11 tracing. C9: clojure.test + ring-mock (golden.contract-test). C10 skipped: no native OpenAPI document.

  Scaffold FROM it: scripts/new-service.sh clojure/ring <your-service>."
  (:require [golden.v2 :as v2])
  (:gen-class))

;; The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
(def service "golden-clojure-ring")

(defn- router
  "C1: the routes, by hand. Each names its template (v2/matched!) before handling, for C5."
  [{:keys [store settings ready metrics test-routes]}]
  (fn [{:keys [request-method uri] :as req}]
    (let [segments (vec (re-seq #"[^/]+" uri))
          [a b] segments]
      (case [request-method (count segments) a]
        [:get 1 "health"] (do (v2/matched! req "/health") (v2/json-response {:status "ok"}))
        [:get 1 "ready"] (do (v2/matched! req "/ready") (v2/ready ready))
        [:get 1 "hello"] (do (v2/matched! req "/hello") (v2/hello metrics settings service))
        [:get 1 "metrics"] (do (v2/matched! req "/metrics") (v2/metrics-response metrics))
        [:get 1 "items"] (do (v2/matched! req "/items") (v2/list-items store req))
        [:post 1 "items"] (do (v2/matched! req "/items") (v2/create-item store req))
        [:get 2 "items"] (do (v2/matched! req "/items/{id}") (v2/get-item store b))
        (when (and test-routes (= [request-method uri] [:get "/boom"]))
          (throw (IllegalStateException. "secret detail")))))))

(defn make-app
  "The Ring handler: the router inside the contract's middleware (golden.v2/wrap-v2), from the deps map (C7)."
  [deps]
  (v2/wrap-v2 (router deps) deps))

(defn -main [& _args]
  (v2/serve! make-app service))
