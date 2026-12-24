#!/usr/bin/env bats
# scripts/langfuse-clickhouse-backup.sh (B272 Closing Gaps, 2026-12-21): the nightly backup of Langfuse's ClickHouse
# database (traces, observations, scores) to MinIO with ClickHouse's own BACKUP ... TO S3, and the rotation that keeps
# the newest 7. These pin its DECISIONS with stubs for clickhouse-client and mc; the stubs' output is the real output
# of ClickHouse 24.8.14.39 and the lab's mc, observed against a scratch pair on rogueone the same day:
#   BACKUP ... FORMAT TSV           -> "<id>\tBACKUP_CREATED"
#   a failed BACKUP                 -> the client echoes the WHOLE query, secret key in clear, on stderr; the server's
#                                      own record (system.backups.error) shows it as '[HIDDEN]'
#   mc ls <prefix>/                 -> "[date time UTC]     0B 20261221T000000Z/" per backup
# B276 (2026-12-24): at 3x the data (the v4 backfill) a synchronous BACKUP ran ~7 minutes and the client twice got an
# empty reply although the server recorded BACKUP_CREATED, so the backup is started ASYNC and its record polled.
# Observed on live ClickHouse 26.8.59.11 the same day:
#   BACKUP ... ASYNC FORMAT TSV     -> "<id>\tCREATING_BACKUP"
#   system.backups while it runs    -> "CREATING_BACKUP\t0\t0\t", then "BACKUP_CREATED\t<entries>\t<bytes>\t"
# The real run is recorded in docs/dr.md, row "Langfuse".

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../langfuse-clickhouse-backup.sh"
  export STUB_DIR="$T" PATH="$T/bin:$PATH"
  export CLICKHOUSE_HOST=ch.test CLICKHOUSE_PASSWORD=ch-pass-not-real
  export S3_ENDPOINT=http://minio.test:9000 S3_BUCKET=langfuse S3_PREFIX=clickhouse-backup
  export S3_ACCESS_KEY=s3-key-not-real S3_SECRET_KEY=s3-secret-not-real
  export BACKUP_DATABASE=langfuse BACKUP_REQUIRE="traces observations" BACKUP_KEEP=3
  export MC_CONFIG_DIR="$T/mc" BACKUP_POLL_SECONDS=0

  cat > "$T/bin/clickhouse-client" <<'SH'
#!/bin/sh
echo "clickhouse-client $*" >> "$STUB_DIR/calls"
q=""; prev=""
for a in "$@"; do [ "$prev" = "-q" ] && q="$a"; prev="$a"; done
[ -n "${STUB_CH_DOWN:-}" ] && { echo "Code: 210. DB::NetException: Connection refused (ch.test:9000)" >&2; exit 210; }
case "$q" in
  "SELECT count() FROM langfuse.traces"*) echo "${STUB_TRACES-30062}";;
  "SELECT count() FROM langfuse.observations"*) echo "${STUB_OBSERVATIONS-74787}";;
  *"FROM system.backups"*)
    n=$(($(cat "$STUB_DIR/polls" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STUB_DIR/polls"
    [ "$n" = "${STUB_POLL_FAILS_AT:-0}" ] && { echo "Code: 210. DB::NetException: Connection reset" >&2; exit 210; }
    if [ "$n" -le "${STUB_CREATING_POLLS-2}" ]; then printf 'CREATING_BACKUP\t0\t0\t\n'
    else printf '%b' "${STUB_STATUS-BACKUP_CREATED\t19\t5614\t\n}"; fi;;
  "")  stdin="$(cat)"; printf '%s\n' "$stdin" >> "$STUB_DIR/stdin"
       if [ -n "${STUB_BACKUP_FAILS:-}" ]; then
         echo "Code: 598. DB::Exception: Backup already exists. (query: $stdin)" >&2; exit 598
       fi
       id="$(printf '%s' "$stdin" | sed -n "s/.*SETTINGS id = '\([^']*\)'.*/\1/p")"
       printf '%s\tCREATING_BACKUP\n' "${STUB_REPLY_ID-$id}";;
esac
exit 0
SH
  cat > "$T/bin/mc" <<'SH'
#!/bin/sh
echo "mc $*" >> "$STUB_DIR/calls"
case "$1" in
  ls) [ -n "${STUB_LS_FAILS:-}" ] && { echo "mc: <ERROR> Unable to list" >&2; exit 1; }
      for d in ${STUB_DIRS-}; do printf '[2026-12-21 20:37:52 UTC]     0B %s/\n' "$d"; done;;
  stat) d="$(basename "$(dirname "$2")")"
        case " ${STUB_INCOMPLETE-} " in *" $d "*) echo "mc: <ERROR> Object does not exist" >&2; exit 1;; esac;;
  rm) :;;
  alias) [ "$2" = set ] && printf '%s\n' "$*" > "$STUB_DIR/alias";;
esac
exit 0
SH
  chmod +x "$T/bin/"*
}

secrets_absent() { # nothing the job prints may carry a credential
  [[ "$output" != *"ch-pass-not-real"* ]] && [[ "$output" != *"s3-secret-not-real"* ]]
}

@test "backup: a good run backs up the database, proves the backup was created, and prints counts, never a secret" {
  run bash "$SCRIPT" backup
  [ "$status" -eq 0 ]
  [[ "$output" =~ backup\ OK\ name=[0-9]{8}T[0-9]{6}Z\ entries=19\ bytes=5614\ traces=30062\ observations=74787 ]]
  secrets_absent
  grep -q "BACKUP DATABASE langfuse TO S3('http://minio.test:9000/langfuse/clickhouse-backup/" "$T/stdin"
  grep -qE "SETTINGS id = 'langfuse-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}' ASYNC FORMAT TSV" "$T/stdin"
  [ "$(cat "$T/polls")" -eq 3 ]   # polled through two CREATING_BACKUP records to the created one
  ! grep -q "s3-secret-not-real" "$T/calls"   # the S3 secret goes on stdin, never on a command line
}

@test "backup: an empty required table is the wrong database, not a backup: exit 2 and no BACKUP is issued" {
  STUB_TRACES=0 run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: required table langfuse.traces is empty"* ]]
  [ ! -e "$T/stdin" ]
}

@test "backup: a count that is not a number (ClickHouse unreachable) fails closed" {
  STUB_CH_DOWN=1 run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: could not count langfuse.traces"* ]]
  secrets_absent
}

@test "backup: a BACKUP that fails reports ClickHouse's masked error, never the client's echo of the secret" {
  STUB_BACKUP_FAILS=1 STUB_STATUS='BACKUP_FAILED\t0\t0\tCode: 598. Backup S3(..., '"'"'[HIDDEN]'"'"') already exists\n' run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: backup status BACKUP_FAILED"* ]]
  [[ "$output" == *"[HIDDEN]"* ]]
  secrets_absent
}

@test "backup: a reply for a different backup id is not this run's backup (a stale record cannot pass)" {
  STUB_REPLY_ID=langfuse-20261220T234000Z-0000 run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: ClickHouse did not confirm backup langfuse-"* ]]
}

@test "backup: an error is reported as its first line, without ClickHouse's stack trace" {
  STUB_BACKUP_FAILS=1 STUB_STATUS='BACKUP_FAILED\t0\t0\tCode: 499. signature mismatch (S3_ERROR), Stack trace (when copying this message, always include the lines below):\\n\\n0. DB::Exception\n' run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"Code: 499. signature mismatch (S3_ERROR)"* ]]
  [[ "$output" != *"Stack trace"* ]]
}

@test "backup: no record of the backup in system.backups is not a pass" {
  STUB_STATUS='' run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: backup status (none)"* ]]
}

@test "backup: a backup still creating after the last poll is a failure, not a pass" {
  STUB_CREATING_POLLS=999 BACKUP_POLLS=4 run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: backup "*" still CREATING_BACKUP after 4 polls"* ]]
  [ "$(cat "$T/polls")" -eq 4 ]
}

@test "backup: a poll that fails (ClickHouse briefly unreachable) is polled again, not read as no record" {
  STUB_POLL_FAILS_AT=2 run bash "$SCRIPT" backup
  [ "$status" -eq 0 ]
  [[ "$output" == *"backup OK name="*" entries=19 "* ]]
  secrets_absent
}

@test "backup: a created backup with no entries is not a pass" {
  STUB_STATUS='BACKUP_CREATED\t0\t0\t\n' run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: the backup holds no entries"* ]]
}

@test "prune: keeps the newest complete backups and removes older ones and abandoned partial ones" {
  STUB_DIRS="20261214T234000Z 20261215T234000Z 20261216T234000Z 20261217T234000Z 20261218T234000Z 20261219T234000Z" \
    STUB_INCOMPLETE="20261215T234000Z" run bash "$SCRIPT" prune
  [ "$status" -eq 0 ]
  [[ "$output" == *"prune OK kept=3 removed=3"* ]]
  [ "$(cat "$T/alias")" = "alias set dst http://minio.test:9000 s3-key-not-real s3-secret-not-real" ]
  secrets_absent
  grep -q "mc rm --recursive --force dst/langfuse/clickhouse-backup/20261214T234000Z/" "$T/calls"
  grep -q "mc rm --recursive --force dst/langfuse/clickhouse-backup/20261215T234000Z/" "$T/calls"
  grep -q "mc rm --recursive --force dst/langfuse/clickhouse-backup/20261216T234000Z/" "$T/calls"
  ! grep -q "mc rm .*2026121[789]T234000Z" "$T/calls"
}

@test "prune: a partial backup newer than the newest complete one is left alone (it may still be writing)" {
  STUB_DIRS="20261218T234000Z 20261219T234000Z" STUB_INCOMPLETE="20261219T234000Z" run bash "$SCRIPT" prune
  [ "$status" -eq 0 ]
  ! grep -q "mc rm" "$T/calls"
}

@test "prune: no complete backup at all fails closed and removes nothing" {
  STUB_DIRS="20261218T234000Z" STUB_INCOMPLETE="20261218T234000Z" run bash "$SCRIPT" prune
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: no complete backup"* ]]
  ! grep -q "mc rm" "$T/calls"
}

@test "prune: a listing that fails is not an empty bucket" {
  STUB_LS_FAILS=1 run bash "$SCRIPT" prune
  [ "$status" -eq 2 ]
  [[ "$output" == *"FAIL: could not list"* ]]
  ! grep -q "mc rm" "$T/calls"
}

@test "a missing setting or an unknown mode prints usage and exits 2" {
  unset S3_SECRET_KEY
  run bash "$SCRIPT" backup
  [ "$status" -eq 2 ]
  [[ "$output" == *"S3_SECRET_KEY"* ]]
  run bash "$SCRIPT" nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}

@test "the CronJob's embedded copy is byte-identical to the tested script (run scripts/embed-langfuse-clickhouse-backup.sh)" {
  M="$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s/langfuse/clickhouse-backup.yaml"
  awk '$0 == "  langfuse-clickhouse-backup.sh: |" {on=1; next} on && ($0 == "---" || $0 ~ /^  [^ ]/) {exit}
       on {sub(/^    /, ""); print}' "$M" > "$BATS_TEST_TMPDIR/embedded.sh"
  [ -s "$BATS_TEST_TMPDIR/embedded.sh" ]
  cmp "$BATS_TEST_TMPDIR/embedded.sh" "$SCRIPT"
}

@test "the CronJob backs up before it prunes, keeps 7, and requires traces + observations + events_full" {
  M="$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s/langfuse/clickhouse-backup.yaml"
  init_line=$(grep -n '^          initContainers:' "$M" | cut -d: -f1)
  backup_line=$(grep -n 'langfuse-clickhouse-backup.sh", "backup"' "$M" | cut -d: -f1)
  main_line=$(grep -n '^          containers:' "$M" | cut -d: -f1)
  prune_line=$(grep -n 'langfuse-clickhouse-backup.sh", "prune"' "$M" | cut -d: -f1)
  [ -n "$init_line" ]   # one check per line: a failure on the left of && never fails a bats test
  [ "$init_line" -lt "$backup_line" ]
  [ "$backup_line" -lt "$main_line" ]
  [ "$main_line" -lt "$prune_line" ]
  grep -q 'name: BACKUP_KEEP, value: "7"' "$M"
  grep -q 'name: BACKUP_REQUIRE, value: "traces observations events_full"' "$M"   # events_full: v4 (B276)
  grep -q 'schedule: "42 23 \* \* \*"' "$M"
}

@test "the backup runs in the live ClickHouse server's own image, so client and server never drift apart" {
  M="$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s"
  server="$(sed -n 's/^ *image: *\(clickhouse\/clickhouse-server:[^ ]*\).*/\1/p' "$M/data-mesh/clickhouse.yaml")"
  backup="$(sed -n 's/^ *image: *\(clickhouse\/clickhouse-server:[^ ]*\).*/\1/p' "$M/langfuse/clickhouse-backup.yaml")"
  [ -n "$server" ]
  [ "$backup" = "$server" ]
}
