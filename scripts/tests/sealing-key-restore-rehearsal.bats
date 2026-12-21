#!/usr/bin/env bats
# scripts/sealing-key-restore-rehearsal.sh (B273 / EMA-380, 2026-12-21): the SealedSecrets keys are restored from the
# newest rogueone restic snapshot into a throwaway kind controller, every SealedSecret committed in git is applied, and
# each must come back as a Secret. These pin its PLUMBING with stubs (restic, kind, helm, kubectl, and python3 for
# verdict.py: the bats image has no Python); the verdict's rules are in scripts/tests/test_sealing_key_rehearsal_verdict.py.
# The real runs are recorded in docs/dr.md, row "SealedSecrets controller key".

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin" "$T/home" "$T/sealed"
  SCRIPT="$BATS_TEST_DIRNAME/../sealing-key-restore-rehearsal.sh"
  export HOME="$T/home" STUB_DIR="$T" PATH="$T/bin:$PATH"
  export REHEARSAL_BACKUP_ENV="$T/backup.env" REHEARSAL_SEALED_DIR="$T/sealed"
  echo 'RESTIC_REPOSITORY=stub' > "$REHEARSAL_BACKUP_ENV"
  printf 'apiVersion: bitnami.com/v1alpha1\nkind: SealedSecret\nmetadata:\n  name: a\n  namespace: weyland\n' > "$T/sealed/weyland__a.yaml"
  printf 'apiVersion: bitnami.com/v1alpha1\nkind: SealedSecret\nmetadata:\n  name: b\n  namespace: n8n\n' > "$T/sealed/n8n__b.yaml"
  echo '# not a manifest' > "$T/sealed/README.md"
  mkdir -p "$T/sealed/operator"
  printf -- '---\napiVersion: bitnami.com/v1alpha1\nkind: SealedSecret\nmetadata:\n  name: c\n  namespace: operator-ns\n' > "$T/sealed/operator/sealedsecret.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: not-sealed\n  namespace: other-ns\n' > "$T/sealed/operator/configmap.yaml"
  export STUB_KEYS='  labels:
    sealedsecrets.bitnami.com/sealed-secrets-key: active
  labels:
    sealedsecrets.bitnami.com/sealed-secrets-key: active'

  cat > "$T/bin/restic" <<'SH'
#!/bin/sh
echo "restic $*" >> "$STUB_DIR/calls"
[ -n "${STUB_RESTIC_FAILS:-}" ] && exit 1
target=""; prev=""
for a in "$@"; do [ "$prev" = "--target" ] && target="$a"; prev="$a"; done
mkdir -p "$target$HOME/.local/share/weyland-escrow"
printf '%s\n' "$STUB_KEYS" > "$target$HOME/.local/share/weyland-escrow/sealed-secrets-key.backup.yaml"
exit 0
SH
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
  "rehearsal config current-context") echo kind-weyland-sealing-key-rehearsal;;
  "rehearsal get sealedsecrets"*) echo '{"items":[]}';;
  "rehearsal get secrets"*) echo 'weyland/a x,';;
  live*) echo "LIVE CALL: $*" >> "$STUB_DIR/violations";;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
echo "python3 $*" >> "$STUB_DIR/calls"
printf '%b\n' "${STUB_VERDICT-verdict: OK sealed=2 decrypted=2 expected=2}"; exit "${STUB_VERDICT_RC:-0}"
SH
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
  chmod +x "$T/bin/"*
  unset KUBECONFIG
}

@test "a full restore passes, restores the keys before the verdict, and never touches live" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"REHEARSAL OK app=sealed-secrets keys=2 sealed=2 decrypted=2"* ]]
  grep -q "restic restore latest --include $HOME/.local/share/weyland-escrow --target " "$T/calls"
  keys_line=$(grep -n "rehearsal kubectl -n kube-system apply -f .*sealed-secrets-key.backup.yaml" "$T/calls" | cut -d: -f1)
  verdict_line=$(grep -n "python3 .*verdict.py" "$T/calls" | head -1 | cut -d: -f1)
  [ -n "$keys_line" ] && [ "$keys_line" -lt "$verdict_line" ]
  grep -q "rehearsal kubectl -n kube-system rollout restart deploy/sealed-secrets-controller" "$T/calls"
  grep -q "rehearsal kubectl create namespace n8n" "$T/calls"
  grep -q "rehearsal kubectl create namespace weyland" "$T/calls"
  grep -q "rehearsal kubectl create namespace operator-ns" "$T/calls"
  grep -q "rehearsal kubectl apply -f $T/sealed/operator/sealedsecret.yaml" "$T/calls"
  ! grep -q "other-ns\|configmap.yaml" "$T/calls"
  grep -q "python3 .*verdict.py .* 3$" "$T/calls"
  [ ! -e "$T/violations" ]
  grep -q "kind delete cluster --name weyland-sealing-key-rehearsal" "$T/calls"
}

@test "the controller chart version is the one Argo deploys, read from helm-apps.yaml" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  want=$(grep -A2 'chart: sealed-secrets$' "$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s/argocd/applications/helm-apps.yaml" | sed -n 's/.*targetRevision: *//p')
  [ -n "$want" ]
  grep -q "helm install sealed-secrets sealed-secrets .*--version $want" "$T/calls"
}

@test "the secrets are read as names and keys only, never values" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  secrets_call=$(grep "rehearsal kubectl get secrets" "$T/calls" | head -1)
  [[ "$secrets_call" == *"go-template"* ]]
  [[ "$secrets_call" != *"-o json"* ]] && [[ "$secrets_call" != *"-o yaml"* ]]
}

@test "a backup that cannot be read is not a pass, and no cluster is made" {
  STUB_RESTIC_FAILS=1 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: could not restore the keys from the newest rogueone snapshot"* ]]
  ! grep -q "kind create" "$T/calls"
}

@test "a restored keys file with no keys is not a pass" {
  STUB_KEYS='kind: List' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: the restored keys file holds no sealing keys"* ]]
  ! grep -q "kind create" "$T/calls"
}

@test "a SealedSecret that does not come back fails the rehearsal" {
  STUB_VERDICT='  n8n/b: not synced (no key could decrypt secret)\nverdict: FAIL sealed=2 decrypted=1 expected=2' STUB_VERDICT_RC=1 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"n8n/b: not synced"* ]]
  [[ "$output" == *"REHEARSAL FAIL app=sealed-secrets"* ]]
  grep -q "kind delete cluster" "$T/calls"
}

@test "--break skips the restored keys, so the controller's own new key must fail to decrypt" {
  STUB_VERDICT='verdict: FAIL sealed=2 decrypted=0 expected=2' STUB_VERDICT_RC=1 run bash "$SCRIPT" --break
  [ "$status" -eq 1 ]
  ! grep -q "apply -f .*sealed-secrets-key.backup.yaml" "$T/calls"
  [[ "$output" == *"REHEARSAL FAIL"* ]]
}

@test "a verdict that gives no answer is not a pass" {
  STUB_VERDICT='NOT A PASS: the rehearsal cluster holds no SealedSecrets' STUB_VERDICT_RC=2 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"* ]]
}

@test "a leftover rehearsal cluster stops the run before anything is made" {
  STUB_CLUSTERS=weyland-sealing-key-rehearsal run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"already exists"* ]]
  ! grep -q "restic" "$T/calls"
}

@test "an unknown argument prints usage" {
  run bash "$SCRIPT" --nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
