;; GENERATED from golden-paths-shared/clojure/test/golden/items_backends_it_test.clj by scripts/sync-golden-shared.sh: edit the source, not this copy.
(ns golden.items-backends-it-test
  "Deep contract v2, integration tier (B263): the shared Java adapters (lab.weyland.golden.shared) against REAL
  Postgres, Valkey, Redpanda and MinIO, in clojure.test: the same cases as the shared JUnit ItemsBackendsIT, which the
  Clojure paths skip (.golden-shared). ^:integration: only the integration profile (the integration-jvm CI step) runs
  it. A missing backend setting FAILS the run: an unchecked backend is never 'passed'.

  SOURCE: golden-paths-shared/clojure/. Each path holds a synced copy (scripts/sync-golden-shared.sh)."
  (:require [clojure.string :as str]
            [clojure.test :refer [deftest is]])
  (:import (java.nio.charset StandardCharsets)
           (java.time Duration)
           (java.util Properties UUID)
           (lab.weyland.golden.shared AttachmentStore Backends CachedItemStore EventingItemStore InMemoryItemStore PostgresItemStore)
           (org.apache.kafka.clients.consumer ConsumerConfig KafkaConsumer)
           (org.apache.kafka.common.serialization StringDeserializer)))

(def ^:private env (System/getenv))
(def ^:private required ["GOLDEN_DATABASE_URL" "GOLDEN_VALKEY_URL" "GOLDEN_KAFKA_BOOTSTRAP" "GOLDEN_S3_ENDPOINT"
                         "GOLDEN_S3_ACCESS_KEY" "GOLDEN_S3_SECRET_KEY"])

(defn- postgres
  "Postgres, after checking EVERY backend setting is present (in each test, not a :once fixture, which would also run
  in a unit pass that selects none of these tests)."
  []
  (let [missing (filter #(str/blank? (get env %)) required)]
    (when (seq missing)
      (throw (IllegalStateException. (str "integration tier: backend settings missing " (vec missing) "; refusing to run")))))
  (PostgresItemStore. (get env "GOLDEN_DATABASE_URL")))

(deftest ^:integration postgres-stores-items-across-a-reopen
  (let [made (with-open [store (doto (postgres) (.open))]
               (let [m (.create store "pg-item" ["x"])]
                 (is (= m (.get (.get store (.id m)))))
                 (is (.contains (.list store 1000 0) m))
                 m))]
    (with-open [reopened (doto (postgres) (.open))]
      (is (= made (.get (.get reopened (.id made))))))))

(deftest ^:integration valkey-serves-the-second-read
  (with-open [store (doto (CachedItemStore. (postgres) (get env "GOLDEN_VALKEY_URL")) (.open))]
    (let [made (.create store "cached" ["a" "b"])]
      (is (= made (.get (.get store (.id made)))))
      (is (= 0 (.hits store)) "first read: Postgres, then cached")
      (is (= made (.get (.get store (.id made)))))
      (is (= 1 (.hits store)) "second read: Valkey"))))

(deftest ^:integration redpanda-receives-item-created
  (let [topic (str "items-" (subs (str (UUID/randomUUID)) 0 8))
        made (with-open [store (doto (EventingItemStore. (postgres) (get env "GOLDEN_KAFKA_BOOTSTRAP") topic) (.open))]
               (.create store "evented" []))
        props (doto (Properties.)
                (.put ConsumerConfig/BOOTSTRAP_SERVERS_CONFIG (get env "GOLDEN_KAFKA_BOOTSTRAP"))
                (.put ConsumerConfig/GROUP_ID_CONFIG topic)
                (.put ConsumerConfig/AUTO_OFFSET_RESET_CONFIG "earliest"))]
    (with-open [consumer (KafkaConsumer. props (StringDeserializer.) (StringDeserializer.))]
      (.subscribe consumer [topic])
      (let [value (some (fn [_] (some-> (first (.poll consumer (Duration/ofSeconds 1))) (.value))) (range 30))]
        (is (= (str "{\"type\":\"item.created\",\"item\":" (.toJson made) "}") value) "no item.created event arrived")))))

(deftest ^:integration minio-stores-and-returns-an-attachment
  (with-open [att (AttachmentStore. (get env "GOLDEN_S3_ENDPOINT") (or (get env "GOLDEN_S3_BUCKET") "golden-items")
                                    (get env "GOLDEN_S3_ACCESS_KEY") (get env "GOLDEN_S3_SECRET_KEY")
                                    (or (get env "GOLDEN_S3_REGION") "us-east-1"))]
    (.ensureBucket att)
    (.put att 7 (.getBytes "attachment-bytes" StandardCharsets/UTF_8))
    (is (= "attachment-bytes" (String. (.get att 7) StandardCharsets/UTF_8)))))

(deftest ^:integration the-composed-store-comes-from-env
  (is (instance? EventingItemStore (Backends/fromEnv env)))
  (is (instance? InMemoryItemStore (Backends/fromEnv {}))))
