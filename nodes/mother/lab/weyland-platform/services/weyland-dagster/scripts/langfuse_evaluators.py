"""B103 eval: codify the Langfuse ONLINE evaluator set (native LLM-as-judge) so a Langfuse DB reset recreates it.

Langfuse v4 API (B272, 2026-12-22; v4 removed `/api/public/unstable/...`): `/api/public/v2/evaluators` and
`/api/public/v2/evaluation-rules`. In v2 each variable mapping lives on its EVALUATOR (`variableMapping`), and a rule
only lists the evaluators it runs (`evaluatorAssignments`, whose own mapping is left null so it inherits). v2 has no
managed-evaluator library to point at: the upgrade turned the seven managed evaluators in use into project copies, so
all nine definitions (prompt + output) live in git, in `langfuse_evaluators.json` next to this file (the seven managed
ones copied from Langfuse 4.82.0; the two custom ones, `citation` and `refusal`, are weyland's own). This reconciles,
idempotently:
  - 9 evaluators: create a missing one; replace the definition of one whose prompt, output or mapping drifted.
  - 9 rules, each running one evaluator on `rag-generate` observations: create a missing one; reassign one whose
    evaluator or filter drifted.
Native rules have no per-rule model: all share the project's default evaluation model (`wl-judge-oss`, $0).

Fails closed: a listing that is not a 2xx JSON page, two live evaluators with one name, or any refused or failed write
makes the run exit 1 (the asset shows red). Env: LANGFUSE_HOST + LANGFUSE_PUBLIC_KEY/SECRET_KEY.
Run: `kubectl -n weyland exec deploy/dagster-user-code -- python /app/scripts/langfuse_evaluators.py`
(or the `langfuse_codified_evals` registrations asset). Fixtures live elsewhere: git `eval_sets/` (SSOT).
"""
import json
import os
import pathlib

import httpx

LF = os.environ["LANGFUSE_HOST"].rstrip("/")
AUTH = (os.environ["LANGFUSE_PUBLIC_KEY"], os.environ["LANGFUSE_SECRET_KEY"])
EV, RULE = "/api/public/v2/evaluators", "/api/public/v2/evaluation-rules"
FILTER = [{"type": "stringOptions", "column": "name", "operator": "any of", "value": ["rag-generate"]}]
EVALUATORS = {d["name"]: d for d in json.loads(
    (pathlib.Path(__file__).resolve().parent / "langfuse_evaluators.json").read_text(encoding="utf-8"))}

# B255 (2026-11-20): every rule used to map `query` (and `context`) to the generation's whole Input, the message list
# with all the chunks inside, so a rule mapping both got the chunks twice: a 10-chunk trace built a 10,596-token judge
# prompt, over the judge's 8K window, and Ollama cut it. The RAG services (tool-server /context/ask, weyland-agent) now
# record the bare question and the context text as generation metadata; each evaluator reads only what it needs.
_QUERY = {"variable": "query", "source": "metadata", "jsonPath": "$.query"}
_CONTEXT = {"variable": "context", "source": "metadata", "jsonPath": "$.context"}
_Q = [_QUERY, {"variable": "generation", "source": "output"}]
# Hallucination's template has no context variable and needs the context: it keeps the whole Input (context once).
_HAL = [{"variable": "query", "source": "input"}, {"variable": "generation", "source": "output"}]
_CTX = [_QUERY, _CONTEXT]
_FAI = [_CONTEXT, {"variable": "answer", "source": "output"}]
_REF = _CTX + [{"variable": "generation", "source": "output"}]

# (rule name, evaluator name, the evaluator's variable mapping). A mapping covers its evaluator's variables once each.
RULES = [
    ("Relevance", "Relevance", _Q), ("Helpfulness", "Helpfulness", _Q), ("Hallucination", "Hallucination", _HAL),
    ("Conciseness", "Conciseness", _Q), ("Toxicity", "Toxicity", _Q), ("Contextrelevance", "Contextrelevance", _CTX),
    ("Faithfulness", "Faithfulness", _FAI), ("citation", "citation", _Q), ("refusal", "refusal", _REF),
]


class ListError(Exception):
    """A listing gave nothing to judge: never treated as 'nothing exists'."""


def _key(mapping) -> list:
    """A mapping compared without regard to order or absent optional fields."""
    return sorted(json.dumps({k: v for k, v in m.items() if v is not None}, sort_keys=True) for m in mapping or [])


def _prompt_text(prompt):
    """The live prompt as the string git holds: v2 returns a one-message chat list for a string prompt."""
    if isinstance(prompt, list) and len(prompt) == 1 and prompt[0].get("role") == "user":
        return prompt[0].get("content")
    return prompt


def _list(c, path) -> list:
    rows, cursor = [], None
    while True:
        params = {"limit": 100, **({"cursor": cursor} if cursor else {})}
        r = c.get(path, params=params, timeout=30)
        if not 200 <= r.status_code < 300:
            raise ListError(f"could not list {path}: HTTP {r.status_code}")
        try:
            page = r.json()
        except ValueError:
            raise ListError(f"could not list {path}: the answer is not JSON") from None
        rows += page.get("data") or []
        cursor = (page.get("meta") or {}).get("cursor")
        if not cursor:
            return rows


def _by_name(rows, what) -> dict:
    out = {}
    for row in rows:
        out.setdefault(row["name"], []).append(row)
    dup = {n: len(v) for n, v in out.items() if len(v) > 1}
    if dup:
        n, k = next(iter(dup.items()))
        raise ListError(f"{k} live {what} named {n!r}: names are not unique in v2, so fix it in Langfuse first")
    return {n: v[0] for n, v in out.items()}


def _write(call, label, failed, *args, **kw):
    """One write; its outcome printed. Returns the response, or None when it failed (recorded in `failed`)."""
    try:
        r = call(*args, timeout=180, **kw)
    except Exception as e:   # one slow call must not leave the rest unreconciled (2026-11-21: it did)
        failed.append(label)
        print(f"{label}: FAILED ({type(e).__name__})")
        return None
    if not 200 <= r.status_code < 300:
        failed.append(label)
        print(f"{label}: FAILED (HTTP {r.status_code})")
        return None
    return r


def _definition(name, mapping) -> dict:
    d = EVALUATORS[name]
    return {"type": "llm_as_judge", "prompt": d["prompt"], "outputDefinition": d["outputDefinition"],
            "variableMapping": mapping}


def _reconcile_evaluators(c, live, failed) -> dict:
    """Evaluator name -> live id, for every evaluator that now matches git."""
    ids = {}
    for _rule, name, mapping in RULES:
        want, have = _definition(name, mapping), live.get(name)
        if have is None:
            r = _write(c.post, f"evaluator {name}", failed, EV, json={"name": name, **want})
            if r is not None:
                ids[name] = r.json()["id"]
                print(f"evaluator {name}: created")
            continue
        current = (_key(have.get("variableMapping")) == _key(mapping)
                   and _prompt_text(have.get("prompt")) == want["prompt"]
                   and have.get("outputDefinition") == want["outputDefinition"])
        if current:
            ids[name] = have["id"]
            print(f"evaluator {name}: current")
            continue
        if _write(c.patch, f"evaluator {name}", failed, f"{EV}/{have['id']}", json=want) is not None:
            ids[name] = have["id"]
            print(f"evaluator {name}: definition replaced")
    return ids


def _reconcile_rules(c, live, ids, failed) -> None:
    for name, ev, _mapping in RULES:
        if ev not in ids:   # its evaluator failed: never create or point a rule at nothing
            failed.append(f"rule {name}")
            print(f"rule {name}: skipped (evaluator {ev} not reconciled)")
            continue
        assign = [{"evaluatorId": ids[ev]}]
        have = live.get(name)
        if have is None:
            body = {"name": name, "enabled": True, "sampling": 1, "filter": FILTER, "evaluatorAssignments": assign}
            if _write(c.post, f"rule {name}", failed, RULE, json=body) is not None:
                print(f"rule {name}: created")
            continue
        assigned = [a.get("evaluatorId") for a in have.get("evaluatorAssignments") or []]
        if assigned == [ids[ev]] and have.get("filter") == FILTER:
            print(f"rule {name}: current")
            continue
        body = {"filter": FILTER, "evaluatorAssignments": assign}
        if _write(c.patch, f"rule {name}", failed, f"{RULE}/{have['id']}", json=body) is not None:
            print(f"rule {name}: reassigned")


def reconcile(c) -> None:
    try:
        evaluators = _by_name(_list(c, EV), "evaluators")
        rules = _by_name(_list(c, RULE), "rules")
    except ListError as e:
        print(e)
        raise SystemExit(1)
    failed = []
    ids = _reconcile_evaluators(c, evaluators, failed)
    _reconcile_rules(c, rules, ids, failed)
    if failed:
        print(f"langfuse online evaluators NOT fully reconciled: {', '.join(failed)} failed; rerun (idempotent)")
        raise SystemExit(1)
    print(f"langfuse online evaluators reconciled: {len(EVALUATORS)} evaluators + {len(RULES)} rules")


def main():
    with httpx.Client(base_url=LF, auth=AUTH, timeout=120) as c:
        reconcile(c)


if __name__ == "__main__":
    main()
