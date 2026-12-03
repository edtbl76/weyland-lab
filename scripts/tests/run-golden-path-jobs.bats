#!/usr/bin/env bats
#
# run-golden-path-jobs.sh — the B153 ephemeral exerciser. It makes decisions BEFORE it ever touches the
# cluster: resolve which paths to exercise, require each has a Dockerfile AND a non-empty .smoke command,
# and (for --dry-run) plan without building. Its exit contract is fail-closed: 2 = could not run (bad
# target / missing Dockerfile / missing .smoke / no paths at all), 1 = a smoke failed, 0 = all served.
#
# These cluster-free decision branches are tested here over a temp golden-paths tree (GOLDEN_PATH_DIR).
# The build + Job legs need a real buildkitd + kube and are proven by the `golden-path-smoke` CI step
# (pipeline #95, all 21 served), not mockable in bats. Fail-closed cases assert the REASON, not just a
# non-zero status — a bare `[ "$status" -eq 2 ]` also passes on exit 127 (command not found).

load helper

setup() {
  EX="$REPO_ROOT/scripts/run-golden-path-jobs.sh"
  GP="$(mktemp -d)"
  export GOLDEN_PATH_DIR="$GP"
}

teardown() {
  [ -n "${GP:-}" ] && [ -d "$GP" ] && rm -rf "$GP"
  unset GOLDEN_PATH_DIR
  return 0
}

# a valid golden path = a dir with a Dockerfile and a non-empty .smoke
mkpath() {
  mkdir -p "$GP/$1"
  printf 'FROM alpine:3.20\nCMD ["true"]\n' > "$GP/$1/Dockerfile"
  printf 'sh smoke.sh\n' > "$GP/$1/.smoke"
}

@test "--dry-run plans every path and touches no cluster (exit 0)" {
  mkpath demo/one
  mkpath demo/two
  run bash "$EX" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"would build"* ]]
  [[ "$output" == *"demo/one"* ]]
  [[ "$output" == *"demo/two"* ]]
  # dry-run must NOT start a real build — no "== <path> ==" execution header.
  [[ "$output" != *"== demo/one =="* ]]
}

@test "discovery prunes build-artifact dirs — a dependency's Dockerfile is NOT a golden path (B104/#114)" {
  # A shared-workspace lane (test-cpp) leaves CMake FetchContent output at <path>/build/_deps/<lib>/Dockerfile.
  # The recursive Dockerfile discovery must NOT treat that as a golden path (no .smoke → the full run
  # failed exactly this way, pipeline #114 exit 2).
  mkpath cpp/httplib
  mkdir -p "$GP/cpp/httplib/build/_deps/httplib-src"
  printf 'FROM alpine:3.20\n' > "$GP/cpp/httplib/build/_deps/httplib-src/Dockerfile"   # a dep's own Dockerfile, no .smoke
  run bash "$EX" --dry-run
  [ "$status" -eq 0 ]                                   # NOT exit 2
  [[ "$output" == *"cpp/httplib"* ]]                    # the real path is planned
  [[ "$output" != *"build/_deps"* ]]                    # the artifact is not
}

@test "discovery prunes SwiftPM .build/checkouts — a dep's Dockerfile is NOT a golden path (B164/#127)" {
  # test-swift builds golden-paths/swift/vapor-app, and SwiftPM clones deps into .build/checkouts/<dep>;
  # swift-nio-ssl ships its OWN docker/Dockerfile there. The shared workspace carries it into this step,
  # and the full run failed exactly this way (#127 exit 2). The dot-dir `.build` is NOT matched by the
  # `-name build` prune term, so it needs its own — this guards that it is pruned.
  mkpath swift/vapor-app
  mkdir -p "$GP/swift/vapor-app/.build/checkouts/swift-nio-ssl/docker"
  printf 'FROM alpine:3.20\n' > "$GP/swift/vapor-app/.build/checkouts/swift-nio-ssl/docker/Dockerfile"
  run bash "$EX" --dry-run
  [ "$status" -eq 0 ]                                   # NOT exit 2
  [[ "$output" == *"swift/vapor-app"* ]]                # the real path is planned
  [[ "$output" != *".build/checkouts"* ]]               # the dep's Dockerfile is not
}

@test "an explicit target with no Dockerfile fails closed with a reason (exit 2)" {
  mkpath demo/real
  run bash "$EX" demo/nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"no golden path with a Dockerfile"* ]]
}

@test "a path with a Dockerfile but no .smoke fails closed with a reason (exit 2)" {
  mkdir -p "$GP/demo/nosmoke"
  printf 'FROM alpine:3.20\n' > "$GP/demo/nosmoke/Dockerfile"   # Dockerfile present, .smoke absent
  run bash "$EX" --dry-run demo/nosmoke
  [ "$status" -eq 2 ]
  [[ "$output" == *"no .smoke command"* ]]
}

@test "no golden paths at all fails closed with a reason (exit 2)" {
  run bash "$EX" --dry-run   # GOLDEN_PATH_DIR is an empty temp dir
  [ "$status" -eq 2 ]
  [[ "$output" == *"no golden paths found"* ]]
}

# --- 2026-10-03: run-scoped Job names ---------------------------------------------------------------------------------
# Pipelines #238 (manual) and #239 (nightly-images) ran golden-path-smoke at the same time (06:01-06:31 UTC). Both used
# the Job name gp-<lang>-<framework> and each DELETES that Job before applying its own, so they killed each other's
# smoke Jobs mid-run: 13 + 12 "SMOKE FAILED" with no log. The Job name now carries the run: p<CI_PIPELINE_NUMBER> in CI,
# h<epoch> by hand, or GOLDEN_PATH_RUN_ID.

@test "in CI the Job name carries the pipeline number" {
  mkpath demo/one
  CI_PIPELINE_NUMBER=240 run bash "$EX" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"run Job gp-demo-one-p240/"* ]] || { echo "$output"; return 1; }
}

@test "two overlapping pipelines get DIFFERENT Job names for the same path (the #238/#239 collision)" {
  mkpath demo/one
  CI_PIPELINE_NUMBER=238 run bash "$EX" --dry-run
  a="$(grep -o 'run Job [^/]*' <<<"$output")"
  CI_PIPELINE_NUMBER=239 run bash "$EX" --dry-run
  b="$(grep -o 'run Job [^/]*' <<<"$output")"
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ] || { echo "a=$a b=$b"; return 1; }
}

@test "by hand (no CI number) the Job name still carries a run suffix" {
  mkpath demo/one
  run env -u CI_PIPELINE_NUMBER bash "$EX" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" =~ run\ Job\ gp-demo-one-h[0-9]+/ ]] || { echo "$output"; return 1; }
}

@test "a GOLDEN_PATH_RUN_ID that would make an invalid k8s name fails closed with a reason (exit 2)" {
  mkpath demo/one
  GOLDEN_PATH_RUN_ID='Bad_ID!' run bash "$EX" --dry-run
  [ "$status" -eq 2 ]
  [[ "$output" == *"GOLDEN_PATH_RUN_ID"* ]] || { echo "$output"; return 1; }
}

@test "the live run deletes, applies, waits on and tears down ONLY its own run-scoped Job" {
  mkpath demo/one
  setup_stubs
  stub buildctl 0 ''
  stub_dispatch kubectl
  stub_case kubectl 'wait' 0 ''
  CI_PIPELINE_NUMBER=240 run bash "$EX" demo/one
  [ "$status" -eq 0 ] || { echo "$output"; teardown_stubs; return 1; }
  called_with kubectl 'delete job gp-demo-one-p240'
  called_with kubectl 'job/gp-demo-one-p240'
  # never the unscoped name another pipeline is using
  ! calls_to kubectl | grep -qE 'gp-demo-one( |$)' || { calls_to kubectl; teardown_stubs; return 1; }
  teardown_stubs
}

# B211 (2026-10-14): the registry's pull host takes GET/HEAD only. A real run pushes through the authenticated push host
# and the smoke Job pulls by the pull name; it refuses to start without the push credentials.
@test "a real run pushes via the push host, runs the Job on the pull name, and refuses without credentials" {
  setup_stubs
  mkpath demo/one
  stub buildctl 0 ""
  stub kubectl 1 ""          # stop right after the build: apply fails → exit 2, which is fine for this assertion
  GOLDEN_PATH_PUSH_REGISTRY=registry-push.weyland.lab REGISTRY_PUSH_AUTH="ci:pw" DOCKER_CONFIG="$GP/docker" run bash "$EX"
  called_with buildctl "name=registry-push.weyland.lab/golden-demo-one:latest,push=true"
  [ -f "$GP/docker/config.json" ]
  [[ "$output" != *"ci:pw"* ]]
  GOLDEN_PATH_PUSH_REGISTRY=registry-push.weyland.lab REGISTRY_PUSH_AUTH="" run bash "$EX"
  [ "$status" -eq 2 ]
  [[ "$output" == *"REGISTRY_PUSH_AUTH is unset"* ]]
  teardown_stubs
}

# B189 (2026-11-06): one JUnit test case per golden path, for Trunk Flaky Tests. And the loop no longer stops at the
# first build or apply failure: it used to `exit 2` there, so every path after a broken one was never built, never
# smoked and never reported — a flaky apt mirror in one path hid the state of all the others.

@test "GOLDEN_PATH_JUNIT writes one passing test case per golden path" {
  mkpath demo/one
  mkpath demo/two
  setup_stubs
  stub buildctl 0 ''
  stub_dispatch kubectl
  stub_case kubectl 'wait' 0 ''
  GOLDEN_PATH_JUNIT="$GP/out/golden-path.xml" run bash "$EX"
  [ "$status" -eq 0 ] || { echo "$output"; teardown_stubs; return 1; }
  [ -f "$GP/out/golden-path.xml" ]
  grep -q 'tests="2"' "$GP/out/golden-path.xml"
  grep -q 'failures="0"' "$GP/out/golden-path.xml"
  grep -q '<testcase classname="golden-path" name="demo/one"' "$GP/out/golden-path.xml"
  grep -q '<testcase classname="golden-path" name="demo/two"' "$GP/out/golden-path.xml"
  teardown_stubs
}

@test "a BUILD failure is recorded and the NEXT path still builds and smokes (exit 2 at the end)" {
  mkpath demo/one
  mkpath demo/two
  setup_stubs
  stub_dispatch buildctl
  stub_case buildctl 'golden-demo-one' 1 'apt mirror timed out'
  stub_case buildctl 'golden-demo-two' 0 ''
  stub_dispatch kubectl
  stub_case kubectl 'wait' 0 ''
  GOLDEN_PATH_JUNIT="$GP/golden-path.xml" run bash "$EX"
  [ "$status" -eq 2 ] || { echo "$output"; teardown_stubs; return 1; }
  [[ "$output" == *"BUILD FAILED"*"golden-demo-one"* ]]
  called_with buildctl 'golden-demo-two'
  called_with kubectl 'job/gp-demo-two-'
  grep -q 'tests="2"' "$GP/golden-path.xml"
  grep -q 'failures="1"' "$GP/golden-path.xml"
  grep -q '<failure message="BUILD FAILED"' "$GP/golden-path.xml"
  grep -q 'apt mirror timed out' "$GP/golden-path.xml"
  teardown_stubs
}

@test "an APPLY failure is recorded and the next path still runs (exit 2 at the end)" {
  mkpath demo/one
  mkpath demo/two
  setup_stubs
  stub buildctl 0 ''
  stub_dispatch kubectl
  stub_case kubectl 'apply' 1 'forbidden'
  stub_case kubectl 'wait' 0 ''
  GOLDEN_PATH_JUNIT="$GP/golden-path.xml" run bash "$EX"
  [ "$status" -eq 2 ] || { echo "$output"; teardown_stubs; return 1; }
  called_with buildctl 'golden-demo-two'
  grep -q 'failures="2"' "$GP/golden-path.xml"
  grep -q '<failure message="APPLY FAILED"' "$GP/golden-path.xml"
  teardown_stubs
}

@test "a SMOKE failure is a failed test case carrying the Job's log tail (exit 1)" {
  mkpath demo/one
  setup_stubs
  stub buildctl 0 ''
  stub_dispatch kubectl
  stub_case kubectl 'wait' 1 ''
  stub_case kubectl 'logs' 0 'connection refused on :8080'
  GOLDEN_PATH_JUNIT="$GP/golden-path.xml" run bash "$EX"
  [ "$status" -eq 1 ] || { echo "$output"; teardown_stubs; return 1; }
  grep -q '<failure message="SMOKE FAILED"' "$GP/golden-path.xml"
  grep -q 'connection refused on :8080' "$GP/golden-path.xml"
  teardown_stubs
}

@test "log text is XML-escaped, so a log with < > & still makes a parseable report" {
  mkpath demo/one
  setup_stubs
  stub_dispatch buildctl
  stub_case buildctl 'golden-demo-one' 1 'error: <tag> & "quote" > here'
  GOLDEN_PATH_JUNIT="$GP/golden-path.xml" run bash "$EX"
  [ "$status" -eq 2 ]
  grep -q '&lt;tag&gt; &amp; &quot;quote&quot; &gt; here' "$GP/golden-path.xml"
  # a raw '<tag>' inside the report would make the file unparseable
  run grep -c '<tag>' "$GP/golden-path.xml"
  [ "$output" = "0" ]
  teardown_stubs
}

@test "a build failure still prefers exit 2 over a later smoke failure" {
  mkpath demo/one
  mkpath demo/two
  setup_stubs
  stub_dispatch buildctl
  stub_case buildctl 'golden-demo-one' 1 'boom'
  stub_case buildctl 'golden-demo-two' 0 ''
  stub_dispatch kubectl
  stub_case kubectl 'wait' 1 ''
  run bash "$EX"
  [ "$status" -eq 2 ] || { echo "$output"; teardown_stubs; return 1; }
  # failed once in CI #785 (passed 8/8 locally, CI's variables included): print what the runner said, so a recurrence
  # shows its cause
  [[ "$output" == *"SMOKE FAILED for demo/two"* ]] || { echo "$output"; cat "$STUB_LOG"; teardown_stubs; return 1; }
  teardown_stubs
}

@test "--dry-run writes no JUnit report" {
  mkpath demo/one
  GOLDEN_PATH_JUNIT="$GP/golden-path.xml" run bash "$EX" --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$GP/golden-path.xml" ]
}


# B200 step 4 (2026-11-18): GOLDEN_PATH_SHARD=k/n splits the paths across n parallel CI workflows (golden-path-1..n), each
# running the same step on its share. Round-robin over the SORTED list (shard k takes the k-th, k+n-th, ... path), so the
# shards are disjoint, together cover every path, and spread the languages. An empty shard (a smoke run of fewer paths
# than shards) is not an error: it exits 0, says so, and writes GOLDEN_PATH_EMPTY_MARKER so its trunk-upload can tell
# "nothing to run here" from "the reports went missing".

five_paths() { for p in a/one b/two c/three d/four e/five; do mkpath "$p"; done; }
planned() { printf '%s\n' "$output" | grep -o 'would build [^ ]*' | sed 's/would build //' | tr '\n' ' '; }

@test "GOLDEN_PATH_SHARD=1/3 plans the 1st and 4th path of the sorted list" {
  five_paths
  GOLDEN_PATH_SHARD=1/3 run bash "$EX" --dry-run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"a/one"* && "$output" == *"d/four"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"b/two"* && "$output" != *"c/three"* && "$output" != *"e/five"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"shard 1/3: 2 of 5"* ]] || { echo "$output"; return 1; }
}

@test "the three shards are disjoint and together cover every path" {
  five_paths
  all=""
  for k in 1 2 3; do
    GOLDEN_PATH_SHARD=$k/3 run bash "$EX" --dry-run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    for p in a/one b/two c/three d/four e/five; do [[ "$output" == *"$p"* ]] && all="$all $p"; done
  done
  [ "$(echo $all | tr ' ' '\n' | sort | tr '\n' ' ')" = "a/one b/two c/three d/four e/five " ] || { echo "covered:$all"; return 1; }
}

@test "the shard applies to explicit targets too (a smoke run of chosen paths)" {
  five_paths
  GOLDEN_PATH_SHARD=2/2 run bash "$EX" --dry-run a/one c/three e/five
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"c/three"* && "$output" != *"a/one"* && "$output" != *"e/five"* ]] || { echo "$output"; return 1; }
}

@test "an empty shard exits 0, says so, and writes the empty marker" {
  mkpath a/one
  GOLDEN_PATH_SHARD=2/3 GOLDEN_PATH_EMPTY_MARKER="$GP/out/empty" run bash "$EX"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"shard 2/3 has no golden path"* ]] || { echo "$output"; return 1; }
  [ -f "$GP/out/empty" ] || { echo "no marker written"; return 1; }
}

@test "a non-empty shard never writes the empty marker" {
  mkpath a/one
  GOLDEN_PATH_SHARD=1/3 GOLDEN_PATH_EMPTY_MARKER="$GP/out/empty" run bash "$EX" --dry-run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$GP/out/empty" ] || { echo "marker written for a non-empty shard"; return 1; }
}

@test "a malformed GOLDEN_PATH_SHARD fails closed with a reason (exit 2)" {
  mkpath a/one
  for bad in 0/3 4/3 abc 1/0 /3 2/ 1/3/2; do
    GOLDEN_PATH_SHARD="$bad" run bash "$EX" --dry-run
    [ "$status" -eq 2 ] || { echo "$bad: status $status: $output"; return 1; }
    [[ "$output" == *"GOLDEN_PATH_SHARD"* ]] || { echo "$bad: $output"; return 1; }
  done
}

@test "without GOLDEN_PATH_SHARD every path is planned, as before" {
  five_paths
  run bash "$EX" --dry-run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  for p in a/one b/two c/three d/four e/five; do [[ "$output" == *"$p"* ]] || { echo "missing $p"; return 1; }; done
  [[ "$output" != *"shard"* ]] || { echo "$output"; return 1; }
}

@test "a .smoke with double quotes and a backslash reaches the Job intact (B267: the Elixir smokes broke the YAML)" {
  # CI #769: `bin/golden_plug eval 'Golden.V2Smoke.main(["bin/golden_plug", "start"])'` was pasted raw into a
  # double-quoted YAML string, so `kubectl apply` failed (APPLY FAILED) for both Elixir paths.
  mkpath demo/quoted
  printf '%s\n' 'bin/app eval '"'"'Mod.main(["bin/app", "start"])'"'"' && echo a\b' > "$GP/demo/quoted/.smoke"
  GOLDEN_PATH_PRINT_MANIFEST=1 run bash "$EX" --dry-run demo/quoted
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  manifest="$(printf '%s\n' "$output" | sed -n '/^apiVersion: batch\/v1$/,$p' | sed '/^dry-run/,$d')"
  got="$(printf '%s\n' "$manifest" | python3 -c 'import sys, yaml; print(yaml.safe_load(sys.stdin)["spec"]["template"]["spec"]["containers"][0]["command"][2])')" \
    || { echo "the manifest is not valid YAML:"; echo "$manifest"; return 1; }
  [ "$got" = "$(cat "$GP/demo/quoted/.smoke")" ] || { echo "got: $got"; return 1; }
}

limit_of() { # limit_of <dry-run output>: the smoke container's memory limit in the printed manifest
  printf '%s\n' "$1" | sed -n '/^apiVersion: batch\/v1$/,$p' | sed '/^dry-run/,$d' \
    | python3 -c 'import sys, yaml; print(yaml.safe_load(sys.stdin)["spec"]["template"]["spec"]["containers"][0]["resources"]["limits"]["memory"])'
}

@test "the smoke Job's memory limit is 256Mi unless the path asks for more in .smoke-memory (B267)" {
  # CI #770: both Elixir smokes (two BEAM VMs: the driver and the server) were OOMKilled at 256Mi on the 16-core node.
  mkpath demo/plain
  GOLDEN_PATH_PRINT_MANIFEST=1 run bash "$EX" --dry-run demo/plain
  [ "$status" -eq 0 ] && [ "$(limit_of "$output")" = "256Mi" ] || { echo "$output"; return 1; }
  mkpath demo/beam; printf '512Mi\n' > "$GP/demo/beam/.smoke-memory"
  GOLDEN_PATH_PRINT_MANIFEST=1 run bash "$EX" --dry-run demo/beam
  [ "$status" -eq 0 ] && [ "$(limit_of "$output")" = "512Mi" ] || { echo "$output"; return 1; }
}

@test "a .smoke-memory that is not a Mi/Gi quantity fails closed with a reason (exit 2) (B267)" {
  mkpath demo/bad; printf 'lots\n' > "$GP/demo/bad/.smoke-memory"
  run bash "$EX" --dry-run demo/bad
  [ "$status" -eq 2 ]
  [[ "$output" == *".smoke-memory"*"lots"* ]] || { echo "$output"; return 1; }
}

# ── B268, CI #780: shard 2's first two builds hit "connection refused" from the buildkitd service, which was not yet
#    listening when the step started; the rest of the shard built. The runner waits for buildkitd before it builds. ──
buildctl_answering_after() { # buildctl_answering_after <failed tries before `debug workers` answers>
  cat > "$STUB_DIR/buildctl" <<EOF
#!/usr/bin/env bash
echo "buildctl \$*" >> "$STUB_DIR/buildctl.calls"
if [[ "\$*" == *"debug workers"* ]]; then
  n=\$(cat "$STUB_DIR/workers.tries" 2>/dev/null || echo 0); n=\$((n + 1)); echo "\$n" > "$STUB_DIR/workers.tries"
  [ "\$n" -gt $1 ] || { echo 'failed to list workers: connection refused' >&2; exit 1; }
fi
exit 0
EOF
  chmod +x "$STUB_DIR/buildctl"
}

@test "a path without .smoke-memory says nothing about it (B268: CI #780 printed 'No such file' for each)" {
  mkpath demo/plain
  run bash "$EX" --dry-run demo/plain
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" != *"No such file"* ]] || { echo "$output"; return 1; }
}

@test "a buildkitd that answers only after a few tries is waited for, then every path builds (B268)" {
  mkpath demo/one
  setup_stubs
  buildctl_answering_after 2
  stub_dispatch kubectl
  stub_case kubectl 'wait' 0 ''
  GOLDEN_PATH_BUILDKIT_TRIES=5 GOLDEN_PATH_BUILDKIT_RETRY_SLEEP=0 run bash "$EX"
  [ "$status" -eq 0 ] || { echo "$output"; teardown_stubs; return 1; }
  [ "$(cat "$STUB_DIR/workers.tries")" = 3 ] || { cat "$STUB_DIR/buildctl.calls"; teardown_stubs; return 1; }
  grep -q 'golden-demo-one' "$STUB_DIR/buildctl.calls" || { cat "$STUB_DIR/buildctl.calls"; teardown_stubs; return 1; }
  teardown_stubs
}

@test "a buildkitd that never answers fails closed before any build, with a reason (exit 2) (B268)" {
  mkpath demo/one
  setup_stubs
  buildctl_answering_after 99
  stub_dispatch kubectl
  GOLDEN_PATH_BUILDKIT_TRIES=3 GOLDEN_PATH_BUILDKIT_RETRY_SLEEP=0 run bash "$EX"
  [ "$status" -eq 2 ] || { echo "$output"; teardown_stubs; return 1; }
  [[ "$output" == *"buildkitd did not answer"* ]] || { echo "$output"; teardown_stubs; return 1; }
  ! grep -q 'golden-demo-one' "$STUB_DIR/buildctl.calls" || { teardown_stubs; return 1; }
  teardown_stubs
}
