"""Tests for register_bifrost_anthropic_wif.py (B217, 2026-12-29) — Bifrost's Anthropic key on workload identity.

Shapes observed on v2.5.1 throwaways and read from production (2026-12-29):
- A workload identity key is POSTed with plain-string `env.` references; Bifrost reads each back as
  `{"value": "<masked>", "ref": "env.X", "type": "env"}`, the identity file path as `{"value": "/...", "type": "plain_text"}`,
  and the empty static value as `{"value": "", "type": "plain_text"}`.
- Production has one Anthropic key, `anthropic-env` (value type `env`), and one virtual key using Anthropic,
  `realm-llm`, with `allow_all_keys: true` (so a new key is picked up). A virtual key that binds keys one by one
  (`allow_all_keys: false`, `keys: [...]`) does NOT pick up a new key: proven on the throwaway ("no keys found").
"""
import pytest

import register_bifrost_anthropic_wif as r

STATIC = {"id": "k-static", "name": "anthropic-env", "value": {"value": "sk-a****", "type": "env"}, "models": ["*"],
          "weight": 1, "enabled": True}


def _env(ref):
    return {"value": "abcd****wxyz", "ref": ref, "type": "env"}


def _stored(body, kid="k-wif"):
    wi = body["anthropic_key_config"]["workload_identity"]
    return {"id": kid, "name": body["name"], "value": {"value": "", "type": "plain_text"}, "models": body["models"],
            "weight": body["weight"], "enabled": body["enabled"],
            "anthropic_key_config": {"workload_identity": {
                **{f: _env(wi[f]) for f in r.ID_FIELDS},
                "identity_source": {"type": wi["identity_source"]["type"],
                                    "path": {"value": wi["identity_source"]["path"], "type": "plain_text"}}}}}


OWNED = _stored(r.owned_key())


def _vk(name, allow_all=True, keys=(), provider="anthropic"):
    return {"id": f"vk-{name}", "name": name, "allow_all_providers": False,
            "provider_configs": [{"id": 1, "provider": provider, "allow_all_keys": allow_all,
                                  "keys": [{"name": k} for k in keys], "allowed_models": ["*"]}]}


class _Resp:
    def __init__(self, status, body=None):
        self.status_code, self._body, self.text = status, body, str(body)

    def json(self):
        return self._body


class _Fake:
    def __init__(self, keys=(), vks=(), write_status=200):
        self.keys, self.vks, self.write_status, self.writes = list(keys), list(vks), write_status, []

    def get(self, path):
        if path == "/api/providers/anthropic/keys":
            return _Resp(200, {"keys": self.keys, "total": len(self.keys)})
        if path == "/api/governance/virtual-keys":
            return _Resp(200, {"virtual_keys": self.vks})
        raise AssertionError(path)

    def post(self, path, json):
        self.writes.append(("POST", path, json))
        assert path == "/api/providers/anthropic/keys"
        if self.write_status < 300:
            self.keys.append(_stored(json))
        return _Resp(self.write_status, self.keys[-1] if self.keys else {})

    def put(self, path, json):
        self.writes.append(("PUT", path, json))
        kid = path.rsplit("/", 1)[1]
        self.keys = [_stored(json, kid) if k["id"] == kid else k for k in self.keys]
        return _Resp(self.write_status, {})

    def delete(self, path):
        self.writes.append(("DELETE", path, None))
        kid = path.rsplit("/", 1)[1]
        self.keys = [k for k in self.keys if k["id"] != kid]
        return _Resp(self.write_status, {})


# ---- the owned key ---------------------------------------------------------------------------------------------------

def test_owned_key_uses_env_references_and_an_empty_static_value():
    k = r.owned_key()
    wi = k["anthropic_key_config"]["workload_identity"]
    assert k["name"] == "anthropic-wif" and k["value"] == ""   # a non-empty value silently disables federation
    assert wi["federation_rule_id"] == "env.ANTHROPIC_WIF_RULE_ID"
    assert wi["organization_id"] == "env.ANTHROPIC_WIF_ORG_ID"
    assert wi["identity_source"] == {"type": "file", "path": "/var/run/secrets/anthropic-wif/token"}


def test_no_identifier_is_written_literally():
    # The repo is public: the org and rule IDs live only in the SealedSecret.
    k = r.owned_key()
    assert all(v.startswith("env.") for f, v in k["anthropic_key_config"]["workload_identity"].items() if f in r.ID_FIELDS)


# ---- add ------------------------------------------------------------------------------------------------------------

def test_add_creates_the_key_beside_the_static_one():
    fake = _Fake(keys=[STATIC], vks=[_vk("realm-llm")])
    out = r.add(fake)
    assert [w[0] for w in fake.writes] == ["POST"]
    assert {k["name"] for k in fake.keys} == {"anthropic-env", "anthropic-wif"}
    assert out.startswith("added")


def test_add_is_a_noop_when_the_key_is_already_owned():
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("realm-llm")])
    assert r.add(fake).startswith("unchanged")
    assert fake.writes == []


def test_add_repairs_a_drifted_key_in_place():
    drifted = {**OWNED, "enabled": False}
    fake = _Fake(keys=[STATIC, drifted], vks=[_vk("realm-llm")])
    assert r.add(fake).startswith("updated")
    assert fake.writes[0][:2] == ("PUT", "/api/providers/anthropic/keys/k-wif")


def test_add_fails_loudly_when_bifrost_refuses():
    fake = _Fake(keys=[STATIC], vks=[_vk("realm-llm")], write_status=400)
    with pytest.raises(SystemExit) as e:
        r.add(fake)
    assert "400" in str(e.value)


# ---- drift ----------------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("change,word", [
    (lambda k: k.update(enabled=False), "enabled"),
    (lambda k: k.update(value={"value": "sk-ant-x", "type": "plain_text"}), "static value"),
    (lambda k: k["anthropic_key_config"]["workload_identity"].update(organization_id=_env("env.WRONG")), "organization_id"),
    (lambda k: k["anthropic_key_config"]["workload_identity"]["identity_source"].update(
        path={"value": "/tmp/token", "type": "plain_text"}), "path"),
    (lambda k: k.update(anthropic_key_config=None), "workload identity"),
])
def test_drift_names_what_is_wrong(change, word):
    import copy
    k = copy.deepcopy(OWNED)
    change(k)
    (problem,) = r.drift(k)
    assert word in problem


def test_an_owned_key_has_no_drift():
    assert r.drift(OWNED) == []


# ---- check ----------------------------------------------------------------------------------------------------------

def test_check_ok_reports_the_static_key_still_present(capsys):
    assert r.check(_Fake(keys=[STATIC, OWNED], vks=[_vk("realm-llm")])) == 0
    out = capsys.readouterr().out
    assert out.startswith("OK") and "anthropic-env still present" in out


def test_check_fails_when_the_key_is_missing(capsys):
    assert r.check(_Fake(keys=[STATIC], vks=[_vk("realm-llm")])) == 1
    assert "anthropic-wif" in capsys.readouterr().out


def test_check_fails_when_a_virtual_key_cannot_reach_the_federated_key(capsys):
    # A key-by-key binding without anthropic-wif would keep that caller on the static key, then break at the purge.
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("realm-llm"), _vk("pinned", allow_all=False, keys=["anthropic-env"])])
    assert r.check(fake) == 1
    assert "pinned" in capsys.readouterr().out


def test_check_ignores_virtual_keys_without_anthropic():
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("realm-llm"), _vk("groq-only", allow_all=False, provider="groq")])
    assert r.check(fake) == 0


def test_check_accepts_a_virtual_key_that_lists_the_federated_key():
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("pinned", allow_all=False, keys=["anthropic-wif"])])
    assert r.check(fake) == 0


# ---- purge-static ---------------------------------------------------------------------------------------------------

def test_purge_deletes_only_the_static_key():
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("realm-llm")])
    out = r.purge_static(fake)
    assert fake.writes == [("DELETE", "/api/providers/anthropic/keys/k-static", None)]
    assert [k["name"] for k in fake.keys] == ["anthropic-wif"] and out.startswith("purged")


def test_purge_refuses_when_the_federated_key_is_not_healthy():
    fake = _Fake(keys=[STATIC, {**OWNED, "enabled": False}], vks=[_vk("realm-llm")])
    with pytest.raises(SystemExit) as e:
        r.purge_static(fake)
    assert "refusing" in str(e.value) and fake.writes == []


def test_purge_refuses_when_a_virtual_key_would_lose_anthropic():
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("pinned", allow_all=False, keys=["anthropic-env"])])
    with pytest.raises(SystemExit):
        r.purge_static(fake)
    assert fake.writes == []


def test_purge_with_nothing_to_purge_is_a_noop():
    fake = _Fake(keys=[OWNED], vks=[_vk("realm-llm")])
    assert r.purge_static(fake).startswith("unchanged") and fake.writes == []


# ---- remove (rollback before the purge) ------------------------------------------------------------------------------

def test_remove_deletes_the_federated_key_and_keeps_the_static_one():
    fake = _Fake(keys=[STATIC, OWNED], vks=[_vk("realm-llm")])
    r.remove(fake)
    assert [k["name"] for k in fake.keys] == ["anthropic-env"]


def test_remove_refuses_when_it_would_leave_no_anthropic_key():
    fake = _Fake(keys=[OWNED], vks=[_vk("realm-llm")])
    with pytest.raises(SystemExit) as e:
        r.remove(fake)
    assert "no Anthropic key" in str(e.value) and fake.writes == []


# ---- main -----------------------------------------------------------------------------------------------------------

def test_main_rejects_an_unknown_mode():
    with pytest.raises(SystemExit):
        r.main(["frobnicate"])


def test_main_requires_the_bifrost_url(monkeypatch):
    monkeypatch.delenv("BIFROST_URL", raising=False)
    with pytest.raises(SystemExit) as e:
        r.main(["check"])
    assert "BIFROST_URL" in str(e.value)
