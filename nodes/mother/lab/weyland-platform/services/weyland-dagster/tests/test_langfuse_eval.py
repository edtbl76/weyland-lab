"""langfuse_eval.py (EMA-359, 2026-12-05): which eval sets the Langfuse Datasets mirror.

The mirror copies the RAG retrieval exams (questions `{type, q}`) into Langfuse as pgvector queries. B253 added
`realm.json` (2026-11-20), the Realm of Agents exam: its tasks carry `kind`, `rubric` and `accept`, no `type`, and they
are agent-routing tasks run by scripts/realm_eval.py, not RAG queries. The mirror read `item["type"]` for every set, so
`registrations_reconcile_job` failed every Sunday from 2026-11-22 (KeyError: 'type') and paged as EMA-359. It now
mirrors the RAG sets, skips any other exam out loud, and refuses a set where only some questions carry a type.
"""
import importlib.util
import json
import pathlib
import sys
import types

import pytest

_PATH = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "langfuse_eval.py"


@pytest.fixture
def le(monkeypatch):
    monkeypatch.setenv("LANGFUSE_HOST", "http://langfuse")
    monkeypatch.setenv("LANGFUSE_PUBLIC_KEY", "pk")
    monkeypatch.setenv("LANGFUSE_SECRET_KEY", "sk")
    # The lane's other tests leave an empty `httpx` stub in sys.modules (test_asset_logic.py), so the script is loaded
    # against this test's own httpx, whose Client records what the mirror sends.
    monkeypatch.setitem(sys.modules, "httpx", types.SimpleNamespace(Client=_FakeLangfuse))
    spec = importlib.util.spec_from_file_location("langfuse_eval", _PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class _Response:
    def __init__(self, status_code=200):
        self.status_code = status_code

    def raise_for_status(self):
        return None


class _FakeLangfuse:
    """Records what the mirror sends; every dataset already exists."""

    def __init__(self, *args, **kwargs):
        self.items = []

    def __enter__(self):
        _FakeLangfuse.last = self
        return self

    def __exit__(self, *exc):
        return False

    def get(self, path):
        return _Response(200)

    def post(self, path, json=None):
        if path == "/api/public/dataset-items":
            self.items.append(json)
        return _Response(200)


def test_every_real_eval_set_is_either_mirrored_or_skipped_out_loud(le, monkeypatch, capsys):
    # The real catalog, as the Sunday job reads it: a new exam shape must fail here, not on a Sunday.
    le.main()
    out = capsys.readouterr().out
    sent = {item["datasetName"] for item in _FakeLangfuse.last.items}
    assert {"weyland-golden", "weyland-multi_entity", "weyland-regression"} <= sent
    assert "weyland-realm" not in sent
    assert "skipped realm.json: not a RAG question set" in out
    assert all(item["metadata"]["question_type"] for item in _FakeLangfuse.last.items)


def test_a_set_with_some_untyped_questions_is_refused_by_name(le, tmp_path, monkeypatch):
    (tmp_path / "half.json").write_text(json.dumps(
        {"name": "half", "questions": [{"q": "a", "type": "lexical"}, {"q": "b"}]}))
    monkeypatch.setattr(le, "EVAL_SETS", tmp_path)
    with pytest.raises(ValueError, match="half.json"):
        le.main()
