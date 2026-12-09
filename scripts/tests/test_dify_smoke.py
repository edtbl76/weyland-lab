"""dify_smoke.py (B161, 2026-12-09): the in-cluster smoke test's verdicts.

Every external path to Dify sits behind Keycloak forward-auth, so the smoke runs inside the api pod and calls the
in-cluster Service. These tests cover its DECISIONS: each must fail closed and name its reason. The response shapes in
the fixtures were observed live on Dify 1.18.0 on 2026-12-09 (a blocking Chatflow answer, a file upload, the console's
app list), not invented.
"""
import importlib.util
import pathlib

import pytest

_PATH = pathlib.Path(__file__).resolve().parents[1] / "dify_smoke.py"


@pytest.fixture
def ds():
    spec = importlib.util.spec_from_file_location("dify_smoke", _PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _chat(**over):
    body = {
        "event": "message", "mode": "advanced-chat",
        "message_id": "9c61d81b-0f29-4b08-a71b-2f68ac06b283",
        "conversation_id": "6d9d74c2-3eaa-4746-89d4-a066b2c066d6",
        "answer": "Hello! How can I assist you today?",
        "metadata": {"usage": {"prompt_tokens": 28, "completion_tokens": 10, "total_tokens": 38, "latency": 40.131}},
    }
    body.update(over)
    return body


# --- find_app -----------------------------------------------------------------------------------------------------

def test_find_app_returns_the_id_of_the_one_app_with_that_exact_name(ds):
    apps = {"data": [{"id": "a1", "name": "weyland-smoke-old"}, {"id": "a2", "name": "weyland-smoke"}]}
    assert ds.find_app(apps, "weyland-smoke") == "a2"


def test_find_app_fails_with_the_install_hint_when_the_app_is_missing(ds):
    with pytest.raises(ds.SmokeFail, match=r"no app named 'weyland-smoke'.*--install"):
        ds.find_app({"data": [{"id": "a1", "name": "B161 trace check"}]}, "weyland-smoke")


def test_find_app_fails_on_two_apps_with_the_same_name_rather_than_pick_one(ds):
    apps = {"data": [{"id": "a1", "name": "weyland-smoke"}, {"id": "a2", "name": "weyland-smoke"}]}
    with pytest.raises(ds.SmokeFail, match="2 apps named"):
        ds.find_app(apps, "weyland-smoke")


def test_find_app_fails_on_a_reply_without_a_data_list(ds):
    with pytest.raises(ds.SmokeFail, match="app list"):
        ds.find_app({"message": "Unauthorized"}, "weyland-smoke")


# --- check_chat ---------------------------------------------------------------------------------------------------

def test_check_chat_passes_a_real_answer_and_reports_its_tokens_and_latency(ds):
    got = ds.check_chat(200, _chat())
    assert got["total_tokens"] == 38
    assert got["latency"] == pytest.approx(40.131)
    assert got["conversation_id"] == "6d9d74c2-3eaa-4746-89d4-a066b2c066d6"


def test_check_chat_fails_on_a_non_200_and_quotes_dify_s_message(ds):
    with pytest.raises(ds.SmokeFail, match=r"HTTP 400.*provider_not_initialize"):
        ds.check_chat(400, {"code": "provider_not_initialize", "message": "Provider Token not initialized"})


@pytest.mark.parametrize("answer", ["", "   ", None])
def test_check_chat_fails_on_an_empty_answer_even_with_200(ds, answer):
    with pytest.raises(ds.SmokeFail, match="empty answer"):
        ds.check_chat(200, _chat(answer=answer))


def test_check_chat_fails_when_no_tokens_were_used_since_then_no_model_answered(ds):
    with pytest.raises(ds.SmokeFail, match="0 tokens"):
        ds.check_chat(200, _chat(metadata={"usage": {"total_tokens": 0}}))


def test_check_chat_fails_when_usage_is_missing(ds):
    with pytest.raises(ds.SmokeFail, match="0 tokens"):
        ds.check_chat(200, _chat(metadata={}))


def test_check_chat_fails_without_a_conversation_id(ds):
    with pytest.raises(ds.SmokeFail, match="conversation_id"):
        ds.check_chat(200, _chat(conversation_id=None))


# --- check_upload / check_readback --------------------------------------------------------------------------------

def test_check_upload_returns_the_preview_url_of_a_201(ds):
    body = {"id": "7c235993", "size": 13, "source_url": "/files/7c235993/file-preview?timestamp=1&nonce=n&sign=s"}
    assert ds.check_upload(201, body) == "/files/7c235993/file-preview?timestamp=1&nonce=n&sign=s"


def test_check_upload_fails_on_a_non_201(ds):
    with pytest.raises(ds.SmokeFail, match=r"HTTP 500"):
        ds.check_upload(500, {"message": "storage error"})


def test_check_upload_fails_without_a_preview_url_to_read_back(ds):
    with pytest.raises(ds.SmokeFail, match="source_url"):
        ds.check_upload(201, {"id": "7c235993"})


def test_check_readback_passes_the_same_bytes(ds):
    ds.check_readback(200, b"weyland smoke 123", b"weyland smoke 123")


def test_check_readback_fails_on_different_bytes(ds):
    with pytest.raises(ds.SmokeFail, match="differ"):
        ds.check_readback(200, b"<html>login</html>", b"weyland smoke 123")


def test_check_readback_fails_on_a_non_200(ds):
    with pytest.raises(ds.SmokeFail, match="HTTP 404"):
        ds.check_readback(404, b"", b"weyland smoke 123")


# --- check_login --------------------------------------------------------------------------------------------------

def test_check_login_returns_both_headers_from_the_cookies(ds):
    h = ds.check_login(200, {"access_token": "at", "csrf_token": "ct", "refresh_token": "rt"})
    assert h == {"Authorization": "Bearer at", "X-CSRF-Token": "ct"}


def test_check_login_fails_on_a_non_200(ds):
    with pytest.raises(ds.SmokeFail, match="HTTP 401"):
        ds.check_login(401, {})


def test_check_login_fails_when_a_cookie_is_missing(ds):
    with pytest.raises(ds.SmokeFail, match="csrf_token"):
        ds.check_login(200, {"access_token": "at"})


# --- the module must load where httpx is absent (CI's test image) -------------------------------------------------

def test_the_module_does_not_import_httpx_at_load_time(ds):
    assert "httpx" not in vars(ds)
