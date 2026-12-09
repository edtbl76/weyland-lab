#!/usr/bin/env bash
# B161: Dify smoke test, run from rogueone; the checks run inside the dify-api pod (docs/runbooks/dify.md § Smoke test).
#
#   dify-smoke.sh             login, then one Chatflow message and a file round trip through the app weyland-smoke
#   dify-smoke.sh --install   first import and publish weyland-smoke (scripts/dify-apps/weyland-smoke.yml) and make
#                             its API key, if missing; then the same checks
#
# Every external path to Dify sits behind Keycloak forward-auth and there is no NodePort, so the Python side
# (scripts/dify_smoke.py) runs in the api pod against the in-cluster Service. The admin credentials come from the
# gitignored scripts/.env and travel on stdin only: never in argv, never printed. Exit 0 only on `dify-smoke: OK`.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${DIFY_SMOKE_ENV_FILE:-$REPO/scripts/.env}"
APP_YAML="$REPO/scripts/dify-apps/weyland-smoke.yml"

case "${1:-}" in
  "") install="" ;;
  --install) install="--install" ;;
  *) echo "usage: dify-smoke.sh [--install]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "usage: dify-smoke.sh [--install]" >&2; exit 2; }

[ -r "$ENV_FILE" ] || { echo "dify-smoke: FAIL input: cannot read $ENV_FILE" >&2; exit 1; }
set -a
# shellcheck source=/dev/null  # a gitignored env file (or the test seam)
. "$ENV_FILE"
set +a
for v in DIFY_ADMIN_EMAIL DIFY_ADMIN_PASSWORD; do
  [ -n "${!v:-}" ] || { echo "dify-smoke: FAIL input: $v is empty or missing in $ENV_FILE" >&2; exit 1; }
done

out="$(
  { printf '%s\n%s\n' "$DIFY_ADMIN_EMAIL" "$DIFY_ADMIN_PASSWORD"; [ -z "$install" ] || cat "$APP_YAML"; } |
    kubectl -n dify exec -i deploy/dify-api -c api -- python -c "$(cat "$REPO/scripts/dify_smoke.py")" $install
)" || true
printf '%s\n' "$out"
# The verdict is the printed line, not kubectl's exit status (an exec can fail before Python prints anything).
case "$out" in *"dify-smoke: OK "*) exit 0 ;; *) exit 1 ;; esac
