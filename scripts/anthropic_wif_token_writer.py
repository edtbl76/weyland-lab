"""Anthropic workload identity token writer (B217): keep a fresh Keycloak JWT on disk for Bifrost.

WHY THIS EXISTS: Bifrost v2.5.1 exchanges a JWT for a short-lived Anthropic token itself (its Anthropic key carries
`anthropic_key_config.workload_identity`), re-reading the JWT from a file on every exchange. It cannot fetch the JWT
from Keycloak, and Anthropic refuses a JWT whose `jti` it has already exchanged, so something must put a NEW token in
that file before Bifrost's next refresh (120 s before its Anthropic token expires). This sidecar is that something.

WHAT IT DOES: every INTERVAL_S (default 60) it fetches a client_credentials token from Keycloak, checks it is one
Anthropic would accept (issuer, audience, a registered signing key, a jti, enough life left), and writes it atomically
(0600) to TOKEN_PATH. A failed fetch or a token that fails the check leaves the old file alone and retries sooner;
nothing is ever written in its place.

HOW A FAILURE SHOWS: it serves Prometheus metrics on METRICS_PORT (default 9464): the token file's age, whether its
configuration is complete, and write/failure counts. The alert fires on a stale, missing or misconfigured writer.
There are deliberately no probes and no exit on bad configuration: a sidecar that crash-loops or fails a probe marks
the whole Bifrost pod not ready and takes Bifrost out of its Service. `--check` reports the file's age for an operator.

SETTINGS (env): KC_TOKEN_URL, KC_CLIENT_ID, KC_CLIENT_SECRET, TOKEN_PATH, EXPECTED_ISS, EXPECTED_AUD, EXPECTED_KIDS
(the comma-separated signing-key ids registered inline with Anthropic);
optional INTERVAL_S (60), RETRY_S (10), MIN_REMAINING_S (120), MAX_AGE_S (180), METRICS_PORT (9464).

EXIT CODES: the loop never exits on its own; `--check` exits 0 fresh, 1 stale or missing, 2 bad configuration.
"""
import base64
import json
import os
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REQUIRED = ("KC_TOKEN_URL", "KC_CLIENT_ID", "KC_CLIENT_SECRET", "TOKEN_PATH", "EXPECTED_ISS", "EXPECTED_AUD",
            "EXPECTED_KIDS")


class BadConfig(Exception):
    """A required setting is missing: refuse to start."""


class FetchFailed(Exception):
    """Keycloak did not return a token. The message never carries the client secret."""


@dataclass
class Config:
    token_url: str
    client_id: str
    client_secret: str
    out_path: str
    expected_iss: str
    expected_aud: str
    expected_kids: tuple = ()
    interval_s: int = 60
    retry_s: int = 10
    min_remaining_s: int = 120
    max_age_s: int = 180

    @classmethod
    def from_env(cls, env):
        missing = [k for k in REQUIRED if not env.get(k)]
        if missing:
            raise BadConfig("missing settings: " + ", ".join(missing))
        return cls(token_url=env["KC_TOKEN_URL"], client_id=env["KC_CLIENT_ID"], client_secret=env["KC_CLIENT_SECRET"],
                   out_path=env["TOKEN_PATH"], expected_iss=env["EXPECTED_ISS"], expected_aud=env["EXPECTED_AUD"],
                   expected_kids=tuple(k.strip() for k in env["EXPECTED_KIDS"].split(",") if k.strip()),
                   interval_s=int(env.get("INTERVAL_S", 60)), retry_s=int(env.get("RETRY_S", 10)),
                   min_remaining_s=int(env.get("MIN_REMAINING_S", 120)), max_age_s=int(env.get("MAX_AGE_S", 180)))


# --- validate ----------------------------------------------------------------------------------------------------------

def _segment(token, i):
    parts = token.split(".")
    if len(parts) != 3 or not all(parts):
        raise ValueError("not a three-part JWT")
    seg = parts[i] + "=" * (-len(parts[i]) % 4)
    return json.loads(base64.urlsafe_b64decode(seg.encode()))


def _claims(token):
    return _segment(token, 1)


def validate(token, expected_iss, expected_aud, now, min_remaining_s, expected_kids=()):
    """Reasons this token would fail Anthropic's exchange, or [] when it would pass.

    expected_kids: the signing-key ids registered inline with Anthropic. Keycloak's realm key can rotate while the
    Console still holds the old key, and then every exchange fails, so a token signed by any other key is refused here.
    """
    try:
        header, c = _segment(token, 0), _claims(token)
    except ValueError:  # binascii.Error and UnicodeDecodeError are ValueErrors
        return ["malformed token (not a decodable JWT)"]
    reasons = []
    if expected_kids and header.get("kid") not in expected_kids:
        reasons.append(f"kid {header.get('kid')!r} is not registered with Anthropic (registered: "
                       f"{', '.join(expected_kids)}); re-paste the realm key in the Console issuer, then update EXPECTED_KIDS")
    if c.get("iss") != expected_iss:
        reasons.append(f"iss is {c.get('iss')!r}, expected {expected_iss!r}")
    aud = c.get("aud")
    auds = [aud] if isinstance(aud, str) else (aud or [])
    if expected_aud not in auds:
        reasons.append(f"aud {auds!r} lacks {expected_aud!r}")
    if not c.get("jti"):
        reasons.append("no jti (Bifrost could not tell a fresh token from an exchanged one)")
    remaining = int(c.get("exp", 0)) - int(now)
    if remaining < min_remaining_s:
        reasons.append(f"exp leaves {remaining} s, need at least {min_remaining_s} s")
    return reasons


def _jti(token):
    try:
        return _claims(token).get("jti")
    except ValueError:  # binascii.Error and UnicodeDecodeError are ValueErrors
        return None


# --- fetch -------------------------------------------------------------------------------------------------------------

def http_post_form(url, form, timeout=15):
    data = urllib.parse.urlencode(form).encode()
    req = urllib.request.Request(url, data, {"content-type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            body = json.loads(e.read() or b"{}")
        except ValueError:
            body = {}
        return e.code, body
    except (OSError, ValueError) as e:  # URLError is an OSError
        raise FetchFailed(f"keycloak unreachable: {type(e).__name__}: {e}") from None


def fetch(cfg, post=http_post_form):
    status, body = post(cfg.token_url, {"grant_type": "client_credentials", "client_id": cfg.client_id,
                                        "client_secret": cfg.client_secret})
    if status != 200:
        raise FetchFailed(f"keycloak answered HTTP {status}: {body.get('error', '')} {body.get('error_description', '')}".strip())
    token = body.get("access_token")
    if not token:
        raise FetchFailed("keycloak answered 200 with no access_token")
    return token


# --- write -------------------------------------------------------------------------------------------------------------

def write_atomic(path, token):
    d = os.path.dirname(path) or "."
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".token-")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(token)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def _current(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def log(msg):
    print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), msg, flush=True)


def tick(cfg, post=http_post_form, now=None):
    """One attempt. True when a new valid token is on disk; False leaves the old file untouched."""
    now = time.time() if now is None else now
    try:
        token = fetch(cfg, post)
    except FetchFailed as e:
        log(f"FAIL fetch: {e}")
        return False
    reasons = validate(token, cfg.expected_iss, cfg.expected_aud, now, cfg.min_remaining_s, cfg.expected_kids)
    if reasons:
        log("FAIL token refused, not written: " + "; ".join(reasons))
        return False
    old_jti = _jti(_current(cfg.out_path))
    if old_jti and old_jti == _jti(token):
        log("FAIL keycloak returned the token already on disk (same jti), not rewritten")
        return False
    write_atomic(cfg.out_path, token)
    log(f"wrote token, expires in {int(_claims(token)['exp'] - now)} s")
    return True


# --- check (liveness) --------------------------------------------------------------------------------------------------

def check(path, max_age_s, now=None):
    now = time.time() if now is None else now
    try:
        st = os.stat(path)
    except FileNotFoundError:
        return False, f"token file {path} missing"
    if st.st_size == 0:
        return False, f"token file {path} empty"
    age = int(now - st.st_mtime)
    if age > max_age_s:
        return False, f"token written {age} s ago, limit {max_age_s} s"
    return True, f"token written {age} s ago"


# --- metrics -----------------------------------------------------------------------------------------------------------

def metrics_text(path, config_ok, counts, now=None):
    """Prometheus exposition. No age series when the file is missing, so the alert reads absence as stale."""
    now = time.time() if now is None else now
    out = []

    def metric(name, kind, help_, value):
        out.extend([f"# HELP {name} {help_}", f"# TYPE {name} {kind}", f"{name} {value}"])

    try:
        st = os.stat(path)
        present = st.st_size > 0
    except FileNotFoundError:
        st, present = None, False
    metric("anthropic_wif_token_present", "gauge", "1 when a non-empty token file is on disk.", int(present))
    if present:
        metric("anthropic_wif_token_age_seconds", "gauge", "Seconds since the token file was last written.",
               int(now - st.st_mtime))
    metric("anthropic_wif_config_ok", "gauge", "1 when every required setting is present.", int(bool(config_ok)))
    metric("anthropic_wif_writes_total", "counter", "Valid tokens written.", counts.get("writes", 0))
    metric("anthropic_wif_failures_total", "counter", "Fetches or tokens refused.", counts.get("failures", 0))
    return "\n".join(out) + "\n"


def serve_metrics(port, render):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            body = render().encode() if self.path.split("?")[0] == "/metrics" else b"not found\n"
            self.send_response(200 if self.path.split("?")[0] == "/metrics" else 404)
            self.send_header("content-type", "text/plain; version=0.0.4")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            # Silence the per-request access log: Prometheus scrapes every 30 s and the lines carry nothing.
            pass

    server = ThreadingHTTPServer(("", port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def idle_forever():
    while True:
        time.sleep(3600)


def main(argv, env):
    port = int(env.get("METRICS_PORT", 9464))
    counts = {"writes": 0, "failures": 0}
    try:
        cfg = Config.from_env(env)
    except (BadConfig, ValueError) as e:
        if "--check" in argv:
            print(f"anthropic-wif-token-writer: {e}", file=sys.stderr)
            return 2
        log(f"FAIL bad configuration, writing nothing (metrics report config_ok 0): {e}")
        serve_metrics(port, lambda: metrics_text(env.get("TOKEN_PATH", "/nonexistent"), False, counts))
        idle_forever()
        return 0
    if "--check" in argv:
        ok, why = check(cfg.out_path, cfg.max_age_s)
        print(why)
        return 0 if ok else 1
    serve_metrics(port, lambda: metrics_text(cfg.out_path, True, counts))
    log(f"start: client {cfg.client_id}, every {cfg.interval_s} s, to {cfg.out_path}, metrics on :{port}")
    while True:
        ok = tick(cfg)
        counts["writes" if ok else "failures"] += 1
        time.sleep(cfg.interval_s if ok else cfg.retry_s)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
