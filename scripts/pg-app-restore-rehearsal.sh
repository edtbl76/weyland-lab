#!/usr/bin/env bash
# pg-app-restore-rehearsal.sh <app> [--break]   (mlflow also: --break-objects) — prove an app whose state is ONE database in the core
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
#   mlflow    no auth: experiments, registered models, gateway endpoints and secrets, plus one real gateway chat;
#             and one artifact per experiment that has any, read from the MinIO backup MIRROR (rclone, read-only)
#   keycloak  the admin signs in with the credentials in Secret keycloak-secret (the restored Keycloak gets NO bootstrap
#             admin, so only the restored rows can sign it in); realms, users, clients and every confidential client's
#             secret match live, and the grafana and open-webui secrets match the Secrets sealed in git
# Counts that change during the day (MLflow experiments) are compared with the restored rows, not with live. So is
# everything for the four apps whose live API rogueone cannot ask (Keycloak forward-auth, or no credential an agent
# holds); what proves them is the restored app accepting a real credential and serving its rows:
#   unleash    the admin token from Secret unleash-secret (NOT seeded into the restored app) lists projects and flags;
#              the deploy gate weyland-ship-enabled has the dump's state
#   glitchtip  an event sent with each in-cluster app's real DSN (Secrets tool-server-sentry, dagster-sentry) is accepted
#   langfuse   both project key pairs in scripts/.env are accepted (live SALT); projects, prompts and LLM connections
#              match the rows. ClickHouse (traces) is restored from the newest langfuse-clickhouse-backup in the MinIO
#              replica on timberback (B272), and the traces the API serves must equal the restored count; Valkey is empty.
#   superset   (namespace data-mesh) a rehearsal-only admin, made in the restored copy with a password for this run,
#              signs in; the object counts match the rows and every saved connection reads back with live's secret key
#   lightdash  (namespace data-mesh) a token made for this run, added to the restored copy only, lists projects, spaces,
#              charts and dashboards; every project reads back with its warehouse connection (live LIGHTDASH_SECRET)
#   weyland    the tool server: a fixed pgvector search returns its full hits from the restored chunks, and the latest
#              eval run and its leaderboard match the rows (sidecar: live's pgvector image; an empty Weaviate beside it)
# --break is the fail-closed proof; the restored app still starts, and the rehearsal must FAIL:
#   litellm: LiteLLM_VerificationToken emptied · mlflow: a wrong KEK passphrase · keycloak: credential emptied
#   mlflow --break-objects: an empty `mlflow` bucket in place of the mirror (no artifact reads back)
#   langfuse --break-objects: the restored traces emptied after they are counted (the API serves 0 of them)
#   unleash: api_tokens emptied · glitchtip: projects_projectkey emptied · langfuse: api_keys emptied ·
#   superset: a wrong SUPERSET_SECRET_KEY · lightdash: a wrong LIGHTDASH_SECRET · weyland: rag_chunks emptied
#   run:   bash scripts/pg-app-restore-rehearsal.sh litellm      (runbook: each app's backup section)
# EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL (the restored app cannot serve its state) · 2 could not run / no verdict
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTS="$REPO_ROOT/scripts/lib/sqlite-restore-rehearsal/facts.py"
SIDECAR="$REPO_ROOT/scripts/lib/pg-restore-sidecar/postgres.sh"
CH_RESTORE_SH="$REPO_ROOT/scripts/lib/pg-restore-sidecar/clickhouse-restore.sh"
SUPERSET_CONFIG="$REPO_ROOT/scripts/lib/pg-restore-sidecar/superset_config.py"
PY_IMAGE='python:3.12.16-alpine3.24@sha256:c5ba3deef00c7758561a0f03c26f44f10589263d40e732b8748e0d1f38f6dd89'
PG_IMAGE='postgres:17-alpine'   # = scripts/pg-restore-drill.sh's
PG_UID=70
# DataHub's empty companions: live's OpenSearch and Redpanda, and the upgrade image live's system-update Job ran
OPENSEARCH_IMAGE='docker.io/opensearchproject/opensearch@sha256:4ee82ecb35d837a6186c81aaa64c8a5bce71aa956edbd87f1f684ab56af52c44'
REDPANDA_IMAGE='docker.redpanda.com/redpandadata/redpanda@sha256:82a69763bef8d8b55ea5a520fa1b38f993908ef68946819ca1aed43541824c48'
DATAHUB_UPGRADE_IMAGE='docker.io/acryldata/datahub-upgrade@sha256:6e6b9f09165007004c20e9387e6ca1a171d1425fd76ae807b217c5dc7883ff02'
RCLONE_IMAGE='rclone/rclone:1.76.1@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134'
NESSIE_ROOT=2e1cfa82b035c26cbbbdae632cea070514eb8b773f616aaeaf668e2f0be8f10d   # Nessie's "no ancestor" commit
# = the live weyland-postgres image: the weyland database needs its `vector` extension (Debian: postgres is uid 999)
PGVECTOR_IMAGE='pgvector/pgvector:0.8.2-pg16@sha256:00ba258a66dac104fd5171074a0084462a64a1369d8513f3d0a634e2f24d15bc'
# empty, throwaway companions some apps will not start without (= the live glitchtip-valkey and data-mesh clickhouse)
VALKEY_IMAGE='valkey/valkey:8.1.8-alpine@sha256:77643d152547b446fc15cbafaff22004545663fcd40c6b28038ad283837baa75'
WEAVIATE_IMAGE='semitechnologies/weaviate:1.38.0-rc.1@sha256:47ce6a83f3bd1bc39b8baa7e06c42b57f6589a21400a33b482194bd5123c02a5'
NS=weyland
NAME=pg-app-restore-rehearsal
OLLAMA_FRONT_DOOR=192.168.1.230

usage() { echo "usage: $0 <litellm|mlflow|keycloak|unleash|glitchtip|langfuse|superset|lightdash|weyland|nessie|lakefs|datahub> [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*" >&2; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }
# Langfuse's throwaway ClickHouse is the image the repo deploys, read from its manifest so the two cannot drift (B272).
# CLICKHOUSE_IMAGE overrides it to try a ClickHouse BEFORE it is deployed (the run says so).
CLICKHOUSE_MANIFEST="$REPO_ROOT/nodes/mother/lab/weyland-platform/k8s/data-mesh/clickhouse.yaml"
if [ -n "${CLICKHOUSE_IMAGE:-}" ]; then
  CLICKHOUSE_IMAGE_NOTE="clickhouse image: ${CLICKHOUSE_IMAGE} (CLICKHOUSE_IMAGE, not the deployed one)"
else
  CLICKHOUSE_IMAGE="$(sed -n 's/^ *image: *\(clickhouse\/clickhouse-server:[^ ]*\).*/\1/p' "$CLICKHOUSE_MANIFEST" 2>/dev/null | head -1)"
  CLICKHOUSE_IMAGE_NOTE=""
fi

APP="${1:-}"; BREAK=0; BREAK_OBJECTS=0
case "${2:-}" in "") ;; --break) BREAK=1 ;; --break-objects) BREAK_OBJECTS=1 ;; *) usage ;; esac
[ "$BREAK_OBJECTS" = 0 ] || [ "$APP" = mlflow ] || [ "$APP" = langfuse ] || usage   # the apps with state in MinIO
[ "$#" -le 2 ] || usage

NO_EGRESS_PROXY="
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost' }"

# ── per-app profile ──────────────────────────────────────────────────────────────────────────────────────────────────
# DB, PORT, APP_MEMORY (the app's limit), the live pod (LIVE_SELECTOR, LIVE_CONTAINER) for the image digest, LIVE_URL (reached from rogueone),
# APP_ARGS / APP_COMMAND, APP_ENV, APP_VOLUMES / APP_MOUNTS, BREAK_SQL, COUNT_SQL with FROM_DUMP (facts compared with the
# restored rows), SEALED ("fact=ns/secret/key ...": a fingerprint fact that must equal that Secret's), EGRESS.
# An empty LIVE_URL means no live comparison: the facts are checked against the restored rows (FROM_DUMP) and EQUAL
# ("a=b": fact a must equal fact b, and not be 0). SIDECARS: extra native sidecars; APP_ENVFROM: the live ConfigMaps and
# Secrets; RUN_SECRET: a password made for this run only, kept in a Secret named like the pod (Superset's admin).
# The app connects as `postgres` with trust auth: the sidecar's Postgres listens on 127.0.0.1 inside the pod only.
APP_MEMORY=3Gi; APP_COMMAND=""; APP_VOLUMES=""; APP_MOUNTS=""; BREAK_SQL=""; COUNT_SQL=""; FROM_DUMP=""; SEALED=""; EGRESS=""
SIDECARS=""; APP_ENVFROM=""; EQUAL=""; RUN_SECRET=0; PREP_SQL=""
EXTRA_CONTAINERS=""; WAIT_CONTAINER=""; SETTLE_POLLS=1; POD_DEADLINE=2700   # a container to finish, then facts polled until they settle
DUMPS_HOST=/mnt/minio/backups; DUMP_FORMAT=""; REPLICA=0; LIVE_AT=0; replica_ip=""
VALKEY="
    - name: valkey
      image: ${VALKEY_IMAGE}
      restartPolicy: Always
      command: [valkey-server, --bind, 127.0.0.1, --save, '', --appendonly, 'no']
      startupProbe: { exec: { command: [valkey-cli, ping] }, periodSeconds: 2, failureThreshold: 60 }
      resources: { requests: { memory: 32Mi }, limits: { memory: 256Mi } }"
CLICKHOUSE="
    - name: clickhouse
      image: ${CLICKHOUSE_IMAGE}
      restartPolicy: Always
      env:   # no CLICKHOUSE_DB: the image would make it on a start-up server and restart, racing the restore (B272)
        - { name: CLICKHOUSE_USER, value: default }
        - { name: CLICKHOUSE_PASSWORD, value: rehearsal-clickhouse }
      startupProbe: { exec: { command: [clickhouse-client, --password, rehearsal-clickhouse, -q, 'SELECT 1'] }, periodSeconds: 3, failureThreshold: 100 }
      resources: { requests: { memory: 512Mi }, limits: { memory: 3Gi } }"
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
    # Artifacts (2026-12-14): the MinIO `mlflow` bucket as the NVMe backup mirror holds it (row "MinIO buckets"),
    # served read-only as S3 by rclone beside it, behind this run's key; --break-objects serves an empty bucket.
    APP_ARGS='["mlflow server --host 127.0.0.1 --port 5000 --backend-store-uri postgresql+psycopg2://postgres@127.0.0.1:5432/mlflow --artifacts-destination s3://mlflow/ --serve-artifacts --allowed-hosts \"*\" --cors-allowed-origins \"*\" --workers 2"]'
    RUN_SECRET=1
    mirror="$(kubectl get pv -o jsonpath='{.items[?(@.spec.claimRef.name=="minio-backup")].spec.local.path}{.items[?(@.spec.claimRef.name=="minio-backup")].spec.hostPath.path}' 2>/dev/null || true)"
    [[ "$mirror" == /* ]] || die "could not find the minio-backup volume's path on mother (got '${mirror}')"
    APP_VOLUMES="
    - { name: mirror, hostPath: { path: ${mirror}/minio, type: Directory } }"
    serve="exec rclone serve s3 --addr 127.0.0.1:9000 --auth-key \"rehearsal,\$SK\" --read-only /mirror"
    mirror_ro=true
    if [ "$BREAK_OBJECTS" = 1 ]; then
      APP_VOLUMES="
    - { name: mirror, emptyDir: {} }"
      serve="mkdir -p /mirror/mlflow && ${serve}"; mirror_ro=false
    fi
    SIDECARS="
    - name: rclone
      image: ${RCLONE_IMAGE}
      restartPolicy: Always
      command: [sh, -c]
      args: ['${serve}']
      env:
        - { name: SK, valueFrom: { secretKeyRef: { name: ${NAME}, key: password } } }
      startupProbe: { exec: { command: [sh, -c, 'nc -z 127.0.0.1 9000'] }, periodSeconds: 3, failureThreshold: 60 }
      resources: { requests: { memory: 64Mi }, limits: { memory: 512Mi } }
      volumeMounts:
        - { name: mirror, mountPath: /mirror, readOnly: ${mirror_ro} }"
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
        - { name: MLFLOW_S3_ENDPOINT_URL, value: 'http://127.0.0.1:9000' }
        - { name: AWS_ACCESS_KEY_ID, value: rehearsal }
        - { name: AWS_SECRET_ACCESS_KEY, valueFrom: { secretKeyRef: { name: ${NAME}, key: password } } }
        - { name: AWS_DEFAULT_REGION, value: us-east-1 }
        - { name: HTTPS_PROXY, value: 'http://127.0.0.1:9' }
        - { name: HTTP_PROXY, value: 'http://127.0.0.1:9' }
        - { name: NO_PROXY, value: '127.0.0.1,localhost,${OLLAMA_FRONT_DOOR}' }"
    # experiments the API lists = the active rows; registered models it lists = those that are not prompts
    COUNT_SQL="SELECT 'experiments=' || (SELECT count(*) FROM experiments WHERE lifecycle_stage = 'active')
      || ' registered_models=' || (SELECT count(*) FROM registered_models r WHERE NOT EXISTS (SELECT 1 FROM
      registered_model_tags t WHERE t.name = r.name AND t.key = 'mlflow.prompt.is_prompt' AND t.value = 'true'))"
    FROM_DUMP='experiments registered_models'
    EQUAL='artifacts_read=artifact_experiments'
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
  unleash)
    # Live's API is behind Keycloak forward-auth (a 307 from rogueone): compared with the restored rows. The restored
    # Unleash gets NO INIT_*_API_TOKENS, so only the restored api_tokens rows can accept the admin token.
    DB=unleash; PORT=4242; APP_MEMORY=768Mi; LIVE_SELECTOR='app=unleash'; LIVE_CONTAINER=unleash; LIVE_URL=""
    APP_ARGS='[]'
    APP_ENV="
        - { name: DATABASE_URL, value: 'postgres://postgres:trust@127.0.0.1:5432/unleash' }
        - { name: DATABASE_SSL, value: 'false' }
        - { name: CHECK_VERSION, value: 'false' }
        - { name: SEND_TELEMETRY, value: 'false' }${NO_EGRESS_PROXY}"
    COUNT_SQL="SELECT 'projects=' || (SELECT count(*) FROM projects WHERE archived_at IS NULL)
      || ' features=' || (SELECT count(*) FROM features WHERE archived_at IS NULL)
      || ' ship_flag=' || COALESCE((SELECT CASE WHEN enabled THEN 'on' ELSE 'off' END FROM feature_environments
      WHERE feature_name = 'weyland-ship-enabled' AND environment = 'development'), 'absent')"
    FROM_DUMP='projects features ship_flag'
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE api_tokens CASCADE'
    ;;
  glitchtip)
    # The proof is GlitchTip's job: accept an event sent with each app's real DSN (the two in-cluster senders).
    DB=glitchtip; PORT=8000; APP_MEMORY=768Mi; LIVE_SELECTOR='app=glitchtip-web'; LIVE_CONTAINER=glitchtip; LIVE_URL=""
    APP_ARGS='[]'
    APP_ENV="
        - { name: PORT, value: '8000' }
        - { name: SECRET_KEY, valueFrom: { secretKeyRef: { name: glitchtip-secret, key: SECRET_KEY } } }
        - { name: DATABASE_URL, value: 'postgres://postgres:trust@127.0.0.1:5432/glitchtip' }
        - { name: DATABASE_POOL_MIN_SIZE, value: '0' }
        - { name: REDIS_URL, value: 'redis://127.0.0.1:6379/0' }
        - { name: VALKEY_URL, value: 'valkey://127.0.0.1:6379/0' }
        - { name: GLITCHTIP_DOMAIN, value: 'http://127.0.0.1:8000' }
        - { name: ALLOWED_HOSTS, value: '*' }
        - { name: EMAIL_URL, value: 'consolemail://' }
        - { name: ENABLE_USER_REGISTRATION, value: 'false' }${NO_EGRESS_PROXY}"
    SIDECARS="$VALKEY"
    EQUAL='accepted=dsns'
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE projects_projectkey CASCADE'
    ;;
  langfuse)
    # Live's API is behind Keycloak forward-auth: compared with the restored rows. The live ConfigMap and Secret, with
    # every connection pointed inside the pod: SALT (API secret keys are stored hashed with it) and ENCRYPTION_KEY are
    # live's. Valkey starts empty; ClickHouse (traces, not in this dump) is restored by the clickhouse-restore init
    # container from the newest langfuse-clickhouse-backup in the MinIO REPLICA on timberback (B272), reached by
    # ClusterIP: the one egress hole. Its count of traces joins the dump's counts, so the traces Langfuse's API serves
    # must equal it. ClickHouse's password is a throwaway literal (nothing outside the pod reaches it). The
    # event-upload endpoint is a closed local port: no S3 call from Langfuse can leave.
    DB=langfuse; PORT=3000; APP_MEMORY=1536Mi; LIVE_SELECTOR='app=langfuse-web'; LIVE_CONTAINER=langfuse; LIVE_URL=""
    REPLICA=1
    [[ "$CLICKHOUSE_IMAGE" == clickhouse/clickhouse-server:*@sha256:* ]] \
      || die "could not read the ClickHouse image from ${CLICKHOUSE_MANIFEST} (got '${CLICKHOUSE_IMAGE}')"
    [ -z "$CLICKHOUSE_IMAGE_NOTE" ] || echo "$CLICKHOUSE_IMAGE_NOTE"
    replica_ip="$(kubectl -n minio get svc minio-replica -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)"
    [[ "$replica_ip" =~ ^[0-9.]+$ ]] || die "could not read the minio-replica service address (got '${replica_ip}')"
    EGRESS="
  egress:
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: minio } }, podSelector: { matchLabels: { app: minio-replica } } } ]
      ports: [ { protocol: TCP, port: 9000 } ]"
    APP_ARGS='[]'
    APP_ENVFROM="
        - { configMapRef: { name: langfuse-config } }
        - { secretRef: { name: langfuse-secret } }"
    APP_ENV="
        - { name: DATABASE_URL, value: 'postgresql://postgres:trust@127.0.0.1:5432/langfuse' }
        - { name: CLICKHOUSE_URL, value: 'http://127.0.0.1:8123' }
        - { name: CLICKHOUSE_MIGRATION_URL, value: 'clickhouse://127.0.0.1:9000' }
        - { name: CLICKHOUSE_USER, value: default }
        - { name: CLICKHOUSE_PASSWORD, value: rehearsal-clickhouse }
        - { name: REDIS_CONNECTION_STRING, value: 'redis://127.0.0.1:6379' }
        - { name: LANGFUSE_S3_EVENT_UPLOAD_ENDPOINT, value: 'http://127.0.0.1:9' }
        - { name: NEXTAUTH_URL, value: 'http://127.0.0.1:3000' }${NO_EGRESS_PROXY}"
    SIDECARS="${CLICKHOUSE}
    - name: clickhouse-restore
      image: ${CLICKHOUSE_IMAGE}
      command: [sh, /rehearsal/clickhouse-restore.sh]
      env:
        - { name: S3_ENDPOINT, value: 'http://${replica_ip}:9000' }
        - { name: S3_BUCKET, value: langfuse }
        - { name: S3_PREFIX, value: clickhouse-backup }
        - { name: DATABASE, value: langfuse }
        - { name: CLICKHOUSE_PASSWORD, value: rehearsal-clickhouse }
        - { name: S3_ACCESS_KEY, valueFrom: { secretKeyRef: { name: ${NAME}, key: s3-access } } }
        - { name: S3_SECRET_KEY, valueFrom: { secretKeyRef: { name: ${NAME}, key: s3-secret } } }
        - { name: BREAK_TRACES, value: \"${BREAK_OBJECTS}\" }
      resources: { requests: { memory: 64Mi }, limits: { memory: 512Mi } }
      volumeMounts:
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }${VALKEY}"
    COUNT_SQL="SELECT 'projects=' || (SELECT count(*) FROM projects WHERE deleted_at IS NULL)
      || ' prompt_names=' || (SELECT count(DISTINCT (project_id, name)) FROM prompts)
      || ' prompt_versions=' || (SELECT count(*) FROM prompts)
      || ' llm_connections=' || (SELECT count(*) FROM llm_api_keys)"
    FROM_DUMP='projects prompt_names prompt_versions llm_connections traces'
    EQUAL='accepted=keypairs'
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE api_keys CASCADE'
    ;;
  superset)
    # Its Secrets live in data-mesh. No agent holds a Superset password, so the restored copy gets a rehearsal-only
    # admin (its password made for this run, in a Secret deleted on exit); the saved connections it reads back are
    # still decrypted with live's SUPERSET_SECRET_KEY. Compared with the restored rows.
    NS=data-mesh; DB=superset; PORT=8088; APP_MEMORY=1Gi; LIVE_SELECTOR='app=superset,release=superset'
    LIVE_CONTAINER=superset; LIVE_URL=""; RUN_SECRET=1
    APP_COMMAND='[/bin/sh, -c]'
    APP_ARGS='[". /app/pythonpath/superset_bootstrap.sh; superset fab create-admin --username rehearsal-admin --firstname Restore --lastname Rehearsal --email rehearsal@weyland.lab --password \"$REHEARSAL_ADMIN_PASSWORD\" && exec /usr/bin/run-server.sh"]'
    APP_ENVFROM="
        - { secretRef: { name: superset-env } }"
    skey=""
    [ "$BREAK" = 1 ] && skey="
        - { name: SUPERSET_SECRET_KEY, value: rehearsal-wrong-key }"
    APP_ENV="
        - { name: SUPERSET_PORT, value: '8088' }
        - { name: SUPERSET_CONFIG_PATH, value: /rehearsal/superset_config.py }
        - { name: REHEARSAL_ADMIN_PASSWORD, valueFrom: { secretKeyRef: { name: ${NAME}, key: password } } }
        - { name: DB_HOST, value: 127.0.0.1 }
        - { name: DB_USER, value: postgres }
        - { name: DB_PORT, value: '5432' }
        - { name: REDIS_HOST, value: 127.0.0.1 }
        - { name: REDIS_PORT, value: '6379' }
        - { name: REDIS_PROTO, value: redis }
        - { name: REDIS_USER, value: '' }${skey}${NO_EGRESS_PROXY}"
    APP_VOLUMES="
    - { name: superset-config, secret: { secretName: superset-config } }
    - { name: weyland-ca, secret: { secretName: weyland-mkcert-ca } }"
    APP_MOUNTS="
        - { name: superset-config, mountPath: /app/pythonpath, readOnly: true }
        - { name: weyland-ca, mountPath: /etc/ssl/weyland-ca, readOnly: true }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }"
    SIDECARS="$VALKEY"
    COUNT_SQL="SELECT 'dashboards=' || (SELECT count(*) FROM dashboards) || ' charts=' || (SELECT count(*) FROM slices)
      || ' datasets=' || (SELECT count(*) FROM tables) || ' databases=' || (SELECT count(*) FROM dbs)"
    FROM_DUMP='dashboards charts datasets databases'
    EQUAL='databases_readable=databases'
    ;;
  lightdash)
    # Its Secrets live in data-mesh. No agent holds a Lightdash token, so the sidecar adds one made for this run to the
    # restored copy (for the org admin; SHA-256, the form Lightdash still accepts for older tokens; 1 hour). Reading a
    # project back decrypts its warehouse connection with live's LIGHTDASH_SECRET. Compared with the restored rows.
    NS=data-mesh; DB=lightdash; PORT=8080; APP_MEMORY=1536Mi; LIVE_CONTAINER=lightdash; LIVE_URL=""; RUN_SECRET=1
    LIVE_SELECTOR='app.kubernetes.io/name=lightdash,app.kubernetes.io/component=backend'
    APP_ARGS='[]'
    APP_ENVFROM="
        - { configMapRef: { name: lightdash } }
        - { secretRef: { name: lightdash-secret } }"
    lsecret=""
    [ "$BREAK" = 1 ] && lsecret="
        - { name: LIGHTDASH_SECRET, value: rehearsal-wrong-secret }"
    APP_ENV="
        - { name: PGHOST, value: 127.0.0.1 }
        - { name: PGPORT, value: '5432' }
        - { name: PGUSER, value: postgres }
        - { name: PGPASSWORD, value: trust }
        - { name: PGDATABASE, value: lightdash }
        - { name: S3_ENDPOINT, value: 'http://127.0.0.1:9' }
        - { name: SCHEDULER_ENABLED, value: 'false' }${lsecret}${NO_EGRESS_PROXY}"
    PREP_SQL="INSERT INTO personal_access_tokens (created_by_user_id, description, token_hash, expires_at)
      SELECT u.user_id, 'B273 restore rehearsal', encode(sha256(convert_to(:'token', 'UTF8')), 'hex'),
      now() + interval '1 hour' FROM users u JOIN organization_memberships m ON m.user_id = u.user_id
      WHERE m.role = 'admin' ORDER BY u.user_id LIMIT 1"
    COUNT_SQL="SELECT 'projects=' || (SELECT count(*) FROM projects) || ' spaces=' || (SELECT count(*) FROM spaces)
      || ' charts=' || (SELECT count(*) FROM saved_queries) || ' dashboards=' || (SELECT count(*) FROM dashboards)"
    FROM_DUMP='projects spaces charts dashboards'
    EQUAL='warehouses_readable=projects'
    ;;
  weyland)
    # The tool server is the app that reads the weyland database back: context search over pgvector (the query is
    # embedded by the model baked into its image) and the eval history. Its content guard fails open, so it answers
    # with no guard; every other backend is left unreachable. It refuses to start without both database passwords, so
    # NEO4J_PASSWORD is live's ref (Neo4j is never reached), nor without connecting to Weaviate at start (the one
    # backend it connects to eagerly), so an empty Weaviate runs beside it on 8081. Compared with the restored rows.
    SIDECARS="
    - name: weaviate
      image: ${WEAVIATE_IMAGE}
      restartPolicy: Always
      args: [--host, 127.0.0.1, --port, '8081', --scheme, http]
      env:
        - { name: AUTHENTICATION_ANONYMOUS_ACCESS_ENABLED, value: 'true' }
        - { name: PERSISTENCE_DATA_PATH, value: /tmp/weaviate }
        - { name: DEFAULT_VECTORIZER_MODULE, value: none }
        - { name: CLUSTER_HOSTNAME, value: node1 }
        - { name: GRPC_PORT, value: '50051' }
      startupProbe: { exec: { command: [wget, -q, -O, /dev/null, http://127.0.0.1:8081/v1/.well-known/ready] }, periodSeconds: 3, failureThreshold: 100 }
      resources: { requests: { memory: 128Mi }, limits: { memory: 1Gi } }"
    DB=weyland; PORT=8080; APP_MEMORY=3Gi; LIVE_SELECTOR='app=weyland-tool-server'; LIVE_CONTAINER=weyland-tool-server
    LIVE_URL=""; PG_IMAGE="$PGVECTOR_IMAGE"; PG_UID=999   # postgres:17-alpine has no `vector`: 13 restore errors
    APP_ARGS='[]'
    APP_ENV="
        - { name: WEYLAND_DB_HOST, value: 127.0.0.1 }
        - { name: WEYLAND_DB_PORT, value: '5432' }
        - { name: WEYLAND_DB_NAME, value: weyland }
        - { name: WEYLAND_DB_USER, value: postgres }
        - { name: WEYLAND_DB_PASSWORD, value: trust }
        - { name: NEO4J_PASSWORD, valueFrom: { secretKeyRef: { name: neo4j-secret, key: password } } }
        - { name: WEAVIATE_HOST, value: 127.0.0.1 }
        - { name: WEAVIATE_PORT, value: '8081' }
        - { name: GUARD_BASE_URL, value: 'http://127.0.0.1:9' }
        - { name: OLLAMA_BASE_URL, value: 'http://127.0.0.1:9/v1' }${NO_EGRESS_PROXY}"
    COUNT_SQL="SELECT 'latest_run=' || (SELECT max(id) FROM eval_runs)
      || ' leaderboard_models=' || (SELECT count(DISTINCT r.model) FROM eval_results r JOIN eval_scores s
      ON s.result_id = r.id WHERE r.run_id = (SELECT max(id) FROM eval_runs WHERE status = 'scored'))"
    FROM_DUMP='latest_run leaderboard_models'
    EQUAL='search_hits=search_limit'
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE rag_chunks CASCADE'
    ;;
  nessie|lakefs)
    # The data mesh (row "Postgres — data mesh"): the pg-backup CronJob's -Fc dump on PVC data-mesh-backup, and the
    # objects read IN PLACE from the MinIO replica on timberback (the owner's choice, 2026-12-14: it alone holds
    # `datasets`, where lakeFS keeps its objects, and `warehouse`), reached by ClusterIP (no DNS): the one egress hole.
    NS=data-mesh; DB="$APP"; DUMP_FORMAT=custom; REPLICA=1; LIVE_URL=""
    DUMPS_HOST="$(kubectl get pv -o jsonpath='{.items[?(@.spec.claimRef.name=="data-mesh-backup")].spec.local.path}' 2>/dev/null || true)"
    [[ "$DUMPS_HOST" == /* ]] || die "could not find the data-mesh-backup volume's path on mother (got '${DUMPS_HOST}')"
    replica_ip="$(kubectl -n minio get svc minio-replica -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)"
    [[ "$replica_ip" =~ ^[0-9.]+$ ]] || die "could not read the minio-replica service address (got '${replica_ip}')"
    EGRESS="
  egress:
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: minio } }, podSelector: { matchLabels: { app: minio-replica } } } ]
      ports: [ { protocol: TCP, port: 9000 } ]"
    s3_access="{ secretKeyRef: { name: ${NAME}, key: s3-access } }"
    s3_secret="{ secretKeyRef: { name: ${NAME}, key: s3-secret } }"
    APP_ARGS='[]'
    ;;&
  nessie)
    # Live is asked, from inside its own pod (no NodePort; its Python is 3.9), for its tables at the restored commit.
    PORT=19120; APP_MEMORY=2Gi; LIVE_SELECTOR='app=nessie'; LIVE_CONTAINER=nessie; LIVE_AT=1
    APP_ENV="
        - { name: NESSIE_VERSION_STORE_TYPE, value: JDBC2 }
        - { name: NESSIE_VERSION_STORE_PERSIST_JDBC_DATASOURCE, value: postgresql }
        - { name: QUARKUS_DATASOURCE_POSTGRESQL_DB_KIND, value: postgresql }
        - { name: QUARKUS_DATASOURCE_POSTGRESQL_JDBC_URL, value: 'jdbc:postgresql://127.0.0.1:5432/nessie' }
        - { name: QUARKUS_DATASOURCE_POSTGRESQL_USERNAME, value: postgres }
        - { name: QUARKUS_DATASOURCE_POSTGRESQL_PASSWORD, value: trust }
        - { name: NESSIE_CATALOG_DEFAULT_WAREHOUSE, value: warehouse }
        - { name: NESSIE_CATALOG_WAREHOUSES_WAREHOUSE_LOCATION, value: 's3://warehouse/' }
        - { name: NESSIE_CATALOG_SERVICE_S3_DEFAULT_OPTIONS_ENDPOINT, value: 'http://${replica_ip}:9000/' }
        - { name: NESSIE_CATALOG_SERVICE_S3_DEFAULT_OPTIONS_REGION, value: us-east-1 }
        - { name: NESSIE_CATALOG_SERVICE_S3_DEFAULT_OPTIONS_PATH_STYLE_ACCESS, value: 'true' }
        - { name: NESSIE_CATALOG_SERVICE_S3_DEFAULT_OPTIONS_AUTH_TYPE, value: STATIC }
        - { name: NESSIE_CATALOG_SERVICE_S3_DEFAULT_OPTIONS_ACCESS_KEY, value: 'urn:nessie-secret:quarkus:s3creds' }
        - { name: S3CREDS_NAME, valueFrom: ${s3_access} }
        - { name: S3CREDS_SECRET, valueFrom: ${s3_secret} }"
    EQUAL='tables_loaded=tables manifests_present=tables'
    [ "$BREAK" = 1 ] && BREAK_SQL='TRUNCATE objs2, refs2'
    ;;
  lakefs)
    # Live via its NodePort with the real key (Secret lakefs-creds, every lakeFS client's): repos and branches must
    # match, and one object per repo must read back, the restored one from the replica.
    PORT=8000; APP_MEMORY=1Gi; LIVE_SELECTOR='app=lakefs'; LIVE_CONTAINER=lakefs
    LIVE_URL="${LAKEFS_URL:-http://192.168.1.243:30800}"
    ekey="{ name: LAKEFS_AUTH_ENCRYPT_SECRET_KEY, valueFrom: { secretKeyRef: { name: lakefs-secret, key: encrypt-key } } }"
    [ "$BREAK" = 1 ] && ekey="{ name: LAKEFS_AUTH_ENCRYPT_SECRET_KEY, value: rehearsal-wrong-key }"
    APP_ENV="
        - ${ekey}
        - { name: LAKEFS_DATABASE_TYPE, value: postgres }
        - { name: LAKEFS_DATABASE_POSTGRES_CONNECTION_STRING, value: 'postgres://postgres:trust@127.0.0.1:5432/lakefs?sslmode=disable' }
        - { name: LAKEFS_BLOCKSTORE_TYPE, value: s3 }
        - { name: LAKEFS_BLOCKSTORE_S3_ENDPOINT, value: 'http://${replica_ip}:9000' }
        - { name: LAKEFS_BLOCKSTORE_S3_FORCE_PATH_STYLE, value: 'true' }
        - { name: LAKEFS_BLOCKSTORE_S3_REGION, value: us-east-1 }
        - { name: LAKEFS_BLOCKSTORE_S3_DISCOVER_BUCKET_REGION, value: 'false' }
        - { name: LAKEFS_BLOCKSTORE_S3_CREDENTIALS_ACCESS_KEY_ID, valueFrom: ${s3_access} }
        - { name: LAKEFS_BLOCKSTORE_S3_CREDENTIALS_SECRET_ACCESS_KEY, valueFrom: ${s3_secret} }
        - { name: LAKEFS_STATS_ENABLED, value: 'false' }"
    EQUAL='objects_readable=repos'
    ;;
  datahub)
    # The documented restore (docs/dr.md row "DataHub metadata"), never exercised before 2026-12-14: the `datahub`
    # database from the core dump, then the search index rebuilt by `RestoreIndices`. Beside it, an EMPTY OpenSearch and
    # an EMPTY Redpanda (live's images, by digest); then the upgrade image runs SystemUpdateBlocking (indices, topics)
    # and RestoreIndices, as init containers, before live's GMS starts. The live system-update Job's environment is NOT
    # copied: its DATAHUB_UPGRADE_K8_* settings scale down and patch LIVE Deployments through the API (this pod has no
    # token and no route there anyway). Counts per type are checked against the restored rows (live's catalog keeps
    # changing after the dump; the same formula equals live's index on live, 2026-12-14).
    NS=data-mesh; DB=datahub; PORT=8080; APP_MEMORY=3Gi
    LIVE_SELECTOR='app.kubernetes.io/name=datahub-gms'; LIVE_CONTAINER=datahub-gms; LIVE_URL=""
    common="
        - { name: EBEAN_DATASOURCE_USERNAME, value: postgres }
        - { name: EBEAN_DATASOURCE_PASSWORD, value: trust }
        - { name: EBEAN_DATASOURCE_HOST, value: '127.0.0.1:5432' }
        - { name: EBEAN_DATASOURCE_URL, value: 'jdbc:postgresql://127.0.0.1:5432/datahub' }
        - { name: EBEAN_DATASOURCE_DRIVER, value: org.postgresql.Driver }
        - { name: KAFKA_BOOTSTRAP_SERVER, value: '127.0.0.1:9092' }
        - { name: KAFKA_SCHEMAREGISTRY_URL, value: 'http://127.0.0.1:8080/schema-registry/api/' }
        - { name: SCHEMA_REGISTRY_TYPE, value: INTERNAL }
        - { name: ELASTICSEARCH_HOST, value: 127.0.0.1 }
        - { name: ELASTICSEARCH_PORT, value: '9200' }
        - { name: ELASTICSEARCH_USE_SSL, value: 'false' }
        - { name: ELASTICSEARCH_SHIM_ENGINE_TYPE, value: AUTO_DETECT }
        - { name: ELASTICSEARCH_SHIM_AUTO_DETECT, value: 'true' }
        - { name: GRAPH_SERVICE_IMPL, value: elasticsearch }
        - { name: ENTITY_REGISTRY_CONFIG_PATH, value: /datahub/datahub-gms/resources/entity-registry.yml }
        - { name: METADATA_SERVICE_AUTH_ENABLED, value: 'true' }
        - { name: DATAHUB_SYSTEM_CLIENT_ID, value: __datahub_system }
        - { name: DATAHUB_SYSTEM_CLIENT_SECRET, valueFrom: { secretKeyRef: { name: datahub-auth-secrets, key: system_client_secret } } }
        - { name: DATAHUB_TOKEN_SERVICE_SIGNING_KEY, valueFrom: { secretKeyRef: { name: datahub-auth-secrets, key: token_service_signing_key } } }
        - { name: DATAHUB_TOKEN_SERVICE_SALT, valueFrom: { secretKeyRef: { name: datahub-auth-secrets, key: token_service_salt } } }
        - { name: ENTITY_VERSIONING_ENABLED, value: 'false' }
        - { name: DATAHUB_REVISION, value: '1' }"
    upgrade_env="${common}
        - { name: DATAHUB_GMS_HOST, value: 127.0.0.1 }
        - { name: DATAHUB_GMS_PORT, value: '8080' }
        - { name: DATAHUB_PRECREATE_TOPICS, value: 'true' }
        - { name: USE_CONFLUENT_SCHEMA_REGISTRY, value: 'false' }
        - { name: DATAHUB_SQL_SETUP_ENABLED, value: 'false' }"
    # RestoreIndices sends every aspect through Kafka, serialized by the schema registry GMS itself serves, and GMS's
    # consumer writes the index: so it runs BESIDE GMS, once GMS answers (as an init container it failed: connection
    # refused on /schema-registry, 2026-12-14). The script waits for it to exit 0, then for the index to settle.
    EXTRA_CONTAINERS="
    - name: restore-indices
      image: ${DATAHUB_UPGRADE_IMAGE}
      command: [sh, -c]
      args: ['until curl -sf http://127.0.0.1:8080/health; do sleep 5; done; exec /datahub/datahub-upgrade/scripts/start.sh -u RestoreIndices']
      env:${upgrade_env}
      resources: { requests: { memory: 1Gi }, limits: { memory: 2Gi } }"
    # it sends ~314k rows in 3 minutes, and GMS's one consumer indexes ~80 a second: about 70 minutes (2026-12-14)
    WAIT_CONTAINER='restore-indices'; SETTLE_POLLS=480; POD_DEADLINE=10800
    if [ "$BREAK" = 1 ]; then   # the fail-closed proof: the database is restored, the index never rebuilt
      EXTRA_CONTAINERS=""; WAIT_CONTAINER=""; SETTLE_POLLS=3
    fi
    SIDECARS="
    - name: opensearch
      image: ${OPENSEARCH_IMAGE}
      restartPolicy: Always
      env:
        - { name: discovery.type, value: single-node }
        - { name: network.host, value: 127.0.0.1 }
        - { name: DISABLE_SECURITY_PLUGIN, value: 'true' }
        - { name: DISABLE_INSTALL_DEMO_CONFIG, value: 'true' }
        - { name: OPENSEARCH_JAVA_OPTS, value: '-Xms1g -Xmx1g' }
      startupProbe: { exec: { command: [sh, -c, 'curl -sf http://127.0.0.1:9200/_cluster/health'] }, periodSeconds: 5, failureThreshold: 120 }
      resources: { requests: { memory: 1536Mi }, limits: { memory: 2Gi } }
    - name: redpanda
      image: ${REDPANDA_IMAGE}
      restartPolicy: Always
      args: [redpanda, start, --mode=dev-container, --smp=1, --overprovisioned, --memory=1G, --reserve-memory=0M,
             --check=false, '--kafka-addr=PLAINTEXT://127.0.0.1:9092', '--advertise-kafka-addr=PLAINTEXT://127.0.0.1:9092',
             '--rpc-addr=127.0.0.1:33145', '--advertise-rpc-addr=127.0.0.1:33145']
      startupProbe: { exec: { command: [sh, -c, 'h=\$(rpk cluster health -X admin.hosts=127.0.0.1:9644); case \"\$h\" in *Healthy:*true*) exit 0;; esac; exit 1'] }, periodSeconds: 5, failureThreshold: 120 }
      resources: { requests: { memory: 1Gi }, limits: { memory: 1536Mi } }
    - name: system-update
      image: ${DATAHUB_UPGRADE_IMAGE}
      args: [-u, SystemUpdateBlocking]
      env:${upgrade_env}
      resources: { requests: { memory: 1Gi }, limits: { memory: 2Gi } }"
    APP_ARGS='[]'
    APP_ENV="${common}
        - { name: SECRET_SERVICE_ENCRYPTION_KEY, valueFrom: { secretKeyRef: { name: datahub-encryption-secrets, key: encryption_key_secret } } }
        - { name: MCE_CONSUMER_ENABLED, value: 'true' }
        - { name: MAE_CONSUMER_ENABLED, value: 'true' }
        - { name: PE_CONSUMER_ENABLED, value: 'true' }
        - { name: UI_INGESTION_ENABLED, value: 'false' }
        - { name: REST_API_AUTHORIZATION_ENABLED, value: 'true' }
        - { name: SKIP_ELASTICSEARCH_CHECK, value: 'false' }"
    # per type: the restored entities whose status is not removed (on live this equals live's index, 2026-12-14)
    COUNT_SQL="WITH u AS (SELECT DISTINCT urn, split_part(urn, ':', 3) AS t FROM metadata_aspect_v2 WHERE version = 0),
      r AS (SELECT urn FROM metadata_aspect_v2 WHERE version = 0 AND aspect = 'status'
            AND (metadata::json->>'removed')::boolean)
      SELECT string_agg('n_' || t || '=' || n, ' ' ORDER BY t) FROM (SELECT t, count(*) AS n FROM u
      WHERE urn NOT IN (SELECT urn FROM r) GROUP BY t) c"
    FROM_DUMP='n_dataset n_chart n_schemaField n_glossaryTerm n_container n_tag n_dashboard n_application n_glossaryNode n_dataJob n_mlModel n_dataProduct n_domain'
    EQUAL='found=searched'
    ;;
  *) usage ;;
esac

# ── the credential (never in a manifest or the output; it reaches facts.py on stdin) ──────────────────────────────────
creds=""
run_pw=""
if [ "$RUN_SECRET" = 1 ]; then   # 48 hex, made for this run (Superset's admin password, Lightdash's token)
  run_pw="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  [ "${#run_pw}" -eq 48 ] || die "could not make this run's credential"
fi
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
  unleash)
    creds="$(kubectl -n "$NS" get secret unleash-secret -o go-template='{{.data.INIT_ADMIN_API_TOKENS | base64decode}}' 2>/dev/null | cut -d, -f1 || true)"
    [ -n "$creds" ] || die "could not read the admin token from Secret unleash-secret"
    ;;
  glitchtip)
    for s in tool-server-sentry dagster-sentry; do   # the two in-cluster senders (docs/runbooks/glitchtip.md)
      dsn="$(kubectl -n "$NS" get secret "$s" -o go-template='{{.data.SENTRY_DSN | base64decode}}' 2>/dev/null || true)"
      [ -n "$dsn" ] || die "could not read SENTRY_DSN from Secret ${s}"
      creds="${creds:+$creds
}${dsn}"
    done
    ;;
  langfuse)
    if [ -z "${LANGFUSE_PUBLIC_KEY:-}" ] && [ -f "$REPO_ROOT/scripts/.env" ]; then
      set -a; . "$REPO_ROOT/scripts/.env"; set +a
    fi
    for v in LANGFUSE_PUBLIC_KEY LANGFUSE_SECRET_KEY LANGFUSE_DIFY_PUBLIC_KEY LANGFUSE_DIFY_SECRET_KEY; do
      [ -n "${!v:-}" ] || die "$v is not set (scripts/.env)"
    done
    creds="$(printf '%s\n' "$LANGFUSE_PUBLIC_KEY" "$LANGFUSE_SECRET_KEY" "$LANGFUSE_DIFY_PUBLIC_KEY" "$LANGFUSE_DIFY_SECRET_KEY")"
    ;;
  superset)
    creds="$(printf 'rehearsal-admin\n%s\n' "$run_pw")"
    ;;
  lightdash) creds="$run_pw" ;;
  datahub)
    creds="$(kubectl -n "$NS" get secret datahub-auth-secrets -o go-template='{{.data.system_client_secret | base64decode}}' 2>/dev/null || true)"
    [ -n "$creds" ] || die "could not read the system client secret from Secret datahub-auth-secrets"
    ;;
  lakefs)
    creds="$(kubectl -n "$NS" get secret lakefs-creds -o go-template='{{.data.LAKEFS_ACCESS_KEY_ID | base64decode}}{{"\n"}}{{.data.LAKEFS_SECRET_ACCESS_KEY | base64decode}}{{"\n"}}' 2>/dev/null || true)"
    [ "$(grep -c . <<<"$creds")" -eq 2 ] || die "could not read the lakeFS key from Secret lakefs-creds"
    ;;
esac
s3_user=""; s3_pass=""
if [ "$REPLICA" = 1 ]; then   # the replica's root credential (Secret minio/minio-creds): a Secret for this run only
  s3="$(kubectl -n minio get secret minio-creds -o go-template='{{.data.MINIO_ROOT_USER | base64decode}}{{"\n"}}{{.data.MINIO_ROOT_PASSWORD | base64decode}}{{"\n"}}' 2>/dev/null || true)"
  s3_user="$(sed -n 1p <<<"$s3")"; s3_pass="$(sed -n 2p <<<"$s3")"
  [ -n "$s3_user" ] && [ -n "$s3_pass" ] || die "could not read the replica's credential from Secret minio/minio-creds"
  [ "$APP" = nessie ] && creds="$(printf '%s\n%s\nhttp://%s:9000\n' "$s3_user" "$s3_pass" "$replica_ip")"
fi

# ── live facts and the live image ────────────────────────────────────────────────────────────────────────────────────
feed() { if [ -n "$creds" ]; then printf '%s\n' "$creds"; fi; }   # MLflow takes none: empty stdin
live="facts: auth=ok"   # no live comparison: every fact is checked against the restored rows (FROM_DUMP, EQUAL)
if [ -n "$LIVE_URL" ]; then
  live="$(feed | python3 "$FACTS" "$APP" "$LIVE_URL" --wait 30 2>/dev/null || true)"
  [[ "$live" == "facts: auth=ok "* ]] || die "could not read the live $APP's facts to compare against (got '${live}')"
fi

image="$(kubectl -n "$NS" get pod -l "$LIVE_SELECTOR" \
  -o jsonpath="{.items[0].status.containerStatuses[?(@.name==\"${LIVE_CONTAINER}\")].imageID}" 2>/dev/null || true)"
image="${image#docker-pullable://}"
[[ "$image" =~ @sha256:[0-9a-f]+$ ]] || die "the live $APP image has no digest to pin (got '${image}')"
# A trial of a release BEFORE it is deployed (B272: Langfuse v4 on a restored copy, so its one-way migrations run here
# first): APP_IMAGE replaces the live image, APP_EXTRA_ENV adds `KEY=value` words to the app's env. Both are printed.
if [ -n "${APP_IMAGE:-}" ]; then
  [[ "$APP_IMAGE" =~ @sha256:[0-9a-f]+$ ]] || die "APP_IMAGE must be pinned by digest (got '${APP_IMAGE}')"
  image="$APP_IMAGE"
  echo "app image: ${APP_IMAGE} (APP_IMAGE, not the live one)"
fi
if [ -n "${APP_EXTRA_ENV:-}" ]; then
  for kv in $APP_EXTRA_ENV; do
    [[ "$kv" =~ ^[A-Z][A-Z0-9_]*=[A-Za-z0-9._:/-]*$ ]] || die "APP_EXTRA_ENV words must be KEY=value (got '${kv}')"
    APP_ENV="${APP_ENV}
        - { name: ${kv%%=*}, value: '${kv#*=}' }"
  done
  echo "app extra env: ${APP_EXTRA_ENV} (APP_EXTRA_ENV)"
fi

# ── the pod ──────────────────────────────────────────────────────────────────────────────────────────────────────────
cleanup() {
  kubectl -n "$NS" delete pod "$NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl -n "$NS" delete configmap "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n "$NS" delete networkpolicy "$NAME" --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n "$NS" delete secret "$NAME" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup
# a same-named pod from an earlier run may still be terminating: wait it out, or the new run attaches to a dying pod
kubectl -n "$NS" wait --for=delete pod/"$NAME" --timeout=120s >/dev/null 2>&1 || true

kubectl -n "$NS" create configmap "$NAME" --from-file=facts.py="$FACTS" --from-file=postgres.sh="$SIDECAR" \
  --from-file=superset_config.py="$SUPERSET_CONFIG" --from-file=clickhouse-restore.sh="$CH_RESTORE_SH" >/dev/null
if [ "$RUN_SECRET" = 1 ]; then   # the password reaches the Secret on stdin: never argv, never the manifest
  printf '%s' "$run_pw" | kubectl -n "$NS" create secret generic "$NAME" --from-file=password=/dev/stdin >/dev/null
fi
if [ "$REPLICA" = 1 ]; then
  printf 's3-access=%s\ns3-secret=%s\n' "$s3_user" "$s3_pass" \
    | kubectl -n "$NS" create secret generic "$NAME" --from-env-file=/dev/stdin >/dev/null
fi

# the SQL goes into the manifest as a YAML double-quoted string
yq_str() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$(printf '%s' "$s" | tr '\n' ' ')"; }
command_line=""
[ -n "$APP_COMMAND" ] && command_line="
      command: ${APP_COMMAND}"
prep_token=""   # the sidecar reads this run's token from the Secret: never the manifest
[ -n "$PREP_SQL" ] && prep_token="
        - { name: REHEARSAL_TOKEN, valueFrom: { secretKeyRef: { name: ${NAME}, key: password } } }"
envfrom_line=""
[ -n "$APP_ENVFROM" ] && envfrom_line="
      envFrom:${APP_ENVFROM}"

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
  activeDeadlineSeconds: ${POD_DEADLINE}
  terminationGracePeriodSeconds: 5   # the checker sleeps as PID 1 and ignores SIGTERM
  automountServiceAccountToken: false
  enableServiceLinks: false
  volumes:
    - { name: dumps, hostPath: { path: ${DUMPS_HOST}, type: Directory } }
    - { name: pgdata, emptyDir: {} }
    - { name: rehearsal, configMap: { name: ${NAME} } }${APP_VOLUMES}
  initContainers:
    - name: postgres
      image: ${PG_IMAGE}
      restartPolicy: Always
      securityContext: { runAsUser: ${PG_UID}, runAsGroup: ${PG_UID}, allowPrivilegeEscalation: false }
      command: [sh, /rehearsal/postgres.sh]
      env:
        - { name: DB, value: ${DB} }
        - { name: DUMP_FORMAT, value: ${DUMP_FORMAT:-plain} }
        - { name: BREAK_SQL, value: $(yq_str "$BREAK_SQL") }
        - { name: PREP_SQL, value: $(yq_str "$PREP_SQL") }${prep_token}
        - { name: COUNT_SQL, value: $(yq_str "$COUNT_SQL") }
      startupProbe: { exec: { command: [test, -f, /pgdata/ready] }, periodSeconds: 10, failureThreshold: 240 }
      resources: { requests: { memory: 256Mi, cpu: 250m }, limits: { memory: 2Gi } }
      volumeMounts:
        - { name: dumps, mountPath: /dumps, readOnly: true }
        - { name: pgdata, mountPath: /pgdata }
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }${SIDECARS}
  containers:
    - name: app
      image: ${image}${command_line}
      args: ${APP_ARGS}${envfrom_line}
      env:${APP_ENV}
      resources: { requests: { memory: 512Mi, cpu: 200m }, limits: { memory: ${APP_MEMORY} } }
      volumeMounts:${APP_MOUNTS:- []}
    - name: checker
      image: ${PY_IMAGE}
      securityContext: { runAsUser: 65534, runAsGroup: 65534, allowPrivilegeEscalation: false }
      command: [sleep, "$((POD_DEADLINE - 300))"]
      resources: { requests: { memory: 32Mi }, limits: { memory: 128Mi } }
      volumeMounts:
        - { name: rehearsal, mountPath: /rehearsal, readOnly: true }${EXTRA_CONTAINERS}
YAML

echo "→ rehearsing $APP on the newest dump (restores the $DB database first; several minutes)…"
phase=""
for _ in $(seq 1 240); do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in Running|Succeeded|Failed) break ;; esac
  sleep 10
done
pglog="$(kubectl -n "$NS" logs "$NAME" -c postgres 2>/dev/null | grep -E '^(dump|restore errors|prep|counts|--break):|^ERROR|^psql:.*ERROR|^pg_restore: error' || true)"
printf '%s\n' "$pglog"
restore="$(sed -n 's/^restore errors: //p' <<<"$pglog" | head -1)"
[ -n "$restore" ] || die "no restore line from the postgres sidecar (the pod is in phase '${phase:-unknown}')"
[ "$restore" = 0 ] || fail "restore: ${restore} errors restoring the ${DB} database"
if [ -n "$PREP_SQL" ]; then
  grep -q '^prep: ran$' <<<"$pglog" || die "the rehearsal token was not added ($(grep -m1 '^prep:' <<<"$pglog" || echo 'no prep line'))"
fi
if [ -n "$BREAK_SQL" ]; then
  grep -q '^--break: ran ' <<<"$pglog" || die "--break did not run ($(grep -m1 '^--break:' <<<"$pglog" || echo 'no --break line'))"
fi
if [ "$APP" = langfuse ]; then   # B272: the ClickHouse half, restored from the replica by its own init container
  chlog="$(kubectl -n "$NS" logs "$NAME" -c clickhouse-restore 2>/dev/null | grep -E '^(clickhouse|--break-objects):' || true)"
  printf '%s\n' "$chlog"
  grep -q '^clickhouse: ' <<<"$chlog" || die "no line from the ClickHouse restore step (the pod is in phase '${phase:-unknown}')"
  cherr="$(sed -n 's/^clickhouse: error=//p' <<<"$chlog" | head -1)"
  [ -z "$cherr" ] || fail "restore: clickhouse: ${cherr}"
  chtraces="$(sed -n 's/^clickhouse: backup=[^ ]* traces=\([0-9]*\).*/\1/p' <<<"$chlog" | head -1)"
  [ -n "$chtraces" ] || die "the ClickHouse restore step printed no trace count ($(head -1 <<<"$chlog"))"
  if [ "$BREAK_OBJECTS" = 1 ]; then
    grep -q '^--break-objects: ran ' <<<"$chlog" || die "--break-objects did not run ($(grep -m1 '^--break-objects:' <<<"$chlog" || echo 'no --break-objects line'))"
  fi
  pglog="$(sed "s/^counts: /counts: traces=${chtraces} /" <<<"$pglog")"   # compared like the dump's own counts
fi
if [ "$phase" != Running ]; then   # name every container that exited non-zero, with its log tail, before the pod goes
  exits="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{range .status.initContainerStatuses[*]}{.name}={.state.terminated.exitCode} {end}{range .status.containerStatuses[*]}{.name}={.state.terminated.exitCode} {end}' 2>/dev/null || true)"
  for pair in $exits; do
    c="${pair%%=*}"; code="${pair#*=}"
    [ -n "$code" ] && [ "$code" != 0 ] || continue
    echo "  ${c} exited ${code}" >&2
    # its error lines first (a JVM's last lines are its shutdown), then its last 5
    kubectl -n "$NS" logs "$NAME" -c "$c" 2>/dev/null > "/tmp/rehearsal-$$-$c.log" || true
    { grep -E 'ERROR|Exception|FAIL' "/tmp/rehearsal-$$-$c.log" | head -15; tail -5 "/tmp/rehearsal-$$-$c.log"; } \
      | cut -c1-400 | sed "s/^/  ${c}| /" >&2 || true
    rm -f "/tmp/rehearsal-$$-$c.log"
  done
fi
[ "$phase" = Running ] || die "the rehearsal pod is not running (phase '${phase:-unknown}')"

if [ -n "$WAIT_CONTAINER" ]; then   # e.g. DataHub's RestoreIndices: it must finish, and cleanly
  code=""
  for _ in $(seq 1 240); do
    code="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath="{.status.containerStatuses[?(@.name==\"${WAIT_CONTAINER}\")].state.terminated.exitCode}" 2>/dev/null || true)"
    [ -n "$code" ] && break
    sleep 10
  done
  [ -n "$code" ] || die "${WAIT_CONTAINER} did not finish in 40 minutes"
  if [ "$code" != 0 ]; then
    kubectl -n "$NS" logs "$NAME" -c "$WAIT_CONTAINER" 2>/dev/null | grep -E 'ERROR|Exception|FAIL' | head -15 \
      | cut -c1-400 | sed "s/^/  ${WAIT_CONTAINER}| /" || true
    fail "restore: ${WAIT_CONTAINER} exited ${code}"
  fi
fi
settled() {   # every count the dump holds is served (a consumer may still be catching up)
  local key want
  for key in $FROM_DUMP; do
    want="$(tr ' ' '\n' <<<"$(sed -n 's/^counts: //p' <<<"$pglog" | head -1)" | sed -n "s/^${key}=//p")"
    [ "$(tr ' ' '\n' <<<"${1#facts: }" | sed -n "s/^${key}=//p")" = "$want" ] || return 1
  done
}
restored=""
for poll in $(seq 1 "$SETTLE_POLLS"); do
  restored="$(feed | kubectl -n "$NS" exec -i "$NAME" -c checker -- \
    python /rehearsal/facts.py "$APP" "http://127.0.0.1:${PORT}" --wait 600 2>/dev/null | grep -m1 '^facts: ' || true)"
  [ "$SETTLE_POLLS" -gt 1 ] && [[ "$restored" == "facts: auth=ok "* ]] && ! settled "$restored" || break
  if [ $((poll % 20)) = 1 ]; then   # progress, every 5 minutes, on the first count the dump holds
    first="${FROM_DUMP%% *}"
    echo "indexing: ${first}=$(tr ' ' '\n' <<<"${restored#facts: }" | sed -n "s/^${first}=//p") of $(sed -n 's/^counts: //p' <<<"$pglog" | head -1 | tr ' ' '\n' | sed -n "s/^${first}=//p")"
  fi
  sleep 15
done
if [ -n "$LIVE_URL" ]; then echo "live:     ${live#facts: }"
elif [ "$LIVE_AT" = 0 ]; then echo "live:     not asked (compared with the restored rows)"; fi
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
if [ "$LIVE_AT" = 1 ]; then   # Nessie: live's tables at the restored commit, asked inside live's pod (Python 3.9)
  hash="$(value main_hash "$restored")"
  [ -n "$hash" ] || die "the restored nessie reports no main hash"
  # An empty version store starts on Nessie's fixed root commit, which begins EVERY branch's history: live would say
  # "in history" with 0 tables (seen 2026-12-14 on the --break run). Nothing was restored, so refuse it by name.
  [ "$hash" != "$NESSIE_ROOT" ] || fail "history: the restored main is Nessie's empty root commit (no history restored)"
  at="$(kubectl -n "$NS" exec -i deploy/nessie -c nessie -- python3 - nessie http://127.0.0.1:19120 --at "$hash" --wait 30 \
    < "$FACTS" 2>/dev/null | grep -m1 '^facts: ' || true)"
  echo "live:     at the restored commit: ${at#facts: }"
  case "$at" in
    "facts: auth=ok in_history=yes "*) live="facts: auth=ok ${at#facts: auth=ok in_history=yes }" ;;
    "facts: auth=ok in_history=no"*) fail "history: live main does not hold the restored commit ${hash}" ;;
    *) die "could not ask live nessie about the restored commit (got '${at}')" ;;
  esac
fi
counts="$(sed -n 's/^counts: /facts: /p' <<<"$pglog" | head -1)"
for key in $FROM_DUMP; do
  want="$(value "$key" "$counts")"
  [ -n "$want" ] || die "the restored rows have no count for ${key} (the sidecar printed '${counts#facts: }')"
  [ "$want" != 0 ] || die "the dump holds no ${key}: a match on zero proves nothing"
  got="$(value "$key" "$restored")"
  [ "$got" = "$want" ] || fail "facts: ${key} restored=${got} dump=${want}"
  live="$(sed -E "s/(^| )${key}=[^ ]*//" <<<"$live")"   # checked against the restored rows; not against live
done
for kv in ${live#facts: }; do
  key="${kv%%=*}"; want="${kv#*=}"; got="$(value "$key" "$restored")"
  [ "$got" = "$want" ] || fail "facts: ${key} restored=${got} live=${want}"
done
for pair in $EQUAL; do   # e.g. accepted=dsns: every credential tried was accepted
  a="${pair%%=*}"; b="${pair#*=}"; va="$(value "$a" "$restored")"; vb="$(value "$b" "$restored")"
  [ -n "$va" ] && [ -n "$vb" ] || die "the restored facts have no ${a} or ${b}"
  [ "$vb" != 0 ] || die "the restored app reports no ${b}: a match on zero proves nothing"
  [ "$va" = "$vb" ] || fail "facts: ${a}=${va} of ${b}=${vb}"
done
for pair in $SEALED; do
  key="${pair%%=*}"; ref="${pair#*=}"; sns="${ref%%/*}"; rest="${ref#*/}"; sname="${rest%%/*}"; skey="${rest#*/}"
  sealed="$(kubectl -n "$sns" get secret "$sname" -o go-template="{{.data.${skey} | base64decode}}" 2>/dev/null | sha256sum | cut -c1-12 || true)"
  [ -n "$sealed" ] || die "could not read Secret ${sns}/${sname}"
  [ "$(value "$key" "$restored")" = "$sealed" ] || fail "sealed: the restored ${key#secret_} client secret does not match its sealed Secret ${sns}/${sname}"
done
echo "REHEARSAL OK app=${APP} dump=$(sed -n 's/^dump: \([^ ]*\).*/\1/p' <<<"$pglog" | head -1) ${restored#facts: auth=ok } image=${image##*@}"
