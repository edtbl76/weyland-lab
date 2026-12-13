#!/usr/bin/env bats
# scripts/pg-app-restore-rehearsal.sh (B273 / EMA-380, 2026-12-13) — the application-level restore rehearsal for the
# apps whose state is one database in the core Postgres dump: LiteLLM, MLflow, Keycloak. These pin its DECISIONS with
# stubs: kubectl (the restored app's facts, the Postgres sidecar's log, the live image, the cluster Secrets) and python3
# (the live app's facts). Only a clean restore whose app accepted the credential and reports the same facts as live
# (volatile counts: as the restored rows) is a pass. The real RUNs are recorded in docs/dr.md.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../pg-app-restore-rehearsal.sh"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *" exec "*) cat > "$STUB_DIR/exec-stdin"; printf '%s\n' "${STUB_RESTORED-facts: auth=ok keys=3 key_aliases=a vks=3 accepted=3 vk_access=v}";;
  *"get secret keycloak-secret"*) printf 'kc-admin-not-real\nkc-pass-not-real\n';;
  *"get secret"*) printf '%s' "${STUB_SEALED-sealed-not-real}";;
  *imageID*) printf '%s' "${STUB_IMAGE-ghcr.io/berriai/litellm@sha256:aaaa}";;
  *"status.phase"*) printf '%s' "${STUB_PHASE:-Running}";;
  *" logs "*) printf '%b' "${STUB_PGLOG-dump: weyland-all-20261212.sql.gz (2026-12-13 04:33 UTC)\nrestore errors: 0\n}";;
  *"apply -f -"*) cat >> "$STUB_DIR/applied.yaml";;
  *) cat >/dev/null 2>&1 </dev/null;;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
cat > "$STUB_DIR/live-stdin"
printf '%s\n' "${STUB_LIVE-facts: auth=ok keys=3 key_aliases=a vks=3 accepted=3 vk_access=v}"
SH
  chmod +x "$T/bin/kubectl" "$T/bin/python3"
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
  export PATH="$T/bin:$PATH" STUB_DIR="$T"
  export LITELLM_API_KEY=sk-master-not-real OJAY_FLOYD_LITELLM_KEY=sk-ojay-not-real \
    SDD_SELECTOR_LITELLM_KEY=sk-sdd-not-real DIFY_LITELLM_KEY=sk-dify-not-real
}

FP_SEALED="$(printf '%s' sealed-not-real | sha256sum | cut -c1-12)"

@test "litellm: a clean restore whose app accepts every key and matches live is REHEARSAL OK" {
  run bash "$SCRIPT" litellm
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=litellm dump=weyland-all-20261212.sql.gz keys=3"* ]]
}

@test "litellm: the master key and the virtual keys reach both checks on stdin, never the manifest or the output" {
  run bash "$SCRIPT" litellm
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(head -1 "$T/live-stdin")" = sk-master-not-real ]
  [ "$(head -1 "$T/exec-stdin")" = sk-master-not-real ]
  grep -qx sk-dify-not-real "$T/exec-stdin"
  [[ "$output" != *"not-real"* ]]
  run grep -c 'not-real' "$T/applied.yaml"
  [ "$output" = "0" ]
  grep -q 'secretKeyRef: { name: litellm-secrets, key: LITELLM_MASTER_KEY }' "$T/applied.yaml"
}

@test "the pod restores ONE database from the dump, read-only, on mother, with all traffic denied" {
  run bash "$SCRIPT" litellm
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'nodeName: mother' "$T/applied.yaml"
  grep -q 'policyTypes: \[Ingress, Egress\]' "$T/applied.yaml"
  grep -q 'path: /mnt/minio/backups' "$T/applied.yaml"
  grep -q 'mountPath: /dumps, readOnly: true' "$T/applied.yaml"
  grep -q '{ name: DB, value: litellm }' "$T/applied.yaml"
  grep -q 'image: ghcr.io/berriai/litellm@sha256:aaaa' "$T/applied.yaml"
  run grep -c 'egress:' "$T/applied.yaml"
  [ "$output" = "0" ]
}

@test "a normal run passes the sidecar EMPTY break and count statements (a space would run as a statement)" {
  run bash "$SCRIPT" litellm
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q '{ name: BREAK_SQL, value: "" }' "$T/applied.yaml"
  grep -q '{ name: COUNT_SQL, value: "" }' "$T/applied.yaml"
}

@test "restore errors are REHEARSAL FAIL restore, whatever the app says" {
  STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 3\nERROR:  relation "x" does not exist\n' \
    run bash "$SCRIPT" litellm
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL restore: 3 errors restoring the litellm database"* ]]
}

@test "no restore line from the sidecar is exit 2" {
  STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\n' run bash "$SCRIPT" litellm
  [ "$status" -eq 2 ]
  [[ "$output" == *"no restore line"* ]]
}

@test "a restored app that refuses the credential is REHEARSAL FAIL auth" {
  STUB_RESTORED='facts: auth=fail:401' run bash "$SCRIPT" litellm
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL auth: the restored litellm refused the credential (401)"* ]]
}

@test "a restored app that never starts is REHEARSAL FAIL start" {
  STUB_RESTORED='facts: start=fail' run bash "$SCRIPT" litellm
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL start"* ]]
}

@test "a fact that differs from live is REHEARSAL FAIL facts, naming both values" {
  STUB_RESTORED='facts: auth=ok keys=3 key_aliases=a vks=3 accepted=2 vk_access=v' run bash "$SCRIPT" litellm
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: accepted restored=2 live=3"* ]]
}

@test "live facts that are not auth=ok are exit 2, before any pod is created" {
  STUB_LIVE='facts: error=URLError:refused' run bash "$SCRIPT" litellm
  [ "$status" -eq 2 ]
  [ ! -s "$T/applied.yaml" ]
}

@test "litellm --break empties the key table in the restored copy; the keys are gone, so it FAILs" {
  STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\n--break: ran TRUNCATE "LiteLLM_VerificationToken" CASCADE\n' \
    STUB_RESTORED='facts: auth=ok keys=0 key_aliases=e vks=3 accepted=0 vk_access=e' run bash "$SCRIPT" litellm --break
  [ "$status" -eq 1 ]
  grep -q 'LiteLLM_VerificationToken' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL facts: keys restored=0 live=3"* ]]
}

@test "a --break statement that did not run is exit 2, never a proof" {
  STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\n--break: FAILED ERROR: relation does not exist\n' \
    STUB_RESTORED='facts: auth=ok keys=0 key_aliases=e vks=3 accepted=0 vk_access=e' run bash "$SCRIPT" litellm --break
  [ "$status" -eq 2 ]
  [[ "$output" == *"--break did not run"* ]]
}

M_LIVE='facts: auth=ok experiments=31 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok'
M_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: experiments=30 registered_models=3\n'

@test "mlflow: experiments are checked against the restored rows, so one created since the dump is not a FAIL" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=mlflow"*"chat=ok"* ]]
}

@test "mlflow: the restored app serving fewer experiments than its own rows is a FAIL" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=29 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: experiments restored=29 dump=30"* ]]
}

@test "mlflow: a dump count the check needs that is missing is exit 2, never a skipped check" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" \
    STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: registered_models=3\n' \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 2 ]
  [[ "$output" == *"no count for experiments"* ]]
}

@test "mlflow: the one egress hole is rogueone's Ollama front door, and the KEK comes from its Secret" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'cidr: 192.168.1.230/32' "$T/applied.yaml"
  grep -q 'port: 11434' "$T/applied.yaml"
  grep -q 'secretKeyRef: { name: mlflow-kek, key: MLFLOW_CRYPTO_KEK_PASSPHRASE }' "$T/applied.yaml"
  [ ! -s "$T/live-stdin" ]   # MLflow takes no credential
  # offline, LiteLLM's (imported by MLflow) failed price-list fetch deadlocks the import: the bundled copy is used
  grep -q "{ name: LITELLM_LOCAL_MODEL_COST_MAP, value: 'True' }" "$T/applied.yaml"
  grep -q 'limits: { memory: 8Gi }' "$T/applied.yaml"   # live's limit: a 3 GiB cap killed the server on its first chat
}

@test "mlflow --break swaps in a wrong KEK: the gateway cannot decrypt, so the chat fails and so does the rehearsal" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=fail:400' \
    run bash "$SCRIPT" mlflow --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: chat restored=fail:400 live=ok"* ]]
  run grep -c 'mlflow-kek' "$T/applied.yaml"
  [ "$output" = "0" ]
}

K_OK="facts: auth=ok realms=2 realm_names=r users=2 clients=24 client_ids=c confidential=8 client_secrets=s secret_grafana=${FP_SEALED} secret_open-webui=${FP_SEALED}"

@test "keycloak: admin credentials come from the cluster Secret on stdin; restored secrets equal the sealed ones" {
  STUB_IMAGE='quay.io/keycloak/keycloak@sha256:cccc' STUB_LIVE="$K_OK" STUB_RESTORED="$K_OK" run bash "$SCRIPT" keycloak
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=keycloak"* ]]
  [ "$(head -1 "$T/exec-stdin")" = kc-admin-not-real ]
  [ "$(sed -n 2p "$T/live-stdin")" = kc-pass-not-real ]
  [[ "$output" != *"not-real"* ]]
  run grep -c 'not-real\|KC_BOOTSTRAP' "$T/applied.yaml"
  [ "$output" = "0" ]   # the restored Keycloak gets NO bootstrap admin: only the restored rows can sign it in
}

@test "keycloak: a restored client secret that differs from its sealed Secret is a FAIL even when live agrees" {
  K_DRIFT="facts: auth=ok realms=2 realm_names=r users=2 clients=24 client_ids=c confidential=8 client_secrets=s secret_grafana=000000000000 secret_open-webui=${FP_SEALED}"
  STUB_IMAGE='quay.io/keycloak/keycloak@sha256:cccc' STUB_LIVE="$K_DRIFT" STUB_RESTORED="$K_DRIFT" run bash "$SCRIPT" keycloak
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL sealed: the restored grafana client secret does not match its sealed Secret"* ]]
}

@test "keycloak --break empties the credential table: the admin sign-in is refused" {
  STUB_IMAGE='quay.io/keycloak/keycloak@sha256:cccc' STUB_LIVE="$K_OK" STUB_RESTORED='facts: auth=fail:401' \
    STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\n--break: ran TRUNCATE credential CASCADE\n' \
    run bash "$SCRIPT" keycloak --break
  [ "$status" -eq 1 ]
  grep -q 'TRUNCATE credential CASCADE' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL auth"* ]]
}

@test "an unknown app or argument is a usage error, exit 2" {
  run bash "$SCRIPT" postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
  run bash "$SCRIPT" litellm --nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
