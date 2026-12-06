#!/usr/bin/env bash
# B161: provision Dify's state on the shared servers and seal its credentials, in one run (docs/runbooks/dify.md).
#
#   1. weyland-postgres: role `dify`, databases `dify` and `dify_plugin` owned by it, and the uuid-ossp extension in
#      both (Dify's migrations need it, and the role is not a superuser).
#   2. MinIO: user `dify` with a policy limited to the buckets `dify` and `dify-plugins`, and the buckets. Not the root
#      key: Dify's api and worker run user-built workflows, and MinIO also holds tofu state and the MLflow models.
#   3. dify-secrets, sealed straight from a dry-run Secret (no live Secret is created by hand), written to
#      k8s/sealed-secrets/sealed/dify__dify-secrets.yaml for the owner to push. Sealed for the `dify` namespace (a
#      SealedSecret decrypts only in the namespace it was sealed for).
#
# Every credential is generated here and never printed. Re-running re-mints the passwords and resets them in place
# (ALTER ROLE, user re-add), so the stores and the sealed secret cannot drift apart: push the new sealed file after.
# Any failed step stops the run before the seal. Exit 0 = all three done.
set -euo pipefail
REPO=/home/edwardmangini/IdeaProjects/weyland
SEALED="$REPO/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/dify__dify-secrets.yaml"
MC_IMAGE="registry.weyland.lab/minio-client:cg-2026-10-22@sha256:f0b1d3d6ae12391d9bbe88345dee6da67027c93cda18dc5c9a463c2cc7d61b29"
step() { printf '\n== %s\n' "$*"; }

DB_PASSWORD="$(openssl rand -hex 24)"
S3_SECRET_KEY="$(openssl rand -hex 24)"

step "1/3 weyland-postgres: role dify, databases dify + dify_plugin, uuid-ossp"
kubectl -n weyland exec -i deploy/weyland-postgres -- sh -c 'PGPASSWORD=$POSTGRES_PASSWORD psql -v ON_ERROR_STOP=1 -q -U ${POSTGRES_USER:-postgres} -d postgres' <<SQL
DO \$\$ BEGIN
  CREATE ROLE dify LOGIN PASSWORD '$DB_PASSWORD';
EXCEPTION WHEN duplicate_object THEN
  ALTER ROLE dify LOGIN PASSWORD '$DB_PASSWORD';
END \$\$;
SELECT 'CREATE DATABASE dify OWNER dify' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'dify')\gexec
SELECT 'CREATE DATABASE dify_plugin OWNER dify' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'dify_plugin')\gexec
\c dify
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
\c dify_plugin
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
SQL
echo "postgres: role dify, databases dify and dify_plugin ready"

step "2/3 MinIO: user dify, policy dify-rw (buckets dify + dify-plugins only), the buckets"
MINIO_USER="$(kubectl -n minio get secret minio-creds -o jsonpath='{.data.MINIO_ROOT_USER}' | base64 -d)"
MINIO_PASS="$(kubectl -n minio get secret minio-creds -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d)"
[ -n "$MINIO_USER" ] && [ -n "$MINIO_PASS" ] || { echo "minio-creds is empty or unreadable" >&2; exit 2; }
printf '%s\n%s\n' "$MINIO_PASS" "$S3_SECRET_KEY" | kubectl -n minio run "mc-dify-$(date +%s)" --rm -i --quiet --restart=Never \
  --image="$MC_IMAGE" --overrides='{"metadata":{"annotations":{"sidecar.istio.io/inject":"false"}}}' \
  --env="MINIO_USER=$MINIO_USER" --command -- sh -euc '
    read -r root_pw; read -r dify_pw
    mc alias set m http://minio.minio.svc:9000 "$MINIO_USER" "$root_pw" >/dev/null
    printf "%s" "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"s3:*\"],\"Resource\":[\"arn:aws:s3:::dify\",\"arn:aws:s3:::dify/*\",\"arn:aws:s3:::dify-plugins\",\"arn:aws:s3:::dify-plugins/*\"]}]}" > /tmp/dify-rw.json
    mc mb -p m/dify m/dify-plugins >/dev/null
    mc admin policy create m dify-rw /tmp/dify-rw.json >/dev/null
    mc admin user add m dify "$dify_pw" >/dev/null
    mc admin policy attach m dify-rw --user dify >/dev/null 2>&1 || true   # already attached on a re-run
    info="$(mc admin user info m dify)"
    case "$info" in *dify-rw*) ;; *) echo "policy dify-rw is not attached to user dify" >&2; exit 1 ;; esac
    echo "minio: user dify (policy dify-rw), buckets dify and dify-plugins ready"'

step "3/3 seal dify-secrets"
kubectl -n dify create secret generic dify-secrets \
  --from-literal=SECRET_KEY="$(openssl rand -base64 42)" \
  --from-literal=INTERNAL_API_KEY="$(openssl rand -hex 32)" \
  --from-literal=AGENT_SERVER_SECRET_KEY="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')" \
  --from-literal=DB_PASSWORD="$DB_PASSWORD" \
  --from-literal=S3_ACCESS_KEY=dify \
  --from-literal=S3_SECRET_KEY="$S3_SECRET_KEY" \
  --dry-run=client -o yaml | kubeseal --format yaml > "$SEALED"
keys="$(grep -c "^    [A-Z0-9_]*: Ag" "$SEALED" || true)"
grep -q "kind: SealedSecret" "$SEALED" && [ "$keys" = 6 ] \
  || { echo "the sealed file is not a SealedSecret with 6 encrypted keys ($keys): $SEALED" >&2; exit 1; }
echo "sealed: $SEALED (6 keys); push it, and Argo's sealed-secrets app creates dify-secrets"
