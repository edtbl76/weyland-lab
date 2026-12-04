# GENERATED from golden-paths-shared/frontend/smoke/frontend_smoke.sh by scripts/sync-golden-shared.sh: edit the source, not this copy.
#!/bin/sh
# The adapted deep contract v2 smoke for the frontends (B269): serves the recorded contract fixture as the backend,
# starts the frontend pointed at it (GOLDEN_API_URL), checks the minimal contract (/ready, /hello), then that the list
# and detail routes RENDER the fixture's items: from the server's HTML for an SSR frontend, through the built bundle in
# jsdom (smoke/render.mjs) for an SPA. Needs sh, curl and node. Exit 0 every step held, 1 with the first failing step,
# 2 usage.
#
#   sh smoke/frontend_smoke.sh ssr|spa <server command...>      (the frontend listens on PORT, default 8080)
#
# SOURCE: golden-paths-shared/frontend/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.
set -u
mode="${1:-}"
case "$mode" in ssr | spa) shift ;; *) echo "usage: sh smoke/frontend_smoke.sh ssr|spa <server command...>" >&2; exit 2 ;; esac
[ $# -gt 0 ] || { echo "usage: sh smoke/frontend_smoke.sh ssr|spa <server command...>" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
port="${PORT:-8080}" api_port="${FIXTURE_API_PORT:-9099}"
base="http://127.0.0.1:$port"

node "$here/fixture-api.mjs" "$api_port" &
api=$!
GOLDEN_API_URL="http://127.0.0.1:$api_port" PORT="$port" "$@" &
app=$!
stop() { kill "$app" "$api" 2>/dev/null; wait "$app" "$api" 2>/dev/null; }
fail() { echo "SMOKE FAIL: $*" >&2; stop; exit 1; }

up=0
for _ in $(seq 1 120); do
  if curl -sf "$base/ready" >/dev/null 2>&1; then up=1; break; fi
  kill -0 "$app" 2>/dev/null || fail "the server exited before it was ready"
  sleep 0.5
done
[ "$up" = 1 ] || fail "/ready never answered"
curl -sf "$base/hello" | grep -q 'hello, weyland' || fail "/hello did not carry the greeting"

# The list route renders both recorded items; the detail route renders item 1 with its tags.
# For SSR the rendered markup must carry the item element (data-testid="item-1"), not only its text: a framework's
# serialised data payload (Next's RSC, React Router's loader data) holds the names too, without rendering them.
if [ "$mode" = ssr ]; then
  list="$(curl -sf "$base/items")" || fail "/items did not answer"
  printf '%s' "$list" | grep -q 'data-testid="item-1"' || fail "/items rendered no item element"
  for text in widget gadget; do printf '%s' "$list" | grep -q "$text" || fail "/items did not render $text"; done
  detail="$(curl -sf "$base/items/1")" || fail "/items/1 did not answer"
  printf '%s' "$detail" | grep -q 'data-testid="item-1"' || fail "/items/1 rendered no item element"
  for text in widget blue small; do printf '%s' "$detail" | grep -q "$text" || fail "/items/1 did not render $text"; done
else
  node --experimental-vm-modules "$here/render.mjs" "$base/items" widget gadget || fail "/items did not render in jsdom"
  node --experimental-vm-modules "$here/render.mjs" "$base/items/1" widget blue small || fail "/items/1 did not render in jsdom"
fi
echo "SMOKE OK: image serves; /items and /items/1 render the contract fixture ($mode)"
stop
exit 0
