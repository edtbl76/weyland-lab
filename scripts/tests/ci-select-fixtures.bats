#!/usr/bin/env bats
# B177 — select-fixtures.sh: decide RUN_FIXTURES (1 = full fixture matrix, 0 = skip fixtures).
#
# The load-bearing invariant is FAIL-CLOSED: "0" (skip) is emitted ONLY on a git diff that succeeded and
# matched none of the manifest's fixture_trigger_paths. A missing/unparseable manifest, or any change
# under a trigger path, must print "1" — an absent/errored result must never read as "nothing changed"
# (project.md c14). The SELECT_CHANGED_FILES seam feeds a fixed changed-file list so the DECISION is
# tested without a git repo.

setup() {
  load helper
  setup_stubs
  GUARD="$REPO_ROOT/scripts/ci/select-fixtures.sh"
  # Real manifest by default; individual tests override CI_LANGS_FILE for the fail-closed cases.
  MANIFEST="$REPO_ROOT/ci-langs.yaml"
}

teardown() { teardown_stubs; }

@test "the selector exists and is executable-as-bash" {
  [ -f "$GUARD" ]
}

@test "a change under golden-paths/ runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'golden-paths/go/gin/main.go' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "a change under tests/lang/ runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'tests/lang/shell/foo.bats' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a change to the lane runner runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'scripts/run-lang-tests.sh' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a change to .woodpecker.yml with no base version to compare runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/absent.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

# --- 2026-10-16: .woodpecker.yml counts only where it touches a fixture lane --------------------------------------------
# Pipeline #382 ran the whole fixture matrix (hours) because one line was added to repo-guards — a step that runs in
# every lean run anyway. The file stays a trigger, but only its fixture-gated steps and its top-level keys (labels,
# when, the shared anchors) decide; a change confined to an ungated step selects lean.

wp() {  # wp <file> <repo-guards command> <test-go image> [top-level label]
  cat > "$1" <<EOF
labels:
  backend: ${4:-kubernetes}
steps:
  - name: repo-guards
    image: alpine
    commands:
      - $2
  - name: test-go
    when: &fixture [{event: [manual, cron], evaluate: 'SMOKE_ONLY != "smoke" && RUN_FIXTURES != "0"'}]
    image: $3
    commands:
      - bash scripts/run-lang-tests.sh go
  - name: test-rust
    when: *fixture
    image: rust:1
EOF
}

@test ".woodpecker.yml changed only in an ungated step selects lean (0)" {
  wp "$STUB_DIR/base.yml" "bash scripts/a.sh" golang:1.26
  wp "$STUB_DIR/head.yml" "bash scripts/b.sh" golang:1.26
  SELECT_CHANGED_FILES=$'.woodpecker.yml\ndocs/backlog.md' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test ".woodpecker.yml changed in a fixture-gated step runs the full matrix (1)" {
  wp "$STUB_DIR/base.yml" "bash scripts/a.sh" golang:1.26
  wp "$STUB_DIR/head.yml" "bash scripts/a.sh" golang:1.27
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test ".woodpecker.yml changed at the top level runs the full matrix (1)" {
  wp "$STUB_DIR/base.yml" "bash scripts/a.sh" golang:1.26 kubernetes
  wp "$STUB_DIR/head.yml" "bash scripts/a.sh" golang:1.26 local
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a step that LOSES its fixture gate runs the full matrix (1)" {
  wp "$STUB_DIR/base.yml" "bash scripts/a.sh" golang:1.26
  wp "$STUB_DIR/head.yml" "bash scripts/a.sh" golang:1.26
  sed -i 's/^    when: \*fixture$//' "$STUB_DIR/head.yml"
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "an unparseable .woodpecker.yml base runs the full matrix (1)" {
  printf 'steps: [unclosed\n' > "$STUB_DIR/base.yml"
  wp "$STUB_DIR/head.yml" "bash scripts/a.sh" golang:1.26
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a base with NO fixture-gated steps runs the full matrix (1), never 'nothing gated changed'" {
  printf 'steps:\n  - name: a\n    image: alpine\n' > "$STUB_DIR/base.yml"
  printf 'steps:\n  - name: a\n    image: alpine:3\n' > "$STUB_DIR/head.yml"
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "the real push that tripped #382 (f9ac9ae1..d7ae173b, repo-guards only) selects lean (0)" {
  { git -C "$REPO_ROOT" cat-file -e d7ae173b && git -C "$REPO_ROOT" cat-file -e f9ac9ae1; } 2>/dev/null || skip "commits not in this clone"
  git -C "$REPO_ROOT" show f9ac9ae1:.woodpecker.yml > "$STUB_DIR/base.yml"
  git -C "$REPO_ROOT" show d7ae173b:.woodpecker.yml > "$STUB_DIR/head.yml"
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" \
    SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "0" ]
}

@test "a change to the manifest itself runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'ci-langs.yaml' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "changes ONLY to production/other code skip fixtures (0)" {
  SELECT_CHANGED_FILES=$'nodes/mother/lab/weyland-platform/services/weyland-dagster/foo.py\nscripts/check-linear-sync.sh\ndocs/backlog.md' \
    CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "an EMPTY diff fails closed to the full matrix (1) — ambiguous, not 'nothing changed'" {
  # Run after a push, HEAD == origin/main, so the diff is empty even if the push touched golden paths.
  # "0" (skip) must require POSITIVE evidence of a non-fixture-only change; empty is not that.
  SELECT_CHANGED_FILES=$'' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a mixed change (fixture + non-fixture) runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'docs/backlog.md\ngolden-paths/rust/axum/Cargo.toml' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "an unreadable manifest fails closed to the full matrix (1)" {
  SELECT_CHANGED_FILES=$'docs/backlog.md' CI_LANGS_FILE="$STUB_DIR/nope.yaml" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a manifest with no fixture_trigger_paths fails closed to the full matrix (1)" {
  printf 'production_lanes:\n  - test-python\n' > "$STUB_DIR/m.yaml"
  SELECT_CHANGED_FILES=$'docs/backlog.md' CI_LANGS_FILE="$STUB_DIR/m.yaml" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a fixture path only counts as a real PREFIX (not a substring elsewhere)" {
  # 'x/golden-paths/go' must NOT match the 'golden-paths/' prefix — startswith, not contains.
  SELECT_CHANGED_FILES=$'vendor/x/golden-paths/go/main.go\ndocs/notes.md' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "0" ]
}

# --- 2026-10-03: the golden-path smoke machinery is a trigger too --------------------------------------------------------
# A change to scripts/run-golden-path-jobs.sh (the run-scoped Job names, pipeline #242) selected LEAN (0), which skips
# golden-path-smoke — the one step that exercises that script. Its RBAC and the lib it sources have the same blind spot.

@test "a change to the golden-path smoke runner runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'scripts/run-golden-path-jobs.sh' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a change to the golden-paths k8s RBAC runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'nodes/mother/lab/weyland-platform/k8s/golden-paths/golden-paths-rbac.yaml' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

@test "a change to scripts/lib/common.sh (sourced by the lane runners) runs the full matrix (1)" {
  SELECT_CHANGED_FILES=$'scripts/lib/common.sh' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD"
  [ "$output" = "1" ]
}

# The audit that keeps the gap closed: every script a fixture-gated step runs — and every file that script sources —
# must be a trigger path, or a change to it gets a lean run that never exercises it.
@test "every script a lean-gated step runs (and what it sources) is in fixture_trigger_paths" {
  run python3 - "$REPO_ROOT" <<'PY'
import os, re, sys, yaml
root = sys.argv[1]
sys.path.insert(0, f"{root}/scripts/lib")
import woodpecker_pipeline as wpl            # the pipeline is .woodpecker/*.yml since B200 (2026-11-18)
trig = yaml.safe_load(open(f"{root}/ci-langs.yaml"))["fixture_trigger_paths"]
gated = [s for _, s in wpl.steps(f"{root}/.woodpecker") if 'RUN_FIXTURES != "0"' in str(s.get("when", ""))]
if not gated:
    sys.exit("no lean-gated steps found — the guard is checking nothing")
scripts = set()
for s in gated:
    for c in s.get("commands") or []:
        scripts.update(re.findall(r"(scripts/[\w./-]+\.sh)", str(c)))
seen, todo = set(), list(scripts)
while todo:                                   # follow `. "$(dirname "$0")/lib/x.sh"` style sources
    f = todo.pop()
    if f in seen or not os.path.exists(f"{root}/{f}"):
        continue
    seen.add(f)
    for m in re.findall(r'^\s*(?:\.|source)\s+"?\$\(dirname "\$(?:0|\{BASH_SOURCE\[0\]\})"\)/([\w./-]+)"?', open(f"{root}/{f}").read(), re.M):
        todo.append(os.path.normpath(os.path.join(os.path.dirname(f), m)))
# A script an UNGATED step also runs is exercised by every lean run anyway (since B200, scripts/ci/trunk-upload.sh:
# platform's trunk-upload is ungated, the sample-app workflows' copies are gated), so it needs no trigger path.
ungated_scripts = set()
for _, s in wpl.steps(f"{root}/.woodpecker"):
    if 'RUN_FIXTURES != "0"' not in str(s.get("when", "")):
        for c in s.get("commands") or []:
            ungated_scripts.update(re.findall(r"(scripts/[\w./-]+\.sh)", str(c)))
missing = sorted(f for f in seen if not any(f.startswith(t) for t in trig) and f not in ungated_scripts)
print(f"{len(gated)} lean-gated steps, {len(seen)} scripts checked")
if missing:
    print("NOT a trigger path (a change here would skip the step that runs it):", missing); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"scripts checked"* ]] || { echo "$output"; return 1; }
}

# --- 2026-10-18: --plan narrows a golden-path-only change to the lanes that test it --------------------------------------
# select-fixtures printed only 0/1, so ONE golden path's change (swift-nio in golden-paths/swift/vapor-app, CI #413) ran
# all ~46 fixture lanes. --plan prints RUN_FIXTURES + FIXTURE_LANES (the lane keys: test-<key>/scan-<key>) +
# GOLDEN_PATH_ONLY (the changed golden paths that have a Dockerfile, for golden-path-smoke). It narrows ONLY when every
# fixture-path change is inside golden-paths/<a>/<b>/ and maps to lanes through the lanes' OWN discovery
# (run-lang-tests.sh --list-roots); anything shared, unmapped or unreadable stays the full matrix (FIXTURE_LANES="").
plan_wp() {  # a .woodpecker.yml with two lane keys (swift, node) + the smoke step
  cat > "$1" <<'YML'
steps:
  - name: test-swift
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/run-lang-tests.sh swift]
  - name: scan-swift
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/run-lang-scan.sh swift]
  - name: test-node
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/run-lang-tests.sh javascript, bash scripts/run-lang-tests.sh react]
  - name: golden-path-smoke
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/run-golden-path-jobs.sh $GOLDEN_PATH_ONLY]
YML
}
ROOTS=$'swift golden-paths/swift/vapor-app\nswift golden-paths/mobile/swift-ios\njavascript golden-paths/node/express\nreact golden-paths/frontend/vite-react'

plan() {  # plan <changed files>
  plan_wp "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES="$1" SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" SELECT_LANG_ROOTS="$ROOTS" \
    CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
}

@test "--plan: one golden path narrows to its own lanes and smoke-tests only that path" {
  plan $'golden-paths/swift/vapor-app/Package.resolved'
  [ "$status" -eq 0 ]
  [[ "$output" == *"RUN_FIXTURES=1"* ]]
  [[ "$output" == *"FIXTURE_LANES='swift'"* ]]
  [[ "$output" == *"GOLDEN_PATH_ONLY='swift/vapor-app'"* ]]
}

@test "--plan: a path the lane DISCOVERS (not its fixture) selects that lane; no Dockerfile means no smoke target" {
  plan $'golden-paths/mobile/swift-ios/Sources/App.swift'
  [[ "$output" == *"FIXTURE_LANES='swift'"* ]]
  [[ "$output" == *"GOLDEN_PATH_ONLY=''"* ]]
}

@test "--plan: two languages select both lanes" {
  plan $'golden-paths/swift/vapor-app/Package.swift\ngolden-paths/frontend/vite-react/src/App.tsx'
  [[ "$output" == *"FIXTURE_LANES='node swift'"* ]]
  [[ "$output" == *"GOLDEN_PATH_ONLY='frontend/vite-react swift/vapor-app'"* ]]
}

@test "--plan: a golden path no fixture lane tests runs no lane (none), only its smoke" {
  plan $'golden-paths/python/flask/app.py'
  [[ "$output" == *"FIXTURE_LANES='none'"* ]]
  [[ "$output" == *"GOLDEN_PATH_ONLY='python/flask'"* ]]
}

@test "--plan: a shared fixture trigger alongside stays the FULL matrix (empty FIXTURE_LANES = all)" {
  plan $'golden-paths/swift/vapor-app/Package.swift\nscripts/run-lang-tests.sh'
  [[ "$output" == *"RUN_FIXTURES=1"* ]]
  [[ "$output" == *"FIXTURE_LANES=''"* ]]
  [[ "$output" == *"GOLDEN_PATH_ONLY=''"* ]]
}

@test "--plan: production-only changes skip fixtures (RUN_FIXTURES=0)" {
  plan $'nodes/mother/lab/weyland-platform/services/weyland-dagster/x.py'
  [[ "$output" == *"RUN_FIXTURES=0"* ]]
}

@test "--plan: lane discovery that fails stays the full matrix, never a narrowed guess" {
  plan_wp "$STUB_DIR/wp.yml"
  stub failing-roots 3 ''
  SELECT_CHANGED_FILES=$'golden-paths/swift/vapor-app/Package.swift' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LIST_ROOTS_CMD="$STUB_DIR/failing-roots" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [[ "$output" == *"RUN_FIXTURES=1"* ]]
  [[ "$output" == *"FIXTURE_LANES=''"* ]]
}

@test "--plan output is eval-safe shell assignments, three lines" {
  plan $'golden-paths/swift/vapor-app/Package.resolved'
  [ "${#lines[@]}" -eq 3 ]
  eval "$output"
  [ "$FIXTURE_LANES" = "swift" ]
}

@test "the REAL pipeline: every fixture lane gates on its OWN lane key, and the smoke step on its scope" {
  python3 - "$REPO_ROOT" <<'PY'
import re, sys
sys.path.insert(0, f"{sys.argv[1]}/scripts/lib")
import woodpecker_pipeline as wpl            # .woodpecker/*.yml since B200 (2026-11-18)
bad = []
for wf, s in wpl.steps(f"{sys.argv[1]}/.woodpecker"):
    w = str(s.get("when", ""))
    if "RUN_FIXTURES" not in w:
        continue
    name = s["name"]
    if name == "golden-path-smoke":
        if "GOLDEN_PATH_ONLY" not in w or "FIXTURE_LANES" not in w:
            bad.append(f"{name}: must gate on FIXTURE_LANES + GOLDEN_PATH_ONLY")
        continue
    if name == "trunk-upload":
        continue                                 # checked by the next test: it gates on its workflow's lane keys
    key = re.sub(r"^(test|scan)-", "", name)
    if f'" {key} "' not in w or "FIXTURE_LANES" not in w:
        bad.append(f"{wf}/{name}: evaluate must test FIXTURE_LANES for \" {key} \"")
print("\n".join(bad)); sys.exit(1 if bad else 0)
PY
}

# B200 (2026-11-18): each sample-app workflow uploads its own JUnit, and its trunk-upload is gated exactly like its lanes
# so it runs when at least one of them ran (and is then fail-closed on a missing report). If a lane moves to another
# workflow, or a lane is added, without the upload gate following, a lane could run with nobody uploading its results
# (or the upload could run with no lane and go red). The gate must name EXACTLY its workflow's lane keys.
@test "the REAL pipeline: each workflow's trunk-upload gates on exactly that workflow's lane keys" {
  python3 - "$REPO_ROOT" <<'PY'
import re, sys
sys.path.insert(0, f"{sys.argv[1]}/scripts/lib")
import woodpecker_pipeline as wpl
bad, checked = [], 0
for wf, doc in wpl.workflows(f"{sys.argv[1]}/.woodpecker"):
    lanes = {re.sub(r"^(test|scan)-", "", s["name"]) for s in doc["steps"]
             if re.match(r"^(test|scan)-", s.get("name", "")) and "RUN_FIXTURES" in str(s.get("when", ""))}
    uploads = [s for s in doc["steps"] if s.get("name") == "trunk-upload"]
    if not lanes:
        continue
    checked += 1
    if len(uploads) != 1:
        bad.append(f"{wf}: has fixture lanes {sorted(lanes)} but {len(uploads)} trunk-upload step(s)"); continue
    named = set(re.findall(r'contains " ([a-z0-9-]+) "', str(uploads[0].get("when", ""))))
    if named != lanes:
        bad.append(f"{wf}: trunk-upload gates on {sorted(named)}, its lanes are {sorted(lanes)}")
if checked == 0:
    bad.append("no workflow with fixture lanes found: the check is checking nothing")
print(f"{checked} workflow(s) checked"); print("\n".join(bad)); sys.exit(1 if bad else 0)
PY
}

# B262 (2026-11-27): the integration tier (integration-<ecosystem> steps, golden-integration.sh <ecosystem>) is keyed by
# its full step name. Narrowing used to know only test-/scan- lanes, so a change to one golden path skipped its
# ecosystem's integration step: the path's backend wiring was never re-proven on the change that touched it.
plan_wp_integration() {
  cat > "$1" <<'YML'
steps:
  - name: test-node
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/run-lang-tests.sh javascript]
  - name: test-python
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/run-lang-tests.sh python]
  - name: integration-node
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [bash scripts/ci/golden-integration.sh node]
  - name: integration-python
    when: [{event: [manual, cron], evaluate: 'RUN_FIXTURES != "0"'}]
    commands: [pip install pytest, bash scripts/ci/golden-integration.sh python]
YML
}

@test "--plan: a change to one Node golden path also selects integration-node (and not integration-python)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/node/express/src/app.js' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\ntypescript golden-paths/node/nestjs\npython golden-paths/python/fastapi' \
    CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-node node'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to one Python golden path selects integration-python" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/python/fastapi/main.py' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\npython golden-paths/python/fastapi' \
    CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-python python'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to one Java golden path selects integration-jvm (B263)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-java\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh java]\n  - name: integration-jvm\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh jvm]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/java/quarkus/pom.xml' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\njava golden-paths/java/quarkus' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-jvm java'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to one Clojure or Kotlin golden path selects its own integration step (B263 batch 2)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  for lang in clojure kotlin scala; do
    printf '  - name: test-%s\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh %s]\n  - name: integration-%s\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh %s]\n' "$lang" "$lang" "$lang" "$lang" >> "$STUB_DIR/wp.yml"
  done
  SELECT_CHANGED_FILES='golden-paths/clojure/ring/project.clj' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'clojure golden-paths/clojure/ring\nkotlin golden-paths/kotlin/ktor\nscala golden-paths/scala/http4s' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='clojure integration-clojure'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to one Go golden path (its synced shared/ copy included) selects integration-go (B264)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-go\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh go]\n  - name: integration-go\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh go]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/go/fiber/shared/backends.go' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\ngo golden-paths/go/fiber' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='go integration-go'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to one Rust golden path selects integration-rust (B265)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-rust\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh rust]\n  - name: integration-rust\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh rust]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/rust/rocket/src/main.rs' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nrust golden-paths/rust/rocket' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-rust rust'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the .NET golden path selects integration-dotnet (B266)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-dotnet\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh dotnet]\n  - name: integration-dotnet\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh dotnet]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/dotnet/aspnet/App/Program.cs' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\ndotnet golden-paths/dotnet/aspnet' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='dotnet integration-dotnet'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to a Ruby golden path selects integration-ruby (B266)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-ruby\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh ruby]\n  - name: integration-ruby\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh ruby]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/ruby/sinatra/app.rb' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nruby golden-paths/ruby/sinatra' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-ruby ruby'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the PHP golden path selects integration-php (B266)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-php\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh php]\n  - name: integration-php\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh php]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/php/slim/src/App.php' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nphp golden-paths/php/slim' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-php php'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to an Erlang golden path selects integration-beam (B267: one step for Elixir and Erlang)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-erlang\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh erlang]\n  - name: integration-beam\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh beam]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/erlang/cowboy/src/golden_cowboy_app.erl' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nerlang golden-paths/erlang/cowboy' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='erlang integration-beam'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Perl golden path selects integration-perl (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-perl\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh perl]\n  - name: integration-perl\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh perl]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/perl/mojolicious/lib/GoldenPerlMojolicious.pm' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nperl golden-paths/perl/mojolicious' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-perl perl'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the C++ golden path selects integration-cpp (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-cpp\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh cpp]\n  - name: integration-cpp\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh cpp]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/cpp/httplib/integration/pgstore.cpp' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\ncpp golden-paths/cpp/httplib' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='cpp integration-cpp'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the C golden path selects integration-c (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-c\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh c]\n  - name: integration-c\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh c]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/c/libmicrohttpd/integration/pgstore.c' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nc golden-paths/c/libmicrohttpd' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='c integration-c'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Ada golden path selects integration-ada (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-ada\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh ada]\n  - name: integration-ada\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh ada]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/ada/aws/integration/src/pgstore.adb' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nada golden-paths/ada/aws' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='ada integration-ada'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Haskell golden path selects integration-haskell (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-haskell\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh haskell]\n  - name: integration-haskell\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh haskell]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/haskell/scotty/integration/app/PgStore.hs' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nhaskell golden-paths/haskell/scotty' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='haskell integration-haskell'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Swift golden path selects integration-swift (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-swift\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh swift]\n  - name: integration-swift\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh swift]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/swift/vapor-app/integration/Sources/ItemsBackends/PgStore.swift' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nswift golden-paths/swift/vapor-app' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-swift swift'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Dart golden path selects integration-dart (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-dart\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh dart]\n  - name: integration-dart\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh dart]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/dart/shelf/integration/lib/pg_store.dart' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\ndart golden-paths/dart/shelf' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='dart integration-dart'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the R golden path selects integration-r (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-r\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh r]\n  - name: integration-r\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh r]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/r/plumber/R/pgstore.R' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nr golden-paths/r/plumber' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-r r'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Julia golden path selects integration-julia (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-julia\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh julia]\n  - name: integration-julia\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh julia]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/julia/oxygen/ext/GoldenPgStoreExt.jl' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\njulia golden-paths/julia/oxygen' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-julia julia'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a change to the Lua golden path selects integration-lua (B268)" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: test-lua\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/run-lang-tests.sh lua]\n  - name: integration-lua\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh lua]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/lua/openresty/lua/golden/app.lua' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express\nlua golden-paths/lua/openresty' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES='integration-lua lua'"* ]] || { echo "$output"; return 1; }
}

@test "--plan: an integration step for an ecosystem with no lane mapping stays the full matrix, never a silent skip" {
  plan_wp_integration "$STUB_DIR/wp.yml"
  printf '  - name: integration-cobol\n    when: [{event: [manual, cron], evaluate: \x27RUN_FIXTURES != "0"\x27}]\n    commands: [bash scripts/ci/golden-integration.sh cobol]\n' >> "$STUB_DIR/wp.yml"
  SELECT_CHANGED_FILES='golden-paths/node/express/src/app.js' SELECT_WOODPECKER_HEAD="$STUB_DIR/wp.yml" \
    SELECT_LANG_ROOTS=$'javascript golden-paths/node/express' CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"FIXTURE_LANES=''"* ]] || { echo "$output"; return 1; }
}

@test "--plan: a .woodpecker.yml change confined to ONE lane's steps narrows to that lane (the swift 6.4.1 bump)" {
  plan_wp "$STUB_DIR/base.yml"
  sed 's|run-lang-tests.sh swift]|run-lang-tests.sh swift, echo swift-6.4.1]|' "$STUB_DIR/base.yml" > "$STUB_DIR/head.yml"
  SELECT_CHANGED_FILES=$'.woodpecker.yml\ngolden-paths/swift/vapor-app/Package.resolved' \
    SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" \
    SELECT_LANG_ROOTS="$ROOTS" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [[ "$output" == *"FIXTURE_LANES='swift'"* ]]
  [[ "$output" == *"GOLDEN_PATH_ONLY='swift/vapor-app'"* ]]
}

@test "--plan: a change to the golden-path-smoke step itself stays the full matrix" {
  plan_wp "$STUB_DIR/base.yml"
  sed 's|run-golden-path-jobs.sh $GOLDEN_PATH_ONLY|run-golden-path-jobs.sh --verbose $GOLDEN_PATH_ONLY|' "$STUB_DIR/base.yml" > "$STUB_DIR/head.yml"
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" \
    SELECT_LANG_ROOTS="$ROOTS" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [[ "$output" == *"FIXTURE_LANES=''"* ]]
}

@test "--plan: a top-level .woodpecker.yml change stays the full matrix even if a lane step also changed" {
  plan_wp "$STUB_DIR/base.yml"
  { echo "labels: {backend: docker}"; sed 's|run-lang-tests.sh swift]|run-lang-tests.sh swift, echo x]|' "$STUB_DIR/base.yml"; } > "$STUB_DIR/head.yml"
  SELECT_CHANGED_FILES=$'.woodpecker.yml' SELECT_WOODPECKER_BASE="$STUB_DIR/base.yml" SELECT_WOODPECKER_HEAD="$STUB_DIR/head.yml" \
    SELECT_LANG_ROOTS="$ROOTS" CI_LANGS_FILE="$MANIFEST" run bash "$GUARD" --plan
  [[ "$output" == *"FIXTURE_LANES=''"* ]]
}
