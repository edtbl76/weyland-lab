"""B273 (EMA-380): run INSIDE the live dify-api image, on a restored database and a restored `dify` bucket.

Builds the real Dify app (create_app: database, Redis, storage, key provider and every other extension), finds every
encrypted credential with scan.sql, and decrypts each one through Dify's own `core.helper.encrypter.decrypt_token`, the
call Dify makes when it uses a stored model, MCP or tracing credential. Prints ONE result line and never a decrypted value:

    found=<n> decrypted=<n> tenants=<n> errors=<ExceptionClass:count,...>

scripts/dify-restore-rehearsal.sh judges that line; this file decides nothing.
"""

import collections
import sys

SCAN = "/rehearsal/scan.sql"
DIFY_API = "/app/api"  # the image's source root; Python puts THIS file's directory first on sys.path, not the cwd


def main() -> int:
    sys.path.insert(0, DIFY_API)
    from sqlalchemy import text

    from app_factory import create_app

    _, app = create_app()

    from core.helper import encrypter
    from extensions.ext_database import db

    with open(SCAN, encoding="utf-8") as fh:
        builder = fh.read()

    with app.app_context():
        union = db.session.execute(text(builder)).scalar()
        rows = db.session.execute(text(union)).all() if union else []
        errors: collections.Counter[str] = collections.Counter()
        tenants = set()
        decrypted = 0
        for _tbl, tenant, token in rows:
            tenants.add(tenant)
            try:
                plain = encrypter.decrypt_token(tenant, token)
            except Exception as exc:  # broad on purpose: every failure class is the finding, counted by name
                errors[type(exc).__name__] += 1
                continue
            if plain:
                decrypted += 1
            else:
                errors["EmptyPlaintext"] += 1

    summary = ",".join(f"{name}:{count}" for name, count in sorted(errors.items()))
    print(f"found={len(rows)} decrypted={decrypted} tenants={len(tenants)} errors={summary}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
