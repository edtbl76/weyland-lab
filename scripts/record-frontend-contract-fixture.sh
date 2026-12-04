#!/usr/bin/env bash
# record-frontend-contract-fixture.sh — record the deep contract's /items responses from the python/fastapi reference
# (B260) into the frontends' contract fixture (B269). The frontends test their API calls against it and their smoke
# serves it; it is a CONTRACT FIXTURE (what the backend answers), never backend coverage.
#
#   bash scripts/record-frontend-contract-fixture.sh        # builds the reference image, runs it, records, writes
#
# Writes golden-paths-shared/frontend/contract/items.json; run scripts/sync-golden-shared.sh afterwards to update the
# six frontends' copies. Every request carries a fixed X-Request-ID, so a re-record of an unchanged contract is
# byte-identical. Fails closed: a response with an unexpected status writes nothing.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/golden-paths-shared/frontend/contract/items.json"
image="golden-contract-recorder:local"
name="golden-contract-recorder-$$"
port="${RECORD_PORT:-18099}"

docker build -q -t "$image" "$root/golden-paths/python/fastapi" >/dev/null
docker run -d --rm --name "$name" -p "127.0.0.1:$port:8080" "$image" >/dev/null
trap 'docker stop "$name" >/dev/null 2>&1 || true' EXIT
up=0
for _ in $(seq 1 60); do curl -sf "http://127.0.0.1:$port/ready" >/dev/null 2>&1 && { up=1; break; }; sleep 0.5; done
[ "$up" = 1 ] || { echo "record: the reference never answered /ready" >&2; exit 1; }

tmp="$(mktemp -d)"
call() { # call <key> <method> <path> <expected status> [json body]
  local status
  if [ $# -ge 5 ]; then
    status="$(curl -s -o "$tmp/$1.body" -w '%{http_code}' -X "$2" -H "X-Request-ID: fixture-$1" \
                -H 'Content-Type: application/json' --data "$5" "http://127.0.0.1:$port$3")"
  else
    status="$(curl -s -o "$tmp/$1.body" -w '%{http_code}' -X "$2" -H "X-Request-ID: fixture-$1" \
                "http://127.0.0.1:$port$3")"
  fi
  [ "$status" = "$4" ] || { echo "record: $2 $3 answered $status, expected $4: $(cat "$tmp/$1.body")" >&2; exit 1; }
  printf '%s %s %s %s\n' "$1" "$2" "$3" "$status" >> "$tmp/index"
}
call list_empty    GET  /items 200
call create        POST /items 201 '{"name":"widget","tags":["blue","small"]}'
call create_second POST /items 201 '{"name":"gadget","tags":[]}'
call list          GET  /items 200
call item          GET  /items/1 200
call not_found     GET  /items/999 404
call invalid_body  POST /items 422 '{"name":"","tags":[1,2,3,4,5,6]}'
call invalid_query GET  '/items?limit=0' 422

python3 "$root/scripts/lib/write_contract_fixture.py" "$tmp" "$out"
