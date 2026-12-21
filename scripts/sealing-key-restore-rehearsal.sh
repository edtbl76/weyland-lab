#!/usr/bin/env bash
# SealedSecrets key restore rehearsal (B273 / EMA-380): do the keys in the nightly rogueone backup decrypt what git
# holds? docs/dr.md, row "SealedSecrets controller key"; the steps are docs/runbooks/secrets.md § Restore on a fresh
# cluster, in that order.
#
# The keys file is restored from the NEWEST rogueone restic snapshot (never the local export) into a private temp
# directory. A throwaway kind cluster gets the controller exactly as Argo deploys it (the chart version in
# helm-apps.yaml, the live values file), the restored keys are applied and the controller restarted, and then every
# SealedSecret committed under k8s/ is applied. PASS when each one is Synced and its Secret holds every encrypted key
# (verdict.py). Secrets are read as names and key names only; no value is printed or written. Live is never touched.
# --break skips the restored keys, so the controller decrypts with a key of its own making: the run must FAIL.
# Exit 0 REHEARSAL OK, 1 REHEARSAL FAIL, 2 NOT A PASS. The cluster and the restored keys are deleted on every exit.
#
#   bash scripts/sealing-key-restore-rehearsal.sh [--break]
set -euo pipefail

NAME=weyland-sealing-key-rehearsal
NODE_IMAGE='kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0'
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLATFORM="$REPO/nodes/mother/lab/weyland-platform/k8s"
VALUES="$PLATFORM/sealed-secrets/sealed-secrets-values.yaml"
SEALED_ROOT="${REHEARSAL_SEALED_DIR:-$PLATFORM}"   # every SealedSecret committed under k8s/, wherever it lives
BACKUP_ENV="${REHEARSAL_BACKUP_ENV:-$REPO/nodes/rogueone/backup/.env}"
ESCROW="$HOME/.local/share/weyland-escrow"
VERDICT="$REPO/scripts/lib/sealing-key-restore-rehearsal/verdict.py"
LABEL="sealedsecrets.bitnami.com/sealed-secrets-key"
POLLS=36          # 5 s apart: 3 minutes for the controller to decrypt every SealedSecret

usage() { echo "usage: $0 [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*"; exit 2; }

BREAK=0
case "${1:-}" in
  "") ;;
  --break) BREAK=1 ;;
  *) usage ;;
esac
[ $# -le 1 ] || usage

CHART_VERSION="$(grep -A2 'chart: sealed-secrets$' "$PLATFORM/argocd/applications/helm-apps.yaml" \
  | sed -n 's/.*targetRevision: *//p' | head -1)"
[ -n "$CHART_VERSION" ] || die "could not read the sealed-secrets chart version from helm-apps.yaml"

clusters="$(kind get clusters 2>/dev/null || true)"
if grep -qx "$NAME" <<<"$clusters"; then
  die "a kind cluster named $NAME already exists (a run that did not clean up?): delete it with 'kind delete cluster --name $NAME'"
fi

umask 077
WORK="$(mktemp -d)"
KCFG="$WORK/kubeconfig"
cleanup() {
  kind delete cluster --name "$NAME" --kubeconfig "$KCFG" >/dev/null 2>&1 || true
  rm -f "$WORK/restore$ESCROW/sealed-secrets-key.backup.yaml" "$WORK"/sealed.json "$WORK"/secrets.txt "$KCFG"
  rmdir -p "$WORK/restore$ESCROW" 2>/dev/null || true
  rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

rk() { KUBECONFIG="$KCFG" kubectl "$@"; }   # the rehearsal cluster, never live

[ -r "$BACKUP_ENV" ] || die "no restic settings at $BACKUP_ENV"
set -a
# shellcheck source=/dev/null  # the gitignored backup env file (or the test seam)
. "$BACKUP_ENV"
set +a
restic restore latest --include "$ESCROW" --target "$WORK/restore" >/dev/null 2>&1 \
  || die "could not restore the keys from the newest rogueone snapshot"
KEYS_FILE="$WORK/restore$ESCROW/sealed-secrets-key.backup.yaml"
keys="$(grep -c "$LABEL: active" "$KEYS_FILE" 2>/dev/null || true)"
[ "${keys:-0}" -gt 0 ] || die "the restored keys file holds no sealing keys"

mapfile -t SEALED_FILES < <(find "$SEALED_ROOT" -type f -name '*.yaml' -exec grep -l '^kind: SealedSecret' {} + | sort)
expected="${#SEALED_FILES[@]}"
[ "$expected" -gt 0 ] || die "no SealedSecrets found under $SEALED_ROOT"

echo "→ restoring $keys sealing keys into a throwaway controller and decrypting $expected SealedSecrets (about 3 minutes)…"
kind create cluster --name "$NAME" --kubeconfig "$KCFG" --image "$NODE_IMAGE" --wait 120s >/dev/null 2>&1 \
  || die "kind could not create the cluster"
[ "$(rk config current-context)" = "kind-$NAME" ] || die "the rehearsal kubeconfig does not point at kind-$NAME"

helm install sealed-secrets sealed-secrets --repo https://bitnami.github.io/sealed-secrets --version "$CHART_VERSION" \
  -n kube-system -f "$VALUES" --kubeconfig "$KCFG" --wait --timeout 5m >/dev/null \
  || die "the sealed-secrets Helm install failed"

if [ "$BREAK" = 0 ]; then
  rk -n kube-system apply -f "$KEYS_FILE" >/dev/null || die "kubectl could not apply the restored keys"
fi
rk -n kube-system rollout restart deploy/sealed-secrets-controller >/dev/null
rk -n kube-system rollout status deploy/sealed-secrets-controller --timeout 120s >/dev/null \
  || die "the controller did not come back after the restart"

for ns in $(sed -n 's/^  namespace: *//p' "${SEALED_FILES[@]}" | sort -u); do
  rk create namespace "$ns" >/dev/null
done
for f in "${SEALED_FILES[@]}"; do
  rk apply -f "$f" >/dev/null || die "kubectl could not apply ${f#"$REPO"/}"
done

verdict=""; rc=2
for _ in $(seq 1 "$POLLS"); do
  rk get sealedsecrets -A -o json > "$WORK/sealed.json"
  rk get secrets -A -o go-template='{{range .items}}{{.metadata.namespace}}/{{.metadata.name}} {{range $k, $v := .data}}{{$k}},{{end}}{{"\n"}}{{end}}' > "$WORK/secrets.txt"
  set +e
  verdict="$(python3 "$VERDICT" "$WORK/sealed.json" "$WORK/secrets.txt" "$expected")"
  rc=$?
  set -e
  [ "$rc" = 0 ] && break
  sleep 5
done
echo "$verdict"
case "$rc" in
  0) n="$(sed -n 's/^verdict: OK sealed=\([0-9]*\) decrypted=\([0-9]*\).*/sealed=\1 decrypted=\2/p' <<<"$verdict")"
     echo "REHEARSAL OK app=sealed-secrets keys=$keys $n chart=$CHART_VERSION" ;;
  1) echo "REHEARSAL FAIL app=sealed-secrets (see the lines above)"; exit 1 ;;
  *) die "verdict.py gave no verdict (exit $rc)" ;;
esac
