# IaC — Argo CD (GitOps) Runbook — weyland

GitOps CD for the weyland **k8s** layer: Argo CD reconciles cluster state from the public `weyland-lab` repo.
The deploy flow is now **edit → push to GitHub → Argo reconciles** (the rsync-to-mother loop is retired for
onboarded apps). UI at `argocd.weyland.lab`. ns `argocd`. Pairs with OpenTofu (which owns the non-k8s lanes —
Proxmox, SaaS). Part of the IaC track (B58).

---

## What it is
- Installed via helm (`argo/argo-cd`, chart 9.6.0). `configs.params.server.insecure: true` — Traefik
  terminates TLS, so the server runs HTTP internally (avoids Argo's own-TLS redirect loop). dex + notifications
  off (local admin; OIDC via Keycloak comes with the data mesh / B1). Values: `k8s/argocd/argocd-values.yaml`.
- **Pull-based** — Argo polls the repo (~3 min) + on manual refresh. **No inbound webhook needed → LAN-safe**
  (unlike Woodpecker push-CI; see [[lan-no-github-webhooks]]).
- **app-of-apps:** a root Application (`k8s/argocd/root-app.yaml`, **auto-sync, prune OFF**) watches
  `k8s/argocd/applications/` and creates one child Application per app. Adding an app = commit an Application
  there. Children carry **no resources-finalizer** → removing a child file never cascade-deletes a real app.

## The onboarding pattern (brownfield-safe)
1. Add an Application **observe-only** (no `syncPolicy.automated`) → it shows Healthy + **OutOfSync** and
   touches nothing.
2. Open **DIFF**. For a clean brownfield app the only diff is Argo adding `argocd.argoproj.io/tracking-id`
   (annotation-based tracking — lands on resource metadata, NOT the pod template → **sync does not restart pods**).
3. **Sync** = pure adoption (stamps ownership, goes green). Then flip to `automated: {selfHeal, prune}` once trusted.

## Apps onboarded (87)
- **Raw** (20, auto-sync): open-webui + subdir apps (`dagster`, `glitchtip`, `minio`, `mlflow`, `n8n`,
  `sonarqube`, `unleash`, `uptime-kuma`, `litellm`) + loose-file apps via include-globs (`postgres`, `qdrant`,
  `weaviate`, `neo4j`, `neodash`, `weyland-tool-server`, `apisix`) + raw-extras (`loki-rules`,
  `monitoring-extras`, `opencost-ingress`). Files: `applications/{subdir,loose}-apps.yaml`, `raw-extras.yaml`.
- **Helm** (19 as of 2026-11-08, multi-source — chart from helm repo + values from git via `$values`): `loki`, `alloy`,
  `tempo`, `kube-prometheus-stack`, `opencost`, `woodpecker`, `port-k8s-exporter`, `port-agent`, `opensearch`,
  `opensearch-dashboards`, `datahub-prerequisites`, `datahub`, `datahub-gms-secret`, `superset`, `lightdash`,
  `gatekeeper`, `jupyterhub`, `flink-operator`, `sealed-secrets`, `headlamp`. File: `applications/helm-apps.yaml`
  (`grep -E '^\s+name: ' …/helm-apps.yaml` lists them). `keda` and `keda-http-add-on` were removed when KEDA was
  retired (2026-08-22, [keda.md](keda.md)).
- **NOT onboarded (deliberate — still running, just not GitOps-tracked):** istio (istioctl), argocd (self),
  traefik/coredns/rbac (k3s system), code-quality (run-once Jobs). **headlamp onboarded 2026-09-28** (`headlamp` app
  in `helm-apps.yaml`: chart 0.42.0 + its Ingress and admin token), found outside Argo by the B198 placement
  inventory. (The `trino-noauth-proxy`, adopted as the `lightdash` app's third source the same day, was removed with
  B233 stage 3 on 2026-10-23: Trino authenticates every caller now.)

## Hard-won gotchas
- **Server-Side Apply for big CRDs.** kube-prometheus-stack `prometheuses`/`alertmanagers` (and, before KEDA's
  retirement, keda `scaledjobs`)
  CRDs exceed the 256 KB `last-applied-configuration` annotation under client-side apply →
  `metadata.annotations: Too long`. Fix = `syncPolicy.syncOptions: [ServerSideApply=true]` (SSA doesn't write
  that annotation). Set on **all** helm apps.
- **Helm→Argo adoption shows a bigger diff** than raw apps (Argo swaps Helm's `managed-by` metadata for its
  tracking) — expected; do helm syncs **deliberately, one at a time**, not all-at-once blind.
- **After adopting a Helm release, delete its release Secrets — never `helm uninstall`.** Argo takes over the objects
  but Helm's `sh.helm.release.v1.<name>.v*` Secrets stay behind, so `helm list` keeps showing a release Argo now owns.
  `helm uninstall` would DELETE the workload. Remove only the records (done for headlamp 2026-09-28):
  `kubectl -n <ns> delete secret -l owner=helm,name=<release>` — then confirm the app is still Synced + Healthy.
- **`releaseName` must match the LIVE helm release** or chart-templated names diverge → duplicates. The
  kube-prometheus-stack release is literally named **`monitoring`**, not `kube-prometheus-stack`.
- **Multi-source helm-with-git-values:** one source = the chart (`chart:` + `targetRevision:` = chart version),
  the other = the git repo with `ref: values`; the chart's `helm.valueFiles` reference `$values/<path-in-repo>`.
- **`server.insecure: true`** behind Traefik (TLS terminated at the ingress) — else redirect loops.
- **Config must be on GitHub**, not just local — Argo reads the repo head (a local-only file → "nothing to sync").

## Operate (CLI — programmatic; use this, NOT the UI)
Drive Argo with the `argocd` CLI on mother — never hand-patch the Application CRD with `kubectl patch` (the
`operation:null` / label-selector tricks silently no-op) and never fall back to UI click-paths.
- **Login** at the LAN NodePort `mother:30880` (`argocd-server-lan`, B135 — the public `argocd.weyland.lab` sits behind
  forward-auth and refuses a CLI login; the CLI context is named `mother:30880`):
  `argocd login mother:30880 --username admin --password "$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)" --plaintext --grpc-web` (`--plaintext`: 30880 serves plain HTTP; see [ship-images.md](ship-images.md))
- **Status / diff:** `argocd app get <app>` · `argocd app diff <app>`
- **Refresh (re-pull git head) + sync:** `argocd app sync <app>` (add `--prune` to remove orphans)
- **Unwedge a stuck sync** — symptom: SYNC STATUS sits on *"waiting for healthy state of …"* and a changed
  Secret/configmap shows **OutOfSync** but never applies, because a deployment that can't go healthy blocks the
  running operation, and `another operation is already in progress` rejects any new sync. Fix:
  `argocd app terminate-op <app>` then `argocd app sync <app> --replace --prune --force`.
  `terminate-op` clears the blocking operation; `--replace` **recreates** resources (so the deployment re-rolls
  against the new Secret checksum instead of a no-op patch). This is the canonical "remove the blocker FIRST"
  move — do NOT just re-sync on top of a wedged op.

## Argo's own config (Helm values) and the `store-park` account (B232, 2026-10-24)
Argo does not manage itself: it is the Helm release `argocd` (chart `argo-cd` 9.6.0), and
`k8s/argocd/argocd-values.yaml` is its source of truth (the live `argocd-cm` / `argocd-rbac-cm` matched the release
exactly on 2026-10-24). Apply a values change with the same chart version, never a newer one by accident. It restarts
`argocd-server`, `argocd-repo-server` and `argocd-application-controller` (their `checksum/cm` changes) and re-runs the
chart's `redis-secret-init` hook; Argo is unavailable for about a minute and the apps are not touched:

[rogueone]
```
helm upgrade argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 9.6.0 -n argocd -f /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/argocd/argocd-values.yaml
```

**The `store-park` account** is an API-token-only local account (no UI login) whose RBAC allows `get` and `sync` on
the `data-mesh` and `superset` apps and nothing else. `scripts/store-park.sh up|down` syncs with its token when the
owner's CLI session has expired, so the ADMIN password is never sent over the plain-HTTP CLI port (security review,
2026-10-24). The owner generates the token straight into the gitignored `scripts/.env` (it is never printed; needs a live
admin CLI session; valid one year):

[rogueone]
```
printf 'ARGOCD_STORE_PARK_TOKEN=%s\n' "$(argocd account generate-token --account store-park --expires-in 8760h --grpc-web)" >> /home/edwardmangini/IdeaProjects/weyland/scripts/.env
```
**Verified 2026-10-24** (Helm revision 2; `argocd account can-i` with the token, never printed): `get` and `sync` on
`default/data-mesh` and `default/superset` yes; `sync` on `weyland-root`, `get` on `trino`, `delete` / `update` on
`data-mesh`, `create` of an app and `update accounts` all no. A real `app sync data-mesh --async` with it returned 0,
and Argo recorded the operation as `initiatedBy: store-park` (so every sync it makes is attributable). `argocd app get`
with it is refused (that call also needs `projects, get`); `store-park.sh` never calls it, so the RBAC stays at two verbs.
Rotate by running it again: the script reads the LAST `ARGOCD_STORE_PARK_TOKEN` line. List or revoke tokens with
`argocd account get --account store-park` and `argocd account delete-token --account store-park <id>`. An expired or
revoked token only costs speed: `up`/`down` print one `argo:` line and wait out Argo's ~3 min poll.

## Cluster bootstrap audit and the `bootstrap-audit` account (B273, 2026-12-14)

A rebuild from git brings back what Argo deploys. [cluster-bootstrap.md](../cluster-bootstrap.md) lists everything
else on the cluster and how it comes back (k3s, the SealedSecrets key, Argo itself, Istio, the hand-made Secrets).
`scripts/check-cluster-bootstrap.py` keeps that list true. It FAILs on:
- any live object that is not Argo-tracked, owned, generated, or listed;
- a listed `installed` object whose runbook does not name it;
- a listed object that is gone.

CI runs it on every pipeline (step `cluster-bootstrap` in `.woodpecker/platform.yml`).

Its sources hold no Secret values: Prometheus (kube-state-metrics: names, namespaces, owners) and Argo's
`/api/v1/applications`. It reads Argo with the **`bootstrap-audit`** account, which is API-token only (no UI login)
and whose RBAC is `applications, get` on every app, nothing else. The account is in `argocd-values.yaml`, so apply the
values with the `helm upgrade` above. Then generate its token straight into `scripts/.env` (never printed; valid one
year). It needs a live admin CLI session first: run the `argocd login mother:30880 ...` command under "What it is"
(`generate-token` fails without one, 2026-12-15):

[rogueone]
```
printf 'ARGOCD_AUDIT_TOKEN=%s\n' "$(argocd account generate-token --account bootstrap-audit --expires-in 8760h --grpc-web)" >> /home/edwardmangini/IdeaProjects/weyland/scripts/.env
```

Then give CI the same token as the Woodpecker secret `argocd_audit_token`:

[rogueone]
```
cd /home/edwardmangini/IdeaProjects/weyland && set -a && . scripts/.env && set +a && woodpecker-cli repo secret add --repository edtbl76/weyland-lab --name argocd_audit_token --value "$ARGOCD_AUDIT_TOKEN" --event push --event cron --event manual
```

Run it on demand from rogueone (the LAN NodePorts of Prometheus and Argo):

[rogueone]
```
cd /home/edwardmangini/IdeaProjects/weyland && set -a && . scripts/.env && set +a && python3 scripts/check-cluster-bootstrap.py --prometheus http://192.168.1.243:30909 --argocd http://192.168.1.243:30880 --list docs/cluster-bootstrap.md
```

`OK` prints the counts (2026-12-14: 1,004 objects; 582 tracked, 116 owned, 219 generated, 84 installed, 3 orphan).
On `FAIL`, each unexplained object is named: adopt it into Argo, or add its row with a runbook step. `NOT A PASS`
(exit 2) means a source did not answer, and that is never a pass. Rotate the token with `generate-token` again and
`repo secret update` with the same arguments.

## Cluster rebuild rehearsal — does git alone rebuild every app? (B273, 2026-12-14)

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/cluster-rebuild-rehearsal.sh
```

A throwaway kind cluster on rogueone runs the pinned node image `kindest/node:v1.35.8` (mother's Kubernetes minor
version), with its own kubeconfig. Steps:
1. Argo is installed exactly as above (chart 9.6.0, `argocd-values.yaml`), plus
   `scripts/lib/cluster-rebuild-rehearsal/readonly-controller.yaml`. Its controller may read and diff everything, and
   create nothing but Applications: every app renders from git, every sync is refused (`SyncError`), and nothing is
   deployed.
2. `root-app.yaml` from git creates every child app.
3. `compare.py` checks the result against live's Applications. Live is only read, with your kubeconfig.

It passes when every live app is there, each was compared without an error, and each renders exactly live's resource
list. Two things are not compared, because a render-only Argo cannot show them:
- Helm hooks, which appear only after a sync runs them. The bootstrap audit above covers them instead.
- The namespace of a cluster-scoped kind whose CRD the kind cluster lacks.

`--break` points the root app at a path that does not exist, and the run must FAIL. The kind cluster is deleted on
every exit. If one is left over, the next run refuses: `kind delete cluster --name weyland-rebuild-rehearsal`. kind
is v0.33.0 in `~/.local/bin` (owner-approved 2026-12-15, checked against the release's sha256).

**What the first run found (2026-12-14):**
- **84 of 87 apps** matched at once.
- **The other 3 differed only by hooks and a cluster-scoped kind**, which led to the two rules above.
- **`datahub-auth-secrets` would be missing after a rebuild.** Live Argo lists it only as an old hook, and current git
  does not render it, so it is now an `installed` row with its step in [datahub.md](datahub.md). The bootstrap audit
  no longer counts hooks as tracked, so it catches this kind of leftover.

## Operate (other)
- Admin password: `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`
- Onboard: drop an Application in `k8s/argocd/applications/`, push → `weyland-root` creates it (`argocd app get weyland-root --refresh` to pull now).
- Pin chart versions to deployed (`helm list -A`) when writing a helm Application.

## Pointers
- `k8s/argocd/` (values, ingress, root-app, applications/) · UI `argocd.weyland.lab`
- Sibling lanes: Woodpecker CI ([runbooks/woodpecker.md](woodpecker.md)) — CI→CD handoff via git is **B57**;
  OpenTofu (Proxmox + SaaS) is the other IaC lane (B58).
