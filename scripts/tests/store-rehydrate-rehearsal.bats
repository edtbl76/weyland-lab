#!/usr/bin/env bats
# scripts/store-rehydrate-rehearsal.sh (B273 / EMA-380, 2026-12-15): an EMPTY copy of a hydrated store (the live image
# by digest) is rebuilt from lakeFS silver by the live loader image, and every table's rows must equal live's. These
# pin its PLUMBING with stubs (kubectl, and python3: the bats image has none); the verdict is store_counts.py's, whose
# rules are in scripts/tests/test_store_counts.py. Stub outputs follow the prototype run of 2026-12-15. The real runs
# are recorded in docs/dr.md, row "Reproducible stores".

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../store-rehydrate-rehearsal.sh"
  export STUB_DIR="$T" PATH="$T/bin:$PATH" REHEARSAL_POLL_SECONDS=0 XDG_CACHE_HOME="$T/cache"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
echo "kubectl $*" >> "$STUB_DIR/calls"
case "$*" in
  *"exec -i deploy/dagster-user-code"*" plan timescaledb"*)
      printf 'assets: datasets_finance_timescaledb_load\ndatasets: fred_macro\n';;
  *"exec -i deploy/dagster-user-code"*" plan mongodb"*)
      printf 'assets: datasets_finance_mongodb_load\ndatasets: company_meta\n';;
  *"exec -i deploy/dagster-user-code"*" plan cassandra"*)
      printf 'assets: datasets_music_cassandra_load\ndatasets: lastfm\n';;
  *"exec -i deploy/dagster-user-code"*" plan clickhouse"*)
      printf 'assets: datasets_music_clickhouse_load\ndatasets: fma_tracks\n';;
  *"exec -i deploy/dagster-user-code"*" plan neo4j"*)
      printf 'assets: datasets_music_neo4j_load\ndatasets: label:Artist rel:PLAYS\n';;
  *"exec -i deploy/dagster-user-code"*" plan qdrant"*)
      printf 'assets: datasets_music_qdrant_load\ndatasets: gtzan\nskipped: datasets_kindle_qdrant_load (no lakeFS repository kindle: nothing to restore)\n';;
  *"exec -i deploy/dagster-user-code"*" plan weaviate"*)
      printf 'assets: datasets_music_weaviate_load\ndatasets: gtzan\n';;
  *"exec -i deploy/dagster-user-code"*" plan opensearch"*)
      printf 'assets: datasets_music_opensearch_load\ndatasets: gtzan\n';;
  *"exec -i deploy/dagster-user-code"*" plan cockroachdb"*)
      printf 'assets: datasets_health_cockroachdb_load\ndatasets: nhis\n';;
  *"exec -i deploy/dagster-user-code"*" plan "*)
      [ -n "${STUB_PLAN_FAILS:-}" ] && { echo "no loader loads into mysql" >&2; exit 2; }
      printf 'assets: datasets_finance_mysql_load,datasets_health_mysql_load\ndatasets: company_meta nhis\n';;
  *"exec -i deploy/dagster-user-code"*" counts "*)
      echo "$*" > "$STUB_DIR/live-counts-args"
      [ -n "${STUB_LIVE_COUNTS_FAIL:-}" ] && { echo "count failed: OperationalError" >&2; exit 2; }
      echo "counts: company_meta.company_meta=49 nhis.adult=31568";;
  *"get pod -l app=mysql"*) echo "${STUB_STORE_IMAGE-docker-pullable://mysql@sha256:aaaa}";;
  *"get pod -l app=timescaledb"*) echo "docker-pullable://timescale/timescaledb-ha@sha256:cccc";;
  *"get pod -l app=mongodb"*) echo "docker-pullable://mongo@sha256:dddd";;
  *"get pod -l app=cassandra"*) echo "docker-pullable://cassandra@sha256:ffff";;
  *"get pod -l app=clickhouse"*) echo "docker-pullable://clickhouse/clickhouse-server@sha256:abab";;
  *"-n weyland get pod -l app=neo4j"*) echo "docker-pullable://neo4j@sha256:cdcd";;
  *"-n weyland get pod -l app=qdrant"*) echo "docker-pullable://qdrant/qdrant@sha256:efef";;
  *"-n weyland get pod -l app=weaviate"*) echo "docker-pullable://semitechnologies/weaviate@sha256:abcd";;
  *"-n opensearch get pod -l app.kubernetes.io/name=opensearch"*) echo "docker-pullable://opensearchproject/opensearch@sha256:1212";;
  *"get pod -l app=cockroachdb"*) echo "docker-pullable://cockroachdb/cockroach@sha256:eeee";;
  *"get pod -l app=dagster-user-code"*) echo "registry.weyland.lab/weyland-dagster-user-code@sha256:bbbb";;
  *"get configmap mysql-bootstrap"*) echo "GRANT ALL ON *.* TO 'weyland'@'%';";;
  *"apply -f -"*) cat > "$STUB_DIR/manifest";;
  *"get pod store-rehydrate-rehearsal -o jsonpath={.status.phase}"*) echo "${STUB_PHASE:-Succeeded}";;
  *"containerStatuses"*"exitCode"*) echo "${STUB_LOADER_EXIT-0}";;
  *"logs store-rehydrate-rehearsal -c loader"*)
      printf 'assets: %s\nmysql nhis.adult: 31,568 rows\nmaterialize: %s\n%s\n' \
        "${STUB_POD_ASSETS-datasets_finance_mysql_load,datasets_health_mysql_load}" "${STUB_MATERIALIZE:-ok}" \
        "${STUB_REBUILT-counts: company_meta.company_meta=49 nhis.adult=31568}";;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
case "$*" in
  *"store_counts.py compare"*) cp "$3" "$STUB_DIR/compared-live"; cp "$4" "$STUB_DIR/compared-rebuilt"
      printf '%s\n' "${STUB_COMPARE_OUT:-MATCH tables=2 rows=31617}"; exit "${STUB_COMPARE_RC:-0}";;
esac
exit 0
SH
  chmod +x "$T/bin/kubectl" "$T/bin/python3"
}

@test "a matching rebuild is REHEARSAL OK" {
  run bash "$SCRIPT" mysql
  [ "$status" -eq 0 ]
  [[ "$output" == *"REHEARSAL OK mysql MATCH tables=2 rows=31617"* ]]
}

@test "a differing rebuild is REHEARSAL FAIL with the differences" {
  STUB_COMPARE_OUT='DIFF nhis.adult rebuilt=7 live=31568' STUB_COMPARE_RC=1 run bash "$SCRIPT" mysql
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL"* ]]
  [[ "$output" == *"DIFF nhis.adult rebuilt=7 live=31568"* ]]
}

@test "live and rebuilt counts are what store_counts compares" {
  run bash "$SCRIPT" mysql
  grep -q "^counts: company_meta.company_meta=49 nhis.adult=31568$" "$T/compared-live"
  grep -q "^counts: company_meta.company_meta=49 nhis.adult=31568$" "$T/compared-rebuilt"
}

@test "live is counted over exactly the datasets live's plan names" {
  run bash "$SCRIPT" mysql
  grep -q " counts mysql company_meta nhis$" "$T/live-counts-args"
}

@test "a failed loader run is REHEARSAL FAIL even when the counts match" {
  STUB_MATERIALIZE=failed STUB_LOADER_EXIT=1 run bash "$SCRIPT" mysql
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL"*"load"* ]]
}

@test "no plan from live is NOT A PASS" {
  STUB_PLAN_FAILS=1 run bash "$SCRIPT" mysql
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"no loader loads into mysql"* ]]
}

@test "no live counts is NOT A PASS before any pod is made" {
  STUB_LIVE_COUNTS_FAIL=1 run bash "$SCRIPT" mysql
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"OperationalError"* ]]
  [ ! -e "$T/manifest" ]
}

@test "a live store image without a digest is NOT A PASS" {
  STUB_STORE_IMAGE='mysql:8.4' run bash "$SCRIPT" mysql
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"digest"* ]]
}

@test "the pod runs the live images by digest, and the loader writes only to its own sidecar" {
  run bash "$SCRIPT" mysql
  grep -q "image: mysql@sha256:aaaa" "$T/manifest"
  grep -q "image: registry.weyland.lab/weyland-dagster-user-code@sha256:bbbb" "$T/manifest"
  grep -q "name: MYSQL_HOST, value: 127.0.0.1" "$T/manifest"
  grep -q 'name: ASSETS, value: "datasets_finance_mysql_load,datasets_health_mysql_load" }' "$T/manifest"   # quoted: in a flow mapping a bare comma ends the value (the first real run lost health this way)
  grep -q 'name: DATASETS, value: "company_meta nhis"' "$T/manifest"
}

@test "the pod may reach lakeFS and DNS only" {
  run bash "$SCRIPT" mysql
  [ "$(grep -c -- '- to:' "$T/manifest")" -eq 2 ]
  grep -q "app: lakefs" "$T/manifest"
  grep -q "port: 53" "$T/manifest"
}

@test "a normal run reads silver from main; --break from a branch that does not exist" {
  run bash "$SCRIPT" mysql
  grep -q "name: LAKEFS_BRANCH, value: main" "$T/manifest"
  run bash "$SCRIPT" mysql --break
  grep -q "name: LAKEFS_BRANCH, value: rehearsal-break-no-such-branch" "$T/manifest"
}

@test "a pod that ends without the loader finishing is NOT A PASS" {
  STUB_PHASE=Failed STUB_LOADER_EXIT= run bash "$SCRIPT" mysql
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"* ]]
}

@test "everything made is deleted on exit, and live is only read" {
  run bash "$SCRIPT" mysql
  grep -q "delete pod store-rehydrate-rehearsal" "$T/calls"
  grep -q "delete configmap store-rehydrate-rehearsal" "$T/calls"
  grep -q "delete networkpolicy store-rehydrate-rehearsal" "$T/calls"
  ! grep -E "kubectl .*(delete|apply|create|patch|scale|rollout)" "$T/calls" | grep -v "store-rehydrate-rehearsal\|apply -f -"
}

@test "a table the loader recorded as an error is shown in Dagster's log format" {
  STUB_REBUILT='2026-12-15 20:10:01 +0000 - dagster - ERROR - __ASSET_JOB - abc - datasets_health_mysql_load - mysql nhis.adult: (1118, Row size too large)
counts: company_meta.company_meta=49 nhis=0' STUB_COMPARE_OUT='DIFF nhis rebuilt=0 live=missing' STUB_COMPARE_RC=1 \
    run bash "$SCRIPT" mysql
  [ "$status" -eq 1 ]
  [[ "$output" == *"loader| "*"mysql nhis.adult: (1118, Row size too large)"* ]]
}

@test "the loader's full log is kept, and its path printed" {
  export XDG_CACHE_HOME="$T/cache"
  run bash "$SCRIPT" mysql
  [ -s "$T/cache/weyland/store-rehydrate-rehearsal/mysql.log" ]
  [[ "$output" == *"$T/cache/weyland/store-rehydrate-rehearsal/mysql.log"* ]]
}

@test "a --break run keeps its own log, never over the proof run's" {
  export XDG_CACHE_HOME="$T/cache"
  run bash "$SCRIPT" mysql
  cp "$T/cache/weyland/store-rehydrate-rehearsal/mysql.log" "$T/proof"
  STUB_COMPARE_RC=1 run bash "$SCRIPT" mysql --break
  [ -s "$T/cache/weyland/store-rehydrate-rehearsal/mysql-break.log" ]
  cmp -s "$T/proof" "$T/cache/weyland/store-rehydrate-rehearsal/mysql.log"
  [[ "$output" == *"mysql-break.log"* ]]
}

@test "a loader that ran other assets than live's plan is NOT A PASS" {
  STUB_POD_ASSETS='datasets_finance_mysql_load' run bash "$SCRIPT" mysql
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"datasets_finance_mysql_load"* ]]
  [[ "$output" != *"REHEARSAL OK"* ]]
}

@test "timescaledb: the empty copy keeps PGDATA on its own volume and listens on 127.0.0.1 only" {
  STUB_POD_ASSETS=datasets_finance_timescaledb_load run bash "$SCRIPT" timescaledb
  [ "$status" -eq 0 ]
  grep -q "image: timescale/timescaledb-ha@sha256:cccc" "$T/manifest"
  grep -q "name: PGDATA, value: /var/lib/postgresql/data/pgdata" "$T/manifest"   # the image's default is NOT the volume
  grep -q "mountPath: /var/lib/postgresql/data" "$T/manifest"
  grep -q "listen_addresses=127.0.0.1" "$T/manifest"
  grep -q "name: TIMESCALEDB_HOST, value: 127.0.0.1" "$T/manifest"
  grep -q "SELECT 1" "$T/manifest"   # ready = a real login, not pg_isready
  ! grep -q "initdb.d" "$T/manifest"
}

@test "mongodb: the empty copy listens on 127.0.0.1 only, is ready on a real login, and the loader points at it" {
  STUB_POD_ASSETS=datasets_finance_mongodb_load run bash "$SCRIPT" mongodb
  [ "$status" -eq 0 ]
  grep -q "image: mongo@sha256:dddd" "$T/manifest"
  grep -q "bind_ip, 127.0.0.1" "$T/manifest"
  grep -q "mountPath: /data/db" "$T/manifest"
  grep -q "authenticationDatabase admin" "$T/manifest"   # an unauthenticated ping answers before the user exists
  grep -q "name: MONGO_HOST, value: 127.0.0.1" "$T/manifest"
  grep -q "key: MONGO_PASSWORD" "$T/manifest"
}

@test "cockroachdb: the empty copy listens on 127.0.0.1 only, keeps live's disk-stall guard, and the loader points at it" {
  STUB_POD_ASSETS=datasets_health_cockroachdb_load run bash "$SCRIPT" cockroachdb
  [ "$status" -eq 0 ]
  grep -q "image: cockroachdb/cockroach@sha256:eeee" "$T/manifest"
  grep -q "start-single-node" "$T/manifest"
  grep -q "listen-addr=127.0.0.1" "$T/manifest"
  grep -q "http-addr=127.0.0.1" "$T/manifest"   # the Admin UI has no login of its own
  grep -q "mountPath: /cockroach/cockroach-data" "$T/manifest"
  grep -q "storage.max_sync_duration = '40s'" "$T/manifest"   # without it a hydrate under I/O load crashes (B123)
  ! grep -q "'40s'; SET" "$T/manifest"   # one -e per SET: two in one -e is a transaction, which CockroachDB refuses
  grep -q "SELECT 1" "$T/manifest"   # ready = a real SQL answer
  grep -q "name: COCKROACH_HOST, value: 127.0.0.1" "$T/manifest"
}

@test "cassandra: the empty copy listens on 127.0.0.1 only with live's heap, ready on a real CQL query" {
  STUB_POD_ASSETS=datasets_music_cassandra_load run bash "$SCRIPT" cassandra
  [ "$status" -eq 0 ]
  grep -q "image: cassandra@sha256:ffff" "$T/manifest"
  grep -q "name: CASSANDRA_LISTEN_ADDRESS, value: 127.0.0.1" "$T/manifest"
  grep -q "name: CASSANDRA_RPC_ADDRESS, value: 127.0.0.1" "$T/manifest"
  grep -q "name: CASSANDRA_SEEDS, value: 127.0.0.1" "$T/manifest"
  grep -q "name: MAX_HEAP_SIZE, value: 3G" "$T/manifest"   # live's: the 17M-row Last.fm load needs it
  grep -q "mountPath: /var/lib/cassandra" "$T/manifest"
  grep -q "cqlsh 127.0.0.1" "$T/manifest"   # ready = a CQL answer, not nodetool
  grep -q "name: CASSANDRA_HOSTS, value: 127.0.0.1" "$T/manifest"
}

@test "clickhouse: the empty copy listens on 127.0.0.1 only, signs in with the loader's password, live's memory" {
  STUB_POD_ASSETS=datasets_music_clickhouse_load run bash "$SCRIPT" clickhouse
  [ "$status" -eq 0 ]
  grep -q "image: clickhouse/clickhouse-server@sha256:abab" "$T/manifest"
  grep -q "\-\-listen_host=127.0.0.1" "$T/manifest"
  grep -q "mountPath: /var/lib/clickhouse" "$T/manifest"
  grep -q "limits: { memory: 8Gi }" "$T/manifest"   # live's: 4Gi OOM'd the Open Food Facts ingest
  grep -q "SELECT 1" "$T/manifest"   # ready = a signed-in query, not /ping
  grep -q "name: CLICKHOUSE_HOST, value: 127.0.0.1" "$T/manifest"
  [ "$(grep -c "key: CLICKHOUSE_PASSWORD" "$T/manifest")" -eq 2 ]   # the store and the loader, one secret
  ! grep -q "clickhouse-users" "$T/manifest"   # live's users file is a data-mesh Secret: never copied across
}

@test "neo4j: the empty copy listens on 127.0.0.1 only, with live's memory and no plugin download" {
  STUB_POD_ASSETS=datasets_music_neo4j_load run bash "$SCRIPT" neo4j
  [ "$status" -eq 0 ]
  grep -q "image: neo4j@sha256:cdcd" "$T/manifest"
  grep -q "name: NEO4J_server_default__listen__address, value: 127.0.0.1" "$T/manifest"
  grep -q "name: NEO4J_server_memory_pagecache_size, value: 2G" "$T/manifest"   # live's: holds the lastfm store hot
  grep -q "name: NEO4J_server_memory_heap_max__size, value: 2G" "$T/manifest"
  ! grep -q "NEO4J_PLUGINS" "$T/manifest"   # the pod reaches lakeFS only: a plugin download would fail the start
  grep -q "mountPath: /data" "$T/manifest"
  grep -q "RETURN 1" "$T/manifest"   # ready = a signed-in query, not an open port
  grep -q "name: NEO4J_URI, value: bolt://127.0.0.1:7687" "$T/manifest"
  grep -q "key: password" "$T/manifest"
  grep -q "DATASETS, value: \"label:Artist rel:PLAYS\"" "$T/manifest"   # the graph's scope, from live's plan
}

@test "qdrant: the empty copy listens on 127.0.0.1 only and is ready when /readyz answers 200" {
  STUB_POD_ASSETS=datasets_music_qdrant_load run bash "$SCRIPT" qdrant
  [ "$status" -eq 0 ]
  grep -q "image: qdrant/qdrant@sha256:efef" "$T/manifest"
  grep -q "name: QDRANT__SERVICE__HOST, value: 127.0.0.1" "$T/manifest"
  grep -q "mountPath: /qdrant/storage" "$T/manifest"
  grep -q "/dev/tcp/127.0.0.1/6333" "$T/manifest"   # the image has no curl or wget; bash asks /readyz itself
  grep -q "readyz" "$T/manifest"
  grep -q "name: QDRANT_HOST, value: 127.0.0.1" "$T/manifest"
}

@test "weaviate: the empty copy serves HTTP on 127.0.0.1 only and is ready when /v1/.well-known/ready answers" {
  STUB_POD_ASSETS=datasets_music_weaviate_load run bash "$SCRIPT" weaviate
  [ "$status" -eq 0 ]
  grep -q "image: semitechnologies/weaviate@sha256:abcd" "$T/manifest"
  grep -q "args: \[--host, 127.0.0.1, --port, \"8080\", --scheme, http\]" "$T/manifest"   # the image's CMD binds 0.0.0.0
  grep -q "name: PERSISTENCE_DATA_PATH, value: /var/lib/weaviate" "$T/manifest"
  grep -q "name: DEFAULT_VECTORIZER_MODULE, value: none" "$T/manifest"   # the loader sends its own vectors
  grep -q "mountPath: /var/lib/weaviate" "$T/manifest"
  grep -q "wget -q -O /dev/null http://127.0.0.1:8080/v1/.well-known/ready" "$T/manifest"   # no curl or bash; 503 fails
  grep -q "name: WEAVIATE_HOST, value: 127.0.0.1" "$T/manifest"
  grep -q "DATASETS, value: \"gtzan\"" "$T/manifest"
}

@test "weaviate: live and the copy share one memory budget, and the Go heap is capped below it" {
  # 2026-12-17: the copy, under live's 3Gi and no GOMEMLIMIT, was OOMKilled 7 times rebuilding; so would live be.
  live="$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s/weaviate.yaml"
  gomem="$(grep -A1 'name: GOMEMLIMIT' "$live" | sed -n 's/.*value: "\{0,1\}\([0-9]*MiB\)"\{0,1\}.*/\1/p')"
  limit="$(sed -n 's/.*limits: { memory: \([0-9]*Gi\) }.*/\1/p' "$live")"
  [ -n "$limit" ]   # one at a time: `set -e` does not stop on a failed `&&` list
  [ -n "$gomem" ]
  [ "${gomem%MiB}" -lt $(( ${limit%Gi} * 1024 * 90 / 100 )) ]   # docs: 80-90% of the container's memory
  STUB_POD_ASSETS=datasets_music_weaviate_load run bash "$SCRIPT" weaviate
  [ "$status" -eq 0 ]
  grep -q "name: GOMEMLIMIT, value: $gomem" "$T/manifest"
  grep -q "limits: { memory: $limit }" "$T/manifest"
}

@test "opensearch: the empty copy is one node on 127.0.0.1 with live's heap, ready at yellow health" {
  STUB_POD_ASSETS=datasets_music_opensearch_load run bash "$SCRIPT" opensearch
  [ "$status" -eq 0 ]
  grep -q "image: opensearchproject/opensearch@sha256:1212" "$T/manifest"
  grep -q "name: network.host, value: 127.0.0.1" "$T/manifest"   # live's values bind 0.0.0.0
  grep -q "name: discovery.type, value: single-node" "$T/manifest"
  grep -q "name: DISABLE_SECURITY_PLUGIN, value: \"true\"" "$T/manifest"   # live runs plain HTTP, no auth
  grep -q "name: OPENSEARCH_JAVA_OPTS, value: \"-Xms1g -Xmx1g\"" "$T/manifest"
  grep -q "limits: { memory: 3Gi }" "$T/manifest"
  grep -q "mountPath: /usr/share/opensearch/data" "$T/manifest"
  grep -q "_cluster/health?wait_for_status=yellow" "$T/manifest"   # one node: replicas stay unassigned, as live's
  grep -q "name: OPENSEARCH_HOST, value: 127.0.0.1" "$T/manifest"
}

@test "a load live's plan skipped is named in the verdict, and the rest still decides it" {
  STUB_POD_ASSETS=datasets_music_qdrant_load run bash "$SCRIPT" qdrant
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipped: datasets_kindle_qdrant_load (no lakeFS repository kindle: nothing to restore)"* ]]
  [[ "$output" == *"REHEARSAL OK qdrant"* ]]
  ! grep -q "kindle" "$T/manifest"   # the pod is never asked to load it
}

@test "an unknown store prints usage" {
  run bash "$SCRIPT" nosuch
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage"* ]]
}
