# GENERATED from golden-paths-shared/python/integration/test_items_backends.py by scripts/sync-golden-shared.sh: edit the source, not this copy.
"""Deep contract v2, integration tier: the framework-neutral adapters against REAL Postgres, Valkey, Redpanda and
MinIO (B260; shared since B261). Each path also has its own test of its HTTP API on Postgres.

SOURCE: golden-paths-shared/python/integration/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
"""
import json
import os
import uuid

from confluent_kafka import Consumer

import items_backends

ENV = os.environ


def _postgres():
    return items_backends.PostgresItemStore(ENV["GOLDEN_DATABASE_URL"])


def test_postgres_stores_items_across_a_reopen():
    store = _postgres()
    store.open()
    try:
        made = store.create("pg-item", ["x"])
        assert store.get(made["id"]) == made and made in store.list(1000, 0)
    finally:
        store.close()
    reopened = _postgres()
    reopened.open()
    try:
        assert reopened.get(made["id"]) == made
    finally:
        reopened.close()


def test_valkey_serves_the_second_read():
    store = items_backends.CachedItemStore(_postgres(), ENV["GOLDEN_VALKEY_URL"])
    store.open()
    try:
        made = store.create("cached", [])
        assert store.get(made["id"]) == made and store.hits == 0      # first read: Postgres, then cached
        assert store.get(made["id"]) == made and store.hits == 1      # second read: Valkey
    finally:
        store.close()


def test_redpanda_receives_item_created():
    topic = f"items-{uuid.uuid4().hex[:8]}"
    store = items_backends.EventingItemStore(_postgres(), ENV["GOLDEN_KAFKA_BOOTSTRAP"], topic)
    store.open()
    try:
        made = store.create("evented", [])
    finally:
        store.close()
    consumer = Consumer({"bootstrap.servers": ENV["GOLDEN_KAFKA_BOOTSTRAP"], "group.id": topic,
                         "auto.offset.reset": "earliest"})
    consumer.subscribe([topic])
    try:
        msg = None
        for _ in range(30):
            msg = consumer.poll(1.0)
            if msg is not None and msg.error() is None:
                break
        assert msg is not None and msg.error() is None, "no item.created event arrived"
        assert json.loads(msg.value()) == {"type": "item.created", "item": made}
    finally:
        consumer.close()


def test_minio_stores_and_returns_an_attachment():
    att = items_backends.AttachmentStore(ENV["GOLDEN_S3_ENDPOINT"], ENV.get("GOLDEN_S3_BUCKET", "golden-items"),
                                         ENV["GOLDEN_S3_ACCESS_KEY"], ENV["GOLDEN_S3_SECRET_KEY"],
                                         ENV.get("GOLDEN_S3_REGION", "us-east-1"))
    att.ensure_bucket()
    att.put(7, b"attachment-bytes")
    assert att.get(7) == b"attachment-bytes"


def test_the_composed_store_comes_from_env():
    assert type(items_backends.build_store_from_env(ENV)).__name__ == "EventingItemStore"
    assert type(items_backends.build_store_from_env({})).__name__ == "InMemoryItemStore"


def test_concurrent_opens_migrate_the_table_once():
    # Replicas open the store at the same moment: CREATE TABLE IF NOT EXISTS alone races (the second creator fails on
    # pg_type's unique index, SQLSTATE 23505), so the migration runs under an advisory lock. Proven on a database of
    # its own, so the race starts from no table at all and no other test is disturbed (B264).
    import threading

    import psycopg
    from psycopg.conninfo import make_conninfo

    db = "golden_race_" + uuid.uuid4().hex[:8]
    with psycopg.connect(ENV["GOLDEN_DATABASE_URL"], autocommit=True) as admin:
        admin.execute(f"CREATE DATABASE {db}")
        try:
            dsn = make_conninfo(ENV["GOLDEN_DATABASE_URL"], dbname=db)
            start, errors = threading.Barrier(8), []

            def open_one():
                store = items_backends.PostgresItemStore(dsn)
                start.wait()
                try:
                    store.open()
                except Exception as exc:  # noqa: BLE001 — every failure is the finding
                    errors.append(exc)
                finally:
                    store.close()

            threads = [threading.Thread(target=open_one) for _ in range(8)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
            assert not errors, f"a concurrent open failed: {errors[0]}"
        finally:
            admin.execute(f"DROP DATABASE {db} WITH (FORCE)")
