#!/usr/bin/env bats
# scripts/sync-golden-shared.sh — one source for code every golden path of a language shares (B261, owner: "One
# source, synced copies"). Each path must stay self-contained (image builds and new-service.sh see only its own
# directory), so the source in golden-paths-shared/<lang>/ is COPIED into every path that opts in with a
# `.golden-shared` marker, stamped as generated; --check (a repo guard) fails on any drift.

setup() {
  SYNC="$BATS_TEST_DIRNAME/../sync-golden-shared.sh"
  ROOT="$(mktemp -d)"; export REPO_ROOT="$ROOT"
  mkdir -p "$ROOT/golden-paths-shared/python/integration" "$ROOT/golden-paths/python/a" "$ROOT/golden-paths/python/b"
  printf 'X = 1\n' > "$ROOT/golden-paths-shared/python/items_store.py"
  printf 'def test(): pass\n' > "$ROOT/golden-paths-shared/python/integration/test_items.py"
  : > "$ROOT/golden-paths/python/a/.golden-shared"          # a opts in; b does not
}

teardown() { rm -rf "$ROOT"; }

@test "sync copies every shared file into each opted-in path, stamped as generated" {
  run bash "$SYNC"
  [ "$status" -eq 0 ]
  head -1 "$ROOT/golden-paths/python/a/items_store.py" | grep -q "GENERATED from golden-paths-shared/python/items_store.py"
  tail -n +2 "$ROOT/golden-paths/python/a/items_store.py" | cmp -s - "$ROOT/golden-paths-shared/python/items_store.py"
  [ -f "$ROOT/golden-paths/python/a/integration/test_items.py" ]
  [ ! -e "$ROOT/golden-paths/python/b/items_store.py" ]        # not opted in: untouched
}

@test "--check passes when every copy matches its source" {
  bash "$SYNC"
  run bash "$SYNC" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"in sync"* ]]
}

@test "--check fails on a hand-edited copy, naming it and the fix" {
  bash "$SYNC"
  printf 'X = 2\n' >> "$ROOT/golden-paths/python/a/items_store.py"
  run bash "$SYNC" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"golden-paths/python/a/items_store.py"* && "$output" == *"sync-golden-shared.sh"* ]]
}

@test "--check fails on a missing copy" {
  bash "$SYNC"
  rm "$ROOT/golden-paths/python/a/integration/test_items.py"
  run bash "$SYNC" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"integration/test_items.py"* ]]
}

@test "shared code with no opted-in path is exit 2: checking nothing is not a pass" {
  rm "$ROOT/golden-paths/python/a/.golden-shared"
  run bash "$SYNC" --check
  [ "$status" -eq 2 ]
  [[ "$output" == *"no golden path opts in"* ]]
}

@test "caches and bytecode are never copied" {
  mkdir -p "$ROOT/golden-paths-shared/python/__pycache__"
  : > "$ROOT/golden-paths-shared/python/__pycache__/items_store.cpython-312.pyc"
  run bash "$SYNC"
  [ "$status" -eq 0 ]
  [ ! -e "$ROOT/golden-paths/python/a/__pycache__" ]
}

@test "a JavaScript or TypeScript copy is stamped with a // comment, never # (B262: # is not a JS comment)" {
  mkdir -p "$ROOT/golden-paths-shared/node/src/shared" "$ROOT/golden-paths/node/x"
  printf 'module.exports = 1;\n' > "$ROOT/golden-paths-shared/node/src/shared/items-store.js"
  printf 'export const y = 1;\n' > "$ROOT/golden-paths-shared/node/src/shared/y.ts"
  : > "$ROOT/golden-paths/node/x/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  head -1 "$ROOT/golden-paths/node/x/src/shared/items-store.js" | grep -q '^// GENERATED from golden-paths-shared/node/src/shared/items-store.js'
  head -1 "$ROOT/golden-paths/node/x/src/shared/y.ts" | grep -q '^// GENERATED from golden-paths-shared/node/src/shared/y.ts'
  head -1 "$ROOT/golden-paths/python/a/items_store.py" | grep -q '^# GENERATED'     # python keeps #
  run bash "$SYNC" --check
  [ "$status" -eq 0 ]
}

@test "--check fails on an orphaned copy whose source was renamed or removed, naming it (B262)" {
  bash "$SYNC"
  printf '# GENERATED from golden-paths-shared/python/old_name.py by scripts/sync-golden-shared.sh: edit the source, not this copy.\nX = 0\n' \
    > "$ROOT/golden-paths/python/a/old_name.py"
  run bash "$SYNC" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"ORPHAN: golden-paths/python/a/old_name.py"* ]] || { echo "$output"; return 1; }
}

@test "a write removes orphaned copies, so a rename never leaves a stale GENERATED file behind (B262)" {
  bash "$SYNC"
  printf '// GENERATED from golden-paths-shared/python/old_name.js by scripts/sync-golden-shared.sh: edit the source, not this copy.\n' \
    > "$ROOT/golden-paths/python/a/old_name.js"
  printf 'hand-written, not generated\n' > "$ROOT/golden-paths/python/a/mine.py"
  run bash "$SYNC"
  [ "$status" -eq 0 ]
  [ ! -e "$ROOT/golden-paths/python/a/old_name.js" ]
  [ -f "$ROOT/golden-paths/python/a/mine.py" ]                    # never touches a file it did not generate
  [[ "$output" == *"removed orphan golden-paths/python/a/old_name.js"* ]] || { echo "$output"; return 1; }
}

@test "JVM copies are stamped in their own comment syntax: // for Java, Kotlin and Scala, ;; for Clojure (B263)" {
  mkdir -p "$ROOT/golden-paths-shared/java/src/main/java/x" "$ROOT/golden-paths/java/svc"
  printf 'package x;\n' > "$ROOT/golden-paths-shared/java/src/main/java/x/A.java"
  printf 'package x\n' > "$ROOT/golden-paths-shared/java/src/main/java/x/B.kt"
  printf 'package x\n' > "$ROOT/golden-paths-shared/java/src/main/java/x/C.scala"
  printf '(ns x)\n' > "$ROOT/golden-paths-shared/java/src/main/java/x/d.clj"
  : > "$ROOT/golden-paths/java/svc/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  for f in A.java B.kt C.scala; do head -1 "$ROOT/golden-paths/java/svc/src/main/java/x/$f" | grep -q '^// GENERATED from golden-paths-shared/java/'; done
  head -1 "$ROOT/golden-paths/java/svc/src/main/java/x/d.clj" | grep -q '^;; GENERATED from golden-paths-shared/java/'
  run bash "$SYNC" --check
  [ "$status" -eq 0 ]
}

@test "the shared JVM module (java/) also syncs into the Kotlin, Scala and Clojure paths that opt in (B263)" {
  mkdir -p "$ROOT/golden-paths-shared/java/src/main/java/x" "$ROOT/golden-paths/kotlin/ktor" "$ROOT/golden-paths/scala/http4s" "$ROOT/golden-paths/clojure/ring"
  printf 'package x;\n' > "$ROOT/golden-paths-shared/java/src/main/java/x/A.java"
  : > "$ROOT/golden-paths/kotlin/ktor/.golden-shared"; : > "$ROOT/golden-paths/scala/http4s/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$ROOT/golden-paths/kotlin/ktor/src/main/java/x/A.java" ] && [ -f "$ROOT/golden-paths/scala/http4s/src/main/java/x/A.java" ]
  [ ! -e "$ROOT/golden-paths/clojure/ring/src/main/java/x/A.java" ]          # not opted in
  run bash "$SYNC" --check
  [ "$status" -eq 0 ]
}

@test "a marker that lists a path skips it: the copy is neither written nor required (B263)" {
  mkdir -p "$ROOT/golden-paths-shared/java/src/main/java/x" "$ROOT/golden-paths-shared/java/src/test/java/x" "$ROOT/golden-paths/scala/http4s"
  printf 'package x;\n' > "$ROOT/golden-paths-shared/java/src/main/java/x/A.java"
  printf 'package x;\n' > "$ROOT/golden-paths-shared/java/src/test/java/x/AIT.java"
  printf '# munit, not JUnit 5: its own backend test\nsrc/test/java/\n' > "$ROOT/golden-paths/scala/http4s/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$ROOT/golden-paths/scala/http4s/src/main/java/x/A.java" ]
  [ ! -e "$ROOT/golden-paths/scala/http4s/src/test/java/x/AIT.java" ]
  run bash "$SYNC" --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "a Go copy is stamped with //, before any build constraint (B264)" {
  mkdir -p "$ROOT/golden-paths-shared/go/shared" "$ROOT/golden-paths/go/gin"
  printf '//go:build backends\n\npackage shared\n' > "$ROOT/golden-paths-shared/go/shared/backends.go"
  : > "$ROOT/golden-paths/go/gin/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  head -1 "$ROOT/golden-paths/go/gin/shared/backends.go" | grep -q '^// GENERATED from golden-paths-shared/go/shared/backends.go'
  sed -n 2p "$ROOT/golden-paths/go/gin/shared/backends.go" | grep -qx '//go:build backends'
}

@test "a nested go.mod copy is stamped with // (Go cannot parse a # line) (B264)" {
  mkdir -p "$ROOT/golden-paths-shared/go/shared" "$ROOT/golden-paths/go/gin"
  printf 'module weyland.lab/golden/shared\n\ngo 1.26.0\n' > "$ROOT/golden-paths-shared/go/shared/go.mod"
  : > "$ROOT/golden-paths/go/gin/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  head -1 "$ROOT/golden-paths/go/gin/shared/go.mod" | grep -q '^// GENERATED from golden-paths-shared/go/shared/go.mod'
}

@test "a Rust copy is stamped with //, and its Cargo.toml keeps # (B265)" {
  mkdir -p "$ROOT/golden-paths-shared/rust/shared/src" "$ROOT/golden-paths/rust/axum"
  printf 'pub fn x() {}\n' > "$ROOT/golden-paths-shared/rust/shared/src/lib.rs"
  printf '[package]\nname = "golden-shared"\n' > "$ROOT/golden-paths-shared/rust/shared/Cargo.toml"
  : > "$ROOT/golden-paths/rust/axum/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  head -1 "$ROOT/golden-paths/rust/axum/shared/src/lib.rs" | grep -q '^// GENERATED from golden-paths-shared/rust/shared/src/lib.rs'
  head -1 "$ROOT/golden-paths/rust/axum/shared/Cargo.toml" | grep -q '^# GENERATED from golden-paths-shared/rust/shared/Cargo.toml'
}

@test "the long tail's shared source (longtail/) syncs into every long-tail path that opts in, stamped with # (B268)" {
  mkdir -p "$ROOT/golden-paths-shared/longtail/smoke" "$ROOT/golden-paths/perl/mojolicious" "$ROOT/golden-paths/lua/openresty" "$ROOT/golden-paths/c/libmicrohttpd"
  printf '#!/bin/sh\necho smoke\n' > "$ROOT/golden-paths-shared/longtail/smoke/v2_smoke.sh"
  : > "$ROOT/golden-paths/perl/mojolicious/.golden-shared"; : > "$ROOT/golden-paths/lua/openresty/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  for p in perl/mojolicious lua/openresty; do
    head -1 "$ROOT/golden-paths/$p/smoke/v2_smoke.sh" | grep -q '^# GENERATED from golden-paths-shared/longtail/smoke/v2_smoke.sh' \
      || { echo "$p: $(head -1 "$ROOT/golden-paths/$p/smoke/v2_smoke.sh")"; return 1; }
  done
  [ ! -e "$ROOT/golden-paths/c/libmicrohttpd/smoke/v2_smoke.sh" ]          # not opted in
  run bash "$SYNC" --check
  [ "$status" -eq 0 ]
}

@test "a JSON copy stays valid JSON: the generated mark is a leading \"_generated\" key, not a comment line (B269)" {
  mkdir -p "$ROOT/golden-paths-shared/frontend/contract" "$ROOT/golden-paths/frontend/vue"
  printf '{\n  "responses": {\n    "list": {"status": 200}\n  }\n}\n' > "$ROOT/golden-paths-shared/frontend/contract/items.json"
  : > "$ROOT/golden-paths/frontend/vue/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  copy="$ROOT/golden-paths/frontend/vue/contract/items.json"
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert list(d)[0]=="_generated", list(d); assert d["responses"]["list"]["status"]==200' "$copy"
  sed -n 2p "$copy" | grep -q '"_generated": "GENERATED from golden-paths-shared/frontend/contract/items.json by scripts/sync-golden-shared.sh: edit the source, not this copy."'
  run bash "$SYNC" --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "a JSON copy whose source was removed is found as an orphan by its \"_generated\" key (B269)" {
  mkdir -p "$ROOT/golden-paths-shared/frontend/contract" "$ROOT/golden-paths/frontend/vue"
  printf '{\n  "a": 1\n}\n' > "$ROOT/golden-paths-shared/frontend/contract/items.json"
  printf 'export const x = 1;\n' > "$ROOT/golden-paths-shared/frontend/keep.ts"
  : > "$ROOT/golden-paths/frontend/vue/.golden-shared"
  bash "$SYNC"
  rm "$ROOT/golden-paths-shared/frontend/contract/items.json"
  run bash "$SYNC" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"ORPHAN: golden-paths/frontend/vue/contract/items.json"* ]] || { echo "$output"; return 1; }
}

@test "the frontends' shared source also syncs into the mobile paths that opt in, each skipping what it cannot use (B270)" {
  mkdir -p "$ROOT/golden-paths-shared/frontend/contract" "$ROOT/golden-paths-shared/frontend/smoke" \
           "$ROOT/golden-paths/frontend/vue" "$ROOT/golden-paths/mobile/flutter" "$ROOT/golden-paths/mobile/react-native"
  printf '{\n  "a": 1\n}\n' > "$ROOT/golden-paths-shared/frontend/contract/items.json"
  printf 'export const api = 1;\n' > "$ROOT/golden-paths-shared/frontend/contract/api.ts"
  printf 'echo smoke\n' > "$ROOT/golden-paths-shared/frontend/smoke/frontend_smoke.sh"
  : > "$ROOT/golden-paths/frontend/vue/.golden-shared"
  printf 'smoke/\n' > "$ROOT/golden-paths/mobile/react-native/.golden-shared"
  printf 'smoke/\ncontract/api.ts\n' > "$ROOT/golden-paths/mobile/flutter/.golden-shared"
  run bash "$SYNC"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$ROOT/golden-paths/mobile/react-native/contract/api.ts" ]
  [ -f "$ROOT/golden-paths/mobile/react-native/contract/items.json" ]
  [ ! -e "$ROOT/golden-paths/mobile/react-native/smoke" ]
  [ -f "$ROOT/golden-paths/mobile/flutter/contract/items.json" ]
  [ ! -e "$ROOT/golden-paths/mobile/flutter/contract/api.ts" ]
  run bash "$SYNC" --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
