#!/usr/bin/env bash
# ODCS data-contract conformance guard (B157 / B158 follow-up E).
#
# WHY THIS EXISTS: the mesh had contract SUBSTANCE scattered across dbt tests, Soda checks, DataHub
# DataContracts and the DomainConfig, but no single declarative contract and nothing that FAILED when a
# contract was malformed or missing a required piece. B157 adopts the Open Data Contract Standard (ODCS,
# Bitol / Linux Foundation) as the canonical shape (a justified lab SUBSET — see the decision doc
# docs/concepts/data-contracts-odcs.md). This is the conformance gate: every `*.odcs.yaml` under the
# contracts root must carry the adopted required fields and be internally well-formed, or CI fails.
#
# It is a STRUCTURAL gate on the lab's own requirements (an owner, a purpose, a data product: things ODCS leaves
# optional), runnable in CI with no cluster. Since B274 (2026-12-28) the STANDARD is checked by datacontract-cli
# (`scripts/check-odcs-breaking.py` runs `datacontract lint` and `breaking` in CI), and the live check (each declared
# column present, of its declared type, and the quality rules holding in Trino) is `datacontract test` in the nightly
# Dagster `odcs_contract_test_job`. That replaced this script's old `--check-schema`, which checked presence only.
#
#   usage: scripts/check-odcs-contracts.sh [--list]
#          --list   print every contract file and its verdict, exit 0
#
# EXIT CODES: 0 = every contract conforms. 1 = a contract is malformed/incomplete. 2 = the guard could
# not run (no python/PyYAML, or the contracts root is missing) — never conflated with a clean pass.
#
# INPUTS: CONTRACTS_ROOT (default the platform contracts dir) — override to a fixture tree for tests.
# Sourced by scripts/tests/odcs-contracts.bats with ODCS_CONTRACTS_LIB=1 to exercise validate_doc.
set -euo pipefail

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONTRACTS_ROOT="${CONTRACTS_ROOT:-$_here/nodes/mother/lab/weyland-platform/services/weyland-dagster/contracts}"
# yaml_to_json <file> -> the doc as JSON on stdout, or non-zero (fail closed) if it will not parse.
yaml_to_json() {
  python3 - "$1" <<'PY' || return 1
import json, sys
try:
    import yaml
except Exception:
    print("FATAL: PyYAML not available", file=sys.stderr); raise SystemExit(2)
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        doc = yaml.safe_load(fh)
except Exception as e:
    print(f"unparseable YAML: {e}", file=sys.stderr); raise SystemExit(1)
if not isinstance(doc, dict):
    print("top level is not a mapping", file=sys.stderr); raise SystemExit(1)
print(json.dumps(doc))
PY
}

# validate_doc <json> -> prints one error per line for every rule broken; exit 0 iff no errors.
# The adopted ODCS subset (see the decision doc): the fundamentals that make a contract usable + governable.
validate_doc() {
  jq -r '
    . as $d |
    # scalar fundamentals — each yields a message string or nothing
    ([
      (if (($d.apiVersion // "") | test("^v3")) then empty else "apiVersion must be v3.x" end),
      (if $d.kind == "DataContract" then empty else "kind must be DataContract" end),
      (if (($d.id // "") != "") then empty else "missing id" end),
      (if (($d.name // "") != "") then empty else "missing name" end),
      (if (($d.version // "") | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) then empty else "version must be semver x.y.z" end),
      (if (($d.status // "") != "") then empty else "missing status" end),
      (if (($d.domain // "") != "") then empty else "missing domain" end),
      (if (($d.dataProduct // "") != "") then empty else "missing dataProduct" end),
      (if (($d.description | type) == "object" and (($d.description.purpose // "") != "")) then empty else "description.purpose is required" end),
      (if (($d.servers | type) == "array" and ($d.servers | length) > 0) then empty else "at least one server is required" end),
      (if (($d.schema | type) == "array" and ($d.schema | length) > 0) then empty else "schema must be a non-empty array" end),
      (if (($d.team | type) == "array" and (($d.team // []) | map(.role) | index("owner")) != null) then empty else "a team member with role owner is required" end)
    ]
    # a schema table with no properties
    + [ ($d.schema // [])[] | select(type == "object") | select((.properties | type) != "array" or (.properties | length) == 0) | "schema table \(.name // "?") has no properties" ]
    # a property missing name or logicalType
    + [ ($d.schema // [])[] | select(type == "object") | (.properties // [])[] | select(type == "object") | select((.name // "") == "" or (.logicalType // "") == "") | "a property is missing name or logicalType" ]
    ) | .[]
  ' <<<"$1"
}

main() {
  local list=0 arg
  for arg in "$@"; do case "$arg" in
    --list) list=1 ;;
    --check-schema)
      echo "--check-schema was retired (B274): datacontract test runs nightly in odcs_contract_test_job" \
           "(docs/runbooks/data-contracts.md)" >&2
      return 2 ;;
    *) echo "unknown arg: $arg" >&2; return 2 ;;
  esac; done
  command -v python3 >/dev/null 2>&1 || { echo "python3 not found" >&2; return 2; }
  command -v jq      >/dev/null 2>&1 || { echo "jq not found" >&2; return 2; }
  [ -d "$CONTRACTS_ROOT" ] || { echo "contracts root missing: $CONTRACTS_ROOT (exit 2)" >&2; return 2; }

  local files n=0 bad=0 f json errs ids=""
  files="$(find "$CONTRACTS_ROOT" -type f -name '*.odcs.yaml' | sort)"
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    n=$((n + 1))
    if ! json="$(yaml_to_json "$f")"; then
      echo "  ❌ $(basename "$f") — could not parse" >&2; bad=$((bad + 1)); continue
    fi
    errs="$(validate_doc "$json")"
    # id uniqueness across the set
    local id; id="$(jq -r '.id // ""' <<<"$json")"
    if [ -n "$id" ] && grep -Fxq -- "$id" <<<"$ids"; then
      errs="$(printf '%s\nduplicate id: %s' "$errs" "$id")"
    fi
    [ -n "$id" ] && ids="$ids"$'\n'"$id"
    if [ -n "$errs" ]; then
      bad=$((bad + 1))
      echo "  ❌ $(basename "$f"):" >&2
      printf '%s\n' "$errs" | sed 's/^/       - /' >&2
    elif [ "$list" -eq 1 ]; then
      printf '  ✓ %s\n' "$(basename "$f")"
    fi
  done <<<"$files"

  if [ "$list" -eq 1 ]; then echo "listed $n contract(s)."; return 0; fi
  if [ "$bad" -ne 0 ]; then echo "❌ $bad of $n ODCS contract(s) do not conform." >&2; return 1; fi
  echo "OK — $n ODCS contract(s) conform to the adopted subset."
  return 0
}

if [ -z "${ODCS_CONTRACTS_LIB:-}" ]; then
  main "$@"
fi
