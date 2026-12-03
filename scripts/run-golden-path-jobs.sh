#!/usr/bin/env bash
# Ephemeral golden-path exerciser (B153) — spin each golden path up in-cluster, then tear it down.
#
# For each golden path (a golden-paths/<lang>/<framework>/ dir with a Dockerfile), this:
#   1. builds the image via buildkit → registry.weyland.lab/golden-<lang>-<framework>   (on mother)
#   2. applies a run-to-completion k8s Job that runs the image's ephemeral smoke (proves it SERVES)
#   3. waits for the Job, asserts it completed (exit 0), prints its log
#   4. DELETES the Job — nothing is left running (golden paths are never Deployments)
#
# This is the "runnable + ephemeral" half of the contract: it proves the built image runs on the real
# platform without occupying it. The "extendable" half is scripts/new-service.sh (scaffold FROM a path).
#
#   usage: run-golden-path-jobs.sh [<lang>/<framework> ...]   (default: all golden paths with a Dockerfile)
#          --dry-run   print the images + Jobs it would build/apply, change nothing
#
#          GOLDEN_PATH_JUNIT=<file>   also write one JUnit test case per path there (B189, for Trunk Flaky Tests)
#          GOLDEN_PATH_SHARD=k/n      exercise only this shard: the k-th, k+n-th, ... of the sorted paths (B200; CI runs
#                                     three shards as golden-path-1..3). Empty shard = exit 0 + GOLDEN_PATH_EMPTY_MARKER.
#
# EXIT: 0 all exercised paths' smoke passed · 1 a smoke failed (named) · 2 could not run (build/apply).
# Every path is attempted: a build or apply failure is recorded and the loop moves on; the exit is decided at the end.
# OPERATOR STEP: the buildkit build + Job apply touch the cluster; run from mother/rogueone with kube +
# buildkit access. Fail-closed: a build or apply failure is exit 2, never a silent pass.
set -uo pipefail
. "$(dirname "$0")/lib/common.sh"
GP_DIR="${GOLDEN_PATH_DIR:-$REPO_ROOT/golden-paths}"   # overridable so the decision logic is bats-testable
# The ephemeral Jobs run in their own namespace (k8s/golden-paths/golden-paths-rbac.yaml), where the
# Woodpecker CI SA is granted Job management and no istio sidecar is injected — not in `weyland`.
NS="${GOLDEN_PATH_NS:-golden-paths}"
REGISTRY="${GOLDEN_PATH_REGISTRY:-registry.weyland.lab}"
# B211: pushes go to the authenticated push host; the Jobs pull by $REGISTRY. Unset = push to $REGISTRY (a local run).
PUSH_REGISTRY="${GOLDEN_PATH_PUSH_REGISTRY:-$REGISTRY}"
# buildkitd is the Woodpecker CI builder and lives in the `woodpecker` namespace (the estate's only
# buildkitd) — NOT `weyland`. This exerciser builds via buildctl against it, so it runs IN-CLUSTER
# (the `golden-path-smoke` CI step, or any in-cluster pod with buildctl that can resolve
# buildkitd.woodpecker.svc:1234); it is not runnable from a host that can't reach the cluster-internal service.
BUILDKIT="${BUILDKIT_ADDR:-tcp://buildkitd.woodpecker.svc:1234}"
# RUN-SCOPED Job names (2026-10-03). Pipelines #238 (manual) and #239 (nightly-images) ran this step at the same time;
# both used gp-<lang>-<framework>, and each deletes that Job before applying its own, so they killed each other's
# smoke Jobs mid-run (13 + 12 "SMOKE FAILED", no log). Every Job name now ends in the run: p<CI_PIPELINE_NUMBER> in CI,
# h<epoch> by hand, or GOLDEN_PATH_RUN_ID. It must keep the name a valid k8s name (lowercase alnum + '-', <= 63).
RUN_ID="${GOLDEN_PATH_RUN_ID:-}"
if [ -z "$RUN_ID" ]; then
  if [ -n "${CI_PIPELINE_NUMBER:-}" ]; then RUN_ID="p${CI_PIPELINE_NUMBER}"; else RUN_ID="h$(date +%s)"; fi
fi
[[ "$RUN_ID" =~ ^[a-z0-9]([a-z0-9-]{0,18}[a-z0-9])?$ ]] || {
  echo "GOLDEN_PATH_RUN_ID / run id '$RUN_ID' is not a valid k8s name suffix (lowercase alnum + '-', <= 20 chars)" >&2; exit 2; }
DRY=0; TARGETS=()
for a in "$@"; do case "$a" in --dry-run) DRY=1 ;; *) TARGETS+=("$a") ;; esac; done

# Resolve the golden paths to exercise: explicit args, else every dir with a Dockerfile.
paths=()
if [ "${#TARGETS[@]}" -gt 0 ]; then
  for t in "${TARGETS[@]}"; do [ -f "$GP_DIR/$t/Dockerfile" ] && paths+=("$t") || { echo "no golden path with a Dockerfile at $t" >&2; exit 2; }; done
else
  # PRUNE build-artifact dirs before matching Dockerfiles. A golden path is <lang>/<framework>/Dockerfile;
  # build/ · _deps/ · _build/ · node_modules/ · target/ · deps/ · vendor/ · dist/ · .build/ · dist-newstyle/ ·
  # .dart_tool/ hold DEPENDENCIES' own Dockerfiles (e.g. CMake FetchContent drops cpp-httplib's Dockerfile at
  # cpp/httplib/build/_deps/httplib-src/; SwiftPM drops swift-nio-ssl's at swift/vapor-app/.build/checkouts/…/docker/).
  # Woodpecker's k8s steps SHARE the workspace, so an earlier lane's build (test-cpp, test-swift) leaves those
  # dirs for this step to trip on — the full run failed exactly this way (#114 build/_deps; #127 .build/checkouts).
  # Same exclusion family as .gitignore + run-lang-tests is_excluded. NOTE the dot-dirs: `-name build` does NOT
  # match `.build`, so SwiftPM's `.build` needs its own term (the identical gap fixed in is_excluded).
  while IFS= read -r df; do paths+=("$(dirname "${df#"$GP_DIR"/}")"); done < <(
    find "$GP_DIR" -type d \( -name build -o -name _build -o -name _deps -o -name deps -o -name node_modules -o -name target -o -name vendor -o -name dist -o -name .build -o -name dist-newstyle -o -name .dart_tool \) -prune \
      -o -type f -name Dockerfile -print 2>/dev/null | sort)
fi
[ "${#paths[@]}" -gt 0 ] || { echo "no golden paths found under $GP_DIR" >&2; exit 2; }

# B200 step 4 (2026-11-18): GOLDEN_PATH_SHARD=k/n keeps this run's share of the paths, so n parallel CI workflows
# (golden-path-1..n) each build and smoke a third. Round-robin over the sorted list (the k-th, k+n-th, ... path):
# disjoint, together complete, and the languages spread. A malformed value is exit 2. An empty shard (a smoke run of
# fewer paths than shards) exits 0 and writes GOLDEN_PATH_EMPTY_MARKER, so its trunk-upload can tell "nothing to run
# here" from "the reports went missing" and stay fail-closed for the second.
if [ -n "${GOLDEN_PATH_SHARD:-}" ]; then
  [[ "$GOLDEN_PATH_SHARD" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] && [ "${BASH_REMATCH[1]}" -le "${BASH_REMATCH[2]}" ] || {
    echo "GOLDEN_PATH_SHARD '$GOLDEN_PATH_SHARD' is not k/n with 1 <= k <= n" >&2; exit 2; }
  shard_k="${BASH_REMATCH[1]}"; shard_n="${BASH_REMATCH[2]}"; total="${#paths[@]}"; mine=()
  for i in "${!paths[@]}"; do [ $(( i % shard_n )) -eq $(( shard_k - 1 )) ] && mine+=("${paths[$i]}"); done
  if [ "${#mine[@]}" -eq 0 ]; then
    echo "shard $GOLDEN_PATH_SHARD has no golden path ($total selected, $shard_n shards): nothing to build or smoke."
    if [ "$DRY" -eq 0 ] && [ -n "${GOLDEN_PATH_EMPTY_MARKER:-}" ]; then
      mkdir -p "$(dirname "$GOLDEN_PATH_EMPTY_MARKER")" && : > "$GOLDEN_PATH_EMPTY_MARKER"
    fi
    exit 0
  fi
  paths=("${mine[@]}")
  echo "shard $GOLDEN_PATH_SHARD: ${#paths[@]} of $total golden path(s): ${paths[*]}"
fi

if [ "$DRY" -eq 0 ] && [ "$PUSH_REGISTRY" != "$REGISTRY" ]; then
  . "$(dirname "$0")/ci/registry-auth.sh"
  registry_push_auth "$PUSH_REGISTRY" || exit 2
fi

# B189: one JUnit test case per path, for Trunk Flaky Tests (GOLDEN_PATH_JUNIT=<file>; unset = no report).
# A build or apply failure no longer `exit 2`s on the spot: it is recorded and the loop moves on, so one broken
# path (a flaky apt mirror, say) cannot hide the state of every path after it. The exit contract is unchanged
# in meaning — 2 if anything could not run, else 1 if a smoke failed, else 0 — it is just decided at the end.
JUNIT="${GOLDEN_PATH_JUNIT:-}"
cases=""; ncase=0; nfail=0
xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' | tr -d '\000-\010\013\014\016-\037'; }
# The smoke Job's manifest. The .smoke command goes in a double-quoted YAML string, so its backslashes and double quotes
# are escaped first: a raw `"` broke the YAML and `kubectl apply` for the Elixir paths (CI #769, B267).
job_manifest() { # job_manifest <job> <name> <image> <smoke> <memory limit>
  local job="$1" name="$2" image="$3" memory="$5" esc="${4//\\/\\\\}"
  esc="${esc//\"/\\\"}"
  cat <<EOF
apiVersion: batch/v1
kind: Job
metadata: { name: $job, namespace: $NS, labels: { app: golden-path, "golden-path/name": "$name", "golden-path/run": "$RUN_ID" } }
spec:
  backoffLimit: 0
  activeDeadlineSeconds: 180
  ttlSecondsAfterFinished: 300
  template:
    metadata: { labels: { "sidecar.istio.io/inject": "false" } }
    spec:
      restartPolicy: Never
      containers:
        - name: smoke
          image: $image
          command: ["sh", "-c", "$esc"]
          resources: { requests: { cpu: 25m, memory: 64Mi }, limits: { memory: $memory } }
EOF
}

record() {   # record <path> <seconds> [<failure message> <failure body>]
  ncase=$((ncase + 1))
  local c="  <testcase classname=\"golden-path\" name=\"$1\" time=\"$2\""
  if [ $# -ge 3 ]; then
    nfail=$((nfail + 1))
    c="$c>
    <failure message=\"$3\">$(printf '%s' "$4" | xml_escape)</failure>
  </testcase>"
  else c="$c/>"; fi
  cases="$cases$c
"
}
write_junit() {
  [ -n "$JUNIT" ] && [ "$DRY" -eq 0 ] || return 0
  mkdir -p "$(dirname "$JUNIT")"
  { printf '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
    printf '<testsuite name="golden-path-smoke" tests="%d" failures="%d" errors="0" skipped="0">\n' "$ncase" "$nfail"
    printf '%s' "$cases"
    printf '</testsuite>\n</testsuites>\n'; } > "$JUNIT"
}

fail=0; broken=0
# B268 (CI #780): the buildkitd service can still be starting when this step begins (shard 2's first two builds got
# "connection refused", the rest of the shard built). Wait for it to answer before building; if it never does, nothing
# was built, which is a broken run (exit 2), never a list of build failures.
if [ "$DRY" -eq 0 ]; then
  tries="${GOLDEN_PATH_BUILDKIT_TRIES:-60}"; pause="${GOLDEN_PATH_BUILDKIT_RETRY_SLEEP:-2}"; try=1
  until buildctl --addr "$BUILDKIT" debug workers >/dev/null 2>&1; do
    [ "$try" -lt "$tries" ] || {
      echo "buildkitd did not answer at $BUILDKIT after $tries tries: nothing was built" >&2; exit 2; }
    try=$((try + 1))
    sleep "$pause"
  done
fi

for p in "${paths[@]}"; do
  name="golden-$(printf '%s' "$p" | tr '/' '-')"      # golden-paths/python/fastapi -> golden-python-fastapi
  image="$REGISTRY/$name:latest"
  push_image="$PUSH_REGISTRY/$name:latest"
  job="gp-$(printf '%s' "$p" | tr '/' '-')-${RUN_ID}"      # run-scoped: an overlapping pipeline has its own
  [ "${#job}" -le 63 ] || { echo "Job name $job is longer than 63 characters" >&2; exit 2; }
  # Each golden path declares its ephemeral smoke command in a `.smoke` file (e.g. `python smoke.py`,
  # `sh smoke.sh`), run via `sh -c` so it is language-agnostic. Fail closed if it is missing.
  smoke="$(cat "$GP_DIR/$p/.smoke" 2>/dev/null || true)"
  [ -n "$smoke" ] || { echo "no .smoke command for $p (add golden-paths/$p/.smoke)" >&2; exit 2; }
  # The smoke Job's memory limit: 256Mi, unless the path asks for more in `.smoke-memory` (B267: the Elixir smokes run
  # two BEAM VMs, the driver and the server, and were OOMKilled at 256Mi on the 16-core node in CI #770).
  # (the file test first: a `< missing-file` redirection fails before any 2>/dev/null applies, which printed
  # "No such file" for every path without one, CI #780)
  memory=""
  [ -f "$GP_DIR/$p/.smoke-memory" ] && memory="$(tr -d '[:space:]' < "$GP_DIR/$p/.smoke-memory")"
  memory="${memory:-256Mi}"
  [[ "$memory" =~ ^[1-9][0-9]*(Mi|Gi)$ ]] || {
    echo "golden-paths/$p/.smoke-memory must be a Mi/Gi quantity such as 512Mi, not '$memory'" >&2; exit 2; }

  if [ "$DRY" -eq 1 ]; then
    echo "would build $image from golden-paths/$p (buildkit $BUILDKIT) and run Job $job/$NS (smoke: $smoke)"
    [ "${GOLDEN_PATH_PRINT_MANIFEST:-}" = 1 ] && job_manifest "$job" "$name" "$image" "$smoke" "$memory"
    continue
  fi

  echo "== $p =="
  # push=true + registry.insecure=true is REQUIRED: the LAN registry is plain-HTTP, so the push fails
  # without it (same as scripts/ci/build-images.sh — that is the one flag we must NOT diverge on).
  #
  # UNIQUE CONTEXT DIR PER BUILD + --no-cache + NO registry buildcache: a DELIBERATE divergence from the
  # estate pipeline, for a reason specific to golden paths. "One contract, many frameworks" gives every
  # framework in a language a BYTE-IDENTICAL Dockerfile (all 4 Go, 3 Rust, 4 Python, 3 Java) AND the same
  # filenames (main.go/go.mod/...). Built back-to-back on the ONE shared buildkitd, buildkit's local-source
  # INCREMENTAL context sync (keyed by a shared context identity + per-file name/size/mtime, NOT disabled
  # by --no-cache, which only bounds the build-vertex cache) reused a same-named file from the previous
  # path: golden-go-fiber's build compiled golden-go-echo's main.go (#92/#93). `test-go` never sees it —
  # it is a plain checkout with no buildkit. The estate pipeline never hits it — distinct Dockerfiles.
  # Fix: build each path from a FRESH temp copy (unique path + fresh mtimes) so buildkit sees an entirely
  # new context and cannot reuse a prior path's files. Throwaway smoke images, so a cold build is the
  # right trade: correctness (each path builds ITS OWN source) over cache reuse.
  started=$SECONDS
  ctx="$(mktemp -d)"; blog="$(mktemp)"
  cp -R "$GP_DIR/$p/." "$ctx/"
  buildctl --addr "$BUILDKIT" build --no-cache \
    --frontend dockerfile.v0 --local context="$ctx" --local dockerfile="$ctx" \
    --output "type=image,name=$push_image,push=true,registry.insecure=true" > "$blog" 2>&1
  brc=$?
  cat "$blog"; rm -rf "$ctx"
  if [ "$brc" -ne 0 ]; then
    echo "BUILD FAILED: $image" >&2
    record "$p" "$((SECONDS - started))" "BUILD FAILED" "$(tail -20 "$blog")"
    rm -f "$blog"; broken=1; continue
  fi
  rm -f "$blog"

  kubectl -n "$NS" delete job "$job" --ignore-not-found >/dev/null 2>&1
  alog="$(mktemp)"
  if ! job_manifest "$job" "$name" "$image" "$smoke" "$memory" | kubectl -n "$NS" apply -f - >"$alog" 2>&1; then
    echo "APPLY FAILED: $job" >&2; sed 's/^/  /' "$alog" >&2   # the reason in the log, not only in the JUnit report
    record "$p" "$((SECONDS - started))" "APPLY FAILED" "$(cat "$alog")"; rm -f "$alog"; broken=1; continue
  fi

  rm -f "$alog"

  if kubectl -n "$NS" wait --for=condition=complete "job/$job" --timeout=180s >/dev/null 2>&1; then
    echo "  SMOKE OK"; kubectl -n "$NS" logs "job/$job" 2>/dev/null | tail -1
    record "$p" "$((SECONDS - started))"
  else
    slog="$(kubectl -n "$NS" logs "job/$job" 2>/dev/null | tail -20)"
    echo "  SMOKE FAILED for $p:" >&2; printf '%s\n' "$slog" | tail -5 >&2; fail=1
    record "$p" "$((SECONDS - started))" "SMOKE FAILED" "$slog"
  fi
  kubectl -n "$NS" delete job "$job" --ignore-not-found >/dev/null 2>&1   # tear down — ephemeral
done

[ "$DRY" -eq 1 ] && { echo "dry-run — ${#paths[@]} golden path(s) planned, nothing built or applied."; exit 0; }
write_junit
[ "$broken" -eq 1 ] && { echo "a golden path could not be built or applied (see BUILD/APPLY FAILED above)" >&2; exit 2; }
[ "$fail" -eq 0 ] && { echo "OK — all ${#paths[@]} golden path(s) served in-cluster and were torn down."; exit 0; }
echo "a golden path smoke failed (see above)" >&2; exit 1
