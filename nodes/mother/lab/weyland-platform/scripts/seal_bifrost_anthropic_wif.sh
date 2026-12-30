#!/usr/bin/env bash
# seal_bifrost_anthropic_wif.sh — seal the Secret `bifrost-anthropic-wif` for Bifrost's Anthropic workload identity
# (B217, 2026-12-29), from the gitignored scripts/.env, writing the COMPLETE SealedSecret file into the repo:
#   KC_CLIENT_SECRET          <- BIFROST_ANTHROPIC_KC_CLIENT_SECRET (tofu output bifrost_anthropic_client_secret);
#                                the token writer sidecar signs in to Keycloak with it
#   ANTHROPIC_WIF_RULE_ID, ANTHROPIC_WIF_ORG_ID, ANTHROPIC_WIF_SERVICE_ACCOUNT_ID, ANTHROPIC_WIF_WORKSPACE_ID
#                             <- the same names; Bifrost's key `anthropic-wif` reads them as env.* references.
#                                Identifiers, not credentials, but the repo is public, so they are sealed too.
#   BIFROST_MODEL_WATCH_VK    <- the same name (phase 2, 2026-12-30): the anthropic-model-watch CronJob's own Bifrost
#                                virtual key (register_bifrost_anthropic_wif.py ensure-vk anthropic-model-watch); it
#                                lists Anthropic's live models through Bifrost. Bifrost's containers read this Secret
#                                key by key, so they never see it.
#
# Fail closed: a missing, empty or multi-line value stops the run naming it, and NOTHING is sealed. The six values go
# to kubectl as one env file on stdin (never the command line, so never in the process list) and are never printed.
# Run on a box with kubectl + kubeseal + cluster access. Runbook: docs/runbooks/mcp-gateway.md § Anthropic workload
# identity.
#
# Exit: 0 sealed · 1 a value missing or malformed · 2 could not run (no .env)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${WIF_ENV_FILE:-$HOME/IdeaProjects/weyland/scripts/.env}"
OUT_DIR="${SEAL_OUT_DIR:-$SCRIPT_DIR/../k8s/sealed-secrets/sealed}"
NS=weyland
NAME=bifrost-anthropic-wif
CTRL_NS="${SEALED_SECRETS_CONTROLLER_NS:-kube-system}"
CTRL_NAME="${SEALED_SECRETS_CONTROLLER_NAME:-sealed-secrets-controller}"

[ -f "$ENV_FILE" ] || { echo "cannot read $ENV_FILE (the gitignored .env with the six values)" >&2; exit 2; }
set -a
# The gitignored .env, its path chosen at run time:
# shellcheck source=/dev/null
. "$ENV_FILE"
set +a

# secret key : .env variable — every one is checked before anything is sealed
PAIRS="KC_CLIENT_SECRET:BIFROST_ANTHROPIC_KC_CLIENT_SECRET ANTHROPIC_WIF_RULE_ID:ANTHROPIC_WIF_RULE_ID
ANTHROPIC_WIF_ORG_ID:ANTHROPIC_WIF_ORG_ID ANTHROPIC_WIF_SERVICE_ACCOUNT_ID:ANTHROPIC_WIF_SERVICE_ACCOUNT_ID
ANTHROPIC_WIF_WORKSPACE_ID:ANTHROPIC_WIF_WORKSPACE_ID BIFROST_MODEL_WATCH_VK:BIFROST_MODEL_WATCH_VK"
bad=""
for pair in $PAIRS; do
  var="${pair#*:}"
  val="${!var:-}"
  if [ -z "$val" ] || [[ "$val" == *$'\n'* ]]; then bad="$bad $var"; fi
done
if [ -n "$bad" ]; then
  echo "missing, empty or multi-line in $ENV_FILE:$bad — nothing sealed" >&2
  exit 1
fi

out="$OUT_DIR/${NS}__${NAME}.yaml"
for pair in $PAIRS; do
  key="${pair%%:*}" var="${pair#*:}"
  printf '%s=%s\n' "$key" "${!var}"
done \
  | kubectl create secret generic "$NAME" -n "$NS" --from-env-file=/dev/stdin --dry-run=client -o yaml \
  | kubeseal --controller-name "$CTRL_NAME" --controller-namespace "$CTRL_NS" --format yaml > "$out"
echo "wrote sealed manifest: $out (KC_CLIENT_SECRET, the four ANTHROPIC_WIF_* ids, BIFROST_MODEL_WATCH_VK)" >&2
echo "next: push it (Argo applies it); the Bifrost pod reads it on its next start." >&2
