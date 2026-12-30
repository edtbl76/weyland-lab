"""Tests for anthropic_wif_token_writer.py (B217): the sidecar that keeps a fresh Keycloak JWT on disk for Bifrost.

Shapes observed live 2026-12-29:
- Keycloak's client_credentials response is `{access_token, expires_in: 300, token_type: "Bearer", ...}`.
- The token carries `iss https://keycloak.weyland.lab/realms/weyland`, `aud ["https://api.anthropic.com", "account"]`,
  `azp anthropic-wif-probe`, a `jti`, and 300 s between `iat` and `exp`.
- Anthropic refuses a JWT whose `jti` it has already exchanged. Bifrost re-reads the file on every exchange and waits
  for it to change, so the writer must put a NEW token on disk, never re-write an old one.
"""
import base64
import json
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))  # scripts/ on path

import anthropic_wif_token_writer as w  # noqa: E402

ISS = "https://keycloak.weyland.lab/realms/weyland"
AUD = "https://api.anthropic.com"
NOW = 1_800_000_000


def _b64(obj):
    return base64.urlsafe_b64encode(json.dumps(obj).encode()).rstrip(b"=").decode()


def _jwt(iss=ISS, aud=(AUD, "account"), exp_in=300, jti="j-1", kid="k1"):
    claims = {"iss": iss, "aud": list(aud) if not isinstance(aud, str) else aud, "iat": NOW, "exp": NOW + exp_in,
              "sub": "2163f053-6667-4457-86a8-13b38fba8be1", "azp": "anthropic-wif-probe"}
    if jti:
        claims["jti"] = jti
    return f"{_b64({'alg': 'RS256', 'kid': kid})}.{_b64(claims)}.c2ln"


def _cfg(tmp_path, **over):
    cfg = w.Config(token_url="http://keycloak.weyland.svc.cluster.local:8080/realms/weyland/protocol/openid-connect/token",
                   client_id="bifrost-anthropic", client_secret="s3cret", out_path=str(tmp_path / "token"),
                   expected_iss=ISS, expected_aud=AUD, expected_kids=("k1",), interval_s=60)
    for k, v in over.items():
        setattr(cfg, k, v)
    return cfg


def _post(status=200, body=None):
    calls = []

    def post(url, form):
        calls.append((url, dict(form)))
        return status, (body if body is not None else {"access_token": _jwt(), "expires_in": 300})
    post.calls = calls
    return post


# --- validate: only a token Anthropic would accept is ever written ---------------------------------------------------

def test_a_good_token_passes():
    assert w.validate(_jwt(), ISS, AUD, NOW, min_remaining_s=120) == []


def test_a_wrong_issuer_is_refused_and_named():
    (reason,) = w.validate(_jwt(iss="http://keycloak:8080/realms/weyland"), ISS, AUD, NOW, 120)
    assert "iss" in reason and "keycloak:8080" in reason


def test_a_missing_audience_is_refused():
    (reason,) = w.validate(_jwt(aud=("account",)), ISS, AUD, NOW, 120)
    assert "aud" in reason


def test_a_string_audience_is_accepted():
    assert w.validate(_jwt(aud=AUD), ISS, AUD, NOW, 120) == []


def test_a_token_with_too_little_life_left_is_refused():
    (reason,) = w.validate(_jwt(exp_in=60), ISS, AUD, NOW, 120)
    assert "exp" in reason


def test_a_token_without_jti_is_refused():
    # Bifrost's single-use guard keys on jti; without one it would re-exchange a token Anthropic may refuse.
    (reason,) = w.validate(_jwt(jti=None), ISS, AUD, NOW, 120)
    assert "jti" in reason


def test_a_token_signed_by_an_unregistered_key_is_refused_and_names_both_kids():
    # Keycloak rotated its key but the Console still holds the old one inline: every exchange would fail.
    (reason,) = w.validate(_jwt(kid="k2"), ISS, AUD, NOW, 120, expected_kids=("k1",))
    assert "kid" in reason and "k2" in reason and "k1" in reason


def test_any_registered_kid_is_accepted_during_a_rotation_overlap():
    assert w.validate(_jwt(kid="k2"), ISS, AUD, NOW, 120, expected_kids=("k1", "k2")) == []


def test_tick_does_not_write_a_token_from_an_unregistered_key(tmp_path):
    cfg = _cfg(tmp_path, expected_kids=("k1",))
    assert w.tick(cfg, _post(body={"access_token": _jwt(kid="k9")}), now=NOW) is False
    assert not os.path.exists(cfg.out_path)


def test_config_reads_registered_kids_as_a_comma_list():
    env = {"KC_TOKEN_URL": "u", "KC_CLIENT_ID": "c", "KC_CLIENT_SECRET": "s", "TOKEN_PATH": "/t",
           "EXPECTED_ISS": ISS, "EXPECTED_AUD": AUD, "EXPECTED_KIDS": "k1, k2"}
    assert w.Config.from_env(env).expected_kids == ("k1", "k2")


def test_config_requires_registered_kids():
    env = {"KC_TOKEN_URL": "u", "KC_CLIENT_ID": "c", "KC_CLIENT_SECRET": "s", "TOKEN_PATH": "/t",
           "EXPECTED_ISS": ISS, "EXPECTED_AUD": AUD}
    with pytest.raises(w.BadConfig) as e:
        w.Config.from_env(env)
    assert "EXPECTED_KIDS" in str(e.value)


@pytest.mark.parametrize("bad", ["", "not-a-jwt", "a.b", "a.!!!.c"])
def test_a_malformed_token_is_refused(bad):
    assert w.validate(bad, ISS, AUD, NOW, 120)


# --- fetch: any HTTP or shape failure is an error, never an empty token -----------------------------------------------

def test_fetch_sends_client_credentials(tmp_path):
    post = _post()
    w.fetch(_cfg(tmp_path), post)
    url, form = post.calls[0]
    assert url.endswith("/protocol/openid-connect/token")
    assert form == {"grant_type": "client_credentials", "client_id": "bifrost-anthropic", "client_secret": "s3cret"}


def test_fetch_raises_on_http_error_without_leaking_the_secret(tmp_path):
    with pytest.raises(w.FetchFailed) as e:
        w.fetch(_cfg(tmp_path), _post(status=401, body={"error": "unauthorized_client"}))
    assert "401" in str(e.value) and "s3cret" not in str(e.value)


def test_fetch_raises_when_no_access_token(tmp_path):
    with pytest.raises(w.FetchFailed):
        w.fetch(_cfg(tmp_path), _post(body={"token_type": "Bearer"}))


# --- tick: write only a new, valid token, atomically -------------------------------------------------------------------

def test_tick_writes_a_valid_token(tmp_path):
    cfg = _cfg(tmp_path)
    assert w.tick(cfg, _post(), now=NOW) is True
    assert open(cfg.out_path).read() == _jwt()
    assert oct(os.stat(cfg.out_path).st_mode & 0o777) == "0o600"


def test_tick_leaves_the_old_token_when_the_new_one_is_invalid(tmp_path):
    cfg = _cfg(tmp_path)
    open(cfg.out_path, "w").write("OLD")
    assert w.tick(cfg, _post(body={"access_token": _jwt(iss="http://wrong")}), now=NOW) is False
    assert open(cfg.out_path).read() == "OLD"


def test_tick_leaves_the_old_token_when_keycloak_fails(tmp_path):
    cfg = _cfg(tmp_path)
    open(cfg.out_path, "w").write("OLD")
    assert w.tick(cfg, _post(status=503, body={}), now=NOW) is False
    assert open(cfg.out_path).read() == "OLD"


def test_tick_refuses_to_rewrite_the_same_jti(tmp_path):
    # A token already on disk was possibly exchanged; writing it again would not give Bifrost a fresh assertion.
    cfg = _cfg(tmp_path)
    assert w.tick(cfg, _post(), now=NOW) is True
    assert w.tick(cfg, _post(), now=NOW) is False


def test_tick_leaves_no_temp_file_behind(tmp_path):
    cfg = _cfg(tmp_path)
    w.tick(cfg, _post(), now=NOW)
    assert sorted(os.listdir(tmp_path)) == ["token"]


# --- check: the liveness probe ---------------------------------------------------------------------------------------

def test_check_passes_on_a_fresh_file(tmp_path):
    p = tmp_path / "token"
    p.write_text("t")
    os.utime(p, (NOW - 30, NOW - 30))
    assert w.check(str(p), max_age_s=180, now=NOW) == (True, "token written 30 s ago")


def test_check_fails_on_a_stale_file(tmp_path):
    p = tmp_path / "token"
    p.write_text("t")
    os.utime(p, (NOW - 600, NOW - 600))
    ok, why = w.check(str(p), max_age_s=180, now=NOW)
    assert ok is False and "600" in why


def test_check_fails_when_the_file_is_missing(tmp_path):
    ok, why = w.check(str(tmp_path / "token"), max_age_s=180, now=NOW)
    assert ok is False and "missing" in why


def test_check_fails_on_an_empty_file(tmp_path):
    p = tmp_path / "token"
    p.write_text("")
    os.utime(p, (NOW, NOW))
    ok, why = w.check(str(p), max_age_s=180, now=NOW)
    assert ok is False and "empty" in why


# --- config: every required setting present, or refuse to start ------------------------------------------------------

def test_config_from_env_requires_every_setting():
    with pytest.raises(w.BadConfig) as e:
        w.Config.from_env({"KC_TOKEN_URL": "http://k"})
    assert "KC_CLIENT_ID" in str(e.value)


def test_config_from_env_reads_everything():
    env = {"KC_TOKEN_URL": "http://k/token", "KC_CLIENT_ID": "c", "KC_CLIENT_SECRET": "s",
           "TOKEN_PATH": "/var/run/secrets/anthropic-wif/token", "EXPECTED_ISS": ISS, "EXPECTED_AUD": AUD,
           "EXPECTED_KIDS": "k1"}
    cfg = w.Config.from_env(env)
    assert (cfg.client_id, cfg.interval_s, cfg.out_path) == ("c", 60, "/var/run/secrets/anthropic-wif/token")


# --- metrics: what Prometheus alerts on (no probes, so a broken writer can never take Bifrost out of its Service) -------

def _metric(text, name):
    (line,) = [ln for ln in text.splitlines() if ln.startswith(name + " ") or ln.startswith(name + "{")]
    return float(line.rsplit(" ", 1)[1])


def test_metrics_report_the_token_file_age(tmp_path):
    p = tmp_path / "token"
    p.write_text("t")
    os.utime(p, (NOW - 42, NOW - 42))
    text = w.metrics_text(str(p), config_ok=True, counts={"writes": 3, "failures": 1}, now=NOW)
    assert _metric(text, "anthropic_wif_token_age_seconds") == 42
    assert _metric(text, "anthropic_wif_config_ok") == 1
    assert _metric(text, "anthropic_wif_writes_total") == 3
    assert _metric(text, "anthropic_wif_failures_total") == 1


def test_metrics_report_a_missing_file_as_never_written(tmp_path):
    # No age series at all: the alert treats absence as stale, so "never wrote" can't read as "fresh".
    text = w.metrics_text(str(tmp_path / "token"), config_ok=True, counts={"writes": 0, "failures": 5}, now=NOW)
    assert "anthropic_wif_token_age_seconds " not in text
    assert _metric(text, "anthropic_wif_token_present") == 0


def test_metrics_report_bad_config(tmp_path):
    text = w.metrics_text(str(tmp_path / "token"), config_ok=False, counts={"writes": 0, "failures": 0}, now=NOW)
    assert _metric(text, "anthropic_wif_config_ok") == 0


def test_metrics_have_help_and_type_lines(tmp_path):
    text = w.metrics_text(str(tmp_path / "token"), config_ok=True, counts={"writes": 0, "failures": 0}, now=NOW)
    for name in ("anthropic_wif_token_present", "anthropic_wif_config_ok", "anthropic_wif_writes_total"):
        assert f"# TYPE {name} " in text and f"# HELP {name} " in text


def test_main_with_bad_config_keeps_running_instead_of_exiting(monkeypatch):
    # Exiting would crash-loop the container and mark the Bifrost pod not ready.
    served = {}
    monkeypatch.setattr(w, "serve_metrics", lambda port, render: served.setdefault("render", render))
    monkeypatch.setattr(w, "idle_forever", lambda: served.setdefault("idled", True))
    assert w.main([], {"METRICS_PORT": "9464"}) == 0
    assert served["idled"] is True
    assert "anthropic_wif_config_ok 0" in served["render"]()
