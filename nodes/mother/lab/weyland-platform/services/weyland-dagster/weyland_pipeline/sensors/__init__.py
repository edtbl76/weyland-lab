"""Sensors for the weyland pipeline.

datasets_music_raw_sensor — triggers music transform when new raw files land in lakeFS
feast_online_store_sensor — refills the Feast online store (Valkey, ephemeral) when it comes back empty

Note: freshness is handled in-asset (each land asset self-skips when fresh via
check_source_freshness / is_fresh_local) + the daily land schedules. The old
freshness sensors were redundant and were removed.
"""
import os

from dagster import DagsterRunStatus, DefaultSensorStatus, RunRequest, RunsFilter, SkipReason, sensor

from weyland_pipeline.schedules import weyland_datasets_music_transform_job


@sensor(
    job=weyland_datasets_music_transform_job,
    minimum_interval_seconds=60,
    default_status=DefaultSensorStatus.STOPPED,
)
def datasets_music_raw_sensor(context):
    from minio import Minio

    client = Minio(
        os.environ.get("MINIO_ENDPOINT", "minio.minio.svc.cluster.local:9000"),
        access_key=os.environ["MINIO_ACCESS_KEY"],
        secret_key=os.environ["MINIO_SECRET_KEY"],
        secure=os.environ.get("MINIO_SECURE", "false").lower() == "true",
    )
    bucket = os.environ.get("DATASETS_BUCKET", "datasets")
    domain = os.environ.get("DATASETS_DOMAIN", "music")

    latest = None
    for obj in client.list_objects(bucket, prefix=f"{domain}/raw/", recursive=True):
        if not obj.object_name.endswith(".csv"):
            continue
        stamp = obj.last_modified.isoformat() if obj.last_modified else obj.object_name
        if latest is None or stamp > latest:
            latest = stamp

    if latest is None:
        return SkipReason("no raw CSVs yet")
    if context.cursor == latest:
        return SkipReason("no new raw writes since last run")
    context.update_cursor(latest)
    return RunRequest(run_key=latest)


_ACTIVE = [DagsterRunStatus.QUEUED, DagsterRunStatus.NOT_STARTED, DagsterRunStatus.STARTING, DagsterRunStatus.STARTED]


@sensor(
    job_name="feast_materialize_job",  # by name: definitions.py imports this module, so importing the job would cycle
    minimum_interval_seconds=300,
    default_status=DefaultSensorStatus.RUNNING,
)
def feast_online_store_sensor(context):
    """Valkey, Feast's online store, keeps nothing across a restart. Every 5 minutes, ask Feast for a real key's value;
    null means the store is empty, so launch the materialize job (at most once an hour, never on top of a running one).
    A probe that cannot tell raises, so the tick shows FAILURE instead of a quiet skip (2026-12-22)."""
    import datetime as dt

    from weyland_pipeline.feast_online_guard import probe, verdict

    key, value = probe()
    active = context.instance.get_runs_count(RunsFilter(job_name="feast_materialize_job", statuses=_ACTIVE))
    decision = verdict(key, value, active, dt.datetime.now(dt.timezone.utc))
    if decision["action"] != "launch":
        return SkipReason(decision["reason"])
    context.log.info(decision["reason"])
    return RunRequest(run_key=decision["run_key"], tags={"weyland/trigger": "feast-online-store-empty"})
