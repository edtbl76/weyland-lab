"""Refill the Feast online store when it comes back empty (2026-12-22). Dagster-free: the sensor wraps it.

Valkey, the online store, is ephemeral by design (arch.md: "no persistence"), so a Valkey restart empties it, and
until 2026-12-22 nothing refilled it before the 00:05 `feast_materialize_job`. That day mother's freeze restarted Valkey
at 14:23 UTC and Feast served null for every key until the job was run by hand; the ship's TXN gate is what noticed.

`feast_online_store_sensor` (weyland_pipeline/sensors) runs `probe` then `verdict` every 5 minutes: it reads a REAL
entity key from the offline table and asks feast-server for its value, the same probe as the ship's TXN gate and the
op's own check. `statuses: PRESENT` is not evidence: Feast answers PRESENT with a null value for a key it never
materialized, so only the value counts. Absolute imports only (conftest.load_isolated loads this without dagster).
"""
import json
import os
import urllib.request

FEAST_SERVER = "http://feast-server.data-mesh.svc.cluster.local:6566/get-online-features"
FEATURE = "state_health_risk:depression_pct"
SAMPLE_SQL = "SELECT state FROM state_health_risk ORDER BY event_timestamp DESC LIMIT 1"


class ProbeError(Exception):
    """The probe could not tell whether the store is full: an error, never a pass and never a launch."""


def feature_value(answer: dict):
    """The feature's value for the one entity asked about. The entity column comes first, the feature last."""
    results = answer.get("results") or []
    if len(results) < 2 or not results[-1].get("values"):
        raise ProbeError(f"feast-server answered with no results for {FEATURE}: {json.dumps(answer)[:200]}")
    return results[-1]["values"][0]


def verdict(sample_key, online_value, active_runs: int, now) -> dict:
    """What the sensor should do. `run_key` buckets by the hour: a store that stays empty (the job itself failing)
    gets one launch an hour, not one every tick."""
    if not sample_key:
        raise ProbeError("the offline table state_health_risk is empty: nothing to probe, nothing to materialize")
    if online_value is not None:
        return {"action": "ok", "run_key": None,
                "reason": f"the online store serves {FEATURE} for state={sample_key!r}"}
    if active_runs:
        return {"action": "busy", "run_key": None,
                "reason": f"the online store is empty, and {active_runs} feast_materialize_job run(s) are already going"}
    return {"action": "launch", "run_key": f"feast-online-empty-{now.strftime('%Y%m%dT%H')}",
            "reason": f"the online store served null for the real key state={sample_key!r}: refilling it"}


def probe(timeout: float = 25.0):
    """(sample key, online value). Any failure to read either side raises ProbeError."""
    try:
        import psycopg2

        dsn = ("host=weyland-postgres.weyland.svc.cluster.local port=5432 dbname=feast user=weyland "
               f"password={os.environ.get('WEYLAND_PG_PASSWORD', '')} sslmode=disable connect_timeout=10")
        with psycopg2.connect(dsn) as conn, conn.cursor() as cur:
            cur.execute(SAMPLE_SQL)
            row = cur.fetchone()
    # any failure is "cannot tell", reported by name
    except Exception as e:  # noqa: BLE001
        raise ProbeError(f"could not read the offline table: {type(e).__name__}: {e}") from e
    key = row[0] if row else None
    if not key:
        return None, None
    body = {"features": [FEATURE], "entities": {"state": [key]}}
    req = urllib.request.Request(FEAST_SERVER, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            answer = json.load(resp)
    except Exception as e:  # noqa: BLE001
        raise ProbeError(f"could not ask feast-server: {type(e).__name__}: {e}") from e
    return key, feature_value(answer)
