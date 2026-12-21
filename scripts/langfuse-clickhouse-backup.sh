#!/bin/sh
# langfuse-clickhouse-backup.sh backup|prune — the nightly backup of Langfuse's ClickHouse database (B272 Closing Gaps,
# 2026-12-21; docs/dr.md row "Langfuse"). Langfuse's traces, observations and scores live in ClickHouse database
# `langfuse`, which no other backup covers (the ClickHouse volume's dataset tables are rebuilt from lakeFS; traces are
# not). POSIX sh: `backup` runs in the ClickHouse image, `prune` in the lab's mc image.
#
#   backup  ClickHouse's own `BACKUP DATABASE ... TO S3(...)` into s3://$S3_BUCKET/$S3_PREFIX/<UTC timestamp>/, read
#           back from system.backups. FAIL CLOSED (exit 2): a required table that is empty or cannot be counted (the
#           wrong database, or ClickHouse unreachable), a backup whose status is not BACKUP_CREATED, or one with no
#           entries. The statement goes to clickhouse-client on STDIN, never the command line, and the client's stderr
#           is dropped: on failure it echoes the whole statement, secret key included. The error reported is the
#           server's own record, which masks the key as '[HIDDEN]'.
#   prune   keeps the newest $BACKUP_KEEP complete backups (a `.backup` metadata file, written last) and removes older
#           ones, and partial ones older than the newest complete one. FAIL CLOSED: a listing that fails, or no complete
#           backup at all, removes nothing.
#
# Settings (env): backup  CLICKHOUSE_HOST CLICKHOUSE_PASSWORD S3_ENDPOINT S3_BUCKET S3_PREFIX S3_ACCESS_KEY
#                         S3_SECRET_KEY BACKUP_DATABASE BACKUP_REQUIRE (space-separated tables)
#                 prune   S3_ENDPOINT S3_ACCESS_KEY S3_SECRET_KEY S3_BUCKET S3_PREFIX BACKUP_KEEP (and a writable
#                         MC_CONFIG_DIR: the alias is set there, so a key with URL-special characters still works)
# Exit 0 OK, 2 FAIL or usage. Tests: scripts/tests/langfuse-clickhouse-backup.bats. Restore: docs/runbooks/langfuse.md.
set -u

die() { printf 'FAIL: %s\n' "$*"; exit 2; }   # printf, not echo: dash's echo expands backslashes
usage() { echo "usage: $0 backup|prune  (settings in env; see the header)"; exit 2; }
need() { for v in "$@"; do eval "[ -n \"\${$v:-}\" ]" || { echo "missing setting $v"; usage; }; done; }

ch() { clickhouse-client --host "$CLICKHOUSE_HOST" --user default --password "$CLICKHOUSE_PASSWORD" "$@"; }

backup() {
  need CLICKHOUSE_HOST CLICKHOUSE_PASSWORD S3_ENDPOINT S3_BUCKET S3_PREFIX S3_ACCESS_KEY S3_SECRET_KEY BACKUP_DATABASE BACKUP_REQUIRE
  counts=""
  for t in $BACKUP_REQUIRE; do
    n="$(ch -q "SELECT count() FROM $BACKUP_DATABASE.$t" 2>/dev/null)"
    case "$n" in ''|*[!0-9]*) die "could not count $BACKUP_DATABASE.$t (ClickHouse unreachable, or no such table)" ;; esac
    [ "$n" -gt 0 ] || die "required table $BACKUP_DATABASE.$t is empty: the wrong database, not Langfuse's state"
    counts="$counts $t=$n"
  done

  name="$(date -u +%Y%m%dT%H%M%SZ)"
  # A random suffix: system.backups keeps every backup since the server started, so a reused id could answer for an
  # older run. The reply on stdout (`<id>\tBACKUP_CREATED`) carries no secret; only the client's stderr does.
  id="$BACKUP_DATABASE-$name-$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n')"
  url="$S3_ENDPOINT/$S3_BUCKET/$S3_PREFIX/$name"
  reply="$(printf "BACKUP DATABASE %s TO S3('%s', '%s', '%s') SETTINGS id = '%s' FORMAT TSV\n" \
    "$BACKUP_DATABASE" "$url" "$S3_ACCESS_KEY" "$S3_SECRET_KEY" "$id" | ch 2>/dev/null)"

  row="$(ch -q "SELECT status, num_entries, total_size, error FROM system.backups WHERE id = '$id' FORMAT TSV" 2>/dev/null | head -1)"
  state="$(printf '%s' "$row" | cut -f1)"
  entries="$(printf '%s' "$row" | cut -f2)"
  bytes="$(printf '%s' "$row" | cut -f3)"
  # the server's record masks the key; keep its first line (TSV escapes the stack trace's newlines as \n)
  err="$(printf '%s' "$row" | cut -f4 | sed 's/, Stack trace.*//; s/\\n.*//' | cut -c1-300)"
  [ "$state" = BACKUP_CREATED ] || die "backup status ${state:-(none)} for $name${err:+: $err}"
  [ "$reply" = "$(printf '%s\tBACKUP_CREATED' "$id")" ] || die "ClickHouse did not confirm backup $id (it replied: $(printf '%s' "$reply" | cut -f1-2 | head -1))"
  case "$entries" in ''|*[!0-9]*|0) die "the backup holds no entries ($name)" ;; esac
  echo "backup OK name=$name entries=$entries bytes=$bytes${counts}"
}

prune() {
  need S3_ENDPOINT S3_ACCESS_KEY S3_SECRET_KEY S3_BUCKET S3_PREFIX BACKUP_KEEP
  mc alias set dst "$S3_ENDPOINT" "$S3_ACCESS_KEY" "$S3_SECRET_KEY" >/dev/null 2>&1 || die "could not set the MinIO alias"
  base="dst/$S3_BUCKET/$S3_PREFIX"
  listing="$(mc ls "$base/" 2>/dev/null)" || die "could not list $S3_BUCKET/$S3_PREFIX"
  names="$(printf '%s\n' "$listing" | awk '{print $NF}' | sed -n 's:^\([0-9]\{8\}T[0-9]\{6\}Z\)/$:\1:p' | sort)"
  complete=""; partial=""
  for n in $names; do
    if mc stat "$base/$n/.backup" >/dev/null 2>&1; then complete="$complete $n"; else partial="$partial $n"; fi
  done
  [ -n "$complete" ] || die "no complete backup under $S3_BUCKET/$S3_PREFIX: removing nothing"

  total="$(echo $complete | wc -w)"
  newest="$(echo $complete | tr ' ' '\n' | tail -1)"
  drop=$((total - BACKUP_KEEP)); [ "$drop" -gt 0 ] || drop=0
  removed=0; i=0
  for n in $complete; do
    i=$((i + 1))
    if [ "$i" -le "$drop" ]; then mc rm --recursive --force "$base/$n/" >/dev/null || die "could not remove $n"; removed=$((removed + 1)); fi
  done
  for n in $partial; do
    # older than the newest complete one (timestamps sort as text; POSIX test has no string <)
    if [ "$n" != "$newest" ] && [ "$(printf '%s\n%s\n' "$n" "$newest" | sort | head -1)" = "$n" ]; then mc rm --recursive --force "$base/$n/" >/dev/null || die "could not remove $n"; removed=$((removed + 1)); fi
  done
  echo "prune OK kept=$((total - drop)) removed=$removed newest=$newest"
}

case "${1:-}" in
  backup) backup ;;
  prune) prune ;;
  *) usage ;;
esac
