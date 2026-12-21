"""Did every committed SealedSecret come back as a Secret? (B273 / EMA-380, 2026-12-21)

The verdict of scripts/sealing-key-restore-rehearsal.sh. A SealedSecret counts as restored only when the controller
reports it Synced AND its Secret exists holding every key the sealed copy encrypts. It never sees a value: the
Secrets arrive as `<namespace>/<name> <key>,<key>,` lines.

    python3 verdict.py <sealedsecrets.json> <secret-keys.txt> <expected-count>

Exit 0 `verdict: OK`, 1 `verdict: FAIL` (each failure named), 2 NOT A PASS (no usable input).
"""
import json
import sys


def _no_verdict(why):
    print(f"NOT A PASS: {why}")
    sys.exit(2)


def _secret_keys(path):
    keys = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            ref, _, names = line.strip().partition(" ")
            if ref:
                keys[ref] = {k for k in names.split(",") if k}
    return keys


def _problem(item, secrets):
    md = item.get("metadata", {})
    ref = f"{md.get('namespace')}/{md.get('name')}"
    conds = item.get("status", {}).get("conditions", [])
    synced = next((c for c in conds if c.get("type") == "Synced"), None)
    if not synced or synced.get("status") != "True":
        why = (synced or {}).get("message", "no Synced condition")
        return ref, f"not synced ({why})"
    if ref not in secrets:
        return ref, "no Secret"
    missing = sorted(set(item.get("spec", {}).get("encryptedData", {})) - secrets[ref])
    if missing:
        return ref, f"missing key(s) {','.join(missing)}"
    return ref, None


def main(argv):
    if len(argv) != 3 or not argv[2].isdigit():
        print("usage: verdict.py <sealedsecrets.json> <secret-keys.txt> <expected-count>")
        sys.exit(2)
    try:
        with open(argv[0], encoding="utf-8") as fh:
            items = json.load(fh).get("items")
        secrets = _secret_keys(argv[1])
    except (OSError, ValueError, AttributeError) as exc:
        _no_verdict(f"could not read the rehearsal's objects ({exc.__class__.__name__})")
    if not items:
        _no_verdict("the rehearsal cluster holds no SealedSecrets")
    expected = int(argv[2])

    failures = [(ref, why) for ref, why in (_problem(i, secrets) for i in items) if why]
    if len(items) < expected:
        failures.append(("(count)", f"{len(items)} SealedSecret(s) in the cluster, {expected} committed in git"))
    for ref, why in failures:
        print(f"  {ref}: {why}")
    decrypted = len(items) - sum(1 for ref, _ in failures if ref != "(count)")
    word = "FAIL" if failures else "OK"
    print(f"verdict: {word} sealed={len(items)} decrypted={decrypted} expected={expected}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
