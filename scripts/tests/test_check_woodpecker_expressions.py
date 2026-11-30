"""Tests for scripts/check-woodpecker-expressions.py — the structural check on every `evaluate:` expression in the
Woodpecker pipeline (B264). Woodpecker parses those expressions only on the server, when a pipeline is created;
YAML lint and `woodpecker-cli lint` both pass a broken one (CI #757: an unclosed parenthesis errored the whole
pipeline before any step ran). What these pin down: an unbalanced or unterminated expression fails NAMING the
workflow, the step and the reason; parentheses inside a string literal do not count; a valid pipeline passes; and an
unreadable pipeline is exit 2, never a pass.
"""
import os
import subprocess
import sys

GUARD = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "check-woodpecker-expressions.py")


def run(tmp_path, evaluate):
    wf = tmp_path / "wf.yml"
    wf.write_text("steps:\n  - name: lane\n    image: alpine:3.20\n    when: [{event: manual, evaluate: '%s'}]\n"
                  "    commands: [echo]\n" % evaluate.replace("'", "''"))
    return subprocess.run([sys.executable, GUARD, str(tmp_path)], capture_output=True, text=True)


def test_a_valid_expression_passes(tmp_path):
    r = run(tmp_path, 'RUN_FIXTURES != "0" && (FIXTURE_LANES == "" || (" " + FIXTURE_LANES + " ") contains " go ")')
    assert r.returncode == 0, r.stdout + r.stderr
    assert "1 expression(s)" in r.stdout


def test_an_unclosed_parenthesis_fails_naming_the_step_REGRESSION_CI_757(tmp_path):
    r = run(tmp_path, 'RUN_FIXTURES != "0" && (FIXTURE_LANES == "" || ((" " + FIXTURE_LANES + " ") contains " go ")')
    assert r.returncode == 1
    assert "wf/lane" in r.stdout and "unclosed parenthesis" in r.stdout


def test_a_stray_closing_parenthesis_fails(tmp_path):
    r = run(tmp_path, 'RUN_FIXTURES != "0")')
    assert r.returncode == 1 and "unmatched closing parenthesis" in r.stdout


def test_an_unterminated_string_fails(tmp_path):
    r = run(tmp_path, 'FIXTURE_LANES contains " go')
    assert r.returncode == 1 and "unterminated string" in r.stdout


def test_parentheses_inside_a_string_literal_do_not_count(tmp_path):
    r = run(tmp_path, 'CI_COMMIT_MESSAGE contains "(wip"')
    assert r.returncode == 0, r.stdout + r.stderr


def test_an_unreadable_pipeline_is_exit_2_never_a_pass(tmp_path):
    r = subprocess.run([sys.executable, GUARD, str(tmp_path / "missing")], capture_output=True, text=True)
    assert r.returncode == 2 and "could not check" in r.stderr


def test_no_expression_at_all_is_exit_2_checking_nothing_is_not_a_pass(tmp_path):
    (tmp_path / "wf.yml").write_text("steps:\n  - name: lane\n    image: alpine:3.20\n    commands: [echo]\n")
    r = subprocess.run([sys.executable, GUARD, str(tmp_path)], capture_output=True, text=True)
    assert r.returncode == 2 and "no evaluate expression" in r.stderr
