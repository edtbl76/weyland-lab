#!/usr/bin/env bash
# sqlite-restore-rehearsal.sh <app> [--break] — prove an app whose whole state is ONE SQLite file runs on its backup
# (B273 / EMA-380, 2026-12-12).
#
# The nightly <app>-backup CronJob (scripts/sqlite_backup.py) writes a consistent snapshot plus manifest.json to a
# backup volume on mother, and the drill in each runbook proved the FILE: integrity_check ok, row counts. That says
# nothing about whether the app starts on it and recognises its own users. This runs ONE throwaway pod on mother, in
# the app's namespace (the only place its backup volume mounts):
#   copy     (init) copies the database from the newest COMPLETE backup (one with manifest.json; volume read-only)
#   app      the LIVE image, pinned by digest, on that copy
#   checker  python, sleeping: scripts/lib/sqlite-restore-rehearsal/facts.py is exec'd in it against 127.0.0.1
# A NetworkPolicy denies the pod all ingress and egress, so a restored app cannot reach anything live (no builds, no
# notifications, no provider calls). Pod, ConfigMap and policy are deleted on exit.
#
# The proof is the app's own API, behind its credential: Woodpecker's API token is signed with the user's hash stored in
# the database, so only the right database accepts it; Bifrost's setup token lives in a cluster Secret and its proof is
# the configuration it serves. A credential is never in a manifest or the output. facts.py asks the app's own API what it
# serves, once against live (read-only GETs) and once against the restored app; PASS only when the restored app
# accepted the credential and every fact equals live. --break restores the backup with the app's key table emptied
# (Woodpecker: users; Bifrost: config_providers); the app still starts, and the rehearsal must FAIL.
#   run:   bash scripts/sqlite-restore-rehearsal.sh woodpecker      (runbook: each app's § Backup and restore)
# Credentials come from the environment, or from scripts/.env when unset there.
# EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL (the restored app cannot serve its state) · 2 could not run / no verdict
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/sqlite-restore-rehearsal"
PY_IMAGE='python:3.12.16-alpine3.24@sha256:c5ba3deef00c7758561a0f03c26f44f10589263d40e732b8748e0d1f38f6dd89'  # = the backup CronJobs'
NAME=sqlite-restore-rehearsal

usage() { echo "usage: $0 <woodpecker|bifrost|uptime-kuma|open-webui> [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*" >&2; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }

APP="${1:-}"; BREAK=0
case "${2:-}" in "") ;; --break) BREAK=1 ;; *) usage ;; esac
BREAK_TABLE=""
[ "$#" -le 2 ] || usage

# ── per-app profile ──────────────────────────────────────────────────────────────────────────────────────────────────
# NS, BACKUP_PVC, BACKUP_DIR (under the volume), DB (file), DATA (the app's data dir), PORT, RUN_UID/GID, the live pod
# (LIVE_SELECTOR, LIVE_CONTAINER) to read the image digest from, the app's env, and where the credential lives:
#   CRED=stdin   in scripts/.env (TOKEN_VAR); live is read from rogueone at LIVE_URL_VAR; both checks get it on stdin
#   CRED=secret  in the cluster Secret SECRET (key SECRET_KEY); the restored app and the checker get it by secretKeyRef,
#                and live is read from inside weyland-guard (which holds it) at LIVE_URL. It never leaves the cluster.
#   CRED=push    every scripts/.env variable matching PUSH_VARS (Uptime Kuma push URLs), one per stdin line. Live is
#                NEVER pushed (a false "up" heartbeat would hide a job that really missed its push), so the expected
#                facts are "every token accepted".
#   FROM_MANIFEST  "fact:table ..." facts that change during the day (chats) are checked against the backup's own
#                  manifest count instead of live, so a chat written since the backup is not a false FAIL.
CHECKER_ENV=""; FROM_MANIFEST=""; LIVE_URL_DEFAULT=""
case "$APP" in
  woodpecker)
    NS=woodpecker; BACKUP_PVC=woodpecker-backup; BACKUP_DIR=woodpecker; DB=woodpecker.sqlite
    DATA=/var/lib/woodpecker; PORT=8000; RUN_UID=1000; RUN_GID=1000
    LIVE_SELECTOR='app.kubernetes.io/instance=woodpecker,app.kubernetes.io/name=server'; LIVE_CONTAINER=server
    CRED=stdin; TOKEN_VAR=WOODPECKER_TOKEN; LIVE_URL_VAR=WOODPECKER_SERVER
    KEY_TABLE=users   # --break empties it: the token's user is gone, so the restored app must refuse it
    # No agents connect and egress is denied, so it cannot run a build; the forge credentials are placeholders (the
    # API token check never calls GitHub). Same database settings as live (k8s/woodpecker values). Woodpecker DOES call
    # GitHub to refresh a repo's stored permissions when they are old, and denied egress makes that hang (packets are
    # dropped, not refused); the proxy is a closed local port, so every forge call fails at once instead.
    APP_ENV="
        - { name: WOODPECKER_HOST, value: 'http://127.0.0.1:${PORT}' }
        - { name: WOODPECKER_ADMIN, value: edtbl76 }
        - { name: WOODPECKER_OPEN, value: 'false' }
        - { name: WOODPECKER_GITHUB, value: 'true' }
        - { name: WOODPECKER_GITHUB_CLIENT, value: rehearsal-placeholder }
        - { name: WOODPECKER_GITHUB_SECRET, value: rehearsal-placeholder }
        - { name: WOODPECKER_AGENT_SECRET, value: rehearsal-placeholder }
        - { name: WOODPECKER_DATABASE_DATASOURCE, value: '${DATA}/${DB}?_journal_mode=WAL&_busy_timeout=15000' }
        - { name: WOODPECKER_DATABASE_MAX_CONNECTIONS, value: '1' }
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost' }"
    ;;
  bifrost)
    NS=weyland; BACKUP_PVC=bifrost-backup; BACKUP_DIR=bifrost; DB=config.db
    DATA=/app/data; PORT=8080; RUN_UID=10001; RUN_GID=10001
    LIVE_SELECTOR='app=bifrost'; LIVE_CONTAINER=bifrost
    CRED=secret; SECRET=bifrost-setup-token; SECRET_KEY=BIFROST_SETUP_TOKEN
    LIVE_URL='http://bifrost.weyland.svc.cluster.local:8080'
    KEY_TABLE=config_providers   # --break empties it: the restored app must serve 0 providers, not live's
    # config.db holds the providers (keys in the clear), virtual keys and MCP clients; logs.db is not backed up (dr.md).
    # Egress is denied and the proxy refuses at once, so it can neither call a provider nor reach an MCP server; the
    # MCP runtime (node, chromium) is not staged, so stdio clients cannot start either.
    APP_ENV="
        - { name: BIFROST_SETUP_TOKEN, valueFrom: { secretKeyRef: { name: ${SECRET}, key: ${SECRET_KEY} } } }
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost' }"
    ;;
  open-webui)
    NS=weyland; BACKUP_PVC=open-webui-backup; BACKUP_DIR=open-webui; DB=webui.db
    DATA=/app/backend/data; PORT=8080; RUN_UID=0; RUN_GID=0   # live Open WebUI runs as root (its image's default)
    LIVE_SELECTOR='app=open-webui'; LIVE_CONTAINER=open-webui
    CRED=stdin; TOKEN_VAR=OPEN_WEBUI_API_KEY; LIVE_URL_VAR=OPEN_WEBUI_URL; LIVE_URL_DEFAULT='https://chat.weyland.lab'
    FROM_MANIFEST='chats:chat'
    KEY_TABLE=api_key   # --break empties it: the admin key is gone, so the restored app must refuse it
    # The backup's uploads/ and vector_db/ archives are unpacked beside webui.db. Offline: no model or version
    # downloads, and the proxy refuses at once; no Ollama, provider or tool server is reachable from the pod.
    APP_ENV="
        - { name: OFFLINE_MODE, value: 'true' }
        - { name: HF_HUB_OFFLINE, value: '1' }
        - { name: ENABLE_VERSION_UPDATE_CHECK, value: 'false' }
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost' }"
    ;;
  uptime-kuma)
    NS=weyland; BACKUP_PVC=uptime-kuma-backup; BACKUP_DIR=uptime-kuma; DB=kuma.db
    DATA=/app/data; PORT=3001; RUN_UID=0; RUN_GID=0   # live Kuma runs as root (its image's default)
    LIVE_SELECTOR='app=uptime-kuma'; LIVE_CONTAINER=uptime-kuma
    CRED=push; PUSH_VARS='^KUMA_[A-Z_]+_PUSH_URL$'
    KEY_TABLE=monitor   # --break empties it: the restored Kuma must accept none of the push tokens
    # Egress is denied, so every HTTP monitor goes down and its notification cannot leave the pod; the proxy makes
    # those attempts fail at once instead of hanging.
    APP_ENV="
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost' }"
    ;;
  *) usage ;;
esac

[ "$BREAK" = 1 ] && BREAK_TABLE="$KEY_TABLE"
token=""
if [ "$CRED" = push ]; then
  if ! grep -qE "$PUSH_VARS" <<<"$(compgen -v)" && [ -f "$REPO_ROOT/scripts/.env" ]; then
    set -a; . "$REPO_ROOT/scripts/.env"; set +a
  fi
  token="$(for v in $(compgen -v | grep -E "$PUSH_VARS"); do [ -n "${!v}" ] && printf '%s\n' "${!v}"; done)"
  n="$(grep -c . <<<"$token" || true)"
  [ "${n:-0}" -gt 0 ] || die "no push URL matching $PUSH_VARS is set (scripts/.env)"
elif [ "$CRED" = stdin ]; then
  if [ -z "${!TOKEN_VAR:-}" ] && [ -f "$REPO_ROOT/scripts/.env" ]; then
    set -a; . "$REPO_ROOT/scripts/.env"; set +a
  fi
  token="${!TOKEN_VAR:-}"; live_url="${!LIVE_URL_VAR:-$LIVE_URL_DEFAULT}"
  [ -n "$token" ] || die "$TOKEN_VAR is not set (scripts/.env)"
  [ -n "$live_url" ] || die "$LIVE_URL_VAR is not set (scripts/.env)"
else
  CHECKER_ENV="
      env: [ { name: ${SECRET_KEY}, valueFrom: { secretKeyRef: { name: ${SECRET}, key: ${SECRET_KEY} } } } ]"
fi

# ── live facts (read-only GETs) and the live image ───────────────────────────────────────────────────────────────────
if [ "$CRED" = push ]; then
  live="facts: auth=ok pushes=${n} accepted=${n}"   # expected, not read: live is never pushed
elif [ "$CRED" = stdin ]; then
  live="$(printf '%s\n' "$token" | python3 "$LIB/facts.py" "$APP" "$live_url" --wait 30 2>/dev/null || true)"
else
  live="$(kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- \
    python - "$APP" "$LIVE_URL" --wait 30 --token-env "$SECRET_KEY" < "$LIB/facts.py" 2>/dev/null || true)"
fi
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

kubectl -n "$NS" create configmap "$NAME" --from-file=facts.py="$LIB/facts.py" --from-file=restore_copy.py="$LIB/restore_copy.py" >/dev/null

kubectl -n "$NS" apply -f - >/dev/null <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: ${NAME}, namespace: ${NS} }
spec:
  podSelector: { matchLabels: { app: ${NAME} } }
  policyTypes: [Ingress, Egress]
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
  activeDeadlineSeconds: 1200
  terminationGracePeriodSeconds: 5   # the checker sleeps as PID 1 and ignores SIGTERM
  automountServiceAccountToken: false
  enableServiceLinks: false
  volumes:
    - { name: backup, persistentVolumeClaim: { claimName: ${BACKUP_PVC}, readOnly: true } }
    - { name: data, emptyDir: {} }
    - { name: rehearsal, configMap: { name: ${NAME} } }
  initContainers:
    - name: copy
      image: ${PY_IMAGE}
      securityContext: { runAsUser: 0, allowPrivilegeEscalation: false }   # the backup files are root-owned
      command: [python, /rehearsal/restore_copy.py, /backup/${BACKUP_DIR}, /data, ${DB}, "${RUN_UID}:${RUN_GID}"]
      env: [ { name: BREAK, value: "${BREAK_TABLE}" } ]   # BREAK=${BREAK_TABLE}: set, that table is emptied (the fail-closed proof)
      volumeMounts:
        - { name: backup, mountPath: /backup, readOnly: true }
        - { name: data, mountPath: /data }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
  containers:
    - name: app
      image: ${image}
      securityContext: { runAsUser: ${RUN_UID}, runAsGroup: ${RUN_GID}, allowPrivilegeEscalation: false }
      env:${APP_ENV}
      resources: { requests: { memory: 128Mi }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: data, mountPath: ${DATA} }
    - name: checker
      image: ${PY_IMAGE}
      securityContext: { runAsUser: 65534, runAsGroup: 65534, allowPrivilegeEscalation: false }
      command: [sleep, "1200"]${CHECKER_ENV}
      resources: { requests: { memory: 32Mi }, limits: { memory: 128Mi } }
      volumeMounts:
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
YAML

echo "→ rehearsing $APP on its newest backup…"
phase=""
for _ in $(seq 1 80); do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in Running|Succeeded|Failed) break ;; esac
  sleep 3
done
copied="$(kubectl -n "$NS" logs "$NAME" -c copy 2>/dev/null || true)"
printf '%s\n' "$copied"
backup="$(sed -n 's/^backup: \([^ ]*\).*/\1/p' <<<"$copied" | head -1)"
[ -n "$backup" ] || die "no backup was copied (the pod is in phase '${phase:-unknown}')"
[ "$phase" = Running ] || die "the rehearsal pod did not start (phase '${phase:-unknown}')"

if [ "$CRED" = stdin ] || [ "$CRED" = push ]; then
  restored="$(printf '%s\n' "$token" | kubectl -n "$NS" exec -i "$NAME" -c checker -- \
    python /rehearsal/facts.py "$APP" "http://127.0.0.1:${PORT}" --wait 240 2>/dev/null | grep -m1 '^facts: ' || true)"
else
  restored="$(kubectl -n "$NS" exec "$NAME" -c checker -- python /rehearsal/facts.py "$APP" \
    "http://127.0.0.1:${PORT}" --wait 240 --token-env "$SECRET_KEY" 2>/dev/null | grep -m1 '^facts: ' || true)"
fi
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
for pair in $FROM_MANIFEST; do
  key="${pair%%:*}"; table="${pair#*:}"
  want="$(grep -m1 -oE "\"${table}\": [0-9]+" <<<"$copied" | grep -oE '[0-9]+$' || true)"
  [ -n "$want" ] || die "the backup's manifest has no count for ${table} (needed for ${key})"
  got="$(value "$key" "$restored")"
  [ "$got" = "$want" ] || fail "facts: ${key} restored=${got} manifest=${want}"
  live="$(sed -E "s/(^| )${key}=[^ ]*//" <<<"$live")"   # checked against the manifest; not against live
done
for kv in ${live#facts: }; do
  key="${kv%%=*}"; want="${kv#*=}"; got="$(value "$key" "$restored")"
  [ "$got" = "$want" ] || fail "facts: ${key} restored=${got} live=${want}"
done
echo "REHEARSAL OK app=${APP} backup=${backup} ${restored#facts: auth=ok } image=${image##*@}"
