#!/usr/bin/env bash
# B273 (2026-12-20) — export the SealedSecrets controller's keys into <dest>, a folder the nightly restic backup covers
# (backup-paths.conf: ~/.local/share/weyland-escrow). Run by restic-backup.sh before every backup, so the keys get the
# same nightly, versioned copy as the rest of rogueone (MinIO on mother's USB disk, replicated to timberback), and a key
# the controller adds every 30 days is picked up the next night. Before this, nothing copied them off mother's
# datastore. The backup itself is encrypted with the restic password, which is kept in 1Password ("Restic Backups").
#
# Fail closed: a kubectl error, no keys, or a key without its private half exits 1 and leaves the last good export in
# place. Prints only the count, never key material. Restore: docs/runbooks/secrets.md.
set -euo pipefail

LABEL="sealedsecrets.bitnami.com/sealed-secrets-key"
dest="${1:-}"
[[ -n "$dest" ]] || { echo "usage: $0 <dest-dir>" >&2; exit 2; }

umask 077
mkdir -p "$dest"
tmp="$(mktemp "$dest/.export.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

if ! kubectl -n kube-system get secret -l "$LABEL" -o yaml >"$tmp" 2>"$tmp.err"; then
  echo "FAIL: kubectl could not read the sealing keys: $(head -c 300 "$tmp.err")" >&2
  rm -f "$tmp.err"; exit 1
fi
rm -f "$tmp.err"

keys="$(grep -c "$LABEL: active" "$tmp" || true)"
private="$(grep -c '^ *tls.key: ' "$tmp" || true)"
if [[ "$keys" -eq 0 ]]; then
  echo "FAIL: no sealing keys returned (an empty export is not a backup)" >&2; exit 1
fi
if [[ "$private" -ne "$keys" ]]; then
  echo "FAIL: $keys keys but $private private halves; not replacing the last good export" >&2; exit 1
fi

mv -f "$tmp" "$dest/sealed-secrets-key.backup.yaml"
trap - EXIT
echo "exported $keys sealing keys to $dest/sealed-secrets-key.backup.yaml"
