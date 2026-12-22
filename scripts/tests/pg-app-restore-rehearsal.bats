#!/usr/bin/env bats
# scripts/pg-app-restore-rehearsal.sh (B273 / EMA-380, 2026-12-13) — the application-level restore rehearsal for the
# apps whose state is one database in the core Postgres dump: LiteLLM, MLflow, Keycloak, Unleash, GlitchTip, Langfuse,
# Superset. These pin its DECISIONS with stubs: kubectl (the restored app's facts, the Postgres sidecar's log, the live
# image, the cluster Secrets) and python3 (the live app's facts). Only a clean restore whose app accepted the credential
# and reports the same facts as live (volatile counts, and the apps rogueone cannot ask live: as the restored rows) is
# a pass. The real RUNs are recorded in docs/dr.md.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../pg-app-restore-rehearsal.sh"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *"exec -i deploy/nessie"*) cat > "$STUB_DIR/live-at-stdin"; echo "$*" > "$STUB_DIR/live-at-args"; printf '%s\n' "${STUB_LIVE_AT-facts: auth=ok in_history=yes tables=127 table_keys=k}";;
  *" exec "*) cat > "$STUB_DIR/exec-stdin"; n=$(cat "$STUB_DIR/polls" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_DIR/polls"
      if [ -n "${STUB_FIRST:-}" ] && [ "$n" = 0 ]; then printf '%s\n' "$STUB_FIRST"; exit 0; fi
      printf '%s\n' "${STUB_RESTORED-facts: auth=ok keys=3 key_aliases=a vks=3 accepted=3 vk_access=v}";;
  *"get secret keycloak-secret"*) printf 'kc-admin-not-real\nkc-pass-not-real\n';;
  *"get secret unleash-secret"*) printf '%s' "${STUB_UNLEASH-*:*.unleash-admin-not-real}";;
  *"get secret dagster-sentry"*) printf 'http://dsnkey1notreal@glitchtip.weyland.svc.cluster.local:8000/2';;
  *"get secret tool-server-sentry"*) printf 'http://dsnkey2notreal@glitchtip.weyland.svc.cluster.local:8000/1';;
  *"create secret"*) cat > "$STUB_DIR/run-secret"; echo "$*" > "$STUB_DIR/run-secret-args";;
  *"get secret minio-creds"*) printf 'root-user-not-real\nroot-pass-not-real\n';;
  *"get secret datahub-auth-secrets"*) printf '%s' 'dh-system-secret-not-real';;
  *"get secret lakefs-creds"*) printf 'AKIA-lakefs-not-real\nlakefs-secret-not-real\n';;
  *"get pv"*) printf '%s' "${STUB_PV-/var/lib/rancher/k3s/storage/pvc-1_data-mesh_data-mesh-backup}";;
  *"get svc minio-replica"*) printf '%s' "${STUB_REPLICA_IP-10.43.134.157}";;
  *"get secret"*) printf '%s' "${STUB_SEALED-sealed-not-real}";;
  *imageID*) printf '%s' "${STUB_IMAGE-ghcr.io/berriai/litellm@sha256:aaaa}";;
  *"status.phase"*) printf '%s' "${STUB_PHASE:-Running}";;
  *'restore-indices")].state.terminated.exitCode'*) printf '%s' "${STUB_RI_EXIT-0}";;
  *"exitCode"*) printf '%s' "${STUB_FAILED_CONTAINERS-}";;
  *" logs "*" -c clickhouse-restore"*) printf '%b' "${STUB_CHLOG-clickhouse: backup=20261221T234200Z traces=30062 observations=74787\n}";;
  *" logs "*" -c restore-indices"*) printf 'ERROR c.l.d.u.restoreindices.SendMAEStep - Error iterating futures\n';;
  *" logs "*" -c system-update"*) printf 'ERROR c.l.d.u.UpgradeCli - SystemUpdateBlocking failed: could not reach kafka\n';;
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
    SDD_SELECTOR_LITELLM_KEY=sk-sdd-not-real DIFY_LITELLM_KEY=sk-dify-not-real \
    LANGFUSE_PUBLIC_KEY=pk-lf-a-not-real LANGFUSE_SECRET_KEY=sk-lf-a-not-real \
    LANGFUSE_DIFY_PUBLIC_KEY=pk-lf-b-not-real LANGFUSE_DIFY_SECRET_KEY=sk-lf-b-not-real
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

@test "the restore errors the sidecar names are shown (psql prefixes them with the file and line)" {
  STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 2\npsql:/pgdata/db.sql:77: ERROR:  role "x" does not exist\n' \
    run bash "$SCRIPT" litellm
  [ "$status" -eq 1 ]
  [[ "$output" == *'psql:/pgdata/db.sql:77: ERROR:  role "x" does not exist'* ]]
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

M_LIVE='facts: auth=ok experiments=31 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok artifact_experiments=4 artifacts_read=4 artifact_files=a'
M_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: experiments=30 registered_models=3\n'

@test "mlflow: experiments are checked against the restored rows, so one created since the dump is not a FAIL" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok artifact_experiments=4 artifacts_read=4 artifact_files=a' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=mlflow"*"chat=ok"* ]]
}

@test "mlflow: the restored app serving fewer experiments than its own rows is a FAIL" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=29 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok artifact_experiments=4 artifacts_read=4 artifact_files=a' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: experiments restored=29 dump=30"* ]]
}

@test "mlflow: a dump count the check needs that is missing is exit 2, never a skipped check" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" \
    STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: registered_models=3\n' \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok artifact_experiments=4 artifacts_read=4 artifact_files=a' \
    run bash "$SCRIPT" mlflow
  [ "$status" -eq 2 ]
  [[ "$output" == *"no count for experiments"* ]]
}

@test "mlflow: the one egress hole is rogueone's Ollama front door, and the KEK comes from its Secret" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok artifact_experiments=4 artifacts_read=4 artifact_files=a' \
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
    STUB_RESTORED='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=fail:400 artifact_experiments=4 artifacts_read=4 artifact_files=a' \
    run bash "$SCRIPT" mlflow --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: chat restored=fail:400 live=ok"* ]]
  run grep -c 'mlflow-kek' "$T/applied.yaml"
  [ "$output" = "0" ]
}

M_ART='facts: auth=ok experiments=30 registered_models=3 endpoints=18 endpoint_names=n secrets=11 secret_names=s chat=ok'

@test "mlflow: artifacts come from the NVMe backup mirror, served read-only by rclone behind this run's key" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED="${M_ART} artifact_experiments=4 artifacts_read=4 artifact_files=a" STUB_PV='/var/lib/rancher/k3s/storage/pvc-7_minio_minio-backup' run bash "$SCRIPT" mlflow
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q -- '--artifacts-destination s3://mlflow/' "$T/applied.yaml"
  grep -q 'image: rclone/rclone:1.76.1@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134' "$T/applied.yaml"
  grep -q 'path: /var/lib/rancher/k3s/storage/pvc-7_minio_minio-backup/minio, type: Directory' "$T/applied.yaml"
  grep -q '{ name: mirror, mountPath: /mirror, readOnly: true }' "$T/applied.yaml"
  grep -q "{ name: MLFLOW_S3_ENDPOINT_URL, value: 'http://127.0.0.1:9000' }" "$T/applied.yaml"
  grep -q 'AWS_SECRET_ACCESS_KEY, valueFrom: { secretKeyRef: { name: pg-app-restore-rehearsal, key: password } }' "$T/applied.yaml"
  grep -q '^[0-9a-f]\{48\}$' "$T/run-secret"
  run grep -c 'root-pass-not-real' "$T/applied.yaml"
  [ "$output" = 0 ]
}

@test "mlflow: an artifact the restored server lists but cannot read is a FAIL" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED="${M_ART} artifact_experiments=4 artifacts_read=3 artifact_files=a" run bash "$SCRIPT" mlflow
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: artifacts_read restored=3 live=4"* ]]
}

@test "mlflow --break-objects serves an empty mlflow bucket: no artifact reads back, and the KEK stays real" {
  STUB_IMAGE='registry.weyland.lab/weyland-mlflow@sha256:bbbb' STUB_LIVE="$M_LIVE" STUB_PGLOG="$M_LOG" \
    STUB_RESTORED="${M_ART} artifact_experiments=0 artifacts_read=0 artifact_files=e" run bash "$SCRIPT" mlflow --break-objects
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: artifact_experiments restored=0 live=4"* ]]
  grep -q '{ name: mirror, emptyDir: {} }' "$T/applied.yaml"
  grep -qF "args: ['mkdir -p /mirror/mlflow && exec rclone serve s3 " "$T/applied.yaml"
  grep -q 'secretKeyRef: { name: mlflow-kek, key: MLFLOW_CRYPTO_KEK_PASSPHRASE }' "$T/applied.yaml"
}

@test "--break-objects is MLflow's and Langfuse's alone" {
  run bash "$SCRIPT" litellm --break-objects
  [ "$status" -eq 2 ]
  [[ "$output" == *usage* ]]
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

# ── apps compared with the dump, not live (their live API sits behind Keycloak sign-in, or no agent holds a credential)
U_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: projects=1 features=2 ship_flag=on\n'
U_OK='facts: auth=ok projects=1 features=2 ship_flag=on flag_states=f'

@test "unleash: no live read; the admin token comes from its Secret on stdin; counts and the deploy gate match the dump" {
  STUB_IMAGE='unleashorg/unleash-server@sha256:dddd' STUB_PGLOG="$U_LOG" STUB_RESTORED="$U_OK" run bash "$SCRIPT" unleash
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=unleash"*"ship_flag=on"* ]]
  [ ! -e "$T/live-stdin" ]   # nothing is asked of live, and the output says so
  [[ "$output" == *"live:     not asked (compared with the restored rows)"* ]]
  [ "$(head -1 "$T/exec-stdin")" = '*:*.unleash-admin-not-real' ]
  [[ "$output" != *"not-real"* ]]
  run grep -c 'not-real\|INIT_ADMIN_API_TOKENS' "$T/applied.yaml"
  [ "$output" = "0" ]   # the restored Unleash is NOT seeded with the token: only the restored rows can accept it
}

@test "unleash: a deploy gate that differs from the dump is a FAIL" {
  STUB_IMAGE='unleashorg/unleash-server@sha256:dddd' STUB_PGLOG="$U_LOG" \
    STUB_RESTORED='facts: auth=ok projects=1 features=2 ship_flag=absent flag_states=f' run bash "$SCRIPT" unleash
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: ship_flag restored=absent dump=on"* ]]
}

@test "a dump that holds none of a counted thing is exit 2: a match on zero proves nothing" {
  STUB_IMAGE='unleashorg/unleash-server@sha256:dddd' \
    STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: projects=1 features=0 ship_flag=on\n' \
    STUB_RESTORED='facts: auth=ok projects=1 features=0 ship_flag=on flag_states=f' run bash "$SCRIPT" unleash
  [ "$status" -eq 2 ]
  [[ "$output" == *"the dump holds no features"* ]]
}

@test "unleash --break empties the token table: the admin token is refused" {
  STUB_IMAGE='unleashorg/unleash-server@sha256:dddd' STUB_RESTORED='facts: auth=fail:401' \
    STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: projects=1 features=2 ship_flag=on\n--break: ran TRUNCATE api_tokens CASCADE\n' \
    run bash "$SCRIPT" unleash --break
  [ "$status" -eq 1 ]
  grep -q 'TRUNCATE api_tokens CASCADE' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL auth"* ]]
}

G_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\n'

@test "glitchtip: both apps' real DSNs come from their Secrets on stdin and both are accepted; Valkey rides along" {
  STUB_IMAGE='glitchtip/glitchtip@sha256:eeee' STUB_PGLOG="$G_LOG" STUB_RESTORED='facts: auth=ok dsns=2 accepted=2' \
    run bash "$SCRIPT" glitchtip
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=glitchtip"*"accepted=2"* ]]
  grep -qx 'http://dsnkey1notreal@glitchtip.weyland.svc.cluster.local:8000/2' "$T/exec-stdin"
  grep -qx 'http://dsnkey2notreal@glitchtip.weyland.svc.cluster.local:8000/1' "$T/exec-stdin"
  [[ "$output" != *"notreal"* ]]
  grep -q 'name: valkey' "$T/applied.yaml"
  grep -q 'secretKeyRef: { name: glitchtip-secret, key: SECRET_KEY }' "$T/applied.yaml"
}

@test "glitchtip: a DSN the restored app refuses is a FAIL naming both counts" {
  STUB_IMAGE='glitchtip/glitchtip@sha256:eeee' STUB_PGLOG="$G_LOG" STUB_RESTORED='facts: auth=ok dsns=2 accepted=1' \
    run bash "$SCRIPT" glitchtip
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: accepted=1 of dsns=2"* ]]
}

@test "glitchtip --break empties the DSN key table" {
  STUB_IMAGE='glitchtip/glitchtip@sha256:eeee' STUB_RESTORED='facts: auth=ok dsns=2 accepted=0' \
    STUB_PGLOG="${G_LOG}--break: ran TRUNCATE projects_projectkey CASCADE\n" run bash "$SCRIPT" glitchtip --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: accepted=0 of dsns=2"* ]]
}

L_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: projects=2 prompt_names=280 prompt_versions=288 llm_connections=1\n'
L_OK='facts: auth=ok keypairs=2 accepted=2 projects=2 prompt_names=280 prompt_versions=288 llm_connections=1 traces=30062'

@test "langfuse: both key pairs from scripts/.env on stdin; ClickHouse restored, Valkey empty; the live salt and key" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" run bash "$SCRIPT" langfuse
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=langfuse"*"prompt_versions=288"* ]]
  [ "$(sed -n 1p "$T/exec-stdin")" = pk-lf-a-not-real ]
  [ "$(sed -n 4p "$T/exec-stdin")" = sk-lf-b-not-real ]
  [[ "$output" != *"not-real"* ]]
  grep -q 'name: clickhouse' "$T/applied.yaml"
  # Langfuse will not start without a ClickHouse password (first run, 2026-12-13): the same literal on every side
  # (the ClickHouse sidecar, the app and, since B272, the restore step)
  run grep -c "{ name: CLICKHOUSE_PASSWORD, value: rehearsal-clickhouse }" "$T/applied.yaml"
  [ "$output" = "3" ]
  grep -q 'name: valkey' "$T/applied.yaml"
  grep -q 'secretRef: { name: langfuse-secret }' "$T/applied.yaml"   # SALT hashes the API keys; ENCRYPTION_KEY
  grep -q "{ name: DATABASE_URL, value: 'postgresql://postgres:trust@127.0.0.1:5432/langfuse' }" "$T/applied.yaml"
}

@test "langfuse: ClickHouse is restored from the newest backup in the timberback replica, and its traces are served (B272)" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" run bash "$SCRIPT" langfuse
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"clickhouse: backup=20261221T234200Z traces=30062"* ]]
  [[ "$output" == *"REHEARSAL OK app=langfuse"*"traces=30062"* ]]
  [[ "$output" != *"not-real"* ]]
  # the restore step: an init container after the ClickHouse sidecar and before the app, in ClickHouse's own image
  grep -q 'name: clickhouse-restore' "$T/applied.yaml"
  grep -q 'command: \[sh, /rehearsal/clickhouse-restore.sh\]' "$T/applied.yaml"
  grep -q "{ name: S3_ENDPOINT, value: 'http://10.43.134.157:9000' }" "$T/applied.yaml"
  grep -q '{ name: BREAK_TRACES, value: "0" }' "$T/applied.yaml"
  ! grep -q 'CLICKHOUSE_DB' "$T/applied.yaml"   # the image's start-up database restart would race the restore
  # the one egress hole: the replica's MinIO, behind its root credential in this run's Secret
  grep -q 'podSelector: { matchLabels: { app: minio-replica } }' "$T/applied.yaml"
  grep -q 'root-user-not-real' "$T/run-secret"
  run grep -c 'not-real' "$T/applied.yaml"
  [ "$output" = "0" ]
}

@test "langfuse: the throwaway ClickHouse is the image the repo deploys, read from its manifest" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" run bash "$SCRIPT" langfuse
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  M="$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s/data-mesh/clickhouse.yaml"
  want="$(sed -n 's/^ *image: *\(clickhouse\/clickhouse-server:[^ ]*\).*/\1/p' "$M")"
  [ -n "$want" ]
  run grep -c "image: ${want}" "$T/applied.yaml"
  [ "$output" = "2" ]   # the sidecar and the restore step
}

@test "langfuse: CLICKHOUSE_IMAGE tries a ClickHouse before it is deployed, and the run says so" {
  CLICKHOUSE_IMAGE='clickhouse/clickhouse-server:26.8.59.11@sha256:f6360d71' STUB_IMAGE='langfuse/langfuse@sha256:ffff' \
    STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" run bash "$SCRIPT" langfuse
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"clickhouse image: clickhouse/clickhouse-server:26.8.59.11@sha256:f6360d71 (CLICKHOUSE_IMAGE, not the deployed one)"* ]]
  run grep -c "image: clickhouse/clickhouse-server:26.8.59.11@sha256:f6360d71" "$T/applied.yaml"
  [ "$output" = "2" ]
}

@test "langfuse: a ClickHouse manifest with no readable image is exit 2, never a guess" {
  mkdir -p "$T/repo/scripts" "$T/repo/nodes/mother/lab/weyland-platform/k8s/data-mesh"
  cp -r "$(cd "$BATS_TEST_DIRNAME/.." && pwd)/." "$T/repo/scripts/"   # the scripts and their libs, in a repo whose ClickHouse manifest names no image
  printf 'kind: Deployment\n' > "$T/repo/nodes/mother/lab/weyland-platform/k8s/data-mesh/clickhouse.yaml"
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" run bash "$T/repo/scripts/pg-app-restore-rehearsal.sh" langfuse
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not read the ClickHouse image from"*"clickhouse.yaml"* ]]
}

@test "APP_IMAGE and APP_EXTRA_ENV try an app release before it is deployed, and the run says so (B272)" {
  APP_IMAGE='langfuse/langfuse:4.82.0@sha256:e7fc2b17' APP_EXTRA_ENV='LANGFUSE_MIGRATION_V4_WRITE_MODE=legacy LANGFUSE_X=a_b-1' \
    STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" run bash "$SCRIPT" langfuse
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"app image: langfuse/langfuse:4.82.0@sha256:e7fc2b17 (APP_IMAGE, not the live one)"* ]]
  [[ "$output" == *"app extra env: LANGFUSE_MIGRATION_V4_WRITE_MODE=legacy LANGFUSE_X=a_b-1 (APP_EXTRA_ENV)"* ]]
  [[ "$output" == *"REHEARSAL OK app=langfuse"*"image=sha256:e7fc2b17"* ]]
  grep -q 'image: langfuse/langfuse:4.82.0@sha256:e7fc2b17' "$T/applied.yaml"
  grep -q "{ name: LANGFUSE_MIGRATION_V4_WRITE_MODE, value: 'legacy' }" "$T/applied.yaml"
  grep -q "{ name: LANGFUSE_X, value: 'a_b-1' }" "$T/applied.yaml"
}

@test "an APP_IMAGE with no digest, or an APP_EXTRA_ENV word that is not KEY=value, is exit 2" {
  APP_IMAGE='langfuse/langfuse:4.82.0' STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" \
    run bash "$SCRIPT" langfuse
  [ "$status" -eq 2 ]
  [[ "$output" == *"APP_IMAGE must be pinned by digest"* ]]
  APP_EXTRA_ENV="A=1 b'c=2" STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" \
    run bash "$SCRIPT" langfuse
  [ "$status" -eq 2 ]
  [[ "$output" == *"APP_EXTRA_ENV words must be KEY=value"* ]]
}

@test "langfuse: traces served that differ from the restored ClickHouse are a FAIL" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="${L_OK% traces=*} traces=30000" \
    run bash "$SCRIPT" langfuse
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: traces restored=30000 dump=30062"* ]]
}

@test "langfuse: a ClickHouse restore that failed is REHEARSAL FAIL restore, naming its reason" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" \
    STUB_CHLOG='clickhouse: error=no complete backup under langfuse/clickhouse-backup in the replica\n' run bash "$SCRIPT" langfuse
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL restore: clickhouse: no complete backup under langfuse/clickhouse-backup in the replica"* ]]
}

@test "langfuse: no line from the ClickHouse restore step is exit 2, never a pass" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="$L_OK" STUB_CHLOG='' run bash "$SCRIPT" langfuse
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: no line from the ClickHouse restore step"* ]]
}

@test "langfuse --break-objects empties the restored traces after counting them: the API serves 0, so it FAILs" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="${L_OK% traces=*} traces=0" \
    STUB_CHLOG='clickhouse: backup=20261221T234200Z traces=30062 observations=74787\n--break-objects: ran (langfuse.traces truncated)\n' \
    run bash "$SCRIPT" langfuse --break-objects
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: traces restored=0 dump=30062"* ]]
  grep -q '{ name: BREAK_TRACES, value: "1" }' "$T/applied.yaml"
}

@test "langfuse --break-objects that did not run is exit 2, never a proof" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" STUB_RESTORED="${L_OK% traces=*} traces=0" \
    run bash "$SCRIPT" langfuse --break-objects
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: --break-objects did not run"* ]]
}

@test "langfuse: prompts served that differ from the restored rows are a FAIL" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="$L_LOG" \
    STUB_RESTORED='facts: auth=ok keypairs=2 accepted=2 projects=2 prompt_names=280 prompt_versions=200 llm_connections=1' \
    run bash "$SCRIPT" langfuse
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: prompt_versions restored=200 dump=288"* ]]
}

@test "langfuse --break empties the API key table: no key pair is accepted" {
  STUB_IMAGE='langfuse/langfuse@sha256:ffff' STUB_PGLOG="${L_LOG}--break: ran TRUNCATE api_keys CASCADE\n" \
    STUB_RESTORED='facts: auth=ok keypairs=2 accepted=0 projects=0 prompt_names=0 prompt_versions=0 llm_connections=0' \
    run bash "$SCRIPT" langfuse --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts:"* ]]
}

S_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: dashboards=14 charts=61 datasets=132 databases=15\n'
S_OK='facts: auth=ok dashboards=14 charts=61 datasets=132 databases=15 databases_readable=15'

@test "superset: runs in data-mesh as a rehearsal-only admin whose password is a per-run Secret, never in the manifest" {
  STUB_IMAGE='registry.weyland.lab/weyland-superset@sha256:9999' STUB_PGLOG="$S_LOG" STUB_RESTORED="$S_OK" \
    run bash "$SCRIPT" superset
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=superset"*"databases_readable=15"* ]]
  grep -q 'namespace: data-mesh' "$T/applied.yaml"
  [ "$(head -1 "$T/exec-stdin")" = rehearsal-admin ]
  pw="$(sed -n 2p "$T/exec-stdin")"
  [ "${#pw}" -ge 24 ]
  [ "$(cat "$T/run-secret")" = "$pw" ]          # the Secret got it on stdin
  run grep -c -- "$pw" "$T/applied.yaml"
  [ "$output" = "0" ]
  run grep -c -- "$pw" "$T/run-secret-args"
  [ "$output" = "0" ]                           # nor on the kubectl command line
  grep -q 'SUPERSET_CONFIG_PATH' "$T/applied.yaml"
  grep -q '{ name: DB_HOST, value: 127.0.0.1 }' "$T/applied.yaml"   # the rehearsal config builds its URL from DB_*
  grep -q '{ name: DB_USER, value: postgres }' "$T/applied.yaml"
}

@test "superset --break swaps in a wrong secret key: saved connections cannot be read back, so it FAILs" {
  STUB_IMAGE='registry.weyland.lab/weyland-superset@sha256:9999' STUB_PGLOG="$S_LOG" \
    STUB_RESTORED='facts: auth=ok dashboards=14 charts=61 datasets=132 databases=15 databases_readable=1' \
    run bash "$SCRIPT" superset --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: databases_readable=1 of databases=15"* ]]
  grep -q "{ name: SUPERSET_SECRET_KEY, value: rehearsal-wrong-key }" "$T/applied.yaml"
}

LD_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\nprep: ran\ncounts: projects=1 spaces=1 charts=21 dashboards=5\n'
LD_OK='facts: auth=ok projects=1 warehouses_readable=1 spaces=1 charts=21 dashboards=5'

@test "lightdash: a token made for this run is added to the restored copy only; content matches the dump" {
  STUB_IMAGE='lightdash/lightdash@sha256:7777' STUB_PGLOG="$LD_LOG" STUB_RESTORED="$LD_OK" run bash "$SCRIPT" lightdash
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=lightdash"*"charts=21"* ]]
  grep -q 'namespace: data-mesh' "$T/applied.yaml"
  tok="$(head -1 "$T/exec-stdin")"
  [ "${#tok}" -ge 24 ]
  [ "$(cat "$T/run-secret")" = "$tok" ]
  run grep -c -- "$tok" "$T/applied.yaml"
  [ "$output" = "0" ]
  grep -q 'REHEARSAL_TOKEN, valueFrom: { secretKeyRef: { name: pg-app-restore-rehearsal, key: password } }' "$T/applied.yaml"
  grep -q 'personal_access_tokens' "$T/applied.yaml"
  grep -q "{ name: SCHEDULER_ENABLED, value: 'false' }" "$T/applied.yaml"
}

@test "lightdash: a token statement that did not run is exit 2, never a pass" {
  STUB_IMAGE='lightdash/lightdash@sha256:7777' STUB_RESTORED="$LD_OK" \
    STUB_PGLOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\nprep: FAILED ERROR: column does not exist\n' \
    run bash "$SCRIPT" lightdash
  [ "$status" -eq 2 ]
  [[ "$output" == *"the rehearsal token was not added"* ]]
}

@test "lightdash --break swaps in a wrong LIGHTDASH_SECRET: the warehouse connection cannot be read, so it FAILs" {
  STUB_IMAGE='lightdash/lightdash@sha256:7777' STUB_PGLOG="$LD_LOG" \
    STUB_RESTORED='facts: auth=ok projects=1 warehouses_readable=0 spaces=1 charts=21 dashboards=5' \
    run bash "$SCRIPT" lightdash --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: warehouses_readable=0 of projects=1"* ]]
  grep -q '{ name: LIGHTDASH_SECRET, value: rehearsal-wrong-secret }' "$T/applied.yaml"
}

W_LOG='dump: weyland-all-20261212.sql.gz (x)\nrestore errors: 0\ncounts: latest_run=57 leaderboard_models=4\n'
W_OK='facts: auth=ok search_limit=5 search_hits=5 search_sources=s latest_run=57 leaderboard_models=4'

@test "weyland: the tool server searches the restored chunks and serves the eval history of the dump" {
  STUB_IMAGE='registry.weyland.lab/weyland-tool-server@sha256:8888' STUB_PGLOG="$W_LOG" STUB_RESTORED="$W_OK" \
    run bash "$SCRIPT" weyland
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=weyland"*"search_hits=5"* ]]
  grep -q "{ name: WEYLAND_DB_HOST, value: 127.0.0.1 }" "$T/applied.yaml"
  grep -q '{ name: DB, value: weyland }' "$T/applied.yaml"
  [ ! -s "$T/exec-stdin" ]   # no credential: the tool server has no auth
  # its tables need the `vector` extension: postgres:17-alpine has none (13 restore errors, first run 2026-12-13), so
  # the sidecar is live's own image (Debian: postgres is uid 999)
  grep -q 'image: pgvector/pgvector:0.8.2-pg16@sha256:00ba258a66dac104fd5171074a0084462a64a1369d8513f3d0a634e2f24d15bc' "$T/applied.yaml"
  grep -q 'runAsUser: 999, runAsGroup: 999' "$T/applied.yaml"
  # the tool server will not start without NEO4J_PASSWORD (first run, 2026-12-13); live's ref, Neo4j unreachable
  grep -q 'NEO4J_PASSWORD, valueFrom: { secretKeyRef: { name: neo4j-secret, key: password } }' "$T/applied.yaml"
  # nor without connecting to Weaviate at start (second run): an empty one beside it, on 8081 (the app has 8080)
  grep -q 'image: semitechnologies/weaviate:1.38.0-rc.1@sha256:47ce6a83f3bd1bc39b8baa7e06c42b57f6589a21400a33b482194bd5123c02a5' "$T/applied.yaml"
  grep -q "{ name: WEAVIATE_PORT, value: '8081' }" "$T/applied.yaml"
  # bound to 127.0.0.1, so its probe runs inside it: an httpGet probe goes to the pod IP and never passed (Pending)
  grep -q 'command: \[wget, -q, -O, /dev/null, http://127.0.0.1:8081/v1/.well-known/ready\]' "$T/applied.yaml"
}

@test "weyland --break empties the chunks: the search finds nothing, so it FAILs" {
  STUB_IMAGE='registry.weyland.lab/weyland-tool-server@sha256:8888' STUB_PGLOG="${W_LOG}--break: ran TRUNCATE rag_chunks CASCADE\n" \
    STUB_RESTORED='facts: auth=ok search_limit=5 search_hits=0 search_sources=e latest_run=57 leaderboard_models=4' \
    run bash "$SCRIPT" weyland --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: search_hits=0 of search_limit=5"* ]]
}

NESSIE_ROOT=2e1cfa82b035c26cbbbdae632cea070514eb8b773f616aaeaf668e2f0be8f10d
N_LOG='dump: nessie-20261213.dump (x)\nrestore errors: 0\n'
N_OK='facts: auth=ok main_hash=abc123 tables=127 table_keys=k tables_loaded=127 manifests_present=127'

@test "nessie: the -Fc dump from data-mesh-backup, objects from the timberback replica; live main holds the commit" {
  STUB_IMAGE='ghcr.io/projectnessie/nessie@sha256:5555' STUB_PGLOG="$N_LOG" STUB_RESTORED="$N_OK" run bash "$SCRIPT" nessie
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=nessie"*"manifests_present=127"* ]]
  grep -q 'namespace: data-mesh' "$T/applied.yaml"
  grep -q 'path: /var/lib/rancher/k3s/storage/pvc-1_data-mesh_data-mesh-backup' "$T/applied.yaml"
  grep -q '{ name: DUMP_FORMAT, value: custom }' "$T/applied.yaml"
  # the one egress hole: the replica's MinIO, port 9000 (no DNS: its ClusterIP is written in)
  grep -q 'namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: minio } }' "$T/applied.yaml"
  grep -q 'podSelector: { matchLabels: { app: minio-replica } }' "$T/applied.yaml"
  grep -q "NESSIE_CATALOG_SERVICE_S3_DEFAULT_OPTIONS_ENDPOINT, value: 'http://10.43.134.157:9000/'" "$T/applied.yaml"
  # the replica's root credential: a Secret made for this run (stdin), and the checker's stdin; never the manifest
  grep -q 'root-user-not-real' "$T/run-secret"
  run grep -c 'not-real' "$T/applied.yaml"
  [ "$output" = "0" ]
  [ "$(sed -n 1p "$T/exec-stdin")" = root-user-not-real ]
  [ "$(sed -n 3p "$T/exec-stdin")" = 'http://10.43.134.157:9000' ]
  grep -q -- '--at abc123' "$T/live-at-args"   # live is asked about the restored commit, from inside its own pod
}

@test "nessie: a restored commit live main does not hold is a FAIL" {
  STUB_IMAGE='ghcr.io/projectnessie/nessie@sha256:5555' STUB_PGLOG="$N_LOG" STUB_RESTORED="$N_OK" \
    STUB_LIVE_AT='facts: auth=ok in_history=no' run bash "$SCRIPT" nessie
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL history: live main does not hold the restored commit abc123"* ]]
}

@test "nessie: tables at that commit that differ from live are a FAIL" {
  STUB_IMAGE='ghcr.io/projectnessie/nessie@sha256:5555' STUB_PGLOG="$N_LOG" STUB_RESTORED="$N_OK" \
    STUB_LIVE_AT='facts: auth=ok in_history=yes tables=126 table_keys=k' run bash "$SCRIPT" nessie
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: tables restored=127 live=126"* ]]
}

@test "nessie: a manifest list missing from the replica is a FAIL" {
  STUB_IMAGE='ghcr.io/projectnessie/nessie@sha256:5555' STUB_PGLOG="$N_LOG" \
    STUB_RESTORED='facts: auth=ok main_hash=abc123 tables=127 table_keys=k tables_loaded=127 manifests_present=120' \
    run bash "$SCRIPT" nessie
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: manifests_present=120 of tables=127"* ]]
}

@test "nessie --break empties its version store: its main is Nessie's empty root commit, a FAIL" {
  STUB_IMAGE='ghcr.io/projectnessie/nessie@sha256:5555' STUB_PGLOG="${N_LOG}--break: ran TRUNCATE objs2, refs2\n" \
    STUB_RESTORED="facts: auth=ok main_hash=${NESSIE_ROOT} tables=0 table_keys=e tables_loaded=0 manifests_present=0" \
    STUB_LIVE_AT='facts: auth=ok in_history=yes tables=0 table_keys=e' run bash "$SCRIPT" nessie --break
  # observed 2026-12-14: an emptied store starts on Nessie's root commit, which begins EVERY branch's history, so live
  # answers in_history=yes (0 tables). The root is refused by name, before live is asked.
  [ "$status" -eq 1 ]
  grep -q 'TRUNCATE objs2, refs2' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL history: the restored main is Nessie's empty root commit"* ]]
  [ ! -f "$T/live-at-args" ]
}

LK_OK='facts: auth=ok repos=3 repo_names=r branches=3 branch_names=b objects_readable=3'

@test "lakefs: the real key from lakefs-creds, live via its NodePort; one object per repo read back from the replica" {
  STUB_IMAGE='treeverse/lakefs@sha256:6666' STUB_PGLOG='dump: lakefs-20261213.dump (x)\nrestore errors: 0\n' \
    STUB_LIVE="$LK_OK" STUB_RESTORED="$LK_OK" run bash "$SCRIPT" lakefs
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=lakefs"*"objects_readable=3"* ]]
  [ "$(head -1 "$T/live-stdin")" = AKIA-lakefs-not-real ]
  [ "$(head -1 "$T/exec-stdin")" = AKIA-lakefs-not-real ]
  grep -q 'LAKEFS_AUTH_ENCRYPT_SECRET_KEY, valueFrom: { secretKeyRef: { name: lakefs-secret, key: encrypt-key } }' "$T/applied.yaml"
  grep -q "LAKEFS_BLOCKSTORE_S3_ENDPOINT, value: 'http://10.43.134.157:9000'" "$T/applied.yaml"
  run grep -c 'not-real' "$T/applied.yaml"
  [ "$output" = "0" ]
}

@test "lakefs --break swaps in a wrong encryption key: the stored key cannot be decrypted, so it is refused" {
  STUB_IMAGE='treeverse/lakefs@sha256:6666' STUB_PGLOG='dump: lakefs-20261213.dump (x)\nrestore errors: 0\n' \
    STUB_LIVE="$LK_OK" STUB_RESTORED='facts: auth=fail:401' run bash "$SCRIPT" lakefs --break
  [ "$status" -eq 1 ]
  grep -q '{ name: LAKEFS_AUTH_ENCRYPT_SECRET_KEY, value: rehearsal-wrong-key }' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL auth"* ]]
}

DH_LOG='dump: weyland-all-20261214.sql.gz (x)\nrestore errors: 0\ncounts: n_dataset=13286 n_chart=7656 n_schemaField=3858 n_glossaryTerm=618 n_container=166 n_tag=81 n_dashboard=72 n_application=30 n_glossaryNode=25 n_dataJob=15 n_mlModel=15 n_dataProduct=14 n_domain=7\n'
DH_OK='facts: auth=ok n_dataset=13286 n_chart=7656 n_schemaField=3858 n_glossaryTerm=618 n_container=166 n_tag=81 n_dashboard=72 n_application=30 n_glossaryNode=25 n_dataJob=15 n_mlModel=15 n_dataProduct=14 n_domain=7 n_mlModelGroup=3 n_corpuser=2 n_dataFlow=1 n_document=1 n_corpGroup=1 searched=10 found=10'

@test "datahub: the index RestoreIndices rebuilt counts every type the restored rows hold, and finds its datasets by name" {
  STUB_IMAGE='docker.io/acryldata/datahub-gms@sha256:6767' STUB_PGLOG="$DH_LOG" STUB_RESTORED="$DH_OK" run bash "$SCRIPT" datahub
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=datahub"*"n_dataset=13286"*"found=10"* ]]
  grep -q 'namespace: data-mesh' "$T/applied.yaml"
  grep -q 'image: docker.io/acryldata/datahub-gms@sha256:6767' "$T/applied.yaml"
  # empty companions (live's images, by digest) and the system update before GMS starts; RestoreIndices AFTER it:
  # it sends every aspect through Kafka, serialized by the schema registry GMS itself serves (2026-12-14, the 2nd run)
  grep -q 'image: docker.io/opensearchproject/opensearch@sha256:4ee82ecb35d837a6186c81aaa64c8a5bce71aa956edbd87f1f684ab56af52c44' "$T/applied.yaml"
  grep -q 'image: docker.redpanda.com/redpandadata/redpanda@sha256:82a69763bef8d8b55ea5a520fa1b38f993908ef68946819ca1aed43541824c48' "$T/applied.yaml"
  grep -q 'args: \[-u, SystemUpdateBlocking\]' "$T/applied.yaml"
  grep -qF 'until curl -sf http://127.0.0.1:8080/health; do sleep 5; done; exec /datahub/datahub-upgrade/scripts/start.sh -u RestoreIndices' "$T/applied.yaml"
  [ "$(awk '/^  containers:/{c=1} c && /name: restore-indices/{print "in containers"}' "$T/applied.yaml")" = "in containers" ]
  # the live upgrade Job scales down and patches LIVE Deployments through the API: none of that here
  run grep -c 'DATAHUB_UPGRADE_K8' "$T/applied.yaml"
  [ "$output" = 0 ]
  [ "$(cat "$T/exec-stdin")" = dh-system-secret-not-real ]
  run grep -c 'not-real' "$T/applied.yaml"
  [ "$output" = 0 ]
  grep -q 'SECRET_SERVICE_ENCRYPTION_KEY, valueFrom: { secretKeyRef: { name: datahub-encryption-secrets, key: encryption_key_secret } }' "$T/applied.yaml"
}

@test "datahub: GMS still indexing what RestoreIndices sent is waited out, not judged" {
  STUB_IMAGE='docker.io/acryldata/datahub-gms@sha256:6767' STUB_PGLOG="$DH_LOG" STUB_RESTORED="$DH_OK" \
    STUB_FIRST="${DH_OK/n_dataset=13286/n_dataset=4100}" run bash "$SCRIPT" datahub
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$T/polls")" = 2 ]
  # RestoreIndices restates ~314k rows as change events and GMS's one consumer indexes ~80 a second (2026-12-14):
  # about 70 minutes, so DataHub's pod lives 3 hours; every other app keeps 45 minutes
  grep -q 'activeDeadlineSeconds: 10800' "$T/applied.yaml"
  [[ "$output" == *"indexing: n_dataset=4100 of 13286"* ]]
}

@test "every other app's pod keeps the 45-minute deadline" {
  run bash "$SCRIPT" litellm
  grep -q 'activeDeadlineSeconds: 2700' "$T/applied.yaml"
}

@test "datahub: RestoreIndices exiting non-zero is a FAIL with its error lines" {
  STUB_IMAGE='docker.io/acryldata/datahub-gms@sha256:6767' STUB_PGLOG="$DH_LOG" STUB_RESTORED="$DH_OK" STUB_RI_EXIT=1 \
    run bash "$SCRIPT" datahub
  [ "$status" -eq 1 ]
  [[ "$output" == *"restore-indices| ERROR c.l.d.u.restoreindices.SendMAEStep - Error iterating futures"* ]]
  [[ "$output" == *"REHEARSAL FAIL restore: restore-indices exited 1"* ]]
}

@test "datahub: a dataset the rebuilt index cannot find by its own name is a FAIL" {
  STUB_IMAGE='docker.io/acryldata/datahub-gms@sha256:6767' STUB_PGLOG="$DH_LOG" \
    STUB_RESTORED="${DH_OK/found=10/found=9}" run bash "$SCRIPT" datahub
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: found=9 of searched=10"* ]]
}

@test "datahub --break skips RestoreIndices: the index is empty, so the counts FAIL against the rows" {
  STUB_IMAGE='docker.io/acryldata/datahub-gms@sha256:6767' STUB_PGLOG="$DH_LOG" \
    STUB_RESTORED='facts: auth=ok n_dataset=0 n_chart=0 n_schemaField=0 n_glossaryTerm=0 n_container=0 n_tag=0 n_dashboard=0 n_application=0 n_glossaryNode=0 n_dataJob=0 n_mlModel=0 n_dataProduct=0 n_domain=0 searched=0 found=0' \
    run bash "$SCRIPT" datahub --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: n_dataset restored=0 dump=13286"* ]]
  run grep -c 'RestoreIndices' "$T/applied.yaml"
  [ "$output" = 0 ]
  grep -q 'SystemUpdateBlocking' "$T/applied.yaml"
}

@test "a pod that fails names each container that exited non-zero, with its log tail" {
  STUB_IMAGE='docker.io/acryldata/datahub-gms@sha256:6767' STUB_PGLOG="$DH_LOG" STUB_PHASE=Failed \
    STUB_FAILED_CONTAINERS='system-update=1 ' run bash "$SCRIPT" datahub
  [ "$status" -eq 2 ]
  [[ "$output" == *"system-update exited 1"* ]]
  [[ "$output" == *"system-update| ERROR c.l.d.u.UpgradeCli - SystemUpdateBlocking failed: could not reach kafka"* ]]
  [[ "$output" == *"NOT A PASS: the rehearsal pod is not running (phase 'Failed')"* ]]
}

@test "an unknown app or argument is a usage error, exit 2" {
  run bash "$SCRIPT" postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
  run bash "$SCRIPT" litellm --nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
