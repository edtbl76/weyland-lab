#!/usr/bin/env bash
# Store rehydrate rehearsal (B273 / EMA-380): does lakeFS silver alone rebuild a hydrated store? docs/dr.md, row
# "Reproducible stores".
#
# ONE throwaway pod on mother in namespace weyland:
#   store   (native sidecar) the LIVE store image, pinned by digest, EMPTY (emptyDir), on 127.0.0.1 only
#   loader  the LIVE Dagster user-code image, pinned by digest: materializes every datasets_*_<store>_load asset live's
#           own code names (store_counts.py plan, asked in the live pod), with the store address pointed at the sidecar,
#           then counts every table of those datasets (store_counts.py counts)
# Live is only READ: its plan and its exact counts come from the live user-code pod (COUNT(*) against the live store).
# A NetworkPolicy lets the pod reach lakeFS and DNS and nothing else: no live store, no DataHub, no Sentry.
# PASS when every table's rows equal live's and the load succeeded (a loader can record a table as an error and still
# succeed, so the counts decide). --break reads silver from a lakeFS branch that does not exist, and must FAIL.
# Exit 0 REHEARSAL OK, 1 REHEARSAL FAIL, 2 NOT A PASS. Pod, ConfigMap and policy are deleted on every exit.
#
#   bash scripts/store-rehydrate-rehearsal.sh <store> [--break]
set -euo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/store-rehydrate-rehearsal"
NS=weyland
NAME=store-rehydrate-rehearsal
POD_DEADLINE=10800               # 3 hours: health's BRFSS alone is ~6 million MySQL rows
POLL="${REHEARSAL_POLL_SECONDS:-15}"
STORES="mysql timescaledb mongodb cockroachdb cassandra clickhouse neo4j qdrant weaviate opensearch"

usage() { echo "usage: $0 <${STORES// /|}> [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*"; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }

STORE="${1:-}"
case " $STORES " in *" $STORE "*) [ -n "$STORE" ] || usage ;; *) usage ;; esac
BREAK=0
case "${2:-}" in
  "") ;;
  --break) BREAK=1 ;;
  *) usage ;;
esac
[ $# -le 2 ] || usage
BRANCH=main
[ "$BREAK" = 1 ] && BRANCH=rehearsal-break-no-such-branch

# ── the store's profile ───────────────────────────────────────────────────────────────────────────────────────────────
# STORE_NS/STORE_SELECTOR/STORE_CONTAINER name the live pod whose image is pinned; the rest is the sidecar and the
# loader's address for it. Each profile follows that store's live manifest under k8s/.
case "$STORE" in
  mysql)   # k8s/data-mesh/mysql.yaml; the live --init-file grant goes to initdb, which runs AFTER the user exists
    STORE_NS=data-mesh; STORE_SELECTOR=app=mysql; STORE_CONTAINER=mysql
    STORE_FILES="bootstrap.sql=$(kubectl -n data-mesh get configmap mysql-bootstrap -o jsonpath='{.data.bootstrap\.sql}' 2>/dev/null || true)"
    STORE_SPEC="
      env:
        - { name: MYSQL_RANDOM_ROOT_PASSWORD, value: \"yes\" }
        - { name: MYSQL_USER, value: weyland }
        - { name: MYSQL_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: MYSQL_PASSWORD } } }
      args: [--bind-address=127.0.0.1, --max_connections=200, --character-set-server=utf8mb4,
             --collation-server=utf8mb4_unicode_ci]
      startupProbe:   # a real login: mysqladmin ping says alive even while it refuses the user
        exec: { command: [sh, -c, 'mysql -h 127.0.0.1 -u weyland --password=\"\$MYSQL_PASSWORD\" -e \"SELECT 1\"'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 512Mi, cpu: 100m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: data, mountPath: /var/lib/mysql }
        - { name: rehearsal, mountPath: /docker-entrypoint-initdb.d/bootstrap.sql, subPath: bootstrap.sql, readOnly: true }"
    LOADER_ENV="
        - { name: MYSQL_HOST, value: 127.0.0.1 }
        - { name: MYSQL_PORT, value: \"3306\" }
        - { name: MYSQL_USER, value: weyland }
        - { name: MYSQL_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: MYSQL_PASSWORD } } }"
    [ -n "${STORE_FILES#*=}" ] || die "could not read the live $STORE configuration the sidecar needs"
    ;;
  timescaledb)   # k8s/data-mesh/timescaledb.yaml. PGDATA is set: the image's default (/home/postgres/pgdata/data) is
                 # NOT the volume, so a copy without it would hold its data in the container (live did, until B273)
    STORE_NS=data-mesh; STORE_SELECTOR=app=timescaledb; STORE_CONTAINER=timescaledb
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: POSTGRES_USER, value: weyland }
        - { name: POSTGRES_DB, value: timeseries }
        - { name: POSTGRES_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: TIMESCALEDB_PASSWORD } } }
        - { name: PGDATA, value: /var/lib/postgresql/data/pgdata }
      args: [-c, max_connections=200, -c, listen_addresses=127.0.0.1]
      startupProbe:   # a real login over TCP: initdb's temporary server answers only on the socket
        exec: { command: [sh, -c, 'PGPASSWORD=\"\$POSTGRES_PASSWORD\" psql -h 127.0.0.1 -U weyland -d timeseries -Atc \"SELECT 1\"'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 512Mi, cpu: 100m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: data, mountPath: /var/lib/postgresql/data }"
    LOADER_ENV="
        - { name: TIMESCALEDB_HOST, value: 127.0.0.1 }
        - { name: TIMESCALEDB_PORT, value: \"5432\" }
        - { name: TIMESCALEDB_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: TIMESCALEDB_PASSWORD } } }"
    ;;
  mongodb)   # k8s/data-mesh/mongodb.yaml; the loader signs in as weyland against admin (store_docs._mongo_client)
    STORE_NS=data-mesh; STORE_SELECTOR=app=mongodb; STORE_CONTAINER=mongodb
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: MONGO_INITDB_ROOT_USERNAME, value: weyland }
        - { name: MONGO_INITDB_ROOT_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: MONGO_PASSWORD } } }
      args: [--bind_ip, 127.0.0.1]
      startupProbe:   # an authenticated command: a bare ping answers while the init server has no user yet
        exec: { command: [sh, -c, 'mongosh --quiet --host 127.0.0.1 -u weyland -p \"\$MONGO_INITDB_ROOT_PASSWORD\" --authenticationDatabase admin --eval \"db.adminCommand({listDatabases: 1}).ok\"'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 512Mi, cpu: 100m }, limits: { memory: 4Gi } }
      volumeMounts:
        - { name: data, mountPath: /data/db }"
    LOADER_ENV="
        - { name: MONGO_HOST, value: 127.0.0.1 }
        - { name: MONGO_PORT, value: \"27017\" }
        - { name: MONGO_USER, value: weyland }
        - { name: MONGO_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: MONGO_PASSWORD } } }"
    ;;
  cockroachdb)   # k8s/data-mesh/cockroachdb.yaml: insecure single node (root, no password); the Admin UI has no login
                 # of its own, so it too listens on 127.0.0.1 only
    STORE_NS=data-mesh; STORE_SELECTOR=app=cockroachdb; STORE_CONTAINER=cockroachdb
    STORE_FILES=""
    STORE_SPEC="
      args: [start-single-node, --insecure, --store=/cockroach/cockroach-data, --listen-addr=127.0.0.1:26257,
             --http-addr=127.0.0.1:8080]
      lifecycle:
        postStart:   # live's B123 disk-stall guard: the 20s default crashed a hydrate under I/O load (2026-08-07).
                     # One -e per SET: both in one -e is a transaction, which SET CLUSTER SETTING refuses (B273)
          exec:
            command:
              - /bin/sh
              - -c
              - >-
                for i in \$(seq 1 40); do cockroach sql --insecure --host=127.0.0.1
                -e \"SET CLUSTER SETTING storage.max_sync_duration = '40s'\"
                -e \"SET CLUSTER SETTING storage.max_sync_duration.fatal.enabled = true\" && exit 0; sleep 5; done; exit 0
      startupProbe:   # a real SQL answer, not the HTTP health endpoint
        exec: { command: [sh, -c, 'cockroach sql --insecure --host=127.0.0.1 -e \"SELECT 1\"'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 1Gi, cpu: 250m }, limits: { memory: 4Gi } }
      volumeMounts:
        - { name: data, mountPath: /cockroach/cockroach-data }"
    LOADER_ENV="
        - { name: COCKROACH_HOST, value: 127.0.0.1 }
        - { name: COCKROACH_PORT, value: \"26257\" }
        - { name: COCKROACH_USER, value: root }"
    ;;
  cassandra)   # k8s/data-mesh/cassandra.yaml: single node, live's 3G heap (the 17M-row Last.fm load needs it)
    STORE_NS=data-mesh; STORE_SELECTOR=app=cassandra; STORE_CONTAINER=cassandra
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: CASSANDRA_CLUSTER_NAME, value: weyland }
        - { name: CASSANDRA_ENDPOINT_SNITCH, value: SimpleSnitch }
        - { name: CASSANDRA_LISTEN_ADDRESS, value: 127.0.0.1 }
        - { name: CASSANDRA_RPC_ADDRESS, value: 127.0.0.1 }
        - { name: CASSANDRA_SEEDS, value: 127.0.0.1 }
        - { name: MAX_HEAP_SIZE, value: 3G }
        - { name: HEAP_NEWSIZE, value: 600M }
      startupProbe:   # a CQL answer: nodetool reports UN before the native port takes queries
        exec: { command: [sh, -c, 'cqlsh 127.0.0.1 -e \"SELECT release_version FROM system.local\"'] }
        periodSeconds: 10
        timeoutSeconds: 30
        failureThreshold: 60
      resources: { requests: { memory: 3Gi, cpu: 250m }, limits: { memory: 6Gi } }
      volumeMounts:
        - { name: data, mountPath: /var/lib/cassandra }"
    LOADER_ENV="
        - { name: CASSANDRA_HOSTS, value: 127.0.0.1 }
        - { name: CASSANDRA_PORT, value: \"9042\" }"
    ;;
  clickhouse)   # k8s/data-mesh/clickhouse.yaml. The SERVER reads silver from lakeFS (s3() table function), so this
                # sidecar makes the lakeFS calls. Live's users file is a data-mesh Secret (password, networks, default
                # profile and quota only); the image's entrypoint writes the same for CLICKHOUSE_PASSWORD
    STORE_NS=data-mesh; STORE_SELECTOR=app=clickhouse; STORE_CONTAINER=clickhouse
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: CLICKHOUSE_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: CLICKHOUSE_PASSWORD } } }
      args: [--, --listen_host=127.0.0.1]
      startupProbe:   # a signed-in query: /ping answers before the user exists
        exec: { command: [sh, -c, 'clickhouse-client --host 127.0.0.1 --password \"\$CLICKHOUSE_PASSWORD\" -q \"SELECT 1\"'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 2Gi, cpu: 250m }, limits: { memory: 8Gi } }
      volumeMounts:
        - { name: data, mountPath: /var/lib/clickhouse }"
    LOADER_ENV="
        - { name: CLICKHOUSE_HOST, value: 127.0.0.1 }
        - { name: CLICKHOUSE_PORT, value: \"8123\" }
        - { name: CLICKHOUSE_USER, value: default }
        - { name: CLICKHOUSE_PASSWORD, valueFrom: { secretKeyRef: { name: datamesh-store-creds, key: CLICKHOUSE_PASSWORD } } }"
    ;;
  qdrant)   # k8s/qdrant.yaml: no auth, live's 1Gi. The loader embeds text with the bge-small model baked into its
            # image (/app/bge_onnx_small), so nothing is downloaded
    STORE_NS=weyland; STORE_SELECTOR=app=qdrant; STORE_CONTAINER=qdrant
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: QDRANT__SERVICE__HOST, value: 127.0.0.1 }
      startupProbe:   # the image has no curl or wget: bash asks /readyz and wants a 200
        exec: { command: [bash, -c, 'exec 3<>/dev/tcp/127.0.0.1/6333 && printf \"GET /readyz HTTP/1.0\\r\\n\\r\\n\" >&3 && read -r line <&3 && [[ \$line == *\" 200 \"* ]]'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 256Mi, cpu: 100m }, limits: { memory: 1Gi } }
      volumeMounts:
        - { name: data, mountPath: /qdrant/storage }"
    LOADER_ENV="
        - { name: QDRANT_HOST, value: 127.0.0.1 }
        - { name: QDRANT_PORT, value: \"6333\" }"
    ;;
  opensearch)   # k8s/opensearch/opensearch-values.yaml (the Helm chart's StatefulSet in ns opensearch): one node, the
                # security plugin off (plain HTTP, no auth), live's 1g heap under 3Gi. Live binds 0.0.0.0; this copy
                # 127.0.0.1. Ready = yellow health, as live's single node never assigns the replicas
    STORE_NS=opensearch; STORE_SELECTOR=app.kubernetes.io/name=opensearch; STORE_CONTAINER=opensearch
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: cluster.name, value: opensearch-cluster }
        - { name: network.host, value: 127.0.0.1 }
        - { name: discovery.type, value: single-node }
        - { name: DISABLE_INSTALL_DEMO_CONFIG, value: \"true\" }
        - { name: DISABLE_SECURITY_PLUGIN, value: \"true\" }
        - { name: OPENSEARCH_JAVA_OPTS, value: \"-Xms1g -Xmx1g\" }
      startupProbe:
        exec: { command: [sh, -c, 'curl -fsS \"http://127.0.0.1:9200/_cluster/health?wait_for_status=yellow&timeout=1s\"'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 2Gi, cpu: 250m }, limits: { memory: 3Gi } }
      volumeMounts:
        - { name: data, mountPath: /usr/share/opensearch/data }"
    LOADER_ENV="
        - { name: OPENSEARCH_HOST, value: 127.0.0.1 }
        - { name: OPENSEARCH_PORT, value: \"9200\" }"
    ;;
  weaviate)   # k8s/weaviate.yaml: anonymous access, no vectorizer (the loader embeds with the bge-small model baked into
              # its image). The image's CMD binds 0.0.0.0, so the args name 127.0.0.1; gRPC (50051) takes no host and
              # listens on every interface, which the NetworkPolicy's empty ingress closes
    STORE_NS=weyland; STORE_SELECTOR=app=weaviate; STORE_CONTAINER=weaviate
    STORE_FILES=""
    STORE_SPEC="
      args: [--host, 127.0.0.1, --port, \"8080\", --scheme, http]
      env:
        - { name: AUTHENTICATION_ANONYMOUS_ACCESS_ENABLED, value: \"true\" }
        - { name: PERSISTENCE_DATA_PATH, value: /var/lib/weaviate }
        - { name: DEFAULT_VECTORIZER_MODULE, value: none }
        - { name: ENABLE_MODULES, value: \"\" }
        - { name: CLUSTER_HOSTNAME, value: node1 }
        - { name: GRPC_PORT, value: \"50051\" }
        - { name: GOMEMLIMIT, value: 2700MiB }   # live's: without it the 3Gi copy was OOMKilled 7 times rebuilding
      startupProbe:   # the image has wget, not curl or bash; wget fails on the 503 Weaviate answers while starting
        exec: { command: [sh, -c, 'wget -q -O /dev/null http://127.0.0.1:8080/v1/.well-known/ready'] }
        periodSeconds: 5
        failureThreshold: 120
      resources: { requests: { memory: 1Gi, cpu: 250m }, limits: { memory: 3Gi } }
      volumeMounts:
        - { name: data, mountPath: /var/lib/weaviate }"
    LOADER_ENV="
        - { name: WEAVIATE_HOST, value: 127.0.0.1 }
        - { name: WEAVIATE_PORT, value: \"8080\" }
        - { name: WEAVIATE_GRPC_PORT, value: \"50051\" }"
    ;;
  neo4j)   # k8s/neo4j.yaml, live's memory. NOT live's NEO4J_PLUGINS (APOC, GDS): the image downloads them at start and
           # this pod reaches lakeFS only; the loaders are plain Cypher. Counts cover the specs' labels and relationship
           # types (store_counts.scope), never the other graphs live holds
    STORE_NS=weyland; STORE_SELECTOR=app=neo4j; STORE_CONTAINER=neo4j
    STORE_FILES=""
    STORE_SPEC="
      env:
        - { name: NEO4J_AUTH, valueFrom: { secretKeyRef: { name: neo4j-secret, key: auth } } }
        - { name: NEO4J_server_default__listen__address, value: 127.0.0.1 }
        - { name: NEO4J_server_memory_heap_initial__size, value: 1G }
        - { name: NEO4J_server_memory_heap_max__size, value: 2G }
        - { name: NEO4J_server_memory_pagecache_size, value: 2G }
      startupProbe:   # a signed-in query: the Bolt port opens before auth is ready
        exec: { command: [sh, -c, 'cypher-shell -a bolt://127.0.0.1:7687 -u neo4j -p \"\${NEO4J_AUTH#neo4j/}\" \"RETURN 1\"'] }
        periodSeconds: 5
        timeoutSeconds: 30
        failureThreshold: 120
      resources: { requests: { memory: 1Gi, cpu: 250m }, limits: { memory: 5Gi } }
      volumeMounts:
        - { name: data, mountPath: /data }"
    LOADER_ENV="
        - { name: NEO4J_URI, value: bolt://127.0.0.1:7687 }
        - { name: NEO4J_USER, value: neo4j }
        - { name: NEO4J_PASSWORD, valueFrom: { secretKeyRef: { name: neo4j-secret, key: password } } }"
    ;;
esac

# ── live: images, plan, counts ────────────────────────────────────────────────────────────────────────────────────────
digest() {   # <ns> <selector> <container>: the running image, pinned; non-zero (printing what it got) when unpinnable
  local image
  image="$(kubectl -n "$1" get pod -l "$2" -o jsonpath="{.items[0].status.containerStatuses[?(@.name==\"$3\")].imageID}" 2>/dev/null || true)"
  image="${image#docker-pullable://}"
  printf '%s' "$image"
  [[ "$image" =~ @sha256:[0-9a-f]+$ ]]
}
store_image="$(digest "$STORE_NS" "$STORE_SELECTOR" "$STORE_CONTAINER")" \
  || die "the live $STORE_CONTAINER image has no digest to pin (got '${store_image}')"
loader_image="$(digest "$NS" app=dagster-user-code dagster-user-code)" \
  || die "the live dagster-user-code image has no digest to pin (got '${loader_image}')"

live_py() { kubectl -n "$NS" exec -i deploy/dagster-user-code -c dagster-user-code -- python3 - "$@" < "$LIB/store_counts.py" 2>&1; }
plan="$(live_py plan "$STORE")" || die "live's loader code gave no plan for $STORE: $(tail -1 <<<"$plan")"
assets="$(sed -n 's/^assets: //p' <<<"$plan")"
datasets="$(sed -n 's/^datasets: //p' <<<"$plan")"
skipped="$(grep '^skipped: ' <<<"$plan" || true)"   # a domain with no lakeFS repository: nothing to restore, said out loud
[ -n "$assets" ] && [ -n "$datasets" ] || die "live's plan for $STORE names no assets or datasets"
# shellcheck disable=SC2086  # one argument per dataset
live="$(live_py counts "$STORE" $datasets)" || die "could not count live $STORE: $(tail -1 <<<"$live")"
grep -q '^counts: ' <<<"$live" || die "no counts from live $STORE"

# ── the pod ───────────────────────────────────────────────────────────────────────────────────────────────────────────
WORK="$(mktemp -d)"
cleanup() {
  kubectl -n "$NS" delete pod "$NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl -n "$NS" delete configmap "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n "$NS" delete networkpolicy "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  rm -f "$WORK"/*
  rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT
cleanup
WORK="$(mktemp -d)"
kubectl -n "$NS" wait --for=delete pod/"$NAME" --timeout=120s >/dev/null 2>&1 || true

printf '%s\n' "$live" > "$WORK/live"
store_file=()   # a file the store's sidecar mounts (MySQL's bootstrap grant), when its profile names one
if [ -n "$STORE_FILES" ]; then
  printf '%s\n' "${STORE_FILES#*=}" > "$WORK/${STORE_FILES%%=*}"
  store_file=(--from-file="${STORE_FILES%%=*}=$WORK/${STORE_FILES%%=*}")
fi
kubectl -n "$NS" create configmap "$NAME" --from-file=store_counts.py="$LIB/store_counts.py" \
  --from-file=run.sh="$LIB/run.sh" "${store_file[@]}" >/dev/null

kubectl -n "$NS" apply -f - >/dev/null <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: ${NAME}, namespace: ${NS} }
spec:
  podSelector: { matchLabels: { app: ${NAME} } }
  policyTypes: [Ingress, Egress]
  egress:
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: kube-system } } } ]
      ports: [ { protocol: UDP, port: 53 }, { protocol: TCP, port: 53 } ]
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: data-mesh } }, podSelector: { matchLabels: { app: lakefs } } } ]
      ports: [ { protocol: TCP, port: 8000 } ]
---
apiVersion: v1
kind: Pod
metadata:
  name: ${NAME}
  namespace: ${NS}
  labels: { app: ${NAME}, rehearsal-store: ${STORE}, sidecar.istio.io/inject: "false" }
spec:
  nodeName: mother
  restartPolicy: Never
  activeDeadlineSeconds: ${POD_DEADLINE}
  automountServiceAccountToken: false
  enableServiceLinks: false
  volumes:
    - { name: data, emptyDir: {} }
    - { name: home, emptyDir: {} }
    - { name: rehearsal, configMap: { name: ${NAME} } }
  initContainers:
    - name: store
      image: ${store_image}
      restartPolicy: Always${STORE_SPEC}
  containers:
    - name: loader
      image: ${loader_image}
      command: [sh, /rehearsal/run.sh]
      env:
        - { name: STORE, value: ${STORE} }
        - { name: ASSETS, value: "${assets}" }
        - { name: DATASETS, value: "${datasets}" }
        - { name: DAGSTER_HOME, value: /dagster-home }
        - { name: LAKEFS_ENDPOINT, value: http://lakefs.data-mesh.svc.cluster.local:8000 }
        - { name: LAKEFS_BRANCH, value: ${BRANCH} }
        - { name: LAKEFS_ACCESS_KEY_ID, valueFrom: { secretKeyRef: { name: lakefs-creds, key: LAKEFS_ACCESS_KEY_ID } } }
        - { name: LAKEFS_SECRET_ACCESS_KEY, valueFrom: { secretKeyRef: { name: lakefs-creds, key: LAKEFS_SECRET_ACCESS_KEY } } }${LOADER_ENV}
      resources: { requests: { memory: 1Gi, cpu: 200m }, limits: { memory: 8Gi } }
      volumeMounts:
        - { name: home, mountPath: /dagster-home }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
YAML

echo "→ rebuilding $STORE from lakeFS ${BRANCH} into an empty copy (${assets}); this can take an hour…"
code=""; phase=""; waited=0
while [ "$waited" -le "$POD_DEADLINE" ]; do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  code="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.containerStatuses[?(@.name=="loader")].state.terminated.exitCode}' 2>/dev/null || true)"
  [ -n "$code" ] && break
  case "$phase" in Succeeded|Failed) break ;; esac
  if [ "$POLL" -gt 0 ] && [ $((waited % 300)) -lt "$POLL" ] && [ "$waited" -gt 0 ]; then   # every 5 minutes
    echo "loading: $(kubectl -n "$NS" logs "$NAME" -c loader 2>/dev/null | grep -E ': [0-9,/]+ (rows|points)' | tail -1 | sed 's/.* - //' || true)"
  fi
  sleep "$POLL"; waited=$((waited + POLL + 1))
done
[ -n "$code" ] || die "the loader did not finish (pod phase '${phase:-unknown}')"

kubectl -n "$NS" logs "$NAME" -c loader > "$WORK/rebuilt" 2>/dev/null || true
KEEP="${XDG_CACHE_HOME:-$HOME/.cache}/weyland/store-rehydrate-rehearsal"   # the pod goes; its log stays
LOG="$KEEP/$STORE.log"
[ "$BREAK" = 1 ] && LOG="$KEEP/$STORE-break.log"   # a --break run never overwrites the proof run's log
mkdir -p "$KEEP" && cp "$WORK/rebuilt" "$LOG"
ran="$(sed -n 's/^assets: //p' "$WORK/rebuilt" | head -1)"   # what the pod received, not what the manifest said
[ "$ran" = "$assets" ] || die "the loader ran '${ran}', not live's plan '${assets}'"
loaded="$(sed -n 's/^materialize: //p' "$WORK/rebuilt" | tail -1)"
# a table the loader recorded as an error is logged by Dagster as "... - ERROR - ... - <store> <table>: <error>"
grep -E ' - ERROR - |^(ERROR|Error)' "$WORK/rebuilt" | head -10 | sed -E 's/^.* - ERROR - ([^ ]+ - ){3}//' \
  | cut -c1-300 | sed 's/^/  loader| /' || true
echo "load:     ${loaded:-no result} (loader exit ${code}); full log: $LOG"

[ -z "$skipped" ] || echo "$skipped"
rc=0
verdict="$(python3 "$LIB/store_counts.py" compare "$WORK/live" "$WORK/rebuilt")" || rc=$?
case "$rc" in
  0) [ "$loaded" = ok ] || fail "load: the loader run failed although the counts match"
     echo "REHEARSAL OK $STORE $verdict" ;;
  1) echo "REHEARSAL FAIL $STORE rebuilt from lakeFS ${BRANCH} does not match live:"; echo "$verdict"; exit 1 ;;
  *) echo "$verdict"; exit 2 ;;
esac
