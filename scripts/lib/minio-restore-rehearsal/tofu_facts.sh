#!/bin/sh
# B273 (EMA-380, 2026-12-14): tofu's own read of every stack's state through one S3 endpoint, as a manifest for
# lib/minio-restore-rehearsal/bucket_facts.py compare. Run in the rehearsal pod (the OpenTofu image, against rclone
# serving the backup mirror) and on rogueone (the same OpenTofu version, against live MinIO's NodePort).
#   tofu_facts.sh <endpoint>      AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY from the environment, never argv
# Each stack is initialised in an empty directory with only an S3 backend (no providers to download), read with
# `tofu state list` (it fails on a missing state, where `state pull` would print an empty one), and never locked.
# Prints: manifest: tofu-state items=4, then per stack  stack<TAB>lineage<TAB>serial<TAB>count<TAB>sha16
#                                         or            stack<TAB>ERROR<TAB>tofu's first error line
set -u
[ $# -eq 1 ] || { echo "usage: tofu_facts.sh <s3-endpoint>" >&2; exit 2; }
ENDPOINT="$1"
STACKS="github keycloak port proxmox"   # = nodes/mother/lab/weyland-platform/tofu/<stack>, key <stack>/terraform.tfstate
WORK="$(mktemp -d)"
trap 'rm -r "$WORK"' EXIT

echo "manifest: tofu-state items=$(echo $STACKS | wc -w)"
for stack in $STACKS; do
  dir="$WORK/$stack"; mkdir -p "$dir"
  printf 'terraform {\n  backend "s3" {}\n}\n' > "$dir/main.tf"
  # init also installs the providers the STATE references. An empty -plugin-dir means nothing is downloaded (the pod
  # has no network), so init exits 1 AFTER configuring the backend, and `state list` needs no providers (observed
  # 2026-12-14). Its exit code is therefore no signal; the backend line is.
  mkdir -p "$dir/no-plugins"
  ( cd "$dir" && tofu init -input=false -no-color "-plugin-dir=$dir/no-plugins" \
      -backend-config=bucket=tofu-state "-backend-config=key=$stack/terraform.tfstate" \
      -backend-config=region=us-east-1 -backend-config=use_path_style=true \
      -backend-config=skip_credentials_validation=true -backend-config=skip_requesting_account_id=true \
      -backend-config=skip_metadata_api_check=true -backend-config=skip_region_validation=true \
      -backend-config=use_lockfile=false "-backend-config=endpoints={s3=\"$ENDPOINT\"}" \
      >"$dir/init.log" 2>&1 ) || true
  if ! grep -q 'Successfully configured the backend' "$dir/init.log"; then
    printf '%s\tERROR\t%s\n' "$stack" "$(grep -m1 -i error "$dir/init.log" || echo 'init printed no error')"
    continue
  fi
  if ! ( cd "$dir" && tofu state list -no-color ) >"$dir/list" 2>"$dir/err"; then
    printf '%s\tERROR\t%s\n' "$stack" "$(grep -m1 . "$dir/err")"
    continue
  fi
  ( cd "$dir" && tofu state pull ) >"$dir/state.json" 2>/dev/null   # never printed: a state holds secrets
  serial="$(grep -o '"serial": *[0-9]*' "$dir/state.json" | head -1 | grep -o '[0-9]*$')"
  lineage="$(grep -o '"lineage": *"[^"]*"' "$dir/state.json" | head -1 | cut -d'"' -f4)"
  rm -f "$dir/state.json"
  printf '%s\t%s\t%s\t%s\t%s\n' "$stack" "${lineage:-none}" "${serial:-0}" "$(grep -c . "$dir/list")" \
    "$(LC_ALL=C sort "$dir/list" | sha256sum | cut -c1-16)"
done
