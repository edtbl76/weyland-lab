"""feast_online_guard: refill the Feast online store when it comes back empty (2026-12-22).

Valkey, the online store, is ephemeral by design (arch.md: "no persistence"), so every Valkey restart empties it, and
until 2026-12-22 nothing refilled it before the 00:05 `feast_materialize_job`. That day mother's freeze restarted
Valkey at 14:23 UTC and Feast served null for every key for the rest of the day; the ship's TXN gate caught it.
A sensor now probes a REAL key (the same probe as the ship gate and the op's own check) and launches the job.

The decision is a pure function, loaded here without dagster (conftest.load_isolated).
"""
import datetime as dt

import pytest

NOW = dt.datetime(2026, 12, 22, 14, 40, tzinfo=dt.timezone.utc)


def test_a_store_serving_a_real_value_needs_nothing(feast_online_guard):
    v = feast_online_guard.verdict("DC", 12.5, active_runs=0, now=NOW)
    assert v["action"] == "ok"
    assert "DC" in v["reason"]


def test_an_empty_store_launches_the_materialize_job(feast_online_guard):
    v = feast_online_guard.verdict("DC", None, active_runs=0, now=NOW)
    assert v["action"] == "launch"
    assert "null" in v["reason"] and "DC" in v["reason"]


def test_a_run_already_going_is_not_doubled(feast_online_guard):
    v = feast_online_guard.verdict("DC", None, active_runs=1, now=NOW)
    assert v["action"] == "busy"


def test_a_store_that_stays_empty_launches_once_an_hour_not_every_tick(feast_online_guard):
    hour = NOW.replace(minute=0)
    keys = {feast_online_guard.verdict("DC", None, 0, hour + dt.timedelta(minutes=m))["run_key"] for m in range(0, 60, 5)}
    assert len(keys) == 1
    later = feast_online_guard.verdict("DC", None, 0, hour + dt.timedelta(hours=1))["run_key"]
    assert later not in keys


def test_an_empty_offline_table_is_an_error_not_a_launch(feast_online_guard):
    with pytest.raises(feast_online_guard.ProbeError, match="offline table"):
        feast_online_guard.verdict(None, None, 0, NOW)


def test_the_probe_reads_the_feature_value_not_the_status(feast_online_guard):
    # Shape served by feast-server /get-online-features, observed live 2026-12-22: the entity column first, then the
    # feature. A never-materialized key comes back PRESENT with a null value, so only the value is evidence.
    answer = {"metadata": {"feature_names": ["state", "depression_pct"]},
              "results": [{"values": ["DC"], "statuses": ["PRESENT"]},
                          {"values": [None], "statuses": ["PRESENT"]}]}
    assert feast_online_guard.feature_value(answer) is None
    answer["results"][1]["values"] = [17.3]
    assert feast_online_guard.feature_value(answer) == 17.3


def test_an_answer_without_results_is_an_error(feast_online_guard):
    with pytest.raises(feast_online_guard.ProbeError, match="no results"):
        feast_online_guard.feature_value({"metadata": {}})
