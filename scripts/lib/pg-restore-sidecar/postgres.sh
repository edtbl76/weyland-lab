#!/bin/sh
# B273 (EMA-380): the Postgres sidecar of the application-level restore rehearsals (postgres:17-alpine, uid 70), shared
# by scripts/dify-restore-rehearsal.sh and scripts/pg-app-restore-rehearsal.sh. Restores the global roles plus ONE
# database ($DB) from the newest nightly pg_dumpall (the same extraction as scripts/pg-restore-drill.sh), then serves it
# on 127.0.0.1 only (trust auth: initdb's default; nothing outside the pod can reach it) for the app in the same pod.
#   DB         the database to restore (required)
#   DUMP_FORMAT `plain` (default): the newest core pg_dumpall, /dumps/pg/weyland-all-*.sql.gz, roles and all.
#              `custom`: the newest /dumps/pg/$DB-*.dump, a pg_dump -Fc of that one database (the data mesh's pg-backup
#              CronJob), restored with --no-owner --no-privileges into a database owned by postgres
#   PREP_SQL   optional: run first after the restore, with psql variable :'token' = $REHEARSAL_TOKEN (Lightdash: add a
#              token made for this run, since no agent holds one); prints `prep: ran` or `prep: FAILED ...`
#   BREAK_SQL  optional: run after the restore, the fail-closed proof (e.g. empty the table the credential lives in)
#   COUNT_SQL  optional: one query printing `name=value` facts read from the restored rows (volatile counts the
#              rehearsal compares with what the restored app serves, rather than with live)
# Prints the lines the rehearsals judge:  dump: <file> · restore errors: <n> · prep: <...> · counts: <...> · --break: <...>
# /pgdata/ready (the sidecar's startupProbe) is written only after all of that, so the app never starts on a half-load.
set -eu
: "${DB:?the database to restore}"
PGDATA=/pgdata/pg
if [ "${DUMP_FORMAT:-plain}" = custom ]; then
  D=$(ls -1t "/dumps/pg/$DB"-*.dump | head -1)
else
  D=$(ls -1t /dumps/pg/weyland-all-*.sql.gz | head -1)
fi
echo "dump: $(basename "$D") ($(stat -c '%y' "$D" | cut -c1-16) UTC)"
rm -rf "$PGDATA" /pgdata/ready
initdb -D "$PGDATA" -U postgres >/dev/null 2>&1
pg_ctl -D "$PGDATA" -o "-k /tmp -c listen_addresses=''" -l /pgdata/restore.log -w start >/dev/null
if [ "${DUMP_FORMAT:-plain}" = custom ]; then
  createdb -h /tmp -U postgres "$DB"
  pg_restore -h /tmp -U postgres --no-owner --no-privileges -d "$DB" "$D" >/dev/null 2>/pgdata/err || true
  echo "restore errors: $(grep -c 'error:' /pgdata/err || true)"
  grep 'error:' /pgdata/err | head -5 || true
else
# The dump is written by a PG17 client; live (and the weyland database's sidecar, live's pgvector image) is PG16, which
# rejects `SET transaction_timeout` (17 only; the dump sets it to 0, the default) once per database. Only that line is
# dropped; every other error still counts (first seen 2026-12-13, restoring weyland into pgvector:0.8.2-pg16).
zcat "$D" | awk -v db="$DB" '
  /^SET transaction_timeout = 0;$/ { next }
  BEGIN { g = 1 }
  /^-- Databases/ { g = 0 }
  g { print; next }
  index($0, "-- Database \"" db "\" dump") == 1 { m = 1 }
  m && /^-- Database "/ && index($0, "\"" db "\"") == 0 { m = 0 }
  m { print }
' > /pgdata/db.sql
psql -h /tmp -U postgres -q -f /pgdata/db.sql >/dev/null 2>/pgdata/err || true
echo "restore errors: $(grep -c ERROR /pgdata/err || true)"
grep ERROR /pgdata/err | head -5 || true
rm -f /pgdata/db.sql
fi
if [ -n "${PREP_SQL:-}" ]; then
  # on stdin, because psql substitutes :'token' only in input it reads, never in -c; the token is never printed
  if printf '%s\n' "$PREP_SQL" | psql -h /tmp -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 -v token="${REHEARSAL_TOKEN:-}" \
      >/dev/null 2>/pgdata/prep.err; then
    echo "prep: ran"
  else
    echo "prep: FAILED $(head -1 /pgdata/prep.err)"
  fi
fi
if [ -n "${COUNT_SQL:-}" ]; then
  echo "counts: $(psql -h /tmp -U postgres -d "$DB" -tA -v ON_ERROR_STOP=1 -c "$COUNT_SQL" 2>&1 | tr '\n' ' ' | sed 's/ *$//')"
fi
if [ -n "${BREAK_SQL:-}" ]; then
  if psql -h /tmp -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 -c "$BREAK_SQL" >/dev/null 2>/pgdata/break.err; then
    echo "--break: ran ${BREAK_SQL}"
  else
    echo "--break: FAILED $(head -1 /pgdata/break.err)"
  fi
fi
pg_ctl -D "$PGDATA" -w stop >/dev/null
touch /pgdata/ready
exec postgres -D "$PGDATA" -k /tmp -c listen_addresses=127.0.0.1 >/pgdata/server.log 2>&1
