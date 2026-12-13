#!/usr/bin/env bash
# dify-restore-rehearsal.sh [--no-key] — prove a restored Dify can USE its stored credentials (B273 / EMA-380, 2026-12-12).
#
# Dify encrypts every stored credential (model providers, MCP tool providers, tracing keys) with the workspace's RSA
# key: the ciphertext is in Postgres (`dify` database), the private key in MinIO (`dify` bucket, privkeys/<tenant>/).
# They are backed up by different jobs an hour apart, so a restore that brings back only one half, or two halves that do
# not belong together, loads cleanly and then fails on the first stored credential. A row-count drill cannot see that.
#
# This runs ONE throwaway pod on mother, in namespace minio (the only place the minio-backup volume can be mounted):
#   keys      (init)    copies privkeys/ from the bucket mirror (minio-backup PVC, read-only); skipped with --no-key
#   postgres  (sidecar) restores roles + `dify` from the newest dump (/mnt/minio/backups, read-only), serves 127.0.0.1
#   valkey    (sidecar) the Redis Dify needs to start
#   check     the LIVE dify-api image, pinned by digest, on that state: builds the real app and decrypts every
#             encrypted credential through Dify's own decrypt_token (scripts/lib/dify-restore-rehearsal/check.py)
# A NetworkPolicy denies the pod all ingress and egress; the containers talk over localhost only, so nothing reaches a
# live system. The pod, its ConfigMap and the policy are deleted on exit. Live Dify is only READ: its token count (the
# same scan, scan.sql, read-only through psql) and the digest of its running image.
#
# PASS only when the database restored with 0 errors, at least one credential was found, EVERY one decrypted, and the
# restored count equals live. --no-key is the fail-closed proof: without the key it must print REHEARSAL FAIL decrypt.
#   run:   bash scripts/dify-restore-rehearsal.sh          (runbook docs/runbooks/dify.md § Backup and restore)
# EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL (the restored app cannot use its state) · 2 could not run / no verdict
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/dify-restore-rehearsal"
NS=minio
NAME=dify-restore-rehearsal
VALKEY_IMAGE='valkey/valkey:8.1.8-alpine@sha256:77643d152547b446fc15cbafaff22004545663fcd40c6b28038ad283837baa75'
PG_IMAGE='postgres:17-alpine'

WITH_KEY=1
case "${1:-}" in
  "") ;;
  --no-key) WITH_KEY=0 ;;
  *) echo "usage: $0 [--no-key]" >&2; exit 2 ;;
esac

die() { echo "NOT A PASS: $*" >&2; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }

# ── live facts (read-only) ───────────────────────────────────────────────────────────────────────────────────────────
live="$({ printf "select 'select count(*) from (' || ("; cat "$LIB/scan.sql"; printf ") || ') x' \\\\gexec\n"; } |
  kubectl -n weyland exec -i deploy/weyland-postgres -c postgres -- \
    sh -c 'psql -U "$POSTGRES_USER" -d dify -tA -v ON_ERROR_STOP=1' 2>/dev/null | tr -d '[:space:]' || true)"
[[ "$live" =~ ^[0-9]+$ ]] || die "could not read the live token count from the dify database (got '${live}')"

image="$(kubectl -n dify get pod -l component=api,app.kubernetes.io/instance=dify \
  -o jsonpath='{.items[0].status.containerStatuses[?(@.name=="api")].imageID}' 2>/dev/null || true)"
image="${image#docker-pullable://}"
[[ "$image" =~ @sha256:[0-9a-f]+$ ]] || die "the live dify-api image has no digest to pin (got '${image}')"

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

if [ "$WITH_KEY" = 1 ]; then
  keys_cmd='mkdir -p /restored/dify && cp -a /backup/minio/dify/privkeys /restored/dify/ && chown -R 1001:1001 /restored/dify && k=$(find /restored/dify/privkeys -name private.pem | wc -l) && echo "key-copy: $(stat -c %y "$(find /backup/minio/dify/privkeys -name private.pem | head -1)" | cut -c1-16) UTC keys=$k"'
else
  keys_cmd='mkdir -p /restored/dify && chown -R 1001:1001 /restored/dify && echo "key-copy: skipped (--no-key)"'
fi

kubectl -n "$NS" create configmap "$NAME" \
  --from-file=postgres.sh="$REPO_ROOT/scripts/lib/pg-restore-sidecar/postgres.sh" --from-file=check.py="$LIB/check.py" \
  --from-file=scan.sql="$LIB/scan.sql" >/dev/null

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
  labels: { app: ${NAME}, sidecar.istio.io/inject: "false" }
spec:
  nodeName: mother
  restartPolicy: Never
  activeDeadlineSeconds: 2700
  automountServiceAccountToken: false
  enableServiceLinks: false
  volumes:
    - { name: bucket-mirror, persistentVolumeClaim: { claimName: minio-backup, readOnly: true } }
    - { name: dumps, hostPath: { path: /mnt/minio/backups, type: Directory } }
    - { name: restored, emptyDir: {} }
    - { name: pgdata, emptyDir: {} }
    - { name: rehearsal, configMap: { name: ${NAME} } }
  initContainers:
    - name: keys
      image: ${PG_IMAGE}
      securityContext: { runAsUser: 0, allowPrivilegeEscalation: false }   # the mirror's files are root-owned
      command: [sh, -c, '${keys_cmd}']
      volumeMounts:
        - { name: bucket-mirror, mountPath: /backup, readOnly: true }
        - { name: restored, mountPath: /restored }
    - name: postgres
      image: ${PG_IMAGE}
      restartPolicy: Always
      securityContext: { runAsUser: 70, runAsGroup: 70, allowPrivilegeEscalation: false }
      command: [sh, /rehearsal/postgres.sh]   # shared: scripts/lib/pg-restore-sidecar/postgres.sh
      env: [ { name: DB, value: dify } ]
      startupProbe: { exec: { command: [test, -f, /pgdata/ready] }, periodSeconds: 10, failureThreshold: 240 }
      resources: { requests: { memory: 256Mi, cpu: 250m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: dumps, mountPath: /dumps, readOnly: true }
        - { name: pgdata, mountPath: /pgdata }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
    - name: valkey
      image: ${VALKEY_IMAGE}
      restartPolicy: Always
      securityContext: { runAsUser: 999, runAsGroup: 1000, allowPrivilegeEscalation: false }
      command: [valkey-server, --bind, 127.0.0.1, --save, "", --appendonly, "no", --loglevel, warning]
      startupProbe: { exec: { command: [valkey-cli, ping] }, periodSeconds: 2, failureThreshold: 30 }
      resources: { requests: { memory: 32Mi }, limits: { memory: 256Mi } }
  containers:
    - name: check
      image: ${image}
      workingDir: /app/api
      securityContext: { runAsUser: 1001, runAsGroup: 1001, allowPrivilegeEscalation: false }
      command: [python, /rehearsal/check.py]
      env:
        - { name: DB_TYPE, value: postgresql }
        - { name: DB_HOST, value: 127.0.0.1 }
        - { name: DB_PORT, value: "5432" }
        - { name: DB_USERNAME, value: postgres }
        - { name: DB_PASSWORD, value: unused-trust-auth }
        - { name: DB_DATABASE, value: dify }
        - { name: REDIS_HOST, value: 127.0.0.1 }
        - { name: REDIS_PORT, value: "6379" }
        - { name: REDIS_DB, value: "0" }
        - { name: CELERY_BROKER_URL, value: "redis://127.0.0.1:6379/1" }
        - { name: STORAGE_TYPE, value: opendal }
        - { name: OPENDAL_SCHEME, value: fs }
        - { name: OPENDAL_FS_ROOT, value: /restored/dify }
        - { name: KEY_PROVIDER_TYPE, value: local }
        - { name: DEPLOYMENT_EDITION, value: COMMUNITY }
        - { name: SECRET_KEY, value: "rehearsal-throwaway-$(date +%s)" }
        - { name: LOG_LEVEL, value: ERROR }
      resources: { requests: { memory: 512Mi, cpu: 200m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: restored, mountPath: /restored }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
YAML

echo "→ rehearsing Dify on the newest backups (restores the dify section of the newest dump; a few minutes)…"
phase=""
for _ in $(seq 1 200); do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in Succeeded|Failed) break ;; esac
  sleep 15
done
out="$(kubectl -n "$NS" logs "$NAME" --all-containers=true 2>/dev/null |
  grep -E '^(dump|restore errors|key-copy|found)[:=]|^ERROR' || true)"
printf '%s\n' "$out"

# ── verdict ──────────────────────────────────────────────────────────────────────────────────────────────────────────
result="$(grep -m1 '^found=' <<<"$out" || true)"
if [ -z "$result" ]; then
  # the pod is deleted on exit, so show WHY now: the check container's last lines (a traceback, never a credential —
  # check.py prints no decrypted value)
  kubectl -n "$NS" logs "$NAME" -c check --tail=25 2>/dev/null | sed 's/^/  check| /' >&2 || true
  die "no result line from the check (the pod ended in phase '${phase:-unknown}')"
fi
restore="$(grep -m1 '^restore errors: ' <<<"$out" | sed 's/^restore errors: //' || true)"
[ -n "$restore" ] || die "no restore line from the postgres sidecar"

field() { tr ' ' '\n' <<<"$result" | sed -n "s/^$1=//p"; }
found="$(field found)"; decrypted="$(field decrypted)"; tenants="$(field tenants)"; errors="$(field errors)"

[ "$restore" = 0 ] || fail "restore: ${restore} errors restoring the dify database"
[ "${found:-0}" -gt 0 ] || fail "found: no encrypted credential in the restored database (live has ${live})"
[ "$decrypted" = "$found" ] || fail "decrypt: ${errors:-unknown} (${decrypted} of ${found} decrypted)"
[ "$found" = "$live" ] || fail "count: restored ${found}, live ${live}"

# Informational, never a gate: the two halves come from different jobs, so say how far apart they were taken. The key
# file's own time is when the mirror last COPIED it (only on change), so the mirror's last successful run is reported.
mirror="$(kubectl -n "$NS" get cronjob minio-backup -o jsonpath='{.status.lastSuccessfulTime}' 2>/dev/null || true)"
dump="$(grep -m1 '^dump: ' <<<"$out" | sed 's/^dump: //')"
echo "REHEARSAL OK tokens=${found} tenants=${tenants} dump=${dump} bucket-mirror-run=${mirror:-unknown} image=${image##*@}"
