#!/usr/bin/env bats
# scripts/lib/minio-restore-rehearsal/tofu_facts.sh (B273 / EMA-380, 2026-12-14): tofu's own read of each stack's
# state through an S3 endpoint, as a manifest line per stack. The tofu stub copies what OpenTofu 1.12.6 did against
# rclone on 2026-12-14: `state list` prints addresses (or fails "No state file was found"); `state pull` prints JSON.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../lib/minio-restore-rehearsal/tofu_facts.sh"
  cat > "$T/bin/tofu" <<'SH'
#!/bin/sh
# the stack is the backend key, from the -backend-config the script passed to init
# real init (observed 2026-12-14): configures the backend, then exits 1 on the providers the STATE references, since
# -plugin-dir is empty and nothing is downloaded. `state list` needs no providers and works after it.
if [ "$1" = init ]; then
  for a in "$@"; do case "$a" in -backend-config=key=*) echo "${a#-backend-config=key=}" > key;; esac; done
  echo "$@" >> "$STUB_DIR/init-args"
  [ -n "$STUB_NO_BACKEND" ] && { echo 'Error: error configuring S3 Backend: no valid credential sources'; exit 1; }
  printf 'Initializing the backend...\nSuccessfully configured the backend "s3"!\nError: Failed to query available provider packages\n'
  exit 1
fi
stack=$(cut -d/ -f1 key)
case "$1 $stack" in
  "state keycloak") [ -n "$STUB_MISSING" ] && { echo 'Error: No state file was found' >&2; exit 1; }; printf 'b.two\na.one\n';;
  "state "*) printf 'x.only\n';;
esac
[ "$2" = pull ] && printf '{\n  "version": 4,\n  "serial": 12,\n  "lineage": "lin-%s",\n  "resources": []\n}\n' "$stack"
exit 0
SH
  chmod +x "$T/bin/tofu"
  export PATH="$T/bin:$PATH" STUB_DIR="$T" AWS_ACCESS_KEY_ID=ak-not-real AWS_SECRET_ACCESS_KEY=sk-not-real
}

@test "every stack is one line: lineage, serial, count and a hash of the sorted addresses" {
  run sh "$SCRIPT" http://127.0.0.1:9000
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "${lines[0]}" = "manifest: tofu-state items=4" ]
  want="$(printf 'a.one\nb.two\n' | sha256sum | cut -c1-16)"
  [ "${lines[2]}" = "$(printf 'keycloak\tlin-keycloak\t12\t2\t%s' "$want")" ]
  grep -q -- '-backend-config=key=proxmox/terraform.tfstate' "$T/init-args"
  grep -q -- '-backend-config=endpoints={s3="http://127.0.0.1:9000"}' "$T/init-args"
  grep -q -- '-backend-config=use_lockfile=false' "$T/init-args"   # a read: never take a lock
  grep -q -- '-plugin-dir=' "$T/init-args"                         # nothing downloaded: the pod has no network
  run grep -c 'not-real' "$T/init-args"
  [ "$output" = 0 ]                                                # credentials by environment only
}

@test "the addresses are sorted in C order, so the pod (busybox) and rogueone (GNU, en_US) hash the same list" {
  # 2026-12-14: rogueone's GNU sort under en_US.UTF-8 ordered github's 14 addresses differently from busybox, and the
  # same state at the same serial FAILed as "other resources". This image's sort ignores locale, so the test pins it.
  grep -q 'LC_ALL=C sort "$dir/list"' "$SCRIPT"
}

@test "a stack tofu cannot list is an ERROR line, not a missing one" {
  STUB_MISSING=1 run sh "$SCRIPT" http://127.0.0.1:9000
  [ "${lines[0]}" = "manifest: tofu-state items=4" ]
  [ "${lines[2]}" = "$(printf 'keycloak\tERROR\tError: No state file was found')" ]
}

@test "a backend tofu cannot configure is an ERROR line with tofu's reason" {
  STUB_NO_BACKEND=1 run sh "$SCRIPT" http://127.0.0.1:9000
  [ "${lines[1]}" = "$(printf 'github\tERROR\tError: error configuring S3 Backend: no valid credential sources')" ]
}

@test "no endpoint is a usage error, exit 2" {
  run sh "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *usage* ]]
}
