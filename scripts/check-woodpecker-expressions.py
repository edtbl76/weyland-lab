#!/usr/bin/env python3
"""check-woodpecker-expressions.py [pipeline] — every `evaluate:` expression in the Woodpecker pipeline is
structurally sound: its parentheses balance and its string literals end (B264).

Why: Woodpecker parses these expressions only on the server, when a pipeline is created. YAML lint and
`woodpecker-cli lint` both pass a broken one, and the server then errors the WHOLE pipeline before any step runs
(CI #757: one unclosed parenthesis in golden-integration.yml's trunk-upload gate). This is a structural check, not a
full parse of Woodpecker's expression language: it catches the unbalanced and unterminated class that broke #757.

Exit 0 all sound; 1 a broken expression, each named (workflow/step: reason); 2 could not check (an unreadable
pipeline, or no expression found: checking nothing is not a pass). Default pipeline: .woodpecker/.
Tests: scripts/tests/test_check_woodpecker_expressions.py.
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))

import woodpecker_pipeline as wp  # noqa: E402

QUOTES = "\"'`"


def string_end(expr, i):
    """The index just past the string literal opening at expr[i], or -1 if it never ends (backticks take no escapes)."""
    quote, j = expr[i], i + 1
    while j < len(expr):
        if expr[j] == "\\" and quote != "`":
            j += 2                          # an escaped character inside the string
            continue
        if expr[j] == quote:
            return j + 1
        j += 1
    return -1


def problem(expr):
    """The structural fault in expr, or None."""
    depth, i = 0, 0
    while i < len(expr):
        ch = expr[i]
        if ch in QUOTES:
            end = string_end(expr, i)
            if end < 0:
                return f"unterminated string ({ch})"
            i = end
            continue
        depth += {"(": 1, ")": -1}.get(ch, 0)
        if depth < 0:
            return f"unmatched closing parenthesis at {i + 1}"
        i += 1
    return f"{depth} unclosed parenthesis(es)" if depth else None


def expressions(when):
    """Every evaluate string in a `when:` (a dict or a list of dicts)."""
    for cond in when if isinstance(when, list) else [when]:
        if isinstance(cond, dict) and isinstance(cond.get("evaluate"), str):
            yield cond["evaluate"]


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else wp.PIPELINE_DIR
    try:
        flows = wp.workflows(path)
    except wp.PipelineError as exc:
        print(f"check-woodpecker-expressions: could not check: {exc}", file=sys.stderr)
        return 2
    checked, bad = 0, []
    for name, doc in flows:
        targets = [(f"{name}/(workflow)", doc.get("when"))]
        targets += [(f"{name}/{st.get('name', '?')}", st.get("when")) for st in doc["steps"] if isinstance(st, dict)]
        for where, when in targets:
            for expr in expressions(when):
                checked += 1
                fault = problem(expr)
                if fault:
                    bad.append(f"{where}: {fault}: {expr}")
    if not checked:
        print(f"check-woodpecker-expressions: could not check: no evaluate expression in {path}", file=sys.stderr)
        return 2
    for line in bad:
        print(f"BROKEN EXPRESSION {line}")
    if bad:
        print(f"check-woodpecker-expressions: {len(bad)} of {checked} expression(s) broken; the server would error "
              "the whole pipeline")
        return 1
    print(f"check-woodpecker-expressions: OK, {checked} expression(s) sound")
    return 0


if __name__ == "__main__":
    sys.exit(main())
