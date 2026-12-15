#!/usr/bin/env bash
# Cluster rebuild rehearsal (B273 / EMA-380): does git alone rebuild every Argo app? docs/dr.md, row "Cluster config".
#
# A throwaway kind cluster on rogueone installs Argo exactly as docs/runbooks/argocd.md says (chart 9.6.0, the live
# argocd-values.yaml), plus readonly-controller.yaml: its controller may read and diff everything and create nothing
# but Applications. The root app from git then creates every child app, and each renders from git. PASS when every
# live app is there, each was compared without error, and each renders exactly live's resources (compare.py).
# Live is only READ (its Applications, with the operator's kubeconfig); every write goes to kind's own kubeconfig.
# --break points the root app at a path that does not exist: it creates no apps, and the run must FAIL.
# Exit 0 REHEARSAL OK, 1 REHEARSAL FAIL, 2 NOT A PASS. The cluster is deleted on every exit.
#
#   bash scripts/cluster-rebuild-rehearsal.sh [--break]
set -euo pipefail

NAME=weyland-rebuild-rehearsal
NODE_IMAGE='kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0'
ARGO_CHART_VERSION=9.6.0
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARGO_DIR="$REPO/nodes/mother/lab/weyland-platform/k8s/argocd"
LIB="$REPO/scripts/lib/cluster-rebuild-rehearsal"
ROOT_PATH='nodes/mother/lab/weyland-platform/k8s/argocd/applications'
POLLS=60          # 15 s apart: 15 minutes for the root app to create and compare every app
STABLE_POLLS=3    # the app count unchanged this many polls, none pending

usage() { echo "usage: $0 [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*"; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }

BREAK=0
case "${1:-}" in
  "") ;;
  --break) BREAK=1 ;;
  *) usage ;;
esac
[ $# -le 1 ] || usage

clusters="$(kind get clusters 2>/dev/null || true)"
if grep -qx "$NAME" <<<"$clusters"; then
  die "a kind cluster named $NAME already exists (a run that did not clean up?): delete it with 'kind delete cluster --name $NAME'"
fi

WORK="$(mktemp -d)"
KCFG="$WORK/kubeconfig"
cleanup() {
  kind delete cluster --name "$NAME" --kubeconfig "$KCFG" >/dev/null 2>&1 || true
  rm -f "$WORK"/*.json "$KCFG"
  rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

rk() { KUBECONFIG="$KCFG" kubectl "$@"; }   # the rehearsal cluster, never live

echo "→ rebuilding every Argo app from git in a throwaway kind cluster (about 5 minutes)…"
kind create cluster --name "$NAME" --kubeconfig "$KCFG" --image "$NODE_IMAGE" --wait 120s >/dev/null 2>&1 \
  || die "kind could not create the cluster"
[ "$(rk config current-context)" = "kind-$NAME" ] || die "the rehearsal kubeconfig does not point at kind-$NAME"

helm install argocd argo-cd --repo https://argoproj.github.io/argo-helm --version "$ARGO_CHART_VERSION" -n argocd \
  --create-namespace -f "$ARGO_DIR/argocd-values.yaml" -f "$LIB/readonly-controller.yaml" --kubeconfig "$KCFG" \
  --wait --timeout 10m >/dev/null || die "Argo's Helm install failed"

root="$(cat "$ARGO_DIR/root-app.yaml")"
if [ "$BREAK" = 1 ]; then
  broken="${root//path: $ROOT_PATH/path: rehearsal-break/does-not-exist}"
  [ "$broken" != "$root" ] || die "--break could not find the root app's path ($ROOT_PATH) to replace"
  root="$broken"
fi
rk apply -f - <<<"$root" >/dev/null

prev=""; stable=0; seen=""
for _ in $(seq 1 "$POLLS"); do
  rk -n argocd get applications.argoproj.io -o json > "$WORK/rebuilt.json"
  seen="$(python3 "$LIB/compare.py" --progress "$WORK/rebuilt.json")"
  if [ "$seen" = "$prev" ] && [[ "$seen" == *" pending=0" ]]; then
    stable=$((stable + 1))
  else
    stable=0
  fi
  prev="$seen"
  [ "$stable" -ge "$STABLE_POLLS" ] && break
  sleep 15
done
echo "rebuilt:  $seen"
[ "$stable" -ge "$STABLE_POLLS" ] || die "the apps did not settle in $((POLLS / 4)) minutes ($seen)"

kubectl -n argocd get applications.argoproj.io -o json > "$WORK/live.json" || die "could not read live's Applications"

set +e
verdict="$(python3 "$LIB/compare.py" "$WORK/rebuilt.json" "$WORK/live.json")"
rc=$?
set -e
echo "$verdict"
case "$rc" in
  0) apps="$(sed -n 's/^compare: OK apps=\([0-9]*\).*/\1/p' <<<"$verdict")"
     echo "REHEARSAL OK app=cluster-config apps=${apps} argo_chart=${ARGO_CHART_VERSION} node=${NODE_IMAGE%@*}" ;;
  1) fail "app=cluster-config (see the lines above)" ;;
  *) die "compare.py gave no verdict (exit $rc)" ;;
esac
