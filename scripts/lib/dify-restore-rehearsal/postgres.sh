#!/bin/sh
# B273 (EMA-380): the rehearsal pod's Postgres sidecar (postgres:17-alpine, uid 70). Restores the global roles plus the
# `dify` database from the newest nightly pg_dumpall (the same extraction as scripts/pg-restore-drill.sh), then serves it
# on 127.0.0.1 only, for the dify-api check container in the same pod. Prints two lines the rehearsal judges:
#   dump: <file>          restore errors: <n>
# /pgdata/ready (the sidecar's startupProbe) is written only after the restore, so dify-api never starts on a half-load.
set -eu
DB=dify
PGDATA=/pgdata/pg
D=$(ls -1t /dumps/pg/weyland-all-*.sql.gz | head -1)
echo "dump: $(basename "$D") ($(stat -c '%y' "$D" | cut -c1-16) UTC)"
rm -rf "$PGDATA" /pgdata/ready
initdb -D "$PGDATA" -U postgres >/dev/null 2>&1
pg_ctl -D "$PGDATA" -o "-k /tmp -c listen_addresses=''" -l /pgdata/restore.log -w start >/dev/null
zcat "$D" | awk -v db="$DB" '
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
pg_ctl -D "$PGDATA" -w stop >/dev/null
touch /pgdata/ready
exec postgres -D "$PGDATA" -k /tmp -c listen_addresses=127.0.0.1 >/pgdata/server.log 2>&1
