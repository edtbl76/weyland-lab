"""register_gateway_endpoints.py — the MLflow gateway's Anthropic secret goes through Bifrost (B217 phase 2, 2026-12-30).

Read from the running MLflow 3.17.2 (2026-12-30):
- gateway_api.py maps a secret's auth_config["api_base"] to AnthropicConfig.anthropic_api_base, and the provider POSTs
  to f"{anthropic_api_base}/messages" with the key as x-api-key — so the base must end in /v1.
- /secrets/list returns {secret_id, secret_name, provider, auth_config, masked_values, ...}; the live `anthropic` secret
  holds auth_config {"auth_mode": "api_key"} (no api_base: straight to api.anthropic.com).
- /secrets/update accepts auth_config as well as secret_value, so the secret is repointed in place (same secret_id,
  so its model definition keeps working).
The module reads scripts/.env at import; WEYLAND_ENV_FILE points it at an empty file so no real key is loaded.
"""
import importlib

import pytest

BASE = "http://bifrost.weyland.svc.cluster.local:8080/anthropic/v1"


@pytest.fixture
def load(tmp_path, monkeypatch):
    empty = tmp_path / "empty.env"
    empty.write_text("")
    monkeypatch.setenv("WEYLAND_ENV_FILE", str(empty))
    for var in ("ANTHROPIC_MLFLOW_KEY", "ANTHROPIC_API_KEY", "OPENAI_MLFLOW_KEY", "OPENAI_API_KEY", "BIFROST_MLFLOW_VK",
                "LITELLM_API_KEY", "GATEWAY_ROTATE_SECRETS"):
        monkeypatch.delenv(var, raising=False)

    def _load(**env):
        for k, v in env.items():
            monkeypatch.setenv(k, v)
        import register_gateway_endpoints as g
        return importlib.reload(g)
    return _load


def _secret(g, name):
    return next((s for s in g.SECRETS if s["secret_name"] == name), None)


def test_the_anthropic_secret_is_the_bifrost_virtual_key_on_the_anthropic_route(load):
    g = load(BIFROST_MLFLOW_VK="sk-bf-mlflow")
    s = _secret(g, "anthropic")
    assert s == {"secret_name": "anthropic", "provider": "anthropic", "api_key": "sk-bf-mlflow", "api_base": BASE}


def test_the_old_direct_anthropic_key_is_never_used(load):
    g = load(ANTHROPIC_MLFLOW_KEY="sk-ant-old", ANTHROPIC_API_KEY="sk-ant-other")
    assert _secret(g, "anthropic") is None   # no virtual key: no Anthropic secret, rather than a stored Anthropic key


def test_other_native_providers_are_unchanged(load):
    g = load(OPENAI_MLFLOW_KEY="sk-openai", BIFROST_MLFLOW_VK="sk-bf-mlflow")
    assert _secret(g, "openai") == {"secret_name": "openai", "provider": "openai", "api_key": "sk-openai"}


class _Gw:
    """The gateway's /secrets endpoints, as observed."""

    def __init__(self, existing=None):
        self.secrets = [existing] if existing else []
        self.calls = []

    def req(self, method, path, payload=None):
        self.calls.append((method, path, payload))
        if path == "/secrets/create":
            self.secrets.append({"secret_id": "s-new", "secret_name": payload["secret_name"],
                                 "provider": payload["provider"], "auth_config": payload["auth_config"]})
        elif path == "/secrets/update":
            for s in self.secrets:
                if s["secret_id"] == payload["secret_id"] and "auth_config" in payload:
                    s["auth_config"] = payload["auth_config"]
        return {}

    def list(self, path):
        assert path == "/secrets/list"
        return self.secrets


def _wire(g, monkeypatch, gw):
    monkeypatch.setattr(g, "_req", gw.req)
    monkeypatch.setattr(g, "_list", gw.list)


DIRECT = {"secret_id": "s-anth", "secret_name": "anthropic", "provider": "anthropic",
          "auth_config": {"auth_mode": "api_key"}}


def test_an_existing_direct_secret_is_repointed_in_place(load, monkeypatch):
    g = load(BIFROST_MLFLOW_VK="sk-bf-mlflow")
    gw = _Gw(existing=dict(DIRECT))
    _wire(g, monkeypatch, gw)
    assert g.ensure_secret(_secret(g, "anthropic")) == "s-anth"           # same id: the model definition keeps working
    (update,) = [c for c in gw.calls if c[1] == "/secrets/update"]
    assert update[2] == {"secret_id": "s-anth", "secret_value": {"api_key": "sk-bf-mlflow"},
                         "auth_config": {"auth_mode": "api_key", "api_base": BASE}}
    assert not [c for c in gw.calls if c[1] == "/secrets/create"]


def test_a_secret_already_on_bifrost_is_left_alone(load, monkeypatch):
    g = load(BIFROST_MLFLOW_VK="sk-bf-mlflow")
    gw = _Gw(existing={**DIRECT, "auth_config": {"auth_mode": "api_key", "api_base": BASE}})
    _wire(g, monkeypatch, gw)
    g.ensure_secret(_secret(g, "anthropic"))
    assert [c for c in gw.calls if c[0] == "POST"] == []


def test_a_new_secret_is_created_with_the_bifrost_base(load, monkeypatch):
    g = load(BIFROST_MLFLOW_VK="sk-bf-mlflow")
    gw = _Gw()
    _wire(g, monkeypatch, gw)
    g.ensure_secret(_secret(g, "anthropic"))
    (create,) = [c for c in gw.calls if c[1] == "/secrets/create"]
    assert create[2]["auth_config"] == {"auth_mode": "api_key", "api_base": BASE}


def test_rotation_of_a_native_secret_still_replaces_only_the_value(load, monkeypatch):
    g = load(OPENAI_MLFLOW_KEY="sk-openai-new", GATEWAY_ROTATE_SECRETS="openai")
    gw = _Gw(existing={"secret_id": "s-oai", "secret_name": "openai", "provider": "openai",
                       "auth_config": {"auth_mode": "api_key"}})
    _wire(g, monkeypatch, gw)
    g.ensure_secret(_secret(g, "openai"))
    (update,) = [c for c in gw.calls if c[1] == "/secrets/update"]
    assert update[2] == {"secret_id": "s-oai", "secret_value": {"api_key": "sk-openai-new"}}
