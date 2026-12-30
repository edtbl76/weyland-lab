"""register_bifrost_providers.py must never touch Bifrost's Anthropic keys (B217).

Anthropic runs on workload identity (register_bifrost_anthropic_wif.py): its key `anthropic-wif` has an EMPTY value
that Bifrost stores as type plain_text. This script adds an `<provider>-env` key for every provider in MAP and, with
--purge, deletes every plain_text key — so an `anthropic` entry would re-add the static key and then delete the
federated one. The script does its work at import, so MAP is read from its source, not imported.
"""
import ast
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "nodes/mother/lab/weyland-platform/scripts/register_bifrost_providers.py"


def _map():
    for node in ast.walk(ast.parse(SCRIPT.read_text())):
        if isinstance(node, ast.Assign) and any(getattr(t, "id", None) == "MAP" for t in node.targets):
            return ast.literal_eval(node.value)
    raise AssertionError("no MAP assignment found in register_bifrost_providers.py")


def test_map_still_registers_the_other_providers():
    m = _map()
    assert m["openai"] == "OPENAI_API_KEY"
    assert len(m) >= 10


def test_anthropic_is_not_in_the_map():
    assert "anthropic" not in _map(), (
        "anthropic in MAP re-adds the static anthropic-env key, and --purge deletes the federated anthropic-wif key")
