# GENERATED from golden-paths-shared/longtail/smoke/v2_smoke.sh by scripts/sync-golden-shared.sh: edit the source, not this copy.
#!/bin/sh
# The deep contract v2 smoke sequence for the long-tail golden paths (B268; the POSIX-sh twin of v2_smoke.py): starts
# the server given as its arguments, waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422
# envelope -> X-Request-ID echo, then stops the server with SIGTERM. Needs only sh and curl, which every long-tail
# image carries. Exit 0 every step held, 1 with the first failing step, 2 usage.
#
#   sh smoke/v2_smoke.sh <server command...>      (PORT, default 8080, is where the server listens)
#
# SOURCE: golden-paths-shared/longtail/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.
set -u
[ $# -gt 0 ] || { echo "usage: sh smoke/v2_smoke.sh <server command...>" >&2; exit 2; }
base="http://127.0.0.1:${PORT:-8080}"
tmp="$(mktemp -d)"
"$@" &
pid=$!

stop() { kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -rf "$tmp"; }
fail() { echo "SMOKE FAIL: $*" >&2; stop; exit 1; }

# call METHOD PATH [BODY] [REQUEST-ID]: the status in $status, the body in $tmp/body, the headers in $tmp/headers.
call() {
  set -- "$1" "$2" "${3:-}" "${4:-}"
  status="$(curl -s -o "$tmp/body" -D "$tmp/headers" -w '%{http_code}' -X "$1" \
    -H 'content-type: application/json' ${4:+-H "x-request-id: $4"} ${3:+--data "$3"} "$base$2")" || status=0
}
body() { cat "$tmp/body"; }
has() { grep -q -- "$1" "$tmp/body"; }

ready=0
for _ in $(seq 1 120); do
  kill -0 "$pid" 2>/dev/null || fail "server exited during startup"
  call GET /ready
  [ "$status" = 200 ] && { ready=1; break; }
  sleep 0.5
done
[ "$ready" = 1 ] || fail "/ready never became ready"

call GET /hello
[ "$status" = 200 ] && has '"hello, weyland"' || fail "/hello returned $status $(body)"

call POST /items '{"name":"smoke","tags":["v2"]}'
[ "$status" = 201 ] || fail "create returned $status $(body)"
id="$(sed -n 's/.*"id" *: *\([0-9][0-9]*\).*/\1/p' "$tmp/body")"
[ -n "$id" ] || fail "create returned no id: $(body)"

call GET "/items/$id"
[ "$status" = 200 ] && has '"smoke"' && grep -q "\"id\" *: *$id[,}]" "$tmp/body" || fail "get returned $status $(body)"

call GET '/items?limit=100'
[ "$status" = 200 ] && grep -q "\"id\" *: *$id[,}]" "$tmp/body" || fail "list returned $status $(body)"

call GET /items/999999999
[ "$status" = 404 ] && has '"not_found"' || fail "unknown item returned $status $(body)"

call POST /items '{"name":""}'
[ "$status" = 422 ] && has '"validation_failed"' || fail "invalid body returned $status $(body)"

call GET /health '' smoke-rid
grep -qi '^x-request-id: *smoke-rid' "$tmp/headers" || fail "X-Request-ID was not echoed: $(cat "$tmp/headers")"

stop
echo "SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence"
