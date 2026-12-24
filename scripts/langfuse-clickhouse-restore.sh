#!/usr/bin/env bash
# langfuse-clickhouse-restore.sh --yes [<backup timestamp>] — DISASTER restore of live Langfuse's ClickHouse database
# from a langfuse-clickhouse-backup (B272, 2026-12-21; docs/runbooks/langfuse.md § Backup and restore). It REPLACES
# live's traces, observations and scores with the backup's: it drops database `langfuse` on live ClickHouse
# (data-mesh), then runs ClickHouse's own RESTORE from MinIO `langfuse/clickhouse-backup/<ts>/` (the newest complete
# backup unless one is named). The rehearsal of the same restore, which touches nothing live, is
# scripts/pg-app-restore-rehearsal.sh langfuse.
#
# Refuses without --yes, and while langfuse-web or langfuse-worker still runs (scale both to 0 first; Argo's selfHeal
# brings them back after). The credentials are read from Secret langfuse-secret; the statements that carry the S3 key
# go to clickhouse-client on stdin and its stderr is dropped (a failed statement is echoed whole, key included), so no
# key reaches the terminal. Exit 0 restored, 1 FAIL, 2 refused/usage. Tests: scripts/tests/langfuse-clickhouse-restore.bats.
set -euo pipefail

usage() { echo "usage: $0 --yes [<backup timestamp, e.g. 20261221T234200Z>]  (replaces live Langfuse traces)"; exit 2; }
fail() { echo "FAIL: $*"; exit 1; }
[ "${1:-}" = --yes ] || usage
want="${2:-}"
[ -z "$want" ] || [[ "$want" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || usage

replicas="$(kubectl -n weyland get deploy langfuse-web langfuse-worker -o jsonpath='{.items[*].spec.replicas}')"
for r in $replicas; do
  [ "$r" = 0 ] || { echo "refused: scale langfuse-web and langfuse-worker to 0 first (replicas: ${replicas})"; exit 2; }
done

creds="$(kubectl -n weyland get secret langfuse-secret -o go-template='{{.data.CLICKHOUSE_PASSWORD | base64decode}}{{"\n"}}{{.data.LANGFUSE_S3_EVENT_UPLOAD_ACCESS_KEY_ID | base64decode}}{{"\n"}}{{.data.LANGFUSE_S3_EVENT_UPLOAD_SECRET_ACCESS_KEY | base64decode}}{{"\n"}}')"
pw="$(sed -n 1p <<<"$creds")"; key="$(sed -n 2p <<<"$creds")"; secret="$(sed -n 3p <<<"$creds")"
[ -n "$pw" ] && [ -n "$key" ] && [ -n "$secret" ] || fail "could not read the credentials from Secret weyland/langfuse-secret"
unset creds

ch() { kubectl -n data-mesh exec -i deploy/clickhouse -c clickhouse -- clickhouse-client --password "$pw" "$@"; }
src="http://minio.minio.svc:9000/langfuse/clickhouse-backup"

if [ -z "$want" ]; then
  want="$(printf "SELECT max(_path) FROM s3('%s/*/.backup', '%s', '%s', 'One') FORMAT TSV\n" "$src" "$key" "$secret" \
    | ch 2>/dev/null | sed -n 's:.*/\([0-9]\{8\}T[0-9]\{6\}Z\)/\.backup$:\1:p' || true)"
  [ -n "$want" ] || fail "no complete backup under langfuse/clickhouse-backup: nothing was changed"
fi

echo "→ replacing live langfuse ClickHouse data with backup ${want}…"
ch -q "DROP DATABASE IF EXISTS langfuse SYNC" >/dev/null 2>&1 || fail "could not drop the live langfuse database"
id="restore-${want}-$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n')"
reply="$(printf "RESTORE DATABASE langfuse FROM S3('%s/%s', '%s', '%s') SETTINGS id = '%s' FORMAT TSV\n" \
  "$src" "$want" "$key" "$secret" "$id" | ch 2>/dev/null || true)"
if [ "$reply" != "$(printf '%s\tRESTORED' "$id")" ]; then
  row="$(ch -q "SELECT status, error FROM system.backups WHERE id = '$id' FORMAT TSV" 2>/dev/null | head -1 || true)"
  fail "restore $(cut -f1 <<<"$row"): $(cut -f2 <<<"$row" | sed 's/, Stack trace.*//; s/\\n.*//' | cut -c1-300)"
fi
# A trace is a root observation of the v4 data model (B276): what Metrics API v2 counts, and what Langfuse serves once
# it writes events only (the legacy traces table stops growing then).
traces="$(ch -q "SELECT countIf(parent_span_id = '') FROM langfuse.events_full FINAL" 2>/dev/null || true)"
[[ "$traces" =~ ^[0-9]+$ ]] || fail "could not count the root observations in the restored langfuse.events_full"
[ "$traces" -gt 0 ] || fail "the restored langfuse.events_full has no root observations"
echo "restore OK backup=${want} traces=${traces}"
