#!/usr/bin/env bats
# scripts/langfuse-clickhouse-restore.sh (B272, 2026-12-21): the disaster restore of live Langfuse's ClickHouse database
# from a langfuse-clickhouse-backup. It REPLACES live's traces, so it refuses without --yes, refuses while Langfuse is
# running, and reports success only when ClickHouse confirms the restore and the restored traces are not empty. Stubbed
# kubectl; the ClickHouse replies are 24.8.14.39's (scripts/tests/langfuse-clickhouse-backup.bats has the observations).

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../langfuse-clickhouse-restore.sh"
  export STUB_DIR="$T" PATH="$T/bin:$PATH"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
echo "kubectl $*" >> "$STUB_DIR/calls"
case "$*" in
  *"get secret langfuse-secret"*) printf 'ch-pass-not-real\ns3-key-not-real\ns3-secret-not-real\n';;
  *"get deploy langfuse-web langfuse-worker"*) printf '%s' "${STUB_REPLICAS-0 0}";;
  *" exec -i "*)
    q=""; prev=""
    for a in "$@"; do [ "$prev" = "-q" ] && q="$a"; prev="$a"; done
    [ -z "$q" ] && q="$(cat)"
    printf '%s\n' "$q" >> "$STUB_DIR/queries"
    case "$q" in
      *"max(_path)"*) printf '%s\n' "${STUB_NEWEST-langfuse/clickhouse-backup/20261221T234200Z/.backup}";;
      "RESTORE DATABASE"*) [ -n "${STUB_RESTORE_FAILS:-}" ] && { echo "Code: 499 (query: $q)" >&2; exit 1; }
        id="$(printf '%s' "$q" | sed -n "s/.*SETTINGS id = '\([^']*\)'.*/\1/p")"; printf '%s\tRESTORED\n' "$id";;
      *"FROM system.backups"*) printf 'RESTORE_FAILED\tCode: 499. key [HIDDEN], Stack trace (x)\n';;
      *"countIf(parent_span_id = '') FROM langfuse.events_full FINAL"*) echo "${STUB_TRACES-30133}";;   # B276: v4 roots
    esac;;
esac
exit 0
SH
  chmod +x "$T/bin/kubectl"
}

@test "refuses without --yes: it replaces live's traces" {
  run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"*"--yes"* ]]
  [ ! -e "$T/queries" ]
}

@test "refuses while Langfuse is still running, so nothing writes during the restore" {
  STUB_REPLICAS='1 1' run bash "$SCRIPT" --yes
  [ "$status" -eq 2 ]
  [[ "$output" == *"scale langfuse-web and langfuse-worker to 0 first"* ]]
  [ ! -e "$T/queries" ]
}

@test "restores the newest backup into live, confirms it, and prints the restored traces, never a secret" {
  run bash "$SCRIPT" --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"restore OK backup=20261221T234200Z traces=30133"* ]]
  grep -q "^DROP DATABASE IF EXISTS langfuse SYNC" "$T/queries"
  grep -q "RESTORE DATABASE langfuse FROM S3('http://minio.minio.svc:9000/langfuse/clickhouse-backup/20261221T234200Z'" "$T/queries"
  [[ "$output" != *"not-real"* ]]
  ! grep -q "s3-secret-not-real" "$T/calls"   # the S3 key goes on stdin, never a command line
}

@test "a named backup is restored instead of the newest" {
  run bash "$SCRIPT" --yes 20261219T234200Z
  [ "$status" -eq 0 ]
  grep -q "clickhouse-backup/20261219T234200Z'" "$T/queries"
  ! grep -q "max(_path)" "$T/queries"
}

@test "a restore ClickHouse does not confirm is a failure with its masked reason" {
  STUB_RESTORE_FAILS=1 run bash "$SCRIPT" --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: restore RESTORE_FAILED: Code: 499. key [HIDDEN]"* ]]
  [[ "$output" != *"not-real"* ]]
}

@test "no backup found is a failure before anything is dropped" {
  STUB_NEWEST='' run bash "$SCRIPT" --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: no complete backup"* ]]
  ! grep -q "DROP DATABASE" "$T/queries"
}

@test "a restored events_full with no root observations is a failure" {
  STUB_TRACES=0 run bash "$SCRIPT" --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: the restored langfuse.events_full has no root observations"* ]]
}
