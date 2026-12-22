"""langfuse_evaluators.py: the online evaluators' variable mappings, and reconciling them against Langfuse v4.

B255 (2026-11-20): the judge (`wl-judge-oss`, gpt-oss:20b at an 8K window) cut a 10,596-token evaluator prompt: every
rule mapped `query` (and `context`) to the generation's whole Input, the message list with all the chunks inside, so a
rule mapping both got the chunks twice. The RAG services now record the bare question and the context text as
generation metadata; each evaluator reads only what it needs. Hallucination keeps the full Input: its template has no
context variable, and it needs the context once.

B272 (2026-12-22): Langfuse v4 removed `/api/public/unstable/{evaluators,evaluation-rules}`. The v2 API keeps each
variable mapping on its evaluator (`variableMapping`); a rule only lists its evaluators (`evaluatorAssignments`). v2 has
no managed-evaluator library, so all nine evaluator definitions live in git (`scripts/langfuse_evaluators.json`, the
seven managed ones copied from Langfuse 4.82.0). The fake below answers in the shapes observed live on 4.82.0.
"""
import importlib.util
import json
import pathlib

import pytest

_PATH = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "langfuse_evaluators.py"
EV, RULE = "/api/public/v2/evaluators", "/api/public/v2/evaluation-rules"


@pytest.fixture
def le(monkeypatch):
    monkeypatch.setenv("LANGFUSE_HOST", "http://langfuse")
    monkeypatch.setenv("LANGFUSE_PUBLIC_KEY", "pk")
    monkeypatch.setenv("LANGFUSE_SECRET_KEY", "sk")
    spec = importlib.util.spec_from_file_location("langfuse_evaluators", _PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _by_name(le):
    return {name: mapping for name, _ev, mapping in le.RULES}


# --- the mappings (B255) ---------------------------------------------------------------------------------------------

def test_no_rule_sends_the_whole_input_twice(le):
    for name, mapping in _by_name(le).items():
        whole = [m for m in mapping if m["source"] == "input" and "jsonPath" not in m]
        assert len(whole) <= 1, f"{name} maps the whole Input more than once"


def test_question_only_evaluators_read_the_bare_question(le):
    rules = _by_name(le)
    for name in ("Relevance", "Helpfulness", "Conciseness", "Toxicity", "citation"):
        q = next(m for m in rules[name] if m["variable"] == "query")
        assert q == {"variable": "query", "source": "metadata", "jsonPath": "$.query"}, name


def test_context_evaluators_read_the_context_once_from_metadata(le):
    rules = _by_name(le)
    for name in ("Contextrelevance", "Faithfulness", "refusal"):
        ctx = [m for m in rules[name] if m["variable"] == "context"]
        assert ctx == [{"variable": "context", "source": "metadata", "jsonPath": "$.context"}], name


def test_hallucination_keeps_the_full_input(le):
    q = next(m for m in _by_name(le)["Hallucination"] if m["variable"] == "query")
    assert q == {"variable": "query", "source": "input"}


# --- the definitions in git (B272) -----------------------------------------------------------------------------------

def test_every_rule_has_an_evaluator_definition_in_git(le):
    assert {ev for _name, ev, _m in le.RULES} == set(le.EVALUATORS)


def test_each_mapping_covers_its_evaluators_variables_exactly_once(le):
    for name, ev, mapping in le.RULES:
        mapped = [m["variable"] for m in mapping]
        assert sorted(mapped) == sorted(le.EVALUATORS[ev]["variables"]), name
        for var in le.EVALUATORS[ev]["variables"]:
            assert "{{" + var + "}}" in le.EVALUATORS[ev]["prompt"], f"{ev} prompt has no {{{{{var}}}}}"


# --- a fake Langfuse v4 ----------------------------------------------------------------------------------------------

class _Resp:
    def __init__(self, body, status=200):
        self._body, self.status_code = body, status

    def json(self):
        if isinstance(self._body, str):
            raise json.JSONDecodeError("Expecting value", self._body, 0)
        return self._body


def _live_evaluator(le, name, eid, **over):
    d = le.EVALUATORS[name]
    ev = {"id": eid, "name": name, "type": "llm_as_judge", "status": "active", "version": 1,
          "prompt": [{"role": "user", "content": d["prompt"]}], "outputDefinition": d["outputDefinition"],
          "variables": d["variables"], "variableMapping": _by_name(le)[name], "modelConfig": None}
    ev.update(over)
    return ev


def _live_rule(le, name, rid, eid, **over):
    rule = {"id": rid, "name": name, "enabled": True, "sampling": 1, "filter": le.FILTER,
            "evaluatorAssignments": [{"evaluatorId": eid, "variableMapping": None}]}
    rule.update(over)
    return rule


def _current(le):
    """A Langfuse whose evaluators and rules all match git: what 4.82.0 held after the upgrade."""
    evs = [_live_evaluator(le, ev, f"e-{ev}") for _n, ev, _m in le.RULES]
    rules = [_live_rule(le, n, f"r-{n}", f"e-{ev}") for n, ev, _m in le.RULES]
    return evs, rules


class _Client:
    """Records each call. A plain fake on purpose: another test in this suite replaces `httpx` in sys.modules with a
    stub (test_ollama_auth.py), so httpx.MockTransport is not reliably there."""

    def __init__(self, evaluators, rules, page=100, status=None):
        self.data = {EV: evaluators, RULE: rules}
        self.page, self.status, self.calls = page, status or {}, []

    def get(self, path, params=None, **kw):
        self.calls.append(("GET", path, dict(params or {})))
        if path in self.status:
            return _Resp("<html>404</html>", self.status[path])
        start = int((params or {}).get("cursor") or 0)
        rows = self.data[path][start:start + self.page]
        nxt = start + self.page
        meta = {"cursor": str(nxt)} if nxt < len(self.data[path]) else {}
        return _Resp({"data": rows, "meta": meta})

    def _write(self, method, path, body):
        self.calls.append((method, path, body))
        code = self.status.get((method, path), 200)
        return _Resp({"id": "new-" + body.get("name", "x")} if code < 300 else {"message": "bad"}, code)

    def post(self, path, json=None, **kw):
        return self._write("POST", path, json)

    def patch(self, path, json=None, **kw):
        return self._write("PATCH", path, json)


def _writes(client):
    return [c for c in client.calls if c[0] in ("POST", "PATCH")]


# --- reconcile -------------------------------------------------------------------------------------------------------

def test_a_current_langfuse_gets_no_writes(le, capsys):
    client = _Client(*_current(le))
    le.reconcile(client)
    assert _writes(client) == []
    assert "reconciled: 9 evaluators + 9 rules" in capsys.readouterr().out


def test_a_missing_evaluator_and_its_rule_are_created_and_linked(le):
    evs, rules = _current(le)
    evs = [e for e in evs if e["name"] != "citation"]
    rules = [r for r in rules if r["name"] != "citation"]
    client = _Client(evs, rules)
    le.reconcile(client)
    d = le.EVALUATORS["citation"]
    assert _writes(client) == [
        ("POST", EV, {"name": "citation", "type": "llm_as_judge", "prompt": d["prompt"],
                      "outputDefinition": d["outputDefinition"], "variableMapping": _by_name(le)["citation"]}),
        ("POST", RULE, {"name": "citation", "enabled": True, "sampling": 1, "filter": le.FILTER,
                        "evaluatorAssignments": [{"evaluatorId": "new-citation"}]}),
    ]


def test_a_drifted_mapping_is_replaced_on_the_evaluator(le):
    evs, rules = _current(le)
    evs = [_live_evaluator(le, "Relevance", "e-Relevance", variableMapping=[
        {"variable": "query", "source": "input"}, {"variable": "generation", "source": "output"}])
        if e["name"] == "Relevance" else e for e in evs]
    client = _Client(evs, rules)
    le.reconcile(client)
    d = le.EVALUATORS["Relevance"]
    assert _writes(client) == [("PATCH", f"{EV}/e-Relevance", {
        "type": "llm_as_judge", "prompt": d["prompt"], "outputDefinition": d["outputDefinition"],
        "variableMapping": _by_name(le)["Relevance"]})]


def test_a_drifted_prompt_is_replaced_on_the_evaluator(le):
    evs, rules = _current(le)
    evs = [_live_evaluator(le, "Toxicity", "e-Toxicity", prompt=[{"role": "user", "content": "edited in the UI"}])
           if e["name"] == "Toxicity" else e for e in evs]
    client = _Client(evs, rules)
    le.reconcile(client)
    assert [(m, p) for m, p, _b in _writes(client)] == [("PATCH", f"{EV}/e-Toxicity")]


def test_mapping_order_and_absent_optional_fields_do_not_count_as_drift(le):
    evs, rules = _current(le)
    evs = [dict(e, variableMapping=[dict(m, jsonPath=m.get("jsonPath")) for m in reversed(e["variableMapping"])])
           for e in evs]
    client = _Client(evs, rules)
    le.reconcile(client)
    assert _writes(client) == []


def test_a_rule_on_the_wrong_evaluator_or_filter_is_reassigned(le):
    evs, rules = _current(le)
    rules = [_live_rule(le, "Helpfulness", "r-Helpfulness", "e-Relevance") if r["name"] == "Helpfulness" else
             _live_rule(le, "Conciseness", "r-Conciseness", "e-Conciseness", filter=[]) if r["name"] == "Conciseness"
             else r for r in rules]
    client = _Client(evs, rules)
    le.reconcile(client)
    assert _writes(client) == [
        ("PATCH", f"{RULE}/r-Helpfulness", {"filter": le.FILTER, "evaluatorAssignments": [{"evaluatorId": "e-Helpfulness"}]}),
        ("PATCH", f"{RULE}/r-Conciseness", {"filter": le.FILTER, "evaluatorAssignments": [{"evaluatorId": "e-Conciseness"}]}),
    ]


def test_every_page_is_read(le):
    client = _Client(*_current(le), page=4)
    le.reconcile(client)
    assert _writes(client) == []   # with only the first page read, five evaluators would look missing
    assert [c[2].get("cursor") for c in client.calls if c[1] == EV] == [None, "4", "8"]


def test_a_listing_that_is_not_json_fails_loudly_and_writes_nothing(le, capsys):
    # Live, 2026-12-22: on v4 the old path returned a 404 page and the run died in json() with no word of why.
    client = _Client(*_current(le), status={EV: 404})
    with pytest.raises(SystemExit) as stop:
        le.reconcile(client)
    assert stop.value.code == 1
    assert _writes(client) == []
    assert f"could not list {EV}: HTTP 404" in capsys.readouterr().out


def test_two_live_evaluators_with_one_name_fail_loudly(le, capsys):
    evs, rules = _current(le)
    client = _Client(evs + [_live_evaluator(le, "refusal", "e-dup")], rules)
    with pytest.raises(SystemExit) as stop:
        le.reconcile(client)
    assert stop.value.code == 1
    assert _writes(client) == []
    assert "2 live evaluators named 'refusal'" in capsys.readouterr().out


def test_a_refused_write_is_a_failure_and_the_rest_still_run(le, capsys):
    evs, rules = _current(le)
    evs = [e for e in evs if e["name"] not in ("citation", "refusal")]
    rules = [r for r in rules if r["name"] not in ("citation", "refusal")]
    client = _Client(evs, rules)
    client.status[("POST", EV)] = 400
    with pytest.raises(SystemExit) as stop:   # a partial reconcile is a failure, loudly (the asset run shows red)
        le.reconcile(client)
    assert stop.value.code == 1
    assert [b["name"] for m, p, b in _writes(client) if p == EV] == ["citation", "refusal"]
    assert not [c for c in _writes(client) if c[1] == RULE]   # no rule without its evaluator
    out = capsys.readouterr().out
    assert "evaluator citation: FAILED (HTTP 400)" in out and "NOT fully reconciled" in out and "rerun" in out


def test_a_slow_write_is_reported_and_does_not_stop_the_rest(le, capsys):
    # Live, 2026-11-21: a rule update timed out (60 s) and the uncaught error stopped the run, leaving six rules on
    # the old mapping. One slow call must not abort the rest.
    evs, rules = _current(le)
    evs = [dict(e, variableMapping=[{"variable": "x", "source": "input"}]) for e in evs]
    client = _Client(evs, rules)
    real_patch = client.patch

    def flaky_patch(path, json=None, **kw):
        if path.endswith("/e-Relevance"):
            raise TimeoutError("timed out")
        return real_patch(path, json=json, **kw)
    client.patch = flaky_patch
    with pytest.raises(SystemExit) as stop:
        le.reconcile(client)
    assert stop.value.code == 1
    patched = {p.rsplit("/", 1)[-1] for m, p, _b in _writes(client)}
    assert patched == {f"e-{ev}" for _n, ev, _m in le.RULES} - {"e-Relevance"}
    out = capsys.readouterr().out
    assert "evaluator Relevance: FAILED (TimeoutError)" in out and "rerun" in out
