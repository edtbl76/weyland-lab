#!/usr/bin/env bats
# sonar-project.properties: every language under golden-paths-shared/ must be OUT of Sonar's coverage denominator or
# have a coverage report Sonar reads. The shared code is proven by each golden path's contract tests and the
# integration tier (golden-paths/** is excluded from analysis), and no coverage report reaches Sonar, so Sonar counted
# every shared line as uncovered; the Ruby harness alone took CI #767's gate under 80% (owner, 2026-12-01: exclude it
# from coverage, still scan it for issues). A new golden-paths-shared/<lang>/ must not silently reopen that hole.

setup() {
  PROPS="$BATS_TEST_DIRNAME/../../sonar-project.properties"
  SHARED="$BATS_TEST_DIRNAME/../../golden-paths-shared"
}

prop() { # prop <key>: the property's value (one line)
  sed -n "s/^$1=//p" "$PROPS"
}

@test "every golden-paths-shared language is out of the coverage denominator or has a coverage report" {
  exclusions="$(prop sonar.coverage.exclusions)"
  [ -n "$exclusions" ] || { echo "sonar.coverage.exclusions is missing or empty"; return 1; }
  langs=0 missing=()
  for dir in "$SHARED"/*/; do
    lang="$(basename "$dir")"; langs=$((langs + 1))
    case ",$exclusions," in
      *,golden-paths-shared/\*\*,*|*,golden-paths-shared/"$lang"/\*\*,*) continue ;;
    esac
    grep -qE "^sonar\.[a-z]+\.coverage\.reportPaths=.*golden-paths-shared/$lang/" "$PROPS" && continue
    missing+=("$lang")
  done
  [ "$langs" -gt 0 ] || { echo "no golden-paths-shared/<lang>/ found: checked nothing"; return 1; }
  [ "${#missing[@]}" -eq 0 ] || { echo "counted as uncovered by Sonar: ${missing[*]}"; return 1; }
}

@test "the shared code stays in the ISSUE scan (only coverage excludes it)" {
  ! prop sonar.exclusions | tr ',' '\n' | grep -qE '^golden-paths-shared(/|$)'
}
