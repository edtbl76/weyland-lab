#!/usr/bin/env bats
# B217 — the token writer's decisions are covered in test_anthropic_wif_token_writer.py. This asserts the one thing
# pytest cannot: the Bifrost sidecar runs the SAME script. scripts/embed-anthropic-wif-writer.sh regenerates the copy.

setup() {
  load helper
}

@test "the sidecar's embedded writer is byte-identical to scripts/anthropic_wif_token_writer.py" {
  manifest="$REPO_ROOT/nodes/mother/lab/weyland-platform/k8s/bifrost/anthropic-wif-writer.yaml"
  run python3 - "$manifest" "$REPO_ROOT/scripts/anthropic_wif_token_writer.py" <<'PY'
import sys, yaml
cm = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind") == "ConfigMap")["data"]
if cm.get("anthropic_wif_token_writer.py") != open(sys.argv[2]).read():
    print("DRIFT — run scripts/embed-anthropic-wif-writer.sh"); sys.exit(1)
print("identical")
PY
  [ "$status" -eq 0 ]
  [[ "$output" == "identical" ]]
}
