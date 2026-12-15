#!/usr/bin/env bats
# scripts/cluster-rebuild-rehearsal.sh (B273 / EMA-380, 2026-12-14): a throwaway kind cluster installs Argo exactly as
# docs/runbooks/argocd.md says, applies the root app from git, and every app must render live's resources. These pin
# its PLUMBING with stubs (kind, helm, kubectl, and python3 for compare.py: the bats image has no Python); the verdict
# is compare.py's, whose rules are in scripts/tests/test_cluster_rebuild_compare.py. The real runs are recorded in docs/dr.md, row "Cluster config".

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../cluster-rebuild-rehearsal.sh"
  cat > "$T/bin/kind" <<'SH'
#!/bin/sh
echo "kind $*" >> "$STUB_DIR/calls"
case "$*" in
  "get clusters"*) printf '%s\n' "${STUB_CLUSTERS-}";;
  "create cluster"*) [ -n "${STUB_CREATE_FAILS:-}" ] && exit 1; :;;
esac
exit 0
SH
  cat > "$T/bin/helm" <<'SH'
#!/bin/sh
echo "helm $*" >> "$STUB_DIR/calls"
[ -n "${STUB_HELM_FAILS:-}" ] && exit 1
exit 0
SH
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "${KUBECONFIG:-}" in
  */kubeconfig) where=rehearsal;;
  *) where=live;;
esac
echo "$where kubectl $*" >> "$STUB_DIR/calls"
case "$where $*" in
  "rehearsal config current-context") echo kind-weyland-rebuild-rehearsal;;
  "rehearsal apply -f -") cat > "$STUB_DIR/applied-root";;
  "rehearsal -n argocd get applications.argoproj.io -o json")
      n=$(cat "$STUB_DIR/polls" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_DIR/polls"
      if [ "$n" -lt "${STUB_EARLY_POLLS:-0}" ]; then printf '%s' "$EARLY"; else printf '%s' "${STUB_REBUILT-$REBUILT}"; fi;;
  "live -n argocd get applications.argoproj.io -o json") printf '%s' "$LIVE";;
  live*) echo "LIVE WRITE: $*" >> "$STUB_DIR/violations";;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
echo "python3 $*" >> "$STUB_DIR/calls"
case "$*" in
  *"compare.py --progress"*) f=$(eval "echo \${$#}")
      if grep -q ComparisonError "$f"; then echo "apps=1 pending=0"
      elif grep -q bifrost "$f"; then echo "apps=2 pending=0"; else echo "apps=1 pending=1"; fi;;
  *compare.py*) printf '%b\n' "${STUB_VERDICT-compare: OK apps=2 resources=2 hooks_skipped=0}"; exit "${STUB_VERDICT_RC:-0}";;
esac
SH
  chmod +x "$T/bin/kind" "$T/bin/helm" "$T/bin/kubectl" "$T/bin/python3"
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
  export PATH="$T/bin:$PATH" STUB_DIR="$T"
  unset KUBECONFIG
  app() { printf '{"metadata":{"name":"%s"},"status":{"sync":{"status":"%s"},"resources":[%s],"conditions":[%s]}}' "$@"; }
  ROOT_OK="$(app weyland-root Synced '{"group":"argoproj.io","kind":"Application","namespace":"argocd","name":"bifrost"}' '')"
  BIFROST_RES='{"group":"apps","kind":"Deployment","namespace":"weyland","name":"bifrost"}'
  export LIVE="{\"items\":[$ROOT_OK,$(app bifrost Synced "$BIFROST_RES" '')]}"
  export REBUILT="{\"items\":[$ROOT_OK,$(app bifrost OutOfSync "$BIFROST_RES" '{"type":"SyncError","message":"forbidden"}')]}"
  export EARLY="{\"items\":[$(app weyland-root OutOfSync '' '')]}"
}

@test "every app rendered from git matches live: REHEARSAL OK, and the kind cluster is deleted" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"compare: OK apps=2 resources=2 hooks_skipped=0"* ]]
  [[ "$output" == *"REHEARSAL OK app=cluster-config apps=2"* ]]
  grep -q '^kind delete cluster --name weyland-rebuild-rehearsal' "$T/calls"
}

@test "kind runs the pinned node image, with its own kubeconfig" {
  run bash "$SCRIPT"
  grep -q '^kind create cluster --name weyland-rebuild-rehearsal --kubeconfig .*/kubeconfig --image kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0' "$T/calls"
}

@test "Argo is installed as the runbook says, plus only the read-only controller rules" {
  run bash "$SCRIPT"
  grep -q '^helm install argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 9.6.0 -n argocd --create-namespace -f .*/nodes/mother/lab/weyland-platform/k8s/argocd/argocd-values.yaml -f .*/scripts/lib/cluster-rebuild-rehearsal/readonly-controller.yaml --kubeconfig .*/kubeconfig' "$T/calls"
}

@test "the root app is git's own, and every write goes to the rehearsal cluster; live is only read" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  diff "$T/applied-root" "$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s/argocd/root-app.yaml"
  [ ! -e "$T/violations" ]
  [ "$(grep -c '^live kubectl' "$T/calls")" = 1 ]
}

@test "apps still appearing are waited out, not judged" {
  STUB_EARLY_POLLS=2 run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$T/polls")" -ge 5 ]
}

@test "--break points the root app at a path that does not exist, so it must FAIL" {
  STUB_VERDICT='compare: FAIL problems=2 apps=1 of 2\n  app missing from the rebuild: bifrost\n  weyland-root: ComparisonError: app path does not exist' STUB_VERDICT_RC=1 \
  STUB_REBUILT="{\"items\":[{\"metadata\":{\"name\":\"weyland-root\"},\"status\":{\"sync\":{\"status\":\"Unknown\"},\"conditions\":[{\"type\":\"ComparisonError\",\"message\":\"app path does not exist\"}]}}]}" \
    run bash "$SCRIPT" --break
  [ "$status" -eq 1 ]
  grep -q 'path: rehearsal-break/does-not-exist' "$T/applied-root"
  [[ "$output" == *"app missing from the rebuild: bifrost"* ]]
  [[ "$output" == *"REHEARSAL FAIL"* ]]
  grep -q '^kind delete cluster' "$T/calls"
}

@test "compare's FAIL is the rehearsal's FAIL, with its lines" {
  STUB_VERDICT='compare: FAIL problems=1 apps=2 of 2\n  bifrost: live only (git does not render it): Deployment/weyland/bifrost' STUB_VERDICT_RC=1 \
    run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"bifrost: live only (git does not render it): Deployment/weyland/bifrost"* ]]
  [[ "$output" == *"REHEARSAL FAIL"* ]]
}

@test "compare given nothing to judge is not a pass" {
  STUB_VERDICT='NOT A PASS: no live applications to compare with' STUB_VERDICT_RC=2 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"* ]]
}

@test "the rehearsal judges the apps it waited for, compared with live's" {
  run bash "$SCRIPT"
  grep -q '^python3 .*/scripts/lib/cluster-rebuild-rehearsal/compare.py .*/rebuilt.json .*/live.json' "$T/calls"
}

@test "a leftover rehearsal cluster is refused, never reused" {
  STUB_CLUSTERS='weyland-rebuild-rehearsal' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: a kind cluster named weyland-rebuild-rehearsal already exists"* ]]
  run grep -c '^kind create' "$T/calls"
  [ "$output" = 0 ]
}

@test "kind failing to create the cluster is not a pass" {
  STUB_CREATE_FAILS=1 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: kind could not create the cluster"* ]]
}

@test "Argo's install failing is not a pass, and the cluster is still deleted" {
  STUB_HELM_FAILS=1 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: Argo's Helm install failed"* ]]
  grep -q '^kind delete cluster' "$T/calls"
}

@test "an unknown argument is a usage error" {
  run bash "$SCRIPT" --nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
