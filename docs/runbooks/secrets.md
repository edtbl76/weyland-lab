# Secrets management — SealedSecrets (B69)

As of **B69 Wave 2**, the cluster's imperative secrets are **GitOps-managed via Bitnami SealedSecrets**. The **57**
credentials we created by hand (`kubectl create secret …` — 53 in the B69 Wave 2 batch + the `kiali` signing-key (B89)
+ `ranger-admin-secret` (B92) + `datamesh-store-creds` (SEC-1) + `cron-freshness-woodpecker` (B135)
+ `port-pr-reconcile-creds` (B144) + `weyland-cluster-port-k8s-exporter` (B145 — the k8s exporter's own
creds, created by a hand-run `helm install` and never sealed)) are now **sealed
into the public repo** and restored by
Argo — closing the "reproducible-from-git / secrets-restorable" gap. Encrypted `SealedSecret` CRs are safe in a
public repo: **only this cluster's controller private key can decrypt them.**

For *what each secret holds* and how to regenerate individual values, see [data-mesh-secrets.md](data-mesh-secrets.md)
(the shapes/regeneration table). This page is the **mechanism**: how sealing, restore, rotation, and escrow work.

## How it works

```
kubectl get secret <name> -o yaml ──kubeseal──▶ SealedSecret CR (encrypted) ──git push──▶ Argo (sealed-secrets-manifests)
                                                                                                    │ apply
                                                                    controller (kube-system) ◀──────┘
                                                                                    │ decrypt with private key
                                                                                    ▼
                                                                    real Secret (adopted, ownerRef=SealedSecret)
```

- **Controller**: `kube-system/sealed-secrets-controller` (chart `sealed-secrets` 2.19.1 / controller v0.37.0),
  installed by the `sealed-secrets` Helm Application (`k8s/argocd/applications/helm-apps.yaml`, B69 Wave 2). Watches all namespaces.
- **Sealed CRs**: `k8s/sealed-secrets/sealed/<ns>__<name>.yaml`, applied by the `sealed-secrets-manifests` Argo app
  (`prune:false` — it never auto-deletes a live Secret). Argo shows this app `Progressing` (no health check exists
  for the CRD) — that's normal; the `ownerReferences[0].kind: SealedSecret` on each live Secret is the real proof.
- **Sealer**: `scripts/seal-secrets.sh` holds the **explicit allow-list** — the single source of truth for what is
  sealed. Adoption of a pre-existing secret works because the script annotates it `sealedsecrets.bitnami.com/managed: "true"`
  before sealing, so the controller takes it over in place (identical value → no disruption).

## What is and isn't sealed

**Sealed (73):** every credential we created imperatively — nothing else recreates them, so they must be in git.
The authoritative list is the `SECRETS=(…)` array in `scripts/seal-secrets.sh` — this count trails it, so when the
two disagree the array wins (it read 53 here against 54 in the array before B135 added the 55th, and 55 against 68
when B194 added `weyland/linear-backup-secret`, the 69th, on 2026-09-26; B174 added `weyland/typesafe-api`, the 70th, on 2026-10-07; B202 added `weyland/bifrost-setup-token`, the 71st, on 2026-10-08; the count then read 71 against 72 in the array until B195 added `monitoring/linear-intake`, the 73rd, on 2026-10-20).

**Deliberately NOT sealed** (do not add these):
- **Chart/operator-generated** secrets — their chart/operator recreates them on install, so they're already
  reproducible: `datahub-{gms,auth,encryption,secret}`, `superset-{config,env}`, `lightdash{,-secret}`,
  jupyterhub `hub`, `prerequisites-kafka-*`, all prometheus-operator `alertmanager-*`/`prometheus-*`,
  `monitoring-kube-prometheus-admission`, `gatekeeper-webhook-server-cert` (the last two are rotating webhook certs
  — pinning them would break rotation).
- **TLS/CA** (`weyland-wildcard-tls`, `weyland-mkcert-ca`) — mkcert-regenerable, replicated across namespaces, and
  they expire. Regenerate from the mkcert CA on a rebuild instead.

### Getting a credential OUT of a chart-generated secret (the `extraEnvRaw` pattern)

A chart-generated secret is reproducible precisely because the chart templates it **from your values file** — so the
plaintext lives in git even though the secret itself isn't sealed. You cannot fix that by editing the secret: it is
Helm-owned (`heritage=Helm`) and Argo reverts hand-added keys on the next sync.

Override it at the **container** level instead. An explicit `env:` entry always outranks the same name arriving via
`envFrom:` — a Kubernetes precedence rule, not an ordering coincidence — so the chart's key becomes inert:

1. Dump the live pod spec first and confirm where the value actually comes from, for **every** consumer (web pods,
   workers, and any init/migration Job — they frequently differ):
   `kubectl -n <ns> get deploy,job -o jsonpath='{range .items[*]}{.kind}/{.metadata.name}{"\n"}{range .spec.template.spec.containers[*]}  {.name} env={.env[*].name} envFrom={.envFrom[*].secretRef.name}{"\n"}{end}{end}'`
2. Seal the **live** value straight out of the existing secret — byte-identical, no rotation, no paste-mangling:
   `kubectl -n <ns> create secret generic <new> --from-literal=KEY="$(kubectl -n <ns> get secret <chart-secret> -o jsonpath='{.data.KEY}' | base64 -d)" --dry-run=client -o yaml | kubeseal --format yaml > <ns>__<new>.yaml`
3. Add the chart's raw-env hook (`extraEnvRaw`, or `envFromSecrets`/`extraSecretEnv` depending on chart) pointing at
   the sealed secret, and check the chart source that the hook renders in **all** relevant templates.
4. Replace the values field with an inert placeholder and comment *why* it's inert.

Live example: superset `connections.db_pass` → `superset-db-pass` SealedSecret (SEC-1/EMA-84). Immutable Jobs may need
a one-time delete, though Argo often recreates them itself. Verify against something that truly exercises the cred —
for superset that's the `superset-init-db` migration Job succeeding, **not** `/health`, which never touches Postgres.

## ⚠️ The controller key is a bricking key — it is backed up every night

The controller auto-generated a private key on first start (Secret labelled
`sealedsecrets.bitnami.com/sealed-secrets-key` in kube-system). **Every committed SealedSecret can only be decrypted
by this key.** If it's lost and a fresh controller generates a new one, all 53 committed CRs become undecryptable and
the sealed values are gone.

The key also renews itself: the controller adds a new sealing key every 30 days (its default) and seals with the
newest, keeping the old ones to decrypt. On 2026-12-20 there were 6 (`sealed-secrets-key*`, the first 2026-07-17).

**How it is backed up (B273, 2026-12-20).** Every night the rogueone backup (`restic-backup.sh`, [backups.md](backups.md))
first runs `nodes/rogueone/backup/export-sealing-keys.sh`, which exports every key (it selects by label, so a new key
is picked up the next night) into `~/.local/share/weyland-escrow/sealed-secrets-key.backup.yaml` (mode 600), a path
in `backup-paths.conf`. That snapshot lands in MinIO on mother's USB disk and is replicated to timberback. A failed
export (kubectl error, no keys, a key without its private half) keeps the last good file and fails the run, so the
backup's Uptime Kuma heartbeat goes down. Tests: `scripts/tests/export-sealing-keys.bats`.

The snapshot is encrypted with the restic password, which is kept in 1Password (vault Weyland, item "Restic
Backups"; proven to open the repository 2026-12-20). That password is the one secret that must live outside the lab.

**Correction (2026-12-20).** This page said from 2026-07-17 that the key "was escrowed at install". No copy was ever
made: an audit of every backup path found the keys only in the cluster's datastore on mother, and the owner confirmed
nothing was saved elsewhere. Until 2026-12-20 a lost mother would have lost every sealed value.

Check the newest backup holds as many keys as live (both numbers must match):

```
kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key --no-headers | wc -l
```
```
bash -c 'set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && restic dump latest /home/edwardmangini/.local/share/weyland-escrow/sealed-secrets-key.backup.yaml | grep -c "sealedsecrets.bitnami.com/sealed-secrets-key: active"'
```

### Defense in depth: the 3 truly-bricking values

Three sealed secrets brick their app *and* can't be regenerated if both the live secret and the controller key are
ever lost at once. This page has advised keeping their decoded values off-cluster too; whether that was done is
**not verified** (2026-12-20). With the controller keys in the nightly backup, the sealed copies in git restore them:

- `weyland/glitchtip-secret` → Django `SECRET_KEY` (invalidates all sessions/tokens if changed)
- `data-mesh/lakefs-secret` → `encrypt-key` (`LAKEFS_AUTH_ENCRYPT_SECRET_KEY`) — decrypts lakeFS's stored creds in Postgres
- `n8n/n8n-secret` → `N8N_ENCRYPTION_KEY` — decrypts stored n8n workflow credentials

## Restore on a fresh cluster

1. Install the controller (Argo syncs the `sealed-secrets` app). Restore the keys file from the newest rogueone
   backup (`restic restore latest --include /home/edwardmangini/.local/share/weyland-escrow --target /`, password
   from 1Password "Restic Backups"), then apply it and restart so the controller adopts the keys instead of
   generating a new one:
   ```
   kubectl -n kube-system apply -f /home/edwardmangini/.local/share/weyland-escrow/sealed-secrets-key.backup.yaml
   kubectl -n kube-system rollout restart deploy/sealed-secrets-controller
   ```
2. Argo applies `sealed-secrets-manifests` (and `weyland-operator`, which holds one more) → the controller decrypts
   all 104 committed SealedSecrets → live Secrets reappear.

**Rehearse it** (B273, 2026-12-21; no live writes): restores the keys from the newest rogueone snapshot into a
throwaway kind cluster, follows step 1 exactly, and checks every committed SealedSecret decrypts. About 2 minutes;
`--break` skips the keys and must FAIL. Last run 2026-12-21: `REHEARSAL OK app=sealed-secrets keys=6 sealed=104 decrypted=104`.
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/sealing-key-restore-rehearsal.sh
```
3. Regenerate the *unsealed* classes: TLS/CA from mkcert; chart-generated secrets come back with their charts.

## Rotate / re-seal a secret

> ⚠ **YOU CANNOT FIX A SEALED SECRET IN THE CLUSTER. Updating the live Secret does not stick.**
> `sealed-secrets-manifests` runs `selfHeal: true`, so Argo re-applies the sealed CR **from git** and the
> controller rewrites the Secret back to the sealed value within minutes. Observed end to end on
> 2026-08-25 (B147) — every intermediate step reported success:
>
> ```
> kubectl apply (real creds)        -> clientId len 32, HTTP 200   ✅
> kubeseal -> new CR -> apply       -> HTTP 200                    ✅
> rollout restart the consumer      -> ~90 s
> kubectl get secret                -> clientId len 7, "YOUR_ID"   ❌ reverted
> ```
>
> The revert arrives on Argo's sync interval, so a verify **immediately after** the change passes and the
> real state comes back a few minutes later. Same family as the `argocd app rollback` trap.

**The sequence that works.** Order matters: `secretKeyRef` injects env vars at pod start, so the restart
must come AFTER the sync, not before.

```
# 1. update the live Secret (so kubeseal has something to read)
kubectl -n <ns> create secret generic <name> --from-literal=<k>=<newval> --dry-run=client -o yaml | kubectl -n <ns> apply -f -

# 2-3. annotate + seal ONE secret into the repo (the two commands seal-secrets.sh runs per entry)
kubectl -n <ns> annotate secret <name> sealedsecrets.bitnami.com/managed=true --overwrite
kubectl -n <ns> get secret <name> -o yaml | kubeseal --format yaml > nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/<ns>__<name>.yaml

# 4. COMMIT + PUSH — without this the next Argo sync undoes everything above
# 5. wait for the app to report Synced on the new revision, THEN restart the consumer
kubectl -n <ns> rollout restart deploy/<consumer>
```

**Seal only the ONE secret you changed**, not `--seal` across the whole allow-list: each seal produces
fresh ciphertext, so a full run rewrites all 69 CRs and buries the real change in the diff.

**Verify by decoding the STORED value and authenticating with it** — never by `DATA n`. See the guard below.

## The placeholder guard (B147)

```
bash scripts/check-secret-placeholders.sh          # assert
bash scripts/check-secret-placeholders.sh --list   # per-key verdicts + accepted exceptions
```

**Why it exists.** `weyland/port-creds` held the literal strings `YOUR_ID` / `YOUR_SECRET` for **63 days**.
Sealed ✅, committed ✅, Argo-applied ✅, `DATA 2` ✅, mounted by a running pod ✅ — and it authenticated to
nothing, so the B62 AI-Dev Usage pipeline never wrote a single entity. Pillar 6 asks whether secrets are
**restorable**, and the honest answer was yes: a full restore faithfully reproduced a 401. A placeholder
and a real credential are byte-indistinguishable from outside; only decoding and looking finds it.

It reads the allow-list **out of** `seal-secrets.sh` rather than duplicating it, decodes every value, and
fails on placeholder vocabulary or an empty value. It fails closed on an unparseable allow-list, an
unreadable Secret, or a secret that is allow-listed but absent from the cluster.

**Not in CI, deliberately.** It must read Secrets, and step pods run as `woodpecker:default` which cannot
(`kubectl auth can-i get secrets -n weyland` → no). Wiring it in means granting CI cluster-wide secret read
to run a lint — a permanent broad privilege for a periodic check. Run it at DoD time and after any secret
change. The durable form is a CronJob with a scoped SA alongside the `pr-lifecycle` watchdogs.

**The false-positive problem is the hard half.** A guard that cries wolf on a legitimate secret gets muted,
and a muted guard is worth nothing. The discriminator: a credential is a **short, single-line** token;
config is long or multi-line. `data-mesh/clickhouse-users` holds an XML document beginning `<clickhouse>`
and was flagged by the first version's `<[a-z-]+>` pattern. Accepted exceptions live in the `ACCEPTED`
array with the condition that justifies each one — same posture as `check-pip-audit-ignores.sh`.

**It found a second problem on its first live run.** An empty `password` in `data-mesh/trino-metrics-auth`
is legitimate (Trino's metrics endpoint ignores it, `k8s/data-mesh/trino.yaml:154`) — but verifying that
claim revealed Trino exports **no metrics to Prometheus at all**, with a 59-day-old ServiceMonitor. Filed
as **B148**.

## Add a NEW secret to the sealed set

Create it imperatively, add its `ns/name` to the `SECRETS=(…)` allow-list in `scripts/seal-secrets.sh`, then
`--seal` → rsync → push. It'll be adopted on the next Argo sync.

## Linear intake email — `monitoring/linear-intake` (B195)

The Linear team's **create-issues-by-email** address (Linear → team settings → General → Create issues by email). It
is a **capability address**: anyone who has it can file issues with no authentication, and this repo is public. So it
lives in the gitignored `scripts/.env` as `LINEAR_INTAKE_EMAIL` and nowhere else in the tree, and its cluster copy is
sealed. No consumer reads it yet; it is the alert → Linear fallback B184 will wire in (out of scope here).

Create and seal (the owner runs these: a credential write). Step 1 refuses an empty value:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ -n "${LINEAR_INTAKE_EMAIL:-}" ] && kubectl -n monitoring create secret generic linear-intake --from-literal=LINEAR_INTAKE_EMAIL="$LINEAR_INTAKE_EMAIL" --dry-run=client -o yaml | kubectl -n monitoring apply -f -
```
[rogueone]
```
kubectl -n monitoring annotate secret linear-intake sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n monitoring get secret linear-intake -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/monitoring__linear-intake.yaml
```
Verify the STORED value equals `.env` (not `DATA 1`; an empty or truncated value is accepted silently), and that the
address appears nowhere in the tree. Neither command prints the value:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ "$(kubectl -n monitoring get secret linear-intake -o jsonpath='{.data.LINEAR_INTAKE_EMAIL}')" = "$(printf %s "$LINEAR_INTAKE_EMAIL" | base64 -w0)" ] && echo "stored value matches .env" || echo "MISMATCH"; grep -rlF --exclude=.env -- "$LINEAR_INTAKE_EMAIL" /home/edwardmangini/IdeaProjects/weyland || echo "address not in the tree"
```
Then commit the sealed file only. Once Argo shows the `sealed-secrets-manifests` app Synced, the live Secret's
`ownerReferences[0].kind` is `SealedSecret`.

**Rotate** (the address leaked, or someone files spam): in Linear's team settings, regenerate the create-by-email
address (the old one stops working). Put the new value in `scripts/.env`, re-run the three commands above, and commit
the re-sealed `monitoring__linear-intake.yaml`. Then update whatever B184 wired to send there.

**Rebuild (DR):** the sealed copy restores with the controller key like every other sealed secret (§ Restore on a
fresh cluster). If the controller key AND `scripts/.env` are both lost, nothing is lost that matters: the address is
reproducible by regenerating it in Linear (the Rotate steps above). Treat a screenshot or paste of the address as a
leak and rotate.

## Slack webhooks — `monitoring/slack-webhooks` (B184)

The `weyland` Slack app's incoming-webhook URLs, one per channel. Each is a **capability URL**: anyone holding it can
post into that channel. They live in the gitignored `scripts/.env` as `SLACK_WEBHOOK_ALERTS` / `SLACK_WEBHOOK_DEPLOYS`
/ `SLACK_WEBHOOK_ERRORS`; the cluster copy of the `#alerts` one is sealed, and Alertmanager reads it from a file
(`api_url_file`), so it never appears in config. Channel map and routing: [slack.md](slack.md).

Create and seal (the owner runs these: a credential write). **Run them BEFORE pushing a values change that mounts the
secret**: the operator cannot start Alertmanager while a listed secret is missing. Step 1 refuses an empty value:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ -n "${SLACK_WEBHOOK_ALERTS:-}" ] && kubectl -n monitoring create secret generic slack-webhooks --from-literal=alerts="$SLACK_WEBHOOK_ALERTS" --dry-run=client -o yaml | kubectl -n monitoring apply -f -
```
[rogueone]
```
kubectl -n monitoring annotate secret slack-webhooks sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n monitoring get secret slack-webhooks -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/monitoring__slack-webhooks.yaml
```
Verify the stored value equals `.env`, and that the URL appears nowhere in the tree. Neither command prints it:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ "$(kubectl -n monitoring get secret slack-webhooks -o jsonpath='{.data.alerts}')" = "$(printf %s "$SLACK_WEBHOOK_ALERTS" | base64 -w0)" ] && echo "stored value matches .env" || echo "MISMATCH"; grep -rlF --exclude=.env -- "$SLACK_WEBHOOK_ALERTS" /home/edwardmangini/IdeaProjects/weyland || echo "URL not in the tree"
```

**`#deploys` — `argocd/argocd-notifications-secret`** (key `slack-webhook-deploys`), read by Argo CD's notifications
controller as `$slack-webhook-deploys`. Same steps, its own names. Create it **before** the `helm upgrade` that enables
notifications (the chart's `notifications.secret.create` is `false`, so nothing else makes it):

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ -n "${SLACK_WEBHOOK_DEPLOYS:-}" ] && kubectl -n argocd create secret generic argocd-notifications-secret --from-literal=slack-webhook-deploys="$SLACK_WEBHOOK_DEPLOYS" --dry-run=client -o yaml | kubectl -n argocd apply -f -
```
[rogueone]
```
kubectl -n argocd annotate secret argocd-notifications-secret sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n argocd get secret argocd-notifications-secret -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/argocd__argocd-notifications-secret.yaml
```
[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ "$(kubectl -n argocd get secret argocd-notifications-secret -o jsonpath='{.data.slack-webhook-deploys}')" = "$(printf %s "$SLACK_WEBHOOK_DEPLOYS" | base64 -w0)" ] && echo "stored value matches .env" || echo "MISMATCH"; grep -rlF --exclude=.env -- "$SLACK_WEBHOOK_DEPLOYS" /home/edwardmangini/IdeaProjects/weyland || echo "URL not in the tree"
```

**`#linear-updates` — `weyland/linear-digest-slack`** (key `webhook`, B237): the incoming webhook the weekly Linear
digest posts through, `SLACK_WEBHOOK_LINEAR_UPDATES` in `scripts/.env`, read by the Dagster user-code pod as an env var
(`optional: true`, so a missing Secret fails only the digest run). Same steps, its own names; order does not matter:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ -n "${SLACK_WEBHOOK_LINEAR_UPDATES:-}" ] && kubectl -n weyland create secret generic linear-digest-slack --from-literal=webhook="$SLACK_WEBHOOK_LINEAR_UPDATES" --dry-run=client -o yaml | kubectl -n weyland apply -f -
```
[rogueone]
```
kubectl -n weyland annotate secret linear-digest-slack sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n weyland get secret linear-digest-slack -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/weyland__linear-digest-slack.yaml
```
[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ "$(kubectl -n weyland get secret linear-digest-slack -o jsonpath='{.data.webhook}')" = "$(printf %s "$SLACK_WEBHOOK_LINEAR_UPDATES" | base64 -w0)" ] && echo "stored value matches .env" || echo "MISMATCH"; grep -rlF --exclude=.env -- "$SLACK_WEBHOOK_LINEAR_UPDATES" /home/edwardmangini/IdeaProjects/weyland || echo "URL not in the tree"
```
Created, sealed and verified 2026-11-07.

**On-call — `monitoring/grafana-irm`** (key `url`, B184 phase 2): the Grafana Cloud IRM Alertmanager integration URL,
`GRAFANA_IRM_AM_URL` in `scripts/.env`. Anyone holding it can page the on-call. Alertmanager reads it from a file
(`url_file`). Create it **before** the values change that mounts it syncs:

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ -n "${GRAFANA_IRM_AM_URL:-}" ] && kubectl -n monitoring create secret generic grafana-irm --from-literal=url="$GRAFANA_IRM_AM_URL" --dry-run=client -o yaml | kubectl -n monitoring apply -f -
```
[rogueone]
```
kubectl -n monitoring annotate secret grafana-irm sealedsecrets.bitnami.com/managed=true --overwrite && kubectl -n monitoring get secret grafana-irm -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/monitoring__grafana-irm.yaml
```
[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && [ "$(kubectl -n monitoring get secret grafana-irm -o jsonpath='{.data.url}')" = "$(printf %s "$GRAFANA_IRM_AM_URL" | base64 -w0)" ] && echo "stored value matches .env" || echo "MISMATCH"; grep -rlF --exclude=.env -- "$GRAFANA_IRM_AM_URL" /home/edwardmangini/IdeaProjects/weyland || echo "URL not in the tree"
```
Rotate: in IRM, regenerate the integration's URL (or delete and recreate the integration), update `.env`, re-run the
three commands, commit. Then prove it with the test page in [on-call.md](on-call.md).

**Testing a notifications change leaks the URL if done naively.** `argocd admin notifications template notify`
prints the full outgoing request, URL included (found 2026-11-05: the `#deploys` URL reached a session transcript;
the owner declined rotation, since the blast radius is posting into `#deploys`). `trigger get` / `template get` /
`trigger run` are safe; filter a real send to its status line ([slack.md](slack.md) § Argo CD).

**Rotate** (a URL leaked, or a channel gets spam): in the Slack app's **Incoming Webhooks** page, remove that webhook
and add a new one for the same channel. Put the new URL in `scripts/.env`, re-run the three commands above, commit the
re-sealed file. Then prove the new URL is in use with the live test in [slack.md](slack.md) § Test (a rotation is not
done until a message arrives through it).

**Rebuild (DR):** restores with the controller key like every other sealed secret. If both the key and `scripts/.env`
are lost, regenerate the webhooks in the Slack app (nothing else depends on the old URLs).
