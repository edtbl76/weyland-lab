"""check-dify-values.py (B161, 2026-12-05): no Dify pod may get a placeholder credential.

The Dify chart writes every credential into per-component Secrets from values.yaml, so every credential value there is
a placeholder, and each component overrides the real ones from the SealedSecret `dify-secrets` with an explicit env
entry (which wins over envFrom). A credential a component reads from its chart Secret WITHOUT an override would run on
the placeholder: for SECRET_KEY, a string anyone can read in git. The check reads the rendered chart and fails on any.
"""
import base64
import importlib.util
import pathlib

import pytest

_PATH = pathlib.Path(__file__).resolve().parents[1] / "check-dify-values.py"


@pytest.fixture
def cdv():
    spec = importlib.util.spec_from_file_location("check_dify_values", _PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _b64(s: str) -> str:
    return base64.b64encode(s.encode()).decode()


def _rendered(env: list) -> list:
    secret = {"kind": "Secret", "metadata": {"name": "dify-api"},
              "data": {"SECRET_KEY": _b64("OVERRIDDEN-BY-dify-secrets"), "DB_USERNAME": _b64("dify"),
                       "REDIS_PASSWORD": _b64("")}}
    deploy = {"kind": "Deployment", "metadata": {"name": "dify-api"},
              "spec": {"template": {"spec": {"containers": [
                  {"name": "api", "env": env, "envFrom": [{"secretRef": {"name": "dify-api"}}]}]}}}}
    return [secret, deploy]


def test_a_placeholder_credential_without_an_override_is_named(cdv):
    problems = cdv.check(_rendered([]))
    assert problems == ["Deployment/dify-api container api: SECRET_KEY comes from Secret dify-api as a placeholder"]


def test_an_override_from_dify_secrets_clears_it(cdv):
    env = [{"name": "SECRET_KEY", "valueFrom": {"secretKeyRef": {"name": "dify-secrets", "key": "SECRET_KEY"}}}]
    assert cdv.check(_rendered(env)) == []


def test_an_override_from_anything_but_dify_secrets_does_not_count(cdv):
    env = [{"name": "SECRET_KEY", "value": "hard-coded"}]
    assert cdv.check(_rendered(env)) == ["Deployment/dify-api container api: SECRET_KEY comes from Secret dify-api "
                                         "as a placeholder"]


def test_the_chart_default_placeholders_count_too(cdv):
    docs = _rendered([])
    docs[0]["data"] = {"INNER_API_KEY_FOR_PLUGIN": _b64("YOUR-INTERNAL-API-KEY")}
    assert cdv.check(docs) == ["Deployment/dify-api container api: INNER_API_KEY_FOR_PLUGIN comes from Secret "
                               "dify-api as a placeholder"]


def test_the_worker_s_health_wait_init_container_is_exempt_by_name_only(cdv):
    # check-api only runs `until curl http://dify-api:5001/health`: it reads none of the credentials it inherits.
    docs = _rendered([])
    docs[1]["metadata"]["name"] = "dify-worker"
    spec = docs[1]["spec"]["template"]["spec"]
    spec["initContainers"] = [{"name": "check-api", "envFrom": [{"secretRef": {"name": "dify-api"}}]}]
    spec["containers"][0]["env"] = [
        {"name": "SECRET_KEY", "valueFrom": {"secretKeyRef": {"name": "dify-secrets", "key": "SECRET_KEY"}}}]
    assert cdv.check(docs) == []
    spec["initContainers"][0]["name"] = "something-else"   # any other init container is still checked
    assert cdv.check(docs) == ["Deployment/dify-worker container something-else: SECRET_KEY comes from Secret "
                               "dify-api as a placeholder"]


def test_a_helm_test_hook_is_not_checked_because_argo_never_syncs_it(cdv):
    docs = _rendered([])
    docs[1] = {"kind": "Job", "metadata": {"name": "dify-test-postgres-connection",
                                           "annotations": {"helm.sh/hook": "test"}},
               "spec": {"template": {"spec": {"containers": [
                   {"name": "check-postgres", "envFrom": [{"secretRef": {"name": "dify-api"}}]}]}}}}
    docs.append({"kind": "Deployment", "metadata": {"name": "dify-web"},
                 "spec": {"template": {"spec": {"containers": [{"name": "web"}]}}}})
    assert cdv.check(docs) == []


def test_a_chart_default_known_only_by_its_hash_still_counts(cdv, monkeypatch):
    # The chart's default appSecretKey looks like an OpenAI key, so GitHub push protection rejects it as a literal
    # (2026-12-05). The check keeps it as a SHA-256 hash; a decoded value with a listed hash is a placeholder.
    import hashlib
    stand_in = "a-chart-default-we-may-not-write-down"
    monkeypatch.setattr(cdv, "PLACEHOLDER_SHA256", {hashlib.sha256(stand_in.encode()).hexdigest()})
    docs = _rendered([])
    docs[0]["data"] = {"SECRET_KEY": _b64(stand_in)}
    assert cdv.check(docs) == ["Deployment/dify-api container api: SECRET_KEY comes from Secret dify-api "
                               "as a placeholder"]


def test_the_appsecretkey_default_s_hash_is_listed(cdv):
    assert "0f44b34c6311bcb547867d393c1c56e6564e03d905fdd023637f549358bf3670" in cdv.PLACEHOLDER_SHA256


def test_a_render_with_no_deployments_is_a_failure_never_a_pass(cdv):
    with pytest.raises(SystemExit) as exc:
        cdv.main_on([])
    assert exc.value.code == 2
