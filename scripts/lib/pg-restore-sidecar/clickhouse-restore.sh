#!/bin/sh
# clickhouse-restore.sh — the Langfuse restore rehearsal's ClickHouse step (B272, 2026-12-21; scripts/pg-app-restore-
# rehearsal.sh langfuse). An init container: it runs once the pod's empty ClickHouse sidecar answers, and before
# Langfuse starts. It restores database $DATABASE from the NEWEST complete backup (a `.backup` metadata file, written
# last) under s3://$S3_BUCKET/$S3_PREFIX/ in the MinIO REPLICA on timberback, the copy that survives losing mother, and
# prints the line the rehearsal compares the restored Langfuse's API against:
#   clickhouse: backup=<name> traces=<count() FINAL, is_deleted = 0: what Langfuse's API counts> observations=<rows>
# BREAK_TRACES=1 (--break-objects) then empties the restored traces, so the API serves 0 against that count: FAIL.
# Statements carrying the key go on stdin, and the client's stderr is dropped (it echoes a failed statement, key
# included); errors come from system.backups, which masks the key. Exit 0 restored, 1 not (the line says why).
set -u

say() { printf 'clickhouse: %s\n' "$*"; }
fail() { say "error=$*"; exit 1; }
ch() { clickhouse-client --host 127.0.0.1 --password "$CLICKHOUSE_PASSWORD" "$@"; }

src="$S3_ENDPOINT/$S3_BUCKET/$S3_PREFIX"
newest="$(printf "SELECT max(_path) FROM s3('%s/*/.backup', '%s', '%s', 'One') FORMAT TSV\n" \
  "$src" "$S3_ACCESS_KEY" "$S3_SECRET_KEY" | ch 2>/dev/null | sed -n 's:.*/\([0-9]\{8\}T[0-9]\{6\}Z\)/\.backup$:\1:p')"
[ -n "$newest" ] || fail "no complete backup under $S3_BUCKET/$S3_PREFIX in the replica"

ch -q "DROP DATABASE IF EXISTS $DATABASE SYNC" >/dev/null 2>&1   # the empty one the image made at start
id="rehearsal-$newest-$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n')"
reply="$(printf "RESTORE DATABASE %s FROM S3('%s/%s', '%s', '%s') SETTINGS id = '%s' FORMAT TSV\n" \
  "$DATABASE" "$src" "$newest" "$S3_ACCESS_KEY" "$S3_SECRET_KEY" "$id" | ch 2>/dev/null)"
if [ "$reply" != "$(printf '%s\tRESTORED' "$id")" ]; then
  row="$(ch -q "SELECT status, error FROM system.backups WHERE id = '$id' FORMAT TSV" 2>/dev/null | head -1)"
  fail "restore $(printf '%s' "$row" | cut -f1): $(printf '%s' "$row" | cut -f2 | sed 's/, Stack trace.*//; s/\\n.*//' | cut -c1-300)"
fi

traces="$(ch -q "SELECT count() FROM $DATABASE.traces FINAL WHERE is_deleted = 0" 2>/dev/null)"
observations="$(ch -q "SELECT count() FROM $DATABASE.observations" 2>/dev/null)"
case "$traces" in ''|*[!0-9]*) fail "could not count the restored $DATABASE.traces" ;; esac
[ "$traces" -gt 0 ] || fail "the restored $DATABASE.traces is empty: a match on zero proves nothing"
say "backup=$newest traces=$traces observations=${observations:-unknown}"

if [ "${BREAK_TRACES:-0}" = 1 ]; then
  ch -q "TRUNCATE TABLE $DATABASE.traces" >/dev/null 2>&1 || fail "--break-objects could not empty $DATABASE.traces"
  echo "--break-objects: ran ($DATABASE.traces truncated)"
fi
