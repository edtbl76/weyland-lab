#!/usr/bin/env bash
# sync-golden-shared.sh [--check] — one source for code every golden path of a language shares (B261).
#
# Each golden path must stay self-contained: golden-path-smoke builds its image from its own directory and
# new-service.sh copies only that directory. So code the paths of one language share (B163's integration tier: the
# ItemStore, the real-backend adapters and their tests) lives ONCE in golden-paths-shared/<lang>/ and is copied into
# every path of that language that opts in with an empty `.golden-shared` marker. Each copy's first line says it is
# generated and names its source. Owner decision 2026-11-25: "One source, synced copies".
#
#   scripts/sync-golden-shared.sh           write every copy
#   scripts/sync-golden-shared.sh --check   exit 0 all copies match · 1 a copy drifted, is missing or is an orphan
#                                           (its source was renamed or removed; a write deletes it), named ·
#                                           2 shared code that no path opts in to (checking nothing is not a pass)
# Runs as a repo guard (--check). Tests: scripts/tests/sync-golden-shared.bats.
set -uo pipefail

root="${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
mode="${1:-write}"
shared="$root/golden-paths-shared"
drift=0 copies=0

# The header is a comment in the copy's own language: `#` is not a comment in JavaScript/TypeScript (B262) or on
# the JVM (B263: Java, Kotlin, Scala use //, Clojure ;;), nor in Go (B264) or Rust (B265). TOML keeps #.
comment_for() {
  case "$1" in
    *.js|*.cjs|*.mjs|*.ts|*.java|*.kt|*.kts|*.scala|*.go|go.mod|*/go.mod|*.rs) echo '//' ;;
    *.clj|*.cljc) echo ';;' ;;
    *) echo '#' ;;
  esac
}

expected() { # expected <lang> <relative file>: the copy's exact content
  local mark="GENERATED from golden-paths-shared/$1/$2 by scripts/sync-golden-shared.sh: edit the source, not this copy."
  case "$2" in
    *.json) # JSON has no comments (B269): the mark is the object's first key, so the copy stays valid JSON. The source
            # must open with a lone "{" line (the recorders write it so).
      [ "$(head -n 1 "$shared/$1/$2")" = "{" ] || {
        echo "sync-golden-shared: golden-paths-shared/$1/$2 must start with a lone '{' line" >&2; exit 2; }
      printf '{\n  "_generated": "%s",\n' "$mark"
      tail -n +2 "$shared/$1/$2" ;;
    *) printf '%s %s\n' "$(comment_for "$2")" "$mark"
       cat "$shared/$1/$2" ;;
  esac
}

# The golden-path languages a shared source serves: an ecosystem can span languages (B263, ADR-0021: one Java module
# for Java, Kotlin, Scala and Clojure, which all compile Java source).
# B268: the long tail's language-neutral half (the POSIX-sh v2 smoke) serves its ten languages.
target_langs() {
  case "$1" in
    java) echo "java kotlin scala clojure" ;;
    longtail) echo "swift dart haskell julia perl r lua ada c cpp" ;;
    # B270: the frontends' shared contract (the recorded fixture, and the TypeScript client for React Native) also
    # serves the mobile clients; each mobile path's .golden-shared skips what it cannot use.
    frontend) echo "frontend mobile" ;;
    *) echo "$1" ;;
  esac
}

# A path's .golden-shared marker may list relative paths (one per line, # comments) to SKIP: a file under one is
# neither written nor required there (B263: Scala and Clojure write their backend test in their own framework).
skips=()
load_skips() { mapfile -t skips < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$1/.golden-shared" | grep -v '^$' || true); }
skipped() { local s; for s in "${skips[@]}"; do [ "${1#"$s"}" != "$1" ] && return 0; done; return 1; }

for langdir in "$shared"/*/; do
  [ -d "$langdir" ] || continue
  lang="$(basename "$langdir")"
  mapfile -t files < <(cd "$langdir" && find . -type f -not -path '*/__pycache__/*' -not -name '*.pyc' -not -path '*/node_modules/*' \
                                             -not -name 'README.md' | sed 's|^\./||' | sort)
  [ "${#files[@]}" -gt 0 ] || continue
  targets=()
  for tl in $(target_langs "$lang"); do
    for marker in "$root/golden-paths/$tl"/*/.golden-shared; do
      [ -f "$marker" ] && targets+=("$(dirname "$marker")")
    done
  done
  if [ "${#targets[@]}" -eq 0 ]; then
    echo "sync-golden-shared: golden-paths-shared/$lang has shared code but no golden path opts in (.golden-shared)" >&2
    exit 2
  fi
  for target in "${targets[@]}"; do
    load_skips "$target"
    for f in "${files[@]}"; do
      skipped "$f" && continue
      copies=$((copies + 1))
      dest="$target/$f" rel="${target#"$root"/}/$f"
      if [ "$mode" = --check ]; then
        if ! expected "$lang" "$f" | cmp -s - "$dest"; then
          echo "DRIFT: $rel differs from golden-paths-shared/$lang/$f (run scripts/sync-golden-shared.sh)" >&2
          drift=1
        fi
      else
        mkdir -p "$(dirname "$dest")"
        expected "$lang" "$f" > "$dest"
      fi
    done
    # Orphans (B262): a copy whose header names a source that no longer exists (renamed or removed). Only a file
    # this script generated (its first line is the header) is ever considered; a hand-written file is never touched.
    while IFS= read -r copy; do
      # (a JSON copy carries the mark as its first key, on line 2)
      src="$(head -n 2 -- "$copy" 2>/dev/null | sed -nE -e '1s~^(#|//|;;) GENERATED from golden-paths-shared/'"$lang"'/([^ ]+) by scripts/sync-golden-shared\.sh: edit the source, not this copy\.$~\2~p' \
                                               -e '2s~^  "_generated": "GENERATED from golden-paths-shared/'"$lang"'/([^ ]+) by scripts/sync-golden-shared\.sh: edit the source, not this copy\.",$~\1~p')"
      [ -n "$src" ] || continue
      [ ! -f "$shared/$lang/$src" ] || skipped "$src" || continue          # gone at the source, or now skipped here
      if [ "$mode" = --check ]; then
        echo "ORPHAN: ${copy#"$root"/} names golden-paths-shared/$lang/$src, which is no longer synced here (removed or skipped; run scripts/sync-golden-shared.sh)" >&2
        drift=1
      else
        rm -f -- "$copy" && echo "sync-golden-shared: removed orphan ${copy#"$root"/}"
      fi
    done < <(find "$target" \( -name node_modules -o -name dist \) -prune -o -type f -print)   # portable: no GNU grep -r flags
  done
done

if [ "$mode" = --check ]; then
  [ "$drift" -eq 0 ] || exit 1
  echo "sync-golden-shared: OK, $copies shared file copy(ies) in sync"
else
  echo "sync-golden-shared: wrote $copies shared file copy(ies)"
fi
