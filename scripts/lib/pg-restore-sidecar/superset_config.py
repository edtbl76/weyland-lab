"""Superset's config for the restore rehearsal (B273 / EMA-380): the LIVE config, then the restored copy's database.

The live superset_config.py (Secret data-mesh/superset-config) ends by hard-coding SQLALCHEMY_DATABASE_URI to
weyland-postgres, after the line that reads it from the environment, so the environment cannot point Superset at the
restored copy. scripts/pg-app-restore-rehearsal.sh sets SUPERSET_CONFIG_PATH to this file: it runs the live file
unchanged and replaces only that one setting, so every other setting (SECRET_KEY above all) is live's. The URL is
built from DB_* as the live file's own first branch builds it; the rehearsal points DB_HOST and DB_USER at the
sidecar, whose trust auth ignores the (live) DB_PASS.
"""
import os
import runpy

globals().update({k: v for k, v in runpy.run_path("/app/pythonpath/superset_config.py").items() if k.isupper()})

SQLALCHEMY_DATABASE_URI = (
    f"postgresql+psycopg2://{os.environ['DB_USER']}:{os.environ['DB_PASS']}"
    f"@{os.environ['DB_HOST']}:{os.environ['DB_PORT']}/{os.environ['DB_NAME']}"
)
