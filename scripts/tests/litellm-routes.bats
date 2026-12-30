#!/usr/bin/env bats
# Guards the assumption LiteLLMSpendObserved is built on (2026-10-02): in LiteLLM's model_list, a route whose model has
# the `openai/` prefix is ALWAYS the hop to Bifrost (api_base = the in-cluster Bifrost /v1). The alert excludes
# api_provider="openai" because Bifrost already counts that money; a direct OpenAI route (or an openai/ route to any
# other host) would be paid spend that NEITHER spend alert sees. Fails closed: a config with no openai/ routes, or one
# that will not parse, is a broken guard, not a pass.

setup() {
  CONFIG="${BATS_TEST_DIRNAME}/../../nodes/mother/lab/weyland-platform/k8s/litellm/configmap.yaml"
  T="$(mktemp -d)"
}
teardown() { rm -rf "$T"; }

# check_routes <configmap.yaml> — exit 0 all openai/ routes go to Bifrost · 1 a violation · 2 cannot check
check_routes() {
  python3 - "$1" <<'PY'
import sys, yaml
BIFROST = "http://bifrost.weyland.svc.cluster.local:8080/v1"
try:
    cm = yaml.safe_load(open(sys.argv[1]))
    routes = yaml.safe_load(cm["data"]["config.yaml"])["model_list"]
except Exception as exc:
    print(f"cannot read the LiteLLM model_list: {exc}"); sys.exit(2)
hops = [r for r in routes if str(r.get("litellm_params", {}).get("model", "")).startswith("openai/")]
if not hops:
    print("no openai/ routes found — guard is checking nothing"); sys.exit(2)
bad = [r["model_name"] for r in hops if r["litellm_params"].get("api_base") != BIFROST]
if bad:
    print(f"openai/ route(s) not pointed at Bifrost: {bad}"); sys.exit(1)
print(f"OK — {len(hops)} openai/ route(s), all via Bifrost")
PY
}

@test "every openai/ LiteLLM route goes to Bifrost (the spend-alert partition holds)" {
  run check_routes "$CONFIG"
  [ "$status" -eq 0 ] && [[ "$output" == OK* ]] || { echo "$output"; return 1; }
}

@test "a direct openai/ route is caught (the guard is not vacuous)" {
  cat > "$T/cm.yaml" <<'EOF'
data:
  config.yaml: |
    model_list:
      - model_name: wl-agentic
        litellm_params: {model: openai/anthropic/claude-haiku-4-5, api_base: "http://bifrost.weyland.svc.cluster.local:8080/v1"}
      - model_name: sneaky
        litellm_params: {model: openai/gpt-4o, api_key: os.environ/OPENAI_API_KEY}
EOF
  run check_routes "$T/cm.yaml"
  [ "$status" -eq 1 ] && [[ "$output" == *"['sneaky']"* ]] || { echo "status=$status $output"; return 1; }
}

@test "a config it cannot read is a broken guard, not a pass" {
  echo "data: {}" > "$T/cm.yaml"
  run check_routes "$T/cm.yaml"
  [ "$status" -eq 2 ] && [[ "$output" == *"cannot read"* ]] || { echo "status=$status $output"; return 1; }
}

# B217 (2026-12-30): LiteLLM holds no Anthropic key. Every anthropic/ route goes through Bifrost's native /anthropic route
# (which egresses on workload identity) with the realm-llm virtual key. A direct anthropic/ route would need a stored
# Anthropic key again — or, with no api_key, fall back to ANTHROPIC_API_KEY from the envFrom secret.
# check_anthropic_routes <configmap.yaml> — exit 0 all via Bifrost · 1 a violation · 2 cannot check
check_anthropic_routes() {
  python3 - "$1" <<'PY'
import sys, yaml
BASE, KEY = "http://bifrost.weyland.svc.cluster.local:8080/anthropic", "os.environ/BIFROST_REALM_VK"
try:
    cm = yaml.safe_load(open(sys.argv[1]))
    routes = yaml.safe_load(cm["data"]["config.yaml"])["model_list"]
except Exception as exc:
    print(f"cannot read the LiteLLM model_list: {exc}"); sys.exit(2)
direct = [r for r in routes if str(r.get("litellm_params", {}).get("model", "")).startswith("anthropic/")]
if not direct:
    print("no anthropic/ routes found — guard is checking nothing"); sys.exit(2)
bad = [r["model_name"] for r in direct
       if r["litellm_params"].get("api_base") != BASE or r["litellm_params"].get("api_key") != KEY]
if bad:
    print(f"anthropic/ route(s) not via Bifrost /anthropic with the realm-llm key: {bad}"); sys.exit(1)
print(f"OK — {len(direct)} anthropic/ route(s), all via Bifrost /anthropic")
PY
}

@test "every anthropic/ LiteLLM route goes through Bifrost /anthropic (no Anthropic key in LiteLLM)" {
  run check_anthropic_routes "$CONFIG"
  [ "$status" -eq 0 ] && [[ "$output" == OK* ]] || { echo "$output"; return 1; }
}

@test "a direct anthropic/ route is caught, with or without its own key" {
  cat > "$T/cm.yaml" <<'EOF'
data:
  config.yaml: |
    model_list:
      - model_name: good
        litellm_params: {model: anthropic/claude-haiku-5-5, api_base: "http://bifrost.weyland.svc.cluster.local:8080/anthropic", api_key: os.environ/BIFROST_REALM_VK}
      - model_name: own-key
        litellm_params: {model: "anthropic/*", api_key: os.environ/LITELLM_ANTHROPIC_API_KEY}
      - model_name: env-fallback
        litellm_params: {model: anthropic/claude-haiku-5-5, api_base: "http://bifrost.weyland.svc.cluster.local:8080/anthropic"}
EOF
  run check_anthropic_routes "$T/cm.yaml"
  [ "$status" -eq 1 ] && [[ "$output" == *"['own-key', 'env-fallback']"* ]] || { echo "status=$status $output"; return 1; }
}

@test "a config with no anthropic/ routes is a broken guard, not a pass" {
  printf 'data:\n  config.yaml: |\n    model_list:\n      - model_name: x\n        litellm_params: {model: openai/gpt-4o}\n' > "$T/cm.yaml"
  run check_anthropic_routes "$T/cm.yaml"
  [ "$status" -eq 2 ] && [[ "$output" == *"checking nothing"* ]] || { echo "status=$status $output"; return 1; }
}
