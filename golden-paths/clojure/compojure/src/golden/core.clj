(ns golden.core
  "Golden path — Clojure / Ring + Compojure (B160; deep contract v2, B263). The idiomatic Clojure web stack: the
  Compojure routing DSL over Ring, served by Jetty. Runnable, ephemeral, extendable.

  The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
  (docs/concepts/golden-path-capabilities.md): this namespace is the ROUTING (C1, Compojure's defroutes, with
  wrap-routes naming each matched template for C5); everything else is Ring middleware and handlers in golden.v2
  (shared with the Ring path): C2 clojure.spec, C3 the envelope, C4 request id + access log, C5 metrics, C6 Settings,
  C7 the deps map, C8 the Jetty lifecycle, C11 tracing. C9: clojure.test + ring-mock. C10 skipped: no native OpenAPI.

  Scaffold FROM it: scripts/new-service.sh clojure/compojure <your-service>."
  (:require [clojure.string :as str]
            [compojure.core :refer [GET POST routes wrap-routes]]
            [golden.v2 :as v2])
  (:gen-class))

;; The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
(def service "golden-clojure-compojure")

(defn- name-route
  "Compojure puts the matched route on the request (:compojure/route [method template]): name it for C5, in the
  contract's form (/items/{id}, as every path labels it; Compojure writes /items/:id)."
  [handler]
  (fn [req]
    (handler (v2/matched! req (some-> (second (:compojure/route req)) (str/replace #":([A-Za-z_-]+)" "{$1}"))))))

(defn- router [{:keys [store settings ready metrics test-routes]}]
  (wrap-routes
   (routes
    (GET "/health" [] (v2/json-response {:status "ok"}))
    (GET "/ready" [] (v2/ready ready))
    (GET "/hello" [] (v2/hello metrics settings service))
    (GET "/metrics" [] (v2/metrics-response metrics))
    (GET "/items" req (v2/list-items store req))
    (POST "/items" req (v2/create-item store req))
    (GET "/items/:id" [id] (v2/get-item store id))
    (when test-routes (GET "/boom" [] (throw (IllegalStateException. "secret detail")))))
   name-route))

(defn make-app
  "The Ring handler: the routes inside the contract's middleware (golden.v2/wrap-v2), from the deps map (C7)."
  [deps]
  (v2/wrap-v2 (router deps) deps))

(defn -main [& _args]
  (v2/serve! make-app service))
