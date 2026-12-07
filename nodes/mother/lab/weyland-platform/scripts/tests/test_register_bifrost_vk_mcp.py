"""Tests for register_bifrost_vk_mcp.py (B203) — virtual-key → MCP-client scoping through Bifrost's v2 API.

The fixtures use the shapes observed live on 2026-10-09 (v2.2.6): `GET /api/governance/virtual-keys` returns
`{virtual_keys: [{id, name, mcp_configs: [{id, mcp_client_id, tools_to_execute, mcp_client: {name, …}}]}], total_count}`
and `GET /api/mcp/clients` returns `{clients: [{config: {name, …}, state, …}], total_count}`. A PUT's `mcp_configs` is
the key's WHOLE set (observed: `[]` revoked a grant), so the script always sends the full desired set, never a delta.
"""
import pytest

import register_bifrost_vk_mcp as r

CLIENTS = ["weyland_fleet", "Context7", "Hugging_Face", "Linear", "Perplexity", "Playwright", "GitHub_Remote",
           "Jam", "Agent_Memory", "Excalidraw", "Malwarebytes"]


def _names(entries):
    return [e if isinstance(e, str) else e[0] for e in entries]
IDS = {n: i + 1 for i, n in enumerate(CLIENTS)}


def _cfg(name, tools=("*",), row=None):
    return {"id": row or 100 + IDS[name], "virtual_key_id": "vk", "mcp_client_id": IDS[name],
            "tools_to_execute": list(tools), "mcp_client": {"id": IDS[name], "name": name}}


def _vk(vid, name, configs):
    return {"id": vid, "name": name, "is_active": True, "mcp_configs": configs}


def _settled():
    return [
        _vk("v1", "coding-agents", [_cfg(n, t) for n, t in r.desired("coding-agents").items()]),
        _vk("v2", "operator", [_cfg("Excalidraw"), _cfg("Malwarebytes")]),
        _vk("v3", "chat-eval", []),
        _vk("v4", "realm-llm", []),
        _vk("v5", "agents-read", [_cfg(n, t) for n, t in r.desired("agents-read").items()]),
        _vk("v6", "ship-txn", [_cfg("weyland_fleet", ["k8s_namespaces_list"])]),
        _vk("v7", "dify", [_cfg(n, t) for n, t in r.desired("dify").items()]),
    ]


class _Resp:
    def __init__(self, status, body=None):
        self.status_code, self._body, self.text = status, body, str(body)

    def json(self):
        return self._body


class _Fake:
    """Serves the key list (re-read after each PUT) and records every PUT body."""

    def __init__(self, vks, clients=CLIENTS, put_status=200, apply=True):
        self.vks, self.clients, self.put_status, self.apply, self.puts = vks, clients, put_status, apply, []

    def get(self, path, params=None):
        if path == "/api/governance/virtual-keys":
            return _Resp(200, {"virtual_keys": self.vks, "count": len(self.vks), "total_count": len(self.vks)})
        if path == "/api/mcp/clients":
            rows = [{"config": {"name": n}, "state": "healthy"} for n in self.clients]
            return _Resp(200, {"clients": rows, "count": len(rows), "total_count": len(rows)})
        raise AssertionError(path)

    def put(self, path, json):
        vid = path.rsplit("/", 1)[1]
        self.puts.append((vid, json))
        if self.apply and self.put_status < 300:
            vk = next(v for v in self.vks if v["id"] == vid)
            vk["mcp_configs"] = [_cfg(c["mcp_client_name"], c.get("tools_to_execute") or ["*"]) for c in json["mcp_configs"]]
        return _Resp(self.put_status, {"ok": True})


def test_settled_keys_are_unchanged_and_nothing_is_written():
    fake = _Fake(_settled())
    lines, rc = r.reconcile(fake)
    assert rc == 0 and fake.puts == []
    assert all("unchanged" in ln for ln in lines if ln.split()[0] in r.SCOPING)


def test_a_missing_grant_is_put_as_the_full_set_and_read_back():
    vks = _settled()
    vks[0]["mcp_configs"] = vks[0]["mcp_configs"][:-1]          # coding-agents lost its last grant (Jam)
    fake = _Fake(vks)
    lines, rc = r.reconcile(fake)
    assert rc == 0
    ((vid, body),) = fake.puts
    assert vid == "v1"
    assert [c["mcp_client_name"] for c in body["mcp_configs"]] == _names(r.SCOPING["coding-agents"])   # the full set
    assert set(body) == {"mcp_configs"}                                                       # nothing else touched
    assert any(ln.startswith("coding-agents") and "updated" in ln for ln in lines)


def test_existing_rows_keep_their_ids_so_unchanged_grants_are_updated_not_recreated():
    vks = _settled()
    vks[1]["mcp_configs"] = [_cfg("Excalidraw", row=36)]     # operator lost Malwarebytes
    fake = _Fake(vks)
    r.reconcile(fake)
    (_, body), = fake.puts
    ids = {c["mcp_client_name"]: c.get("id") for c in body["mcp_configs"]}
    assert ids == {"Excalidraw": 36, "Malwarebytes": None}


def test_partial_tool_scoping_round_trips_and_order_alone_is_not_a_change():
    vks = _settled()
    vks[0]["mcp_configs"][-1]["tools_to_execute"] = list(reversed(r.JAM_READ))   # coding-agents' Jam, reordered
    fake = _Fake(vks)
    _, rc = r.reconcile(fake)
    assert rc == 0 and fake.puts == []


def test_a_widened_tool_list_is_narrowed_back():
    vks = _settled()
    vks[0]["mcp_configs"][-1]["tools_to_execute"] = ["*"]       # coding-agents' Jam gained its write tools
    fake = _Fake(vks)
    r.reconcile(fake)
    (_, body), = fake.puts
    jam = next(c for c in body["mcp_configs"] if c["mcp_client_name"] == "Jam")
    assert sorted(jam["tools_to_execute"]) == sorted(r.JAM_READ)


def test_an_extra_grant_is_revoked_and_chat_eval_stays_toolless():
    vks = _settled()
    vks[2]["mcp_configs"] = [_cfg("Context7")]
    fake = _Fake(vks)
    r.reconcile(fake)
    (vid, body), = fake.puts
    assert vid == "v3" and body == {"mcp_configs": []}


def test_keys_outside_the_scoping_are_never_touched():
    vks = _settled()
    vks[3]["mcp_configs"] = [_cfg("Context7")]                 # realm-llm is not ours to scope
    fake = _Fake(vks)
    _, rc = r.reconcile(fake)
    assert rc == 0 and fake.puts == []


def test_a_client_not_registered_fails_and_its_key_is_not_written():
    vks = _settled()
    vks[0]["mcp_configs"] = []
    fake = _Fake(vks, clients=[c for c in CLIENTS if c != "Linear"])
    lines, rc = r.reconcile(fake)
    assert rc == 1
    assert all(vid != "v1" for vid, _ in fake.puts)            # never drop Linear silently
    assert any("Linear" in ln and "not registered" in ln for ln in lines)


def test_a_missing_key_fails():
    vks = [v for v in _settled() if v["name"] != "operator"]
    _, rc = r.reconcile(_Fake(vks))
    assert rc == 1


def test_a_put_that_did_not_take_fails_on_read_back():
    vks = _settled()
    vks[0]["mcp_configs"] = []
    lines, rc = r.reconcile(_Fake(vks, apply=False))
    assert rc == 1 and any("read-back" in ln for ln in lines)


def test_a_rejected_put_fails():
    vks = _settled()
    vks[0]["mcp_configs"] = []
    lines, rc = r.reconcile(_Fake(vks, put_status=400))
    assert rc == 1 and any("PUT" in ln and "400" in ln for ln in lines)


def test_a_short_key_list_is_refused():
    class Short(_Fake):
        def get(self, path, params=None):
            resp = super().get(path, params)
            if path == "/api/governance/virtual-keys":
                resp._body["total_count"] = 9
            return resp
    with pytest.raises(SystemExit, match="partial"):
        r.reconcile(Short(_settled()))


def test_a_locked_api_fails_with_the_token_hint():
    class Locked(_Fake):
        def get(self, path, params=None):
            return _Resp(401, {"error": "setup token required"})
    with pytest.raises(SystemExit, match="BIFROST_SETUP_TOKEN"):
        r.reconcile(Locked(_settled()))


def test_main_without_the_url_fails_before_any_call(monkeypatch):
    monkeypatch.delenv("BIFROST_URL", raising=False)
    with pytest.raises(SystemExit, match="BIFROST_URL is not set"):
        r.main()


# --- B209 (2026-10-14): `agents-read`, the key for UNATTENDED agents (Realm). No human approves their tool calls, so the
# key itself must hold no write: no Playwright (runs inside the Bifrost pod and can POST anywhere in-cluster), no Linear,
# no GitHub writes, no memory writes. A wildcard is allowed only on clients that are read-only by construction. --------
READ_ONLY_CLIENTS = {"weyland_fleet", "Context7", "Perplexity"}   # fleet: k8s view, restricted SQL, Grafana viewer
WRITE_WORDS = ("push", "create", "update", "delete", "merge", "write", "fork", "add_", "request_copilot", "upload",
               "run_code", "evaluate", "edit", "move", "generate", "dynamic_space")


def test_agents_read_holds_no_write_tool():
    grants = r.desired("agents-read")
    assert "Playwright" not in grants and "Linear" not in grants
    for client, tools in grants.items():
        if tools == ["*"]:
            assert client in READ_ONLY_CLIENTS, f"{client} granted '*' on the read-only key"
            continue
        writes = [t for t in tools if any(w in t for w in WRITE_WORDS)]
        assert not writes, f"{client} grants write-shaped tools on the read-only key: {writes}"


def test_agents_read_keeps_what_realms_roster_uses():
    # roster.py tool_prefixes: context7, datahub, k8s, grafana, trino, postgres, neo4j, context, perplexity — all served by
    # weyland_fleet, Context7 and Perplexity. Dropping one would leave a Realm agent tool-less.
    grants = r.desired("agents-read")
    assert {"weyland_fleet", "Context7", "Perplexity"} <= set(grants)
    assert "Agent_Memory" not in grants   # B256: memory only through the governed gateway; the Realm declares none


# --- B161 (2026-12-06): `dify`, the key Dify's canvas uses for tools. A published Dify workflow runs with no person
# approving each call, so the agents-read rule applies: no write anywhere. No Perplexity either (paid), and no memory.
# Owner-approved scope: fleet reads, Context7, GitHub read tools. Models do not come through this key (LiteLLM does). --
def test_dify_holds_exactly_the_approved_read_only_clients():
    grants = r.desired("dify")
    assert set(grants) == {"weyland_fleet", "Context7", "GitHub_Remote"}
    assert grants["GitHub_Remote"] == sorted(r.GITHUB_READ)
    for client, tools in grants.items():
        if tools == ["*"]:
            assert client in READ_ONLY_CLIENTS, f"{client} granted '*' on dify's read-only key"
            continue
        writes = [t for t in tools if any(w in t for w in WRITE_WORDS)]
        assert not writes, f"{client} grants write-shaped tools on dify's key: {writes}"


# --- 2026-10-16: `ship-txn`, the key the ship's MCP transaction uses from rogueone. It lives in a .env file on a laptop,
# so it holds exactly one read-only tool and nothing else: a leaked copy can list namespaces, no more. ------------------
def test_ship_txn_holds_exactly_one_read_tool():
    assert r.desired("ship-txn") == {"weyland_fleet": ["k8s_namespaces_list"]}


# --- B192 (2026-11-11): Jam (jam.dev bug captures). Its server tells agents to "post one short comment on the Jam with
# createComment", and its 40 tools include delete/update/feedback, so no key may hold a Jam write or a '*'. The write
# names below are copied from the live server's tools/list (Jam MCP 1.41.0, 2026-11-11). -----------------------------
JAM_WRITES = {"createComment", "editComment", "deleteComment", "addReaction", "removeReaction", "updateJam",
              "addResource", "removeResource", "markRelated", "markUnrelated", "deleteJam", "createFolder",
              "updateFolder", "deleteFolder", "createRecordingLink", "updateRecordingLink", "deleteRecordingLink",
              "getRecordingUrlVerifyLink", "submitFeedback"}


def test_no_key_holds_a_jam_write_or_wildcard():
    for vk_name in r.SCOPING:
        tools = r.desired(vk_name).get("Jam")
        if tools is None:
            continue
        assert tools != ["*"], f"{vk_name} grants Jam '*'"
        assert not JAM_WRITES & set(tools), f"{vk_name} grants Jam writes: {sorted(JAM_WRITES & set(tools))}"


def test_coding_agents_can_read_a_jams_evidence():
    jam = set(r.desired("coding-agents").get("Jam") or [])
    assert {"getDetails", "getConsoleLogs", "getNetworkRequests", "getEvents", "getFrames"} <= jam


def test_no_key_reaches_the_shared_memory_directly():
    # B256 (2026-11-23, owner: A strict): every memory read and write goes through the governed gateway, where the caller
    # is identified and a read can never name a person's own project. Basic Memory's tools straight from Bifrost carry
    # no identity and can name any project, so no key holds them, read or write.
    for name, entries in r.SCOPING.items():
        for e in entries:
            client = e[0] if isinstance(e, tuple) else e
            assert client != "Agent_Memory", f"{name} still reaches Basic Memory directly"
