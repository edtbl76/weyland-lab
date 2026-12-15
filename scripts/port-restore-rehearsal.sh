#!/usr/bin/env bash
# Port catalog lost-state rehearsal (B273 / EMA-380): does git alone rebuild the tofu state of the Port catalog?
# docs/dr.md, row "Port catalog config".
#
# tofu/port/*.tf is copied to a scratch directory whose backend is a LOCAL, EMPTY state (MinIO's tofu-state copy is
# never read: the MinIO credentials are unset). Every resource is imported from live Port by the id its own code
# names (import_ids.py), then the plan must match git (plan_check.py: no-op, or a scorecard whose rules Port returns
# in another order). Live Port is only READ: import and plan refresh, nothing is applied.
# --break changes the cost blueprint's title in the copy, and the run must FAIL.
# Exit 0 REHEARSAL OK, 1 REHEARSAL FAIL, 2 NOT A PASS. The scratch directory is removed on every exit.
#
#   bash scripts/port-restore-rehearsal.sh [--break]
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$REPO/scripts/lib/port-restore-rehearsal"
TF_SRC="${PORT_TF_DIR:-$REPO/nodes/mother/lab/weyland-platform/tofu/port}"
ENV_FILE="${PORT_ENV_FILE:-$TF_SRC/.env}"
# tofu's working data (providers, backend config) is reused across runs, so the scratch directory holds flat files only
DATA_DIR="${PORT_REHEARSAL_DATA_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/weyland/port-restore-rehearsal}"
BREAK_FROM='title                 = "Recurring Cost"'
BREAK_TO='title                 = "Recurring Cost (rehearsal break)"'

usage() { echo "usage: $0 [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*"; exit 2; }

BREAK=0
case "${1:-}" in
  "") ;;
  --break) BREAK=1 ;;
  *) usage ;;
esac
[ $# -le 1 ] || usage

[ -r "$ENV_FILE" ] || die "no Port credentials file at $ENV_FILE"
set -a
# shellcheck source=/dev/null  # tofu/port/.env is gitignored; shellcheck can never follow it
. "$ENV_FILE"
set +a
[ -n "${PORT_CLIENT_ID:-}" ] || die "PORT_CLIENT_ID is empty in $ENV_FILE"
[ -n "${PORT_CLIENT_SECRET:-}" ] || die "PORT_CLIENT_SECRET is empty in $ENV_FILE"
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY   # the MinIO state must be unreachable: this run proves it is not needed
export TF_DATA_DIR="$DATA_DIR" TF_IN_AUTOMATION=1
mkdir -p "$DATA_DIR"

WORK="$(mktemp -d)"
cleanup() {
  rm -f "$WORK"/* "$WORK"/.[!.]* 2>/dev/null || true
  rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

cp "$TF_SRC"/*.tf "$TF_SRC/.terraform.lock.hcl" "$WORK"/
printf 'terraform {\n  backend "local" {\n    path = "%s/terraform.tfstate"\n  }\n}\n' "$WORK" > "$WORK/backend_override.tf"

if ! ids="$(python3 "$LIB/import_ids.py" "$WORK" 2>&1)"; then
  die "the code does not name an import id for every resource: $ids"
fi
expected="$(grep -c . <<<"$ids")"

if [ "$BREAK" = 1 ]; then
  grep -qF "$BREAK_FROM" "$WORK/cost.tf" || die "--break could not find the cost blueprint's title to change"
  sed -i "s/$BREAK_FROM/$BREAK_TO/" "$WORK/cost.tf"
fi

cd "$WORK"
echo "→ importing $expected Port resources from live into an empty state (about 1 minute)…"
tofu init -input=false -no-color -reconfigure > init.log 2>&1 || die "tofu init failed: $(tail -5 init.log)"
while read -r address id; do
  tofu import -input=false -no-color "$address" "$id" > import.log 2>&1 \
    || die "import of $address ($id) failed: $(grep -m1 -E 'Error' import.log || tail -3 import.log)"
done <<<"$ids"

tofu plan -input=false -no-color -out="$WORK/plan.bin" > plan.log 2>&1 || die "tofu plan failed: $(tail -5 plan.log)"
tofu show -json -no-color "$WORK/plan.bin" > plan.json || die "tofu show could not read the plan"

rc=0
verdict="$(python3 "$LIB/plan_check.py" "$WORK/plan.json" "$expected")" || rc=$?
case "$rc" in
  0) echo "REHEARSAL OK $verdict" ;;
  1) echo "REHEARSAL FAIL the code does not match live Port:"; echo "$verdict"; exit 1 ;;
  *) echo "$verdict"; exit 2 ;;
esac
