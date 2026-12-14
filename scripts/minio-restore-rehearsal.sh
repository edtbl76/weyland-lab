#!/usr/bin/env bash
# minio-restore-rehearsal.sh <aidlc-kb|ai-sessions|tofu-state> [--break] — prove a MinIO bucket's backup copy is read
# back by the bucket's REAL consumer, and matches live (B273 / EMA-380, 2026-12-14; design approved by the owner the
# same day).
#
# The minio-backup CronJob mirrors each bucket nightly (`mc mirror`, 22:30 NY) to PVC minio-backup on mother's NVMe
# (docs/dr.md row "MinIO buckets"). This runs ONE throwaway pod on mother in namespace minio:
#   rclone    (native sidecar) rclone/rclone:1.76.1, pinned by digest, serves that mirror READ-ONLY as S3 on port 9000
#             (`rclone serve s3`), behind a key made for this run: no live MinIO credential enters the pod
#   consumer  the bucket's own reader, sleeping until exec'd:
#               aidlc-kb, ai-sessions   the LIVE Dagster user-code image (by digest): the assets' own readers
#                                       (`_read_minio_docs`, `_read_minio_sessions`) via lib/minio-restore-rehearsal/
#                                       bucket_facts.py, pointed at 127.0.0.1:9000
#               tofu-state              OpenTofu 1.12.6 (rogueone's version), pinned by digest: `tofu state list` on
#                                       all four stacks through an S3 backend (lib/minio-restore-rehearsal/tofu_facts.sh)
# A NetworkPolicy denies the pod all ingress and egress. Live is read the same way: the Dagster reader in live's own
# user-code pod, or tofu on rogueone against live MinIO's NodePort. Both sides print a manifest (keys and hashes, never
# content); bucket_facts.py compare is the verdict (its rules: scripts/tests/test_minio_bucket_facts.py).
# --break serves an EMPTY bucket in place of the mirror: the consumer reads nothing, and the rehearsal must FAIL.
#   run:   bash scripts/minio-restore-rehearsal.sh aidlc-kb      (runbook: docs/runbooks/storage-minio.md)
# EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL · 2 could not run / no verdict
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/minio-restore-rehearsal"
BUCKET_FACTS="$LIB/bucket_facts.py"
TOFU_FACTS="$LIB/tofu_facts.sh"
RCLONE_IMAGE='rclone/rclone:1.76.1@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134'
TOFU_IMAGE='ghcr.io/opentofu/opentofu:1.12.6@sha256:22cb52f6c5bf5c72a48a8f56d993d8df3e9462b1cdfb5db7e77143c87e8d159f'
MINIO_LAN="${MINIO_LAN:-http://192.168.1.243:30990}"   # live MinIO's NodePort (minio-s3-lan), for tofu on rogueone
NS=minio
NAME=minio-restore-rehearsal

usage() { echo "usage: $0 <aidlc-kb|ai-sessions|tofu-state> [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*" >&2; exit 2; }

BUCKET="${1:-}"; BREAK=0
case "$BUCKET" in aidlc-kb|ai-sessions|tofu-state) ;; *) usage ;; esac
case "${2:-}" in "") ;; --break) BREAK=1 ;; *) usage ;; esac
[ $# -le 2 ] || usage

# ── the copy, the consumer image ─────────────────────────────────────────────────────────────────────────────────────
pv="$(kubectl get pv -o jsonpath='{.items[?(@.spec.claimRef.name=="minio-backup")].spec.local.path}{.items[?(@.spec.claimRef.name=="minio-backup")].spec.hostPath.path}' 2>/dev/null || true)"
[[ "$pv" == /* ]] || die "could not find the minio-backup volume's path on mother (got '${pv}')"
mirror_volume="{ name: mirror, hostPath: { path: ${pv}/minio, type: Directory } }"
serve="exec rclone serve s3 --addr 0.0.0.0:9000 --auth-key \"\$AK,\$SK\" --read-only /mirror"
if [ "$BREAK" = 1 ]; then   # an empty bucket where the copy was: the consumer reads nothing
  mirror_volume="{ name: mirror, emptyDir: {} }"
  serve="mkdir -p /mirror/${BUCKET} && ${serve}"
fi

if [ "$BUCKET" = tofu-state ]; then
  image="$TOFU_IMAGE"
  consumer_env="
        - { name: HOME, value: /tmp }
        - { name: AWS_ACCESS_KEY_ID, valueFrom: { secretKeyRef: { name: ${NAME}, key: access } } }
        - { name: AWS_SECRET_ACCESS_KEY, valueFrom: { secretKeyRef: { name: ${NAME}, key: secret } } }"
  read_copy=(sh /rehearsal/tofu_facts.sh http://127.0.0.1:9000)
else
  image="$(kubectl -n weyland get pod -l app=dagster-user-code \
    -o jsonpath='{.items[0].status.containerStatuses[?(@.name=="dagster-user-code")].imageID}' 2>/dev/null || true)"
  image="${image#docker-pullable://}"
  [[ "$image" =~ @sha256:[0-9a-f]+$ ]] || die "the live dagster-user-code image has no digest to pin (got '${image}')"
  consumer_env="
        - { name: MINIO_ENDPOINT, value: '127.0.0.1:9000' }
        - { name: MINIO_SECURE, value: 'false' }
        - { name: MINIO_ACCESS_KEY, valueFrom: { secretKeyRef: { name: ${NAME}, key: access } } }
        - { name: MINIO_SECRET_KEY, valueFrom: { secretKeyRef: { name: ${NAME}, key: secret } } }"
  # as live is read: `python -` keeps the image working directory (/app, weyland_pipeline) on the import path
  read_copy=(sh -c "python - manifest $BUCKET < /rehearsal/bucket_facts.py")
fi

WORK="$(mktemp -d)"
remove_pod() {
  kubectl -n "$NS" delete pod "$NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl -n "$NS" delete configmap "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n "$NS" delete networkpolicy "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n "$NS" delete secret "$NAME" --ignore-not-found >/dev/null 2>&1 || true
}
trap 'remove_pod; rm -r "$WORK" 2>/dev/null || true' EXIT

# ── live, read by the same consumer ──────────────────────────────────────────────────────────────────────────────────
if [ "$BUCKET" = tofu-state ]; then   # tofu on rogueone (same version), live MinIO's root credential by env only
  creds="$(kubectl -n minio get secret minio-creds -o go-template='{{.data.MINIO_ROOT_USER | base64decode}} {{.data.MINIO_ROOT_PASSWORD | base64decode}}' 2>/dev/null || true)"
  [ -n "${creds% *}" ] && [ -n "${creds#* }" ] && [ "$creds" != "${creds#* }" ] || die "could not read Secret minio/minio-creds"
  AWS_ACCESS_KEY_ID="${creds%% *}" AWS_SECRET_ACCESS_KEY="${creds#* }" sh "$TOFU_FACTS" "$MINIO_LAN" > "$WORK/live" 2>/dev/null || true
else                                  # the asset's reader in live's own user-code pod, against live MinIO
  kubectl -n weyland exec -i deploy/dagster-user-code -c dagster-user-code -- python - manifest "$BUCKET" \
    < "$BUCKET_FACTS" > "$WORK/live" 2>/dev/null || true
fi

# ── the pod ──────────────────────────────────────────────────────────────────────────────────────────────────────────
remove_pod
# a same-named pod from an earlier run may still be terminating: wait it out, or the new run attaches to a dying pod
kubectl -n "$NS" wait --for=delete pod/"$NAME" --timeout=120s >/dev/null 2>&1 || true
key="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"   # rclone's key for this run only
[ "${#key}" -eq 48 ] || die "could not make this run's key"
printf 'access=rehearsal\nsecret=%s\n' "$key" | kubectl -n "$NS" create secret generic "$NAME" --from-env-file=/dev/stdin >/dev/null
kubectl -n "$NS" create configmap "$NAME" --from-file=bucket_facts.py="$BUCKET_FACTS" \
  --from-file=tofu_facts.sh="$TOFU_FACTS" >/dev/null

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
  labels: { app: ${NAME}, rehearsal-bucket: ${BUCKET}, sidecar.istio.io/inject: "false" }
spec:
  nodeName: mother
  restartPolicy: Never
  activeDeadlineSeconds: 1800
  terminationGracePeriodSeconds: 5   # the consumer sleeps as PID 1 and ignores SIGTERM
  automountServiceAccountToken: false
  enableServiceLinks: false
  volumes:
    - ${mirror_volume}
    - { name: rehearsal, configMap: { name: ${NAME} } }
  initContainers:
    - name: rclone
      image: ${RCLONE_IMAGE}
      restartPolicy: Always
      command: [sh, -c]
      args: ['${serve}']
      env:
        - { name: AK, valueFrom: { secretKeyRef: { name: ${NAME}, key: access } } }
        - { name: SK, valueFrom: { secretKeyRef: { name: ${NAME}, key: secret } } }
      startupProbe: { tcpSocket: { port: 9000 }, periodSeconds: 3, failureThreshold: 60 }
      resources: { requests: { memory: 64Mi, cpu: 100m }, limits: { memory: 512Mi } }
      volumeMounts:
        - { name: mirror, mountPath: /mirror, readOnly: $([ "$BREAK" = 1 ] && echo false || echo true) }
  containers:
    - name: consumer
      image: ${image}
      command: [sleep, "1700"]
      env:${consumer_env}
      resources: { requests: { memory: 256Mi, cpu: 100m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }
YAML

echo "→ rehearsing the ${BUCKET} bucket from the backup mirror$([ "$BREAK" = 1 ] && echo ' (--break: an EMPTY bucket)')…"
phase=""
for _ in $(seq 1 120); do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in Running|Succeeded|Failed) break ;; esac
  sleep 5
done
[ "$phase" = Running ] || die "the rehearsal pod is not running (phase '${phase:-unknown}')"

kubectl -n "$NS" exec "$NAME" -c consumer -- "${read_copy[@]}" > "$WORK/restored" 2>/dev/null || true
echo "copy: $(head -1 "$WORK/restored" 2>/dev/null)"
echo "live: $(head -1 "$WORK/live" 2>/dev/null)"

# ── verdict ──────────────────────────────────────────────────────────────────────────────────────────────────────────
set +e
python3 "$BUCKET_FACTS" compare "$BUCKET" "$WORK/restored" "$WORK/live"
code=$?
set -e
exit "$code"
