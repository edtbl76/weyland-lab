;; GENERATED from golden-paths-shared/clojure/test/golden/api_postgres_it_test.clj by scripts/sync-golden-shared.sh: edit the source, not this copy.
(ns golden.api-postgres-it-test
  "A Clojure path's own integration test (B263): its HTTP API (golden.core/make-app, the path's router) with REAL
  Postgres behind it, across a restart: the wiring from the routes through golden.v2/deps (GOLDEN_DATABASE_URL selects
  Postgres) to the store. ^:integration: only the integration profile runs it.

  SOURCE: golden-paths-shared/clojure/. Each path holds a synced copy (scripts/sync-golden-shared.sh)."
  (:require [cheshire.core :as json]
            [clojure.string :as str]
            [clojure.test :refer [deftest is]]
            [golden.core :as core]
            [golden.v2 :as v2]
            [ring.mock.request :as mock]))

(defn- with-app [f]
  (when (str/blank? (System/getenv "GOLDEN_DATABASE_URL"))
    (throw (IllegalStateException. "integration tier: GOLDEN_DATABASE_URL is not set; refusing to run")))
  (let [{:keys [store] :as d} (assoc (v2/deps {}) :log (fn [_]))]
    (.open store)
    (reset! (:ready d) true)
    (try (f (core/make-app d)) (finally (.close store)))))

(defn- body [resp] (let [b (:body resp)] (if (string? b) b (slurp b))))

(defn- listed?
  "The CI Postgres is shared by every path's tests, so the item can be on any page: walk them."
  [h id]
  (loop [offset 0]
    (let [ids (map :id (:items (json/parse-string (body (h (mock/request :get (str "/items?limit=100&offset=" offset)))) true)))]
      (cond (some #{id} ids) true
            (< (count ids) 100) false
            :else (recur (+ offset 100))))))

(deftest ^:integration the-http-api-runs-on-postgres-and-survives-a-restart
  (let [[id made] (with-app (fn [h]
                              (let [r (h (-> (mock/request :post "/items" (str "{\"name\":\"" core/service "-pg\",\"tags\":[\"x\"]}"))
                                             (mock/content-type "application/json")))
                                    made (body r)
                                    id (:id (json/parse-string made true))]
                                (is (= 201 (:status r)) made)
                                (is (= made (body (h (mock/request :get (str "/items/" id))))))
                                (is (listed? h id) (str "item " id " is in a page of GET /items"))
                                (is (= 404 (:status (h (mock/request :get "/items/999999999")))))
                                [id made])))]
    (with-app (fn [h] (is (= made (body (h (mock/request :get (str "/items/" id))))) "a new process's view: it was stored")))))
