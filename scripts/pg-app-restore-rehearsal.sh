#!/usr/bin/env bash
# pg-app-restore-rehearsal.sh <litellm|mlflow|keycloak> [--break] — prove an app whose state is ONE database in the core
# Postgres dump runs on that dump and serves what live serves (B273 / EMA-380, 2026-12-13).
#
# The nightly postgres-backup CronJob writes /mnt/minio/backups/pg/weyland-all-<date>.sql.gz on mother, and
# scripts/pg-restore-drill.sh proved the ROWS come back. That says nothing about whether the app starts on them and
# still recognises its own credentials. This runs ONE throwaway pod on mother in namespace weyland:
#   postgres  (native sidecar) restores the global roles plus the app's database from the newest dump (mounted
#             read-only; scripts/lib/pg-restore-sidecar/postgres.sh) and serves it on 127.0.0.1 only
#   app       the LIVE image, pinned by digest, on that copy
#   checker   python, sleeping: scripts/lib/sqlite-restore-rehearsal/facts.py is exec'd in it against 127.0.0.1
# A NetworkPolicy denies the pod all ingress and egress, and a proxy on a closed local port makes any other outbound
# call fail at once. The one exception is MLflow's: egress to rogueone's Ollama front door (192.168.1.230:11434) only,
# for one real chat through a restored gateway endpoint; it is the only call that proves the restored, encrypted
# front-door token decrypts with the KEK and is still accepted. Pod, ConfigMap and policy are deleted on exit.
#
# The proof is the app's own API, behind its credential, once against live and once against the restored app:
#   litellm   the master key (scripts/.env; the restored app reads the same value from Secret litellm-secrets) lists
#             every key, and each virtual key in scripts/.env is accepted with the same alias and models
#   mlflow    no auth: experiments, registered models, gateway endpoints and secrets, plus one real gateway chat
#   keycloak  the admin signs in with the credentials in Secret keycloak-secret (the restored Keycloak gets NO bootstrap
#             admin, so only the restored rows can sign it in); realms, users, clients and every confidential client's
#             secret match live, and the grafana and open-webui secrets match the Secrets sealed in git
# Counts that change during the day (MLflow experiments) are compared with the restored rows, not with live.
# --break is the fail-closed proof; the restored app still starts, and the rehearsal must FAIL:
#   litellm: LiteLLM_VerificationToken emptied · mlflow: a wrong KEK passphrase · keycloak: credential emptied
#   run:   bash scripts/pg-app-restore-rehearsal.sh litellm      (runbook: each app's backup section)
# EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL (the restored app cannot serve its state) · 2 could not run / no verdict
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTS="$REPO_ROOT/scripts/lib/sqlite-restore-rehearsal/facts.py"
SIDECAR="$REPO_ROOT/scripts/lib/pg-restore-sidecar/postgres.sh"
PY_IMAGE='python:3.12.16-alpine3.24@sha256:c5ba3deef00c7758561a0f03c26f44f10589263d40e732b8748e0d1f38f6dd89'
PG_IMAGE='postgres:17-alpine'   # = scripts/pg-restore-drill.sh's
NS=weyland
NAME=pg-app-restore-rehearsal
OLLAMA_FRONT_DOOR=192.168.1.230

usage() { echo "usage: $0 <litellm|mlflow|keycloak> [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*" >&2; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }

APP="${1:-}"; BREAK=0
case "${2:-}" in "") ;; --break) BREAK=1 ;; *) usage ;; esac
[ "$#" -le 2 ] || usage

NO_EGRESS_PROXY="
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost' }"

# ── per-app profile ──────────────────────────────────────────────────────────────────────────────────────────────────
# DB, PORT, APP_MEMORY (the app's limit), the live pod (LIVE_SELECTOR, LIVE_CONTAINER) for the image digest, LIVE_URL (reached from rogueone),
# APP_ARGS / APP_COMMAND, APP_ENV, APP_VOLUMES / APP_MOUNTS, BREAK_SQL, COUNT_SQL with FROM_DUMP (facts compared with the
# restored rows), SEALED ("fact=ns/secret/key ...": a fingerprint fact that must equal that Secret's), EGRESS.
# The app connects as `postgres` with trust auth: the sidecar's Postgres listens on 127.0.0.1 inside the pod only.
APP_MEMORY=3Gi; APP_COMMAND=""; APP_VOLUMES=""; APP_MOUNTS=""; BREAK_SQL=""; COUNT_SQL=""; FROM_DUMP=""; SEALED=""; EGRESS=""
case "$APP" in
  litellm)
    DB=litellm; PORT=4000; LIVE_SELECTOR='app=litellm'; LIVE_CONTAINER=litellm
    LIVE_URL="${LITELLM_URL:-http://192.168.1.243:30400}"
    APP_ARGS='[--config, /etc/litellm/config.yaml, --port, "4000"]'
    # The live config (ConfigMap litellm-config) names provider keys by env var; none is set here, so no provider can
    # be called, and the proxy refuses the Langfuse callback and any other outbound call at once.
    APP_ENV="
        - { name: LITELLM_MASTER_KEY, valueFrom: { secretKeyRef: { name: litellm-secrets, key: LITELLM_MASTER_KEY } } }
        - { name: DATABASE_URL, value: 'postgresql://postgres:trust@127.0.0.1:5432/litellm' }${NO_EGRESS_PROXY}"
    APP_VOLUMES="
    - { name: litellm-config, configMap: { name: litellm-config } }"
    APP_MOUNTS="
        - { name: litellm-config, mountPath: /etc/litellm, readOnly: true }"
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE "LiteLLM_VerificationToken" CASCADE'
    ;;
  mlflow)
    DB=mlflow; PORT=5000; LIVE_SELECTOR='app=mlflow'; LIVE_CONTAINER=mlflow
    APP_MEMORY=8Gi   # = live's limit: live runs at ~3.5 GiB, and a 3 GiB cap killed the server on the first chat
    LIVE_URL="${MLFLOW_URL:-http://192.168.1.243:30500}"
    # The live server's settings (k8s/mlflow), on the restored copy; artifacts go to the pod, never to MinIO. The
    # image's schema is live's, so no `db upgrade`; dumps since 2026-10-25 hold v2 secrets, so no KEK rotation.
    # Two workers: 3.17's guarded gateway calls itself, and one worker deadlocks (scripts/mlflow-upgrade-drill.sh).
    # MLflow imports LiteLLM at start, and LiteLLM fetches its model price list from GitHub. Offline, that fetch fails,
    # and the warning it logs deadlocks the import (a logging filter imports a module while the import lock is held; a
    # faulthandler dump, 2026-12-13): the server never starts. LITELLM_LOCAL_MODEL_COST_MAP=True uses the bundled copy.
    # Live's host and CORS allow-lists too: with the default (localhost-only) security middleware, /health never
    # answered the checker (first run, 2026-12-13); nothing outside the pod can reach it either way.
    APP_COMMAND='[sh, -c]'
    APP_ARGS='["mlflow server --host 127.0.0.1 --port 5000 --backend-store-uri postgresql+psycopg2://postgres@127.0.0.1:5432/mlflow --artifacts-destination /tmp/artifacts --serve-artifacts --allowed-hosts \"*\" --cors-allowed-origins \"*\" --workers 2"]'
    kek="{ name: MLFLOW_CRYPTO_KEK_PASSPHRASE, valueFrom: { secretKeyRef: { name: mlflow-kek, key: MLFLOW_CRYPTO_KEK_PASSPHRASE } } }"
    [ "$BREAK" = 1 ] && kek="{ name: MLFLOW_CRYPTO_KEK_PASSPHRASE, value: rehearsal-wrong-kek }"
    APP_ENV="
        - ${kek}
        - { name: MLFLOW_CRYPTO_KEK_VERSION, value: '2' }
        - { name: MLFLOW_GATEWAY_URI, value: 'http://localhost:5000' }
        - { name: MLFLOW_TRACKING_URI, value: 'http://localhost:5000' }
        - { name: MLFLOW_GATEWAY_API_BASE_ALLOW_PRIVATE_IPS, value: 'true' }
        - { name: MLFLOW_GATEWAY_API_BASE_ALLOWED_SCHEMES, value: 'http,https' }
        - { name: LITELLM_LOCAL_MODEL_COST_MAP, value: 'True' }
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost,${OLLAMA_FRONT_DOOR}' }"
    # experiments the API lists = the active rows; registered models it lists = those that are not prompts
    COUNT_SQL="SELECT 'experiments=' || (SELECT count(*) FROM experiments WHERE lifecycle_stage = 'active')
      || ' registered_models=' || (SELECT count(*) FROM registered_models r WHERE NOT EXISTS (SELECT 1 FROM
      registered_model_tags t WHERE t.name = r.name AND t.key = 'mlflow.prompt.is_prompt' AND t.value = 'true'))"
    FROM_DUMP='experiments registered_models'
    EGRESS="
  egress:
    - to: [ { ipBlock: { cidr: ${OLLAMA_FRONT_DOOR}/32 } } ]
      ports: [ { protocol: TCP, port: 11434 } ]"
    ;;
  keycloak)
    DB=keycloak; PORT=8080; LIVE_SELECTOR='app=keycloak'; LIVE_CONTAINER=keycloak
    LIVE_URL="${KEYCLOAK_URL:-https://keycloak.weyland.lab}"
    APP_ARGS='[start]'
    APP_ENV="
        - { name: KC_DB, value: postgres }
        - { name: KC_DB_URL, value: 'jdbc:postgresql://127.0.0.1:5432/keycloak' }
        - { name: KC_DB_USERNAME, value: postgres }
        - { name: KC_DB_PASSWORD, value: trust }
        - { name: KC_HOSTNAME, value: 'http://127.0.0.1:${PORT}' }
        - { name: KC_HTTP_ENABLED, value: 'true' }${NO_EGRESS_PROXY}"
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE credential CASCADE'
    SEALED='secret_grafana=monitoring/grafana-oauth/GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET secret_open-webui=weyland/open-webui-oauth/OAUTH_CLIENT_SECRET'
    ;;
  *) usage ;;
esac

# ── the credential (never in a manifest or the output; it reaches facts.py on stdin) ──────────────────────────────────
creds=""
case "$APP" in
  litellm)
    if [ -z "${LITELLM_API_KEY:-}" ] && [ -f "$REPO_ROOT/scripts/.env" ]; then
      set -a; . "$REPO_ROOT/scripts/.env"; set +a
    fi
    for v in LITELLM_API_KEY OJAY_FLOYD_LITELLM_KEY SDD_SELECTOR_LITELLM_KEY DIFY_LITELLM_KEY; do
      [ -n "${!v:-}" ] || die "$v is not set (scripts/.env)"
    done
    creds="$(printf '%s\n' "$LITELLM_API_KEY" "$OJAY_FLOYD_LITELLM_KEY" "$SDD_SELECTOR_LITELLM_KEY" "$DIFY_LITELLM_KEY")"
    ;;
  keycloak)
    creds="$(kubectl -n "$NS" get secret keycloak-secret -o go-template='{{.data.KC_BOOTSTRAP_ADMIN_USERNAME | base64decode}}{{"\n"}}{{.data.KC_BOOTSTRAP_ADMIN_PASSWORD | base64decode}}{{"\n"}}' 2>/dev/null || true)"
    [ "$(grep -c . <<<"$creds")" -eq 2 ] || die "could not read the admin credentials from Secret keycloak-secret"
    ;;
esac

# ── live facts and the live image ────────────────────────────────────────────────────────────────────────────────────
feed() { if [ -n "$creds" ]; then printf '%s\n' "$creds"; fi; }   # MLflow takes none: empty stdin
live="$(feed | python3 "$FACTS" "$APP" "$LIVE_URL" --wait 30 2>/dev/null || true)"
[[ "$live" == "facts: auth=ok "* ]] || die "could not read the live $APP's facts to compare against (got '${live}')"

image="$(kubectl -n "$NS" get pod -l "$LIVE_SELECTOR" \
  -o jsonpath="{.items[0].status.containerStatuses[?(@.name==\"${LIVE_CONTAINER}\")].imageID}" 2>/dev/null || true)"
image="${image#docker-pullable://}"
[[ "$image" =~ @sha256:[0-9a-f]+$ ]] || die "the live $APP image has no digest to pin (got '${image}')"

# ── the pod ──────────────────────────────────────────────────────────────────────────────────────────────────────────
cleanup() {
  kubectl -n "$NS" delete pod "$NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl -n "$NS" delete configmap "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n "$NS" delete networkpolicy "$NAME" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup
# a same-named pod from an earlier run may still be terminating: wait it out, or the new run attaches to a dying pod
kubectl -n "$NS" wait --for=delete pod/"$NAME" --timeout=120s >/dev/null 2>&1 || true

kubectl -n "$NS" create configmap "$NAME" --from-file=facts.py="$FACTS" --from-file=postgres.sh="$SIDECAR" >/dev/null

# the SQL goes into the manifest as a YAML double-quoted string
yq_str() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$(printf '%s' "$s" | tr '\n' ' ')"; }
command_line=""
[ -n "$APP_COMMAND" ] && command_line="
      command: ${APP_COMMAND}"

kubectl -n "$NS" apply -f - >/dev/null <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: ${NAME}, namespace: ${NS} }
spec:
  podSelector: { matchLabels: { app: ${NAME} } }
  policyTypes: [Ingress, Egress]${EGRESS}
---
apiVersion: v1
kind: Pod
metadata:
  name: ${NAME}
  namespace: ${NS}
  labels: { app: ${NAME}, rehearsal-app: ${APP}, sidecar.istio.io/inject: "false" }
spec:
  nodeName: mother
  restartPolicy: Never
  activeDeadlineSeconds: 2700
  terminationGracePeriodSeconds: 5   # the checker sleeps as PID 1 and ignores SIGTERM
  automountServiceAccountToken: false
  enableServiceLinks: false
  volumes:
    - { name: dumps, hostPath: { path: /mnt/minio/backups, type: Directory } }
    - { name: pgdata, emptyDir: {} }
    - { name: rehearsal, configMap: { name: ${NAME} } }${APP_VOLUMES}
  initContainers:
    - name: postgres
      image: ${PG_IMAGE}
      restartPolicy: Always
      securityContext: { runAsUser: 70, runAsGroup: 70, allowPrivilegeEscalation: false }
      command: [sh, /rehearsal/postgres.sh]
      env:
        - { name: DB, value: ${DB} }
        - { name: BREAK_SQL, value: $(yq_str "$BREAK_SQL") }
        - { name: COUNT_SQL, value: $(yq_str "$COUNT_SQL") }
      startupProbe: { exec: { command: [test, -f, /pgdata/ready] }, periodSeconds: 10, failureThreshold: 240 }
      resources: { requests: { memory: 256Mi, cpu: 250m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: dumps, mountPath: /dumps, readOnly: true }
        - { name: pgdata, mountPath: /pgdata }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
  containers:
    - name: app
      image: ${image}${command_line}
      args: ${APP_ARGS}
      env:${APP_ENV}
      resources: { requests: { memory: 512Mi, cpu: 200m }, limits: { memory: ${APP_MEMORY} } }
      volumeMounts:${APP_MOUNTS:- []}
    - name: checker
      image: ${PY_IMAGE}
      securityContext: { runAsUser: 65534, runAsGroup: 65534, allowPrivilegeEscalation: false }
      command: [sleep, "2400"]
      resources: { requests: { memory: 32Mi }, limits: { memory: 128Mi } }
      volumeMounts:
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
YAML

echo "→ rehearsing $APP on the newest core dump (restores the $DB database first; several minutes)…"
phase=""
for _ in $(seq 1 240); do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in Running|Succeeded|Failed) break ;; esac
  sleep 10
done
pglog="$(kubectl -n "$NS" logs "$NAME" -c postgres 2>/dev/null | grep -E '^(dump|restore errors|counts|--break):|^ERROR' || true)"
printf '%s\n' "$pglog"
restore="$(sed -n 's/^restore errors: //p' <<<"$pglog" | head -1)"
[ -n "$restore" ] || die "no restore line from the postgres sidecar (the pod is in phase '${phase:-unknown}')"
[ "$restore" = 0 ] || fail "restore: ${restore} errors restoring the ${DB} database"
if [ -n "$BREAK_SQL" ]; then
  grep -q '^--break: ran ' <<<"$pglog" || die "--break did not run ($(grep -m1 '^--break:' <<<"$pglog" || echo 'no --break line'))"
fi
[ "$phase" = Running ] || die "the rehearsal pod is not running (phase '${phase:-unknown}')"

restored="$(feed | kubectl -n "$NS" exec -i "$NAME" -c checker -- \
  python /rehearsal/facts.py "$APP" "http://127.0.0.1:${PORT}" --wait 600 2>/dev/null | grep -m1 '^facts: ' || true)"
echo "live:     ${live#facts: }"
echo "restored: ${restored#facts: }"

# ── verdict ──────────────────────────────────────────────────────────────────────────────────────────────────────────
if [ -z "$restored" ]; then
  kubectl -n "$NS" logs "$NAME" -c app --tail=25 2>/dev/null | sed 's/^/  app| /' >&2 || true
  die "no facts from the restored app"
fi
case "$restored" in
  "facts: start=fail")
    kubectl -n "$NS" logs "$NAME" -c app --tail=25 2>/dev/null | sed 's/^/  app| /' >&2 || true
    fail "start: the restored $APP never answered its health check" ;;
  "facts: auth=fail:"*) fail "auth: the restored $APP refused the credential (${restored#facts: auth=fail:})" ;;
  "facts: error="*) fail "api: ${restored#facts: error=}" ;;
  "facts: auth=ok "*) ;;
  *) die "unreadable facts from the restored app: ${restored}" ;;
esac

value() { tr ' ' '\n' <<<"${2#facts: }" | sed -n "s/^$1=//p"; }
counts="$(sed -n 's/^counts: /facts: /p' <<<"$pglog" | head -1)"
for key in $FROM_DUMP; do
  want="$(value "$key" "$counts")"
  [ -n "$want" ] || die "the restored rows have no count for ${key} (the sidecar printed '${counts#facts: }')"
  got="$(value "$key" "$restored")"
  [ "$got" = "$want" ] || fail "facts: ${key} restored=${got} dump=${want}"
  live="$(sed -E "s/(^| )${key}=[^ ]*//" <<<"$live")"   # checked against the restored rows; not against live
done
for kv in ${live#facts: }; do
  key="${kv%%=*}"; want="${kv#*=}"; got="$(value "$key" "$restored")"
  [ "$got" = "$want" ] || fail "facts: ${key} restored=${got} live=${want}"
done
for pair in $SEALED; do
  key="${pair%%=*}"; ref="${pair#*=}"; sns="${ref%%/*}"; rest="${ref#*/}"; sname="${rest%%/*}"; skey="${rest#*/}"
  sealed="$(kubectl -n "$sns" get secret "$sname" -o go-template="{{.data.${skey} | base64decode}}" 2>/dev/null | sha256sum | cut -c1-12 || true)"
  [ -n "$sealed" ] || die "could not read Secret ${sns}/${sname}"
  [ "$(value "$key" "$restored")" = "$sealed" ] || fail "sealed: the restored ${key#secret_} client secret does not match its sealed Secret ${sns}/${sname}"
done
echo "REHEARSAL OK app=${APP} dump=$(sed -n 's/^dump: \([^ ]*\).*/\1/p' <<<"$pglog" | head -1) ${restored#facts: auth=ok } image=${image##*@}"
