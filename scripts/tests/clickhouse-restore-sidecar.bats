#!/usr/bin/env bats
# scripts/lib/pg-restore-sidecar/clickhouse-restore.sh (B272, 2026-12-21): inside the Langfuse restore rehearsal's pod,
# after its empty ClickHouse starts, this restores database `langfuse` from the NEWEST complete backup in the MinIO
# replica (langfuse-clickhouse-backup's), then prints the counts the restored Langfuse must serve. Stubbed
# clickhouse-client; its replies are ClickHouse 24.8.14.39's, observed on rogueone 2026-12-21:
#   SELECT max(_path) FROM s3('.../*/.backup', ...)   -> "langfuse/clickhouse-backup/20261221T204037Z/.backup"
#   RESTORE ... SETTINGS id = 'x' FORMAT TSV           -> "x\tRESTORED"
# B276 (2026-12-24): a trace is a root observation of the v4 data model, so the count is events_full's roots (live:
# 30133 over both projects = Metrics API v2), and --break-objects empties events_full and events_core, which v2 reads.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../lib/pg-restore-sidecar/clickhouse-restore.sh"
  export STUB_DIR="$T" PATH="$T/bin:$PATH"
  export S3_ENDPOINT=http://10.0.0.9:9000 S3_BUCKET=langfuse S3_PREFIX=clickhouse-backup DATABASE=langfuse
  export S3_ACCESS_KEY=replica-key-not-real S3_SECRET_KEY=replica-secret-not-real CLICKHOUSE_PASSWORD=rehearsal-clickhouse
  cat > "$T/bin/clickhouse-client" <<'SH'
#!/bin/sh
q=""; prev=""
for a in "$@"; do [ "$prev" = "-q" ] && q="$a"; prev="$a"; done
[ -z "$q" ] && q="$(cat)"
printf '%s\n' "$q" >> "$STUB_DIR/queries"
case "$q" in
  *"max(_path)"*) printf '%s\n' "${STUB_NEWEST-langfuse/clickhouse-backup/20261221T234200Z/.backup}";;
  "DROP DATABASE"*) :;;
  "RESTORE DATABASE"*)
    if [ -n "${STUB_RESTORE_FAILS:-}" ]; then echo "Code: 499. S3 error (query: $q)" >&2; exit 499; fi
    id="$(printf '%s' "$q" | sed -n "s/.*SETTINGS id = '\([^']*\)'.*/\1/p")"; printf '%s\tRESTORED\n' "$id";;
  *"FROM system.backups"*) printf 'RESTORE_FAILED\tCode: 499. S3 error with key [HIDDEN], Stack trace (when copying)\n';;
  *"countIf(parent_span_id = '') FROM langfuse.events_full FINAL"*) echo "${STUB_TRACES-30133}";;
  *"count() FROM langfuse.events_full FINAL"*) echo "105247";;
  "TRUNCATE TABLE langfuse.events_full"*|"TRUNCATE TABLE langfuse.events_core"*) :;;
esac
exit 0
SH
  chmod +x "$T/bin/clickhouse-client"
}

@test "restores the newest backup and prints the counts the restored Langfuse must serve" {
  run sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"clickhouse: backup=20261221T234200Z traces=30133 events=105247"* ]]
  grep -q "RESTORE DATABASE langfuse FROM S3('http://10.0.0.9:9000/langfuse/clickhouse-backup/20261221T234200Z'" "$T/queries"
  grep -q "^DROP DATABASE IF EXISTS langfuse" "$T/queries"   # the empty one the image made at start
  [[ "$output" != *"replica-secret-not-real"* ]]
  ! grep -q "TRUNCATE" "$T/queries"
}

@test "no backup in the replica is not a restore" {
  STUB_NEWEST='' run sh "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"clickhouse: error=no complete backup under langfuse/clickhouse-backup"* ]]
  ! grep -q "RESTORE" "$T/queries"
}

@test "a restore that fails reports ClickHouse's masked error, never the client's echo of the key" {
  STUB_RESTORE_FAILS=1 run sh "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"clickhouse: error=restore RESTORE_FAILED: Code: 499. S3 error with key [HIDDEN]"* ]]
  [[ "$output" != *"replica-secret-not-real"* ]]
  [[ "$output" != *"Stack trace"* ]]
}

@test "a restored database with no root observations is not a restore" {
  STUB_TRACES=0 run sh "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"clickhouse: error=the restored langfuse.events_full has no root observations"* ]]
}

@test "BREAK_TRACES empties the restored v4 events AFTER counting them, so the rehearsal must FAIL" {
  BREAK_TRACES=1 run sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"clickhouse: backup=20261221T234200Z traces=30133"* ]]
  [[ "$output" == *"--break-objects: ran (langfuse.events_full and langfuse.events_core truncated)"* ]]
  count_line=$(grep -n "countIf(parent_span_id = '') FROM langfuse.events_full FINAL" "$T/queries" | head -1 | cut -d: -f1)
  for t in events_full events_core; do
    trunc_line=$(grep -n "^TRUNCATE TABLE langfuse.$t" "$T/queries" | cut -d: -f1)
    [ -n "$trunc_line" ]   # its own line: a failure on the left of && never fails a bats test
    [ "$count_line" -lt "$trunc_line" ]
  done
}
