#!/usr/bin/env python3
"""Generate an ODCS contract skeleton from the mesh's existing substance (B157 / B158 follow-up E).

"Generate ODCS from the substance": rather than hand-author every contract, this reads what the mesh
already knows — the Trino physical schema (columns + types), the Soda checks (data-quality rules), and the
dbt model/column descriptions — and emits a standard ODCS v3.1 contract (B274: one datacontract-cli lints, diffs and
tests; the Soda rules become ODCS quality checks on the table or the column they name). It is how the
music/health contracts were produced and how a new product's contract is bootstrapped; a human then adds
the prose (purpose/usage/limitations) that only a person knows. Re-running it keeps the schema + quality
sections in lockstep with the substance.

  usage: gen_odcs_contract.py --domain <d> --product "<Name>" --table <catalog.schema.table> \
                              --id <slug> [--layer gold|silver] [--source <system>] [--out <file>]

Reads Trino at $TRINO_HTTP (default the noauth gateway); the Soda file at
services/weyland-dagster/soda/checks/<domain>.yml (+ <domain>_silver.yml); the dbt schema at
services/weyland-dagster/dbt/models/marts/<domain>/schema.yml when the table is a mart.
"""
import argparse
import json
import base64
import os
import pathlib
import re
import ssl
import sys
import urllib.request

_HERE = pathlib.Path(__file__).resolve().parent.parent
_DAGSTER = _HERE / "nodes/mother/lab/weyland-platform/services/weyland-dagster"
# B233 (2026-10-23): Trino authenticates — a password, only over HTTPS (8443), the cert from the lab's mkcert CA. The
# generator reads Trino as whatever login its pod holds (TRINO_USER / TRINO_PASSWORD; dagster-user-code's is `dbt`).
_TRINO = os.environ.get("TRINO_HTTP", "https://trino.data-mesh.svc.cluster.local:8443")
_OWNER = "ed@timberbacklabs.com"
# ODCS puts the store's address on the server. The contracts name Trino by its in-cluster address; a caller elsewhere
# (CI, rogueone) overrides host/port with DATACONTRACT_TRINO_HOST / _PORT, never by editing the contract.
_TRINO_HOST, _TRINO_PORT = "trino.data-mesh.svc.cluster.local", 8443

# Trino physical type -> ODCS logicalType.
_LOGICAL = {
    "varchar": "string", "char": "string",
    "bigint": "integer", "integer": "integer", "int": "integer", "smallint": "integer", "tinyint": "integer",
    "double": "number", "real": "number", "decimal": "number",
    "boolean": "boolean", "date": "date", "timestamp": "date",
}


def _logical(physical_type):
    base = re.split(r"[(\s]", physical_type.strip().lower(), maxsplit=1)[0]
    return _LOGICAL.get(base, "string")


# Soda comparison operator -> the ODCS quality field that expresses it.
_MUST = {">=": "mustBeGreaterOrEqualTo", "<=": "mustBeLessOrEqualTo", ">": "mustBeGreaterThan",
         "<": "mustBeLessThan", "=": "mustBe"}
_NUM = r"(-?\d+(?:\.\d+)?)"
_OP = r"(>=|<=|>|<|=)"


def _num(text):
    return float(text) if "." in text else int(text)


def soda_to_odcs(rule):
    """One Soda rule string -> (column or None, ODCS v3.1 quality check). None means a table-level check.

    Raises ValueError for a form with no mapping: a rule silently dropped would leave the contract promising less than
    the Soda scan enforces, and nothing would say so."""
    r = rule.strip()
    base = {"description": r}
    if m := re.fullmatch(rf"row_count\s*{_OP}\s*{_NUM}", r):
        return None, {"type": "library", "metric": "rowCount", _MUST[m[1]]: _num(m[2]), **base}
    if m := re.fullmatch(r"missing_count\((\w+)\)\s*=\s*0", r):
        return m[1], {"type": "library", "metric": "nullValues", "mustBe": 0, **base}
    if m := re.fullmatch(rf"missing_percent\((\w+)\)\s*{_OP}\s*{_NUM}", r):
        return m[1], {"type": "library", "metric": "nullValues", "unit": "percent", _MUST[m[2]]: _num(m[3]), **base}
    if m := re.fullmatch(r"duplicate_count\(([\w\s,]+)\)\s*=\s*0", r):
        cols = [c.strip() for c in m[1].split(",")]
        if len(cols) == 1:
            return cols[0], {"type": "library", "metric": "duplicateValues", "mustBe": 0, **base}
        key = ", ".join(cols)
        return None, {"type": "sql", "query": f"SELECT COUNT(*) FROM (SELECT {key} FROM {{model}} "
                                              f"GROUP BY {key} HAVING COUNT(*) > 1) d", "mustBe": 0, **base}
    if m := re.fullmatch(rf"(min|max)\((\w+)\)\s*{_OP}\s*{_NUM}", r):
        return None, {"type": "sql", "query": f"SELECT {m[1].upper()}({m[2]}) FROM {{model}}",
                      _MUST[m[3]]: _num(m[4]), **base}
    raise ValueError(f"no ODCS mapping for Soda rule {r!r}: add one to soda_to_odcs")


def place_quality(rules, props):
    """Attach each rule's check to its property (in place); return the table-level checks."""
    by_name = {p["name"]: p for p in props}
    table = []
    for rule in rules:
        col, check = soda_to_odcs(rule)
        if col is None:
            table.append(check)
        elif col in by_name:
            by_name[col].setdefault("quality", []).append(check)
        else:
            raise ValueError(f"Soda rule {rule!r} names column {col}, which the table does not have")
    return table


def trino_columns(catalog, schema, table):
    """[(name, physical_type)] for a Trino table, in ordinal order — or raise (fail closed)."""
    # nosec B608 — catalog/schema/table come from a git-reviewed contract's physicalName (a dev-run CLI arg),
    # not from untrusted input, and Trino's REST /v1/statement has no bind-parameter API to use instead.
    sql = (f"SELECT column_name, data_type FROM {catalog}.information_schema.columns "  # nosec B608
           f"WHERE table_schema='{schema}' AND table_name='{table}' ORDER BY ordinal_position")
    body = _post(f"{_TRINO}/v1/statement", sql.encode())
    rows = []
    while True:
        rows.extend(body.get("data") or [])
        nxt = body.get("nextUri")
        if not nxt:
            break
        nxt = _TRINO + re.sub(r"^[a-zA-Z]+://[^/]+", "", nxt)
        body = _get(nxt)
        if (body.get("stats") or {}).get("state") == "FAILED":
            raise RuntimeError(f"Trino query FAILED for {catalog}.{schema}.{table}")
    if not rows:
        raise RuntimeError(f"no columns found for {catalog}.{schema}.{table} (wrong table?)")
    return [(r[0], r[1]) for r in rows]


def _auth_header():
    user, password = os.environ.get("TRINO_USER"), os.environ.get("TRINO_PASSWORD")
    if not (user and password):
        raise RuntimeError("TRINO_PASSWORD is not set (or TRINO_USER): Trino takes a password only (B233); "
                           "run the generator in a pod with a Trino login")
    return "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()


def _ca_context():
    """A TLS context that verifies Trino's cert (and hostname) against the lab's mkcert CA."""
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2   # an explicit floor rather than the interpreter's default
    ctx.load_verify_locations(cafile=os.environ.get("TRINO_CA", "/etc/weyland-ca/rootCA.pem"))
    return ctx


def _post(url, data):
    req = urllib.request.Request(url, data=data, method="POST",
                                 headers={"Authorization": _auth_header(), "Content-Type": "text/plain"})
    with urllib.request.urlopen(req, timeout=60, context=_ca_context()) as r:  # nosec B310 — fixed TRINO_HTTP gateway (env-configured in-cluster host), no user-controlled URL
        return json.load(r)


def _get(url):
    req = urllib.request.Request(url, headers={"Authorization": _auth_header()})
    with urllib.request.urlopen(req, timeout=60, context=_ca_context()) as r:  # nosec B310 — nextUri stays on TRINO_HTTP (host re-pointed by the caller); no user-controlled URL
        return json.load(r)


def soda_rules(domain, table):
    """Raw Soda checks under `checks for <table>:` across the domain's soda files → quality-rule strings."""
    rules = []
    for name in (f"{domain}.yml", f"{domain}_silver.yml"):
        path = _DAGSTER / "soda" / "checks" / name
        if not path.exists():
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        grabbing = False
        for ln in lines:
            if re.match(rf"^checks for {re.escape(table)}:\s*$", ln):
                grabbing = True
                continue
            if grabbing:
                if re.match(r"^\S", ln):  # dedent to column 0 = next block
                    grabbing = False
                    continue
                m = re.match(r"^\s*-\s*(.+?)\s*$", ln)
                if m:
                    rules.append(re.sub(r"\s*#.*$", "", m.group(1)).strip())
    return rules


def dbt_descriptions(domain, table):
    """{column: description} + a model description for a mart, parsed loosely from dbt schema.yml."""
    path = _DAGSTER / "dbt" / "models" / "marts" / domain / "schema.yml"
    out, model_desc = {}, ""
    if not path.exists():
        return out, model_desc
    try:
        import yaml
        doc = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        for model in doc.get("models", []):
            if model.get("name") == table:
                model_desc = (model.get("description") or "").strip()
                for col in model.get("columns", []):
                    if col.get("name"):
                        out[col["name"]] = (col.get("description") or "").strip()
    except Exception:
        pass
    return out, model_desc


def build_contract(domain, product, physical, cid, layer, source):
    catalog, schema, table = physical.split(".", 2)
    cols = trino_columns(catalog, schema, table)
    descs, model_desc = dbt_descriptions(domain, table)
    rules = soda_rules(domain, table)

    props = []
    for name, ptype in cols:
        p = {"name": name, "logicalType": _logical(ptype), "physicalType": ptype}
        if descs.get(name):
            p["description"] = descs[name]
        props.append(p)

    table_quality = place_quality(rules or ["row_count > 0"], props)

    return {
        "apiVersion": "v3.1.0",
        "kind": "DataContract",
        "id": cid,
        "name": product,
        "version": "1.0.0",
        "status": "active",
        "domain": domain,
        "dataProduct": product,
        "tenant": "weyland",
        "description": {
            "purpose": model_desc or f"The {product} data product of the {domain} domain.",
            "usage": f"Query the {physical} table in Trino; see docs/demos/{domain}-domain.md for worked queries and the BI surfaces.",
        },
        "servers": [{"server": f"trino-{schema}", "type": "trino", "host": _TRINO_HOST, "port": _TRINO_PORT,
                     "catalog": catalog, "schema": schema}],
        "schema": [{"name": table, "physicalName": table, "properties": props, "quality": table_quality}],
        "slaProperties": [{"property": "frequency", "value": "on-demand"},
                          {"property": "retention", "value": "indefinite"}],
        "team": [{"role": "owner", "username": _OWNER}],
        "support": [{"channel": "runbook", "url": f"docs/demos/{domain}-domain.md"}],
        "customProperties": [{"property": "medallion_layer", "value": layer},
                             {"property": "source_system", "value": source}],
    }


def to_yaml(contract):
    import yaml
    return yaml.safe_dump(contract, sort_keys=False, default_flow_style=False, width=100, allow_unicode=True)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--domain", required=True)
    ap.add_argument("--product", required=True)
    ap.add_argument("--table", required=True, help="catalog.schema.table")
    ap.add_argument("--id", required=True)
    ap.add_argument("--layer", default="gold")
    ap.add_argument("--source", default="")
    ap.add_argument("--out")
    a = ap.parse_args(argv)
    contract = build_contract(a.domain, a.product, a.table, a.id, a.layer, a.source)
    text = ("# Generated by scripts/gen_odcs_contract.py from Trino + Soda + dbt substance (B157). "
            "Enrich the description prose by hand.\n" + to_yaml(contract))
    if a.out:
        out = pathlib.Path(a.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(text, encoding="utf-8")
        print(f"wrote {a.out}")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
