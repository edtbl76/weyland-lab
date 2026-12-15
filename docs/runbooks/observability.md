# B5 — Observability (kube-prometheus-stack) — Deploy & Validate

Prometheus + Grafana + Alertmanager + node-exporter + kube-state-metrics via the
`kube-prometheus-stack` Helm chart, in the `monitoring` namespace. Grafana fronted by
Traefik TLS at `grafana.weyland.lab`. Values: `k8s/monitoring/kube-prometheus-stack-values.yaml`.

Commands on mother unless noted.

## Phase 1 — stack up + Grafana on TLS + cluster dashboards

### 1. Helm repo + namespace
```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update prometheus-community
kubectl create namespace monitoring
```

### 2. Secrets in the monitoring namespace (NOT committed)
```bash
# Grafana admin login (pick a real password)
kubectl create secret generic grafana-admin -n monitoring \
  --from-literal=admin-user=admin \
  --from-literal=admin-password='CHANGE-ME-strong-pw'

# wildcard TLS cert for the Grafana Ingress (from ~/certs, same cert as other UIs)
cd ~/certs
kubectl create secret tls weyland-wildcard-tls -n monitoring \
  --cert=weyland-wildcard.pem --key=weyland-wildcard-key.pem
```

### 3. Install the stack
```bash
# from repo box: sync values
rsync -a nodes/mother/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml \
  emangini@mother:~/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml
# on mother: release name "monitoring" (-> service monitoring-grafana)
helm install monitoring prometheus-community/kube-prometheus-stack \
  -n monitoring -f ~/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml
kubectl rollout status deploy/monitoring-grafana -n monitoring
kubectl get pods -n monitoring
```

### 4. Grafana Ingress + DNS
```bash
# from repo box:
rsync -a nodes/mother/lab/weyland-platform/k8s/monitoring/grafana-ingress.yaml \
  emangini@mother:~/lab/weyland-platform/k8s/monitoring/grafana-ingress.yaml
# on mother:
kubectl apply -f ~/lab/weyland-platform/k8s/monitoring/grafana-ingress.yaml
kubectl get ingress -n monitoring
# on rogueone: add the host to /etc/hosts (leading \n avoids gluing onto a last line
# that lacks a trailing newline; verify with getent, NOT dig)
printf '\n192.168.1.243  grafana.weyland.lab\n' | sudo tee -a /etc/hosts
getent hosts grafana.weyland.lab   # expect: 192.168.1.243  grafana.weyland.lab
```

### 5. Validate (from rogueone)
```bash
curl -sI https://grafana.weyland.lab        # expect HTTP/2 200/302, trusted cert
```
Open `https://grafana.weyland.lab`, log in (grafana-admin secret), confirm the
out-of-box dashboards have data: **Kubernetes / Compute Resources / Cluster**, **Node
Exporter / Nodes**, etc. Check `Status > Targets` in Prometheus (`http://192.168.1.243:30909`, the `prometheus-lan` NodePort) shows the stack targets UP.

---

## Phase 2a — alert routing → Telegram (native) ✅ (2026-06-13)

**Native Alertmanager → Telegram** — chosen over Alertmanager→n8n→Telegram to keep dependencies
minimal in the failure-detection path (n8n stays standby for actions/orchestration, not delivery).
Config lives in the values file (`alertmanager.config` + `alertmanagerSpec.secrets`); the bot token
lives ONLY in a Secret (`bot_token_file`), so the values file is committable.

### 1. Bot + token Secret (NOT committed)
Bot: **Weyland Alerts** / `@weyland_alerts_bot` (via @BotFather). Chat ID: message the bot once, then
`curl -s "https://api.telegram.org/bot<TOKEN>/getUpdates" | jq '.result[].message.chat.id'`.
```
kubectl create secret generic weyland-alerts-telegram -n monitoring --from-literal=bot-token='<BOT_TOKEN>'
```

### 2. Config (in the values file)
`alertmanager.config`: route → `telegram` receiver (with `Watchdog` → `null` so the always-firing
liveness alert never notifies); `telegram_configs` uses
`bot_token_file: /etc/alertmanager/secrets/weyland-alerts-telegram/bot-token` + `chat_id` +
`send_resolved`. `alertmanagerSpec.secrets: [weyland-alerts-telegram]` makes the operator mount it.

### 3. Apply — version-pinned upgrade (never bump the chart unintentionally)
```
helm list -n monitoring
rsync -a nodes/mother/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml emangini@mother:~/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml
helm upgrade monitoring prometheus-community/kube-prometheus-stack -n monitoring -f ~/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml --version <CHART_VERSION>
kubectl get pods -n monitoring | grep alertmanager
```
`<CHART_VERSION>` = the `CHART` column from `helm list` (e.g. `kube-prometheus-stack-XX.Y.Z` → `XX.Y.Z`).

### 4. Validate delivery
```
kubectl apply -f ~/lab/weyland-platform/k8s/monitoring/telegram-test-rule.yaml
kubectl delete -f ~/lab/weyland-platform/k8s/monitoring/telegram-test-rule.yaml
```
The apply fires `WeylandTelegramTest` → Weyland Alerts chat within ~1–2 min; the delete sends the
resolve (proves `send_resolved`).

## Phase 2b — app ServiceMonitors ✅ (2026-06-13)

Four app emitters now scraped via ServiceMonitors in the `weyland` namespace:
**Qdrant**, **Weaviate**, **APISIX**, **CoreDNS** (the LAN resolver). All four targets `up` in
Prometheus. Manifest: `k8s/monitoring/servicemonitors.yaml`.

**Traefik is intentionally descoped** — it's the k3s-managed, load-bearing ingress; reconfiguring it to
expose `/metrics` (entryPoint + ServiceMonitor against the kube-system service) carries real blast radius
for a metric we don't need in a lab. Revisit only if we start debugging ingress latency.

### ServiceMonitor coverage — the guard (B148, 2026-08-26)

`serviceMonitorSelectorNilUsesHelmValues: false` (below) means the operator discovers every
ServiceMonitor **regardless of label**. That solved discovery of the *monitor*; it says nothing about
whether the monitor finds anything. **`data-mesh/trino` existed for 59 days and produced zero series**
because its Service had no `metadata.labels` — a ServiceMonitor matches **Services** by their own
labels, while the `spec.selector` beside it matches **pods**. Both said `app: trino`.

The condition has **no positive signal**: `kubectl get servicemonitor` → `60d` ✅, `up{job="trino"}` →
*no data* (reads as idle), Grafana → empty panel. It can only be found by enumerating what should
exist and subtracting what does — the inverse question `check-port-iac-coverage.sh` asks of Port.

**`scripts/check-servicemonitor-coverage.sh`** reconciles every live ServiceMonitor across **three planes**:

| Plane | Source |
|---|---|
| **intended** | `.spec.replicas` on the workload the monitor selects |
| **actual** | `.status.readyReplicas` |
| **observed** | its Prometheus scrape-pool target count |

| verdict | meaning | fails? |
|---|---|---|
| `ok` | running and scraped | no |
| `blind` | **running and unmonitored** | **yes** |
| `down` | should be up and is not | **yes** |
| `sleeping` | deliberately parked (`replicas: 0` in git) | no |
| `zombie` | awake while declared parked | **yes** |
| `stale` | parked but still producing targets | **yes** |
| `orphan` | no workload **and** no targets ← trino | **yes** |
| `unmanaged` | no k8s workload declares intent, but actively scraping (kube-apiserver, kubelet) | no |

**Why reading `intended` from the cluster is legitimate here** — and normally would not be. Asking the
cluster what it intends is usually circular: it grades itself, which is how `argocd app rollback`
fools you. But **Argo `selfHeal` (all 87 apps since 2026-09-28 — the last three manual ones, `coredns-custom`, `coredns-lan` and `istio-config`, were switched with `prune: false` after a clean diff; two of them own Deployments, `coredns-lan` and Kiali, which is why it mattered) continuously
overwrites `.spec.replicas` from git**, so that field stops being cluster state and becomes a cached
read of git. The mechanism that makes rollback a trap is what makes this field trustworthy. Store
sleep is deliberately *not* delegated to an external scaler for the same reason
(`k8s/argocd/applications/helm-apps.yaml:267-275`): the sleep state would then live only in the cluster.

Without the intended plane, `0 replicas` is **ambiguous input rather than an answer** — deliberately
parked and crashed-at-3am are byte-identical.

- Runs as CronJob **`servicemonitor-coverage`, 02:45 NY** (`k8s/monitoring/servicemonitor-coverage.yaml`),
  **unmeshed** — both targets (kube-apiserver, the Prometheus ClusterIP) have no sidecar, which is the
  opposite of `cron-freshness-check`, whose target *is* meshed. Read-only SA with four `list` verbs and
  no `pods/proxy`.
- **Not in CI**, and that is a trade not an oversight: `woodpecker:default` can read none of those four,
  and buying permanent cluster-wide read for a periodic lint is not worth it. The *decision logic* does
  run in CI — `scripts/tests/servicemonitor-coverage.bats`, 30 cases.
- The CronJob's embedded copy of the script is **byte-identical** to the repo file, asserted by a bats
  case. Regenerate the ConfigMap after editing the script.
- Exit **1** = the estate has a defect. Exit **2** = the guard could not do its job. Never conflate them.

```
bash scripts/check-servicemonitor-coverage.sh          # OK — 32 ServiceMonitor(s)
bash scripts/check-servicemonitor-coverage.sh --list   # every monitor + its verdict
```

### Dashboard coverage — the guard (B148's companion; run on demand)

CronJob **`dashboard-coverage`, 02:50 NY** (`k8s/monitoring/dashboard-coverage.yaml`) reconciles every Prometheus
scrape job against the Grafana dashboards. A job is covered when a dashboard names it (`job="<job>"`) or charts a metric
distinctive to it, or when the guard's `ACCEPTED` list documents why it needs no dashboard. A failed run names each gap
(`❌ GAP <job>`); `ScheduledJobStale` fires after a day without a success. Fix a gap by adding a panel that names the job
(as `litellm-db` got on 2026-11-04, B234 follow-up), or with an `ACCEPTED` row that states why. Then re-run it on demand
instead of waiting for 02:50 (it reads the live dashboards, so wait for Argo to sync the dashboard change first):

[rogueone]
```
J=dashboard-coverage-manual-$(date +%s); kubectl -n monitoring create job "$J" --from=cronjob/dashboard-coverage && kubectl -n monitoring wait --for=condition=complete --timeout=300s job/$J; kubectl -n monitoring logs job/$J --all-containers | tail -4
```

Expected: `OK — 42 scrape job(s), every one has a dashboard or a documented exception.` (2026-11-04)

### Synthetic probe coverage — the guard (U14 DoD, 2026-11-04)

Every `*.weyland.lab` ingress has a blackbox target in the `weyland-uis` Probe (`k8s/monitoring/blackbox-exporter.yaml`),
except the on-demand hosts listed there. That rule was kept by hand, and by 2026-11-04 17 live ingresses had drifted out
of it, n8n among them. Alert **`IngressNotProbed`** (warning, after 1 h, in the same file) now joins kube-state-metrics'
live ingress hosts (`kube_ingress_path`) against the probe targets, so a new ingress without a probe pages. To fix one,
add the target alphabetically, at a path that answers 200 / 30x / 401 / 403 (check first:
`curl -sk -o /dev/null -w '%{http_code}' --resolve <host>:443:192.168.1.243 https://<host>/`), or exempt an on-demand
host in the rule's `host!~` beside the exemption list. Tested by `alert-rules.bats` (promtool). Check it now, read-only:

[rogueone]
```
curl -s -G 'http://192.168.1.243:30909/api/v1/query' --data-urlencode 'query=count by (host) (kube_ingress_path{host=~".+\\.weyland\\.lab", host!~"flink\\.weyland\\.lab"}) unless on (host) count by (host) (label_replace(probe_success{job="weyland-blackbox"}, "host", "$1", "instance", "https://([^/]+).*"))' | python3 -c "import json,sys;r=json.load(sys.stdin)['data']['result'];print(len(r),'unprobed:',sorted(x['metric']['host'] for x in r))"
```

Expected: `0 unprobed: []` (2026-11-04 it was 16 before the fix).

### DataHub catalog coverage — the guard (B158 follow-up A, 2026-09-05)

The **fourth** coverage guard, and the first on the DATA estate rather than infrastructure. The trilogy
proves a service is SCRAPED / VISUALIZED / ALERTED; **`scripts/check-datahub-coverage.sh`** proves every
mesh dataset is CATALOGED. It reconciles two planes and a table in the first but not the second is drift:

| Plane | Source |
|---|---|
| REALITY | the `iceberg.datasets_*.*` silver/gold + `iceberg.dbt.mart_*` tables Trino exposes |
| CATALOGED | the dataset URNs DataHub GMS holds (`scrollAcrossEntities`, the emit's own read path) |

Match rule: a Trino `schema.table` is catalogued when some DataHub dataset URN's **last two dotted
segments** equal `schema.table` — which absorbs the platform prefixes (`iceberg,dbt.mart_x`,
`trino,iceberg.dbt.mart_x`) and the sibling twins the emit merges, without matching on table name alone.

- **Fails closed.** An empty catalogued set while Trino is non-empty is "GMS unreachable / token missing" →
  **exit 2**, never "all uncatalogued" (exit 1) and never clean (exit 0). The GMS scroll also asserts it
  fetched all `total` datasets before grading — a partial page never reads as drift.
- **Two live-run gotchas the guard already handles** (both found on the first live run, invisible to
  fixtures): Trino's `nextUri` comes back on its own in-cluster host, so the guard re-points it at the
  endpoint it was given; and `awk | grep -Fxq` under `set -o pipefail` returns a real match as no-match
  (grep short-circuits, awk dies with SIGPIPE, pipefail surfaces the 141), so the awk output is captured
  to a variable first.
- Runs as CronJob **`datahub-coverage`, 03:05 NY** (`k8s/monitoring/datahub-coverage.yaml`), **unmeshed**,
  in the **weyland** namespace (it needs the `DATAHUB_GMS_TOKEN` from the local `datahub-token` Secret and
  reaches Trino (HTTPS 8443, login `datahub-coverage`, since B233) + datahub-gms in data-mesh by FQDN). No kubectl, no RBAC.
- Failure routes to Telegram via the existing `ScheduledJobFailed` rule; freshness via `ScheduledJobStale`
  (daily 26h budget) — both in `cron-freshness-rules.yaml`. `scripts/tests/datahub-coverage.bats` (14
  cases, incl. the byte-identity assertion) runs in CI. Regenerate the ConfigMap after editing the guard:
  `scripts/embed-datahub-coverage.sh`.
- **The first Trino call retries a refused connection** (`--retry 5 --retry-delay 3 --retry-connrefused`, ~15 s,
  then exit 2). k3s's NetworkPolicy controller admits a new pod's IP a few seconds after it starts, and the
  Trino front-door policy admits this job by label (the trino-noauth proxy's before B233), so its opening dial can be refused with the rule live and correct.
  Seen 2026-10-17 03:05 NY: `Failed to connect ... after 1 ms`, the night failed, `monitoring-extras` went Degraded.

**After a failed night, don't wait for the next one** — run the CronJob now, in-cluster, exactly as scheduled:
```
J=datahub-coverage-manual-$(date +%s); kubectl -n weyland create job --from=cronjob/datahub-coverage "$J" && kubectl -n weyland wait --for=jsonpath='{.status.conditions[0].status}'=True --timeout=300s job/"$J" && kubectl -n weyland logs job/"$J" --tail=3
```
Expect `OK — all N mesh table(s) in Trino are catalogued in DataHub.` A pass clears Argo's Degraded, but the failed
Job keeps `ScheduledJobFailed` / `KubeJobFailed` firing until its 72 h TTL; once its cause is recorded, delete it:
`kubectl -n weyland delete job <failed-job>`. The per-table verdicts (`--list`, every mesh table + cataloged /
UNCATALOGED) are the first part of the same Job's log: `kubectl -n weyland logs job/"$J"`. The Job is the canonical
run. From rogueone the guard also runs against the `trino-lan` (`192.168.1.233:30843`, HTTPS + the `datahub-coverage` login
since B233; admitted for rogueone only) and
`datahub-gms-lan` (`:30818`) NodePorts — the walkthrough is in [demos/datahub-coverage.md](../demos/datahub-coverage.md);
the lab never port-forwards.

Live baseline 2026-09-05: **111/111 mesh tables catalogued, 0 drift** (exit 0).

### Placement inventory — placement.yaml and its checks (B198, 2026-09-27)

[`placement.yaml`](../../placement.yaml) records where every workload runs, what state it holds, whether it can move,
and its second-node target (`target`, B134: where it goes now that timberback is the second k3s node). Three checks keep it honest (`scripts/placement_check.py`; exit 1 = drift named,
2 = a source could not be read):

| Check | Where | What fails it |
|---|---|---|
| repo | `bash scripts/check-placement.sh` in `repo-guards` | a bad field or enum, an unknown host, a LikeC4 node / host-native component with no row, a pvc/host-path row marked movable |
| live | `placement-coverage` CronJob (monitoring, 03:40 NY) | a running Deployment/StatefulSet/DaemonSet/CronJob, active rogueone service/timer or Proxmox guest with no row; a row naming nothing running (unless `on_demand`) |
| host | `placement_check.py --hosts` inside the nightly `machine-inv-drift` (rogueone, 03:45 NY; Kuma → Telegram) — B180 | on mother, rogueone and timberback: a unit or `host_config` file with a repo `source` that is missing or differs from it (comment-only differences pass), a unit file in `/etc/systemd/system` or `~/.config/systemd/user` with no row (and not in `host_os_units`), a failed unit, a timer that never fired or last fired more than 2x its `every` ago |

The repo check also asserts that every host file under `nodes/*/host/`, `nodes/rogueone/{systemd,apparmor}/`
and the `services/*/*.service` units is referenced by exactly one row, and that each `source`
exists. The host check reaches each host by its `access` field in `hosts:` (`local`, `ssh emangini@mother`,
`ssh emangini@timberback`; a Proxmox guest would use `ssh root@weyland pct exec <ctid>`). Unit and config rows also appear in Port as `installed_package` kinds
`systemd-unit` / `host-config` (status `system`), emitted with the machine inventory; a guest that is not a cataloged
machine is filed under the host it `runs_on` (whisper CT 103 was the case until it was destroyed, 2026-11-17).

The live check reads Prometheus only: kube-state-metrics, pve-exporter, and rogueone's systemd-only node-exporter
(job `systemd-rogueone`, config `nodes/rogueone/systemd/prometheus-node-exporter.default`). rogueone is read over the
**last 24h** because it sleeps; no series in 24h is exit 2, never "nothing running". A unit counts as running when
it was active in more than half of the host's samples that day, so on-demand OS helpers that run for minutes
(`systemd-hostnamed`, `flatpak-system-helper`) are not workloads; a row for a service that is deliberately up less than
half the day needs `on_demand: true`. User-level units
(`systemctl --user`) and tools are declared rows (`user-systemd:` / `tool:`) the exporter cannot see.

**Adding a workload:** add its row (the live check prints one to start from), then re-embed so the CronJob reads it:
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/embed-placement.sh && bash /home/edwardmangini/IdeaProjects/weyland/scripts/check-placement.sh
```
**Run the live check now** instead of waiting for 03:40:

```
kubectl -n monitoring create job placement-coverage-now --from=cronjob/placement-coverage && kubectl -n monitoring wait --for=condition=complete job/placement-coverage-now --timeout=300s; kubectl -n monitoring logs job/placement-coverage-now; kubectl -n monitoring delete job placement-coverage-now
```
A pass clears Argo's Degraded, but each earlier failed nightly Job keeps `ScheduledJobFailed` / `KubeJobFailed` firing
until its 72 h TTL. Once the fix is pushed and the run above prints `live check clean`, delete them (alerts resolve
within a minute; done 2026-10-21 for the anthropic-model-watch + rogueone-units failures):
```
kubectl -n monitoring get jobs | grep placement-coverage | grep Failed
kubectl -n monitoring delete job <failed-job>...
```
**Run the host check now** (every host; exit 1 names each finding, 2 = a host could not be read):

[rogueone]
```
python3 /home/edwardmangini/IdeaProjects/weyland/scripts/placement_check.py --hosts --file /home/edwardmangini/IdeaProjects/weyland/placement.yaml
```
**A host file differs** (`DRIFT`): the repo copy is the source of truth. Install it with the deploy command in its
header (for example `weyland-image-prune.timer`, moved to Sun 00:15 NY on 2026-09-29), or, if the host copy is the
correct one, copy it into the repo. **A hand-installed unit with no row:** add a row (scope `unknown` when the owner
is not confirmed), or add an OS/package unit to `host_os_units`.

**The second-node migration table** (rows whose target is k3s-worker / tbd, plus counts):
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/check-placement.sh --migration
```

### Dagster job watchdog — budgets and the guard (B94, B196 2026-09-27)

`dagster-freshness-check` (`k8s/dagster/freshness.yaml`, `*/30`) reads the Dagster run database and, per job in its
`BUDGETS` block, fires to Alertmanager → Telegram:

| Alert | Condition |
|---|---|
| `DagsterJobFailed` | the job's most recent run is FAILURE |
| `DagsterJobStale` | the last SUCCESS is older than the job's budget: **warning**, then **critical** once more than a day past it (B239, 2026-11-08), which opens a Linear incident (U14) and pages through on-call |
| `DagsterJobNeverRan` | the job is budgeted but has no run at all (B196 — a schedule that never fires was invisible before) |

The watchdog fails the Job (so `ScheduledJobFailed` fires) when psql errors or returns no runs — an empty run list is
never "0 alerts".

**The rule:** every Dagster schedule whose code `default_status` is RUNNING has exactly one `BUDGETS` row at ≥ 110% of
its cron interval, and no STOPPED schedule has one. `scripts/check-dagster-watchdog-budgets.sh` enforces it in
`repo-guards` (exit 1 names the job; exit 2 = could not parse, never a pass). Enabling or stopping a schedule means
changing its code `default_status` AND the budget in the same change — a UI toggle alone is drift.

Check the rule locally, then run the watchdog now instead of waiting for its next tick:
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/check-dagster-watchdog-budgets.sh --list
```
[mother]
```
kubectl -n weyland create job dagster-freshness-check-now --from=cronjob/dagster-freshness-check && kubectl -n weyland wait --for=condition=complete job/dagster-freshness-check-now --timeout=150s && kubectl -n weyland logs job/dagster-freshness-check-now -c check; kubectl -n weyland delete job dagster-freshness-check-now
```

### Scheduling alerts (B134, 2026-08-27)

`k8s/monitoring/scheduling-rules.yaml` — two rules for the failure mode that has no natural signal:
**work that never started.** The existing `ScheduledJobFailed` / `ScheduledBackupFailed` rules fire on
a job that RAN AND BROKE; these fire on a pod the scheduler never placed.

| Alert | Fires on |
|---|---|
| `PodUnschedulable` | `kube_pod_status_scheduled{condition="false"} == 1`, **for: 1m** |
| `NodeMemoryRequestsNearCeiling` | memory requests > 95% of allocatable, for: 30m |

**The `for: 1m` window is the design, and 15m would be useless.** A pod that cannot schedule lives
only as long as its deadline: `dagster-freshness-check` has `activeDeadlineSeconds: 120`, and the two
PR watchdogs 180. An alert with a 15-minute window would silently cover only the three long-deadline
jobs and miss every watchdog. At a 30s scrape interval, 1m is 2-3 samples — past ordinary scheduling
latency, ahead of a 120s deadline.

**Why this metric.** `kube_pod_status_unschedulable` is absent from this KSM build (0 series).
`kube_pod_status_phase{phase="Pending"}` also covers image pulls and init containers, which are not
scheduling failures. `kube_pod_status_scheduled{condition="false"}` is exactly "not placed", and only
kube-state-metrics publishes it — no opencost double-count.

**Proven able to fire:** `max_over_time(count(... == 1)[7d:5m])` returns 1, so the condition really
does occur here.

> **Do not "correct" `NodeMemoryRequestsNearCeiling` by excluding terminal pods.** The obvious remedy
> (`and on(namespace,pod) kube_pod_status_phase{phase=~"Running|Pending"}`) was measured and is worse:
> naive 66.65 Gi, joined 59.10 Gi, `kubectl describe node` **65.94 Gi**. The join drops 34 pods
> including `istiod`, because `kube_pod_status_phase` covers fewer pods than the requests metric. The
> naive sum is within 1% of the scheduler; the corrected one is off by 10%.

### Key enabler — discover ServiceMonitors cluster-wide
By default the operator only scrapes ServiceMonitors carrying `release: monitoring`. Setting
`prometheus.prometheusSpec.serviceMonitorSelectorNilUsesHelmValues: false` (in the values file) makes it
discover **all** ServiceMonitors regardless of label — so our `k8s/monitoring/servicemonitors.yaml` needs
no release label, and any future SM is picked up automatically.

### What each emitter needed
| Emitter | Metrics endpoint | Change required |
|---------|------------------|-----------------|
| Qdrant | `:6333/metrics` (HTTP port) | none — already on `0.0.0.0`; just the SM |
| Weaviate | `:2112/metrics` | env `PROMETHEUS_MONITORING_ENABLED=true` + containerPort/service port `2112` (→ pod restart) |
| CoreDNS | `:9153/metrics` (`prometheus` plugin) | add `metrics` port `9153` to the Service + `app` label (already in Corefile) |
| APISIX | `:9091/apisix/prometheus/metrics` | service port `9091` **+ bind `export_addr.ip: 0.0.0.0`** (see gotcha) → pod restart |

> **APISIX gotcha:** the prometheus plugin defaults `export_addr.ip` to `127.0.0.1`, so metrics bind to
> loopback *inside* the pod. Prometheus scrapes the **pod IP** from another pod → `connection refused`.
> Set `plugin_attr.prometheus.export_addr.ip: 0.0.0.0` in the APISIX ConfigMap and restart APISIX.

### 1. Apply — version-pinned upgrade (values change) + manifests
```
rsync -a nodes/mother/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml nodes/mother/lab/weyland-platform/k8s/monitoring/servicemonitors.yaml emangini@mother:~/lab/weyland-platform/k8s/monitoring/
rsync -a nodes/mother/lab/weyland-platform/k8s/weaviate.yaml nodes/mother/lab/weyland-platform/k8s/apisix.yaml nodes/mother/lab/weyland-platform/k8s/coredns-lan.yaml emangini@mother:~/lab/weyland-platform/k8s/
helm upgrade monitoring prometheus-community/kube-prometheus-stack -n monitoring -f ~/lab/weyland-platform/k8s/monitoring/kube-prometheus-stack-values.yaml --version "$(helm list -n monitoring -o json | jq -r '.[]|select(.name=="monitoring").chart|sub("kube-prometheus-stack-";"")')"
kubectl apply -f ~/lab/weyland-platform/k8s/weaviate.yaml -f ~/lab/weyland-platform/k8s/apisix.yaml -f ~/lab/weyland-platform/k8s/coredns-lan.yaml
kubectl apply -f ~/lab/weyland-platform/k8s/monitoring/servicemonitors.yaml
kubectl rollout restart deployment/weyland-apisix -n weyland
kubectl rollout status deployment/weaviate -n weyland
kubectl rollout status deployment/weyland-apisix -n weyland
```

### 2. Validate — all four targets `up` (mother is headless: CLI, no browser)
```
curl -s 'http://192.168.1.243:30909/api/v1/targets?state=active' | jq -r '.data.activeTargets[]|select(.scrapePool|test("weyland/"))|"\(.health)  \(.scrapePool)  \(.lastError)"'
```
Expect four lines starting `up` for `serviceMonitor/weyland/{qdrant,weaviate,weyland-apisix,weyland-lan-dns}/0`.
A `down` line's `lastError` is the diagnosis (`connection refused` = wrong bind addr/port; `404` = wrong path).
From rogueone's browser instead: `https://grafana.weyland.lab` → Explore → `up{namespace="weyland"}`.

## Phase 3 — Grafana datasources (Jaeger + Alertmanager) + Proxmox metrics ✅ (2026-06-20)

**Surface the already-running tools INSIDE Grafana** (no new services) — provisioned datasources in the values file
under `grafana.additionalDataSources`; the datasource sidecar reloads on the version-pinned `helm upgrade`.

> **⚠️ Both Phase-3 datasources below were later REMOVED (B49, 2026-08-08).** Terminology that bites: a Grafana
> **datasource** is only a config *pointer* to a backend — deleting it **never** touches the backend pod/workload.
> Grafana provisioning is **add-only**, so dropping a datasource from `additionalDataSources` does NOT delete the live
> object; it's pruned explicitly via `grafana.deleteDatasources` (see the long note in `kube-prometheus-stack-values.yaml`).
> - **Jaeger** — retired with the trace backend in B48 (Tempo replaced it); the datasource orphaned until B49 pruned it.
> - **Alertmanager** — Grafana 13 **deprecated** the standalone `alertmanager` datasource and ships its plugin
>   **disabled** (health check → "plugin unavailable"), so B49 removed it. **GOTCHA:** kube-prometheus-stack
>   AUTO-INJECTS the AM datasource, so `deleteDatasources` alone LOSES — Grafana deletes it, the chart re-adds it in
>   the same provisioning pass. Real fix = **both** `grafana.sidecar.datasources.alertmanager.enabled: false` (stop
>   the re-add) **and** the `deleteDatasources` entry (prune the existing copy). **Alerting is unaffected** — the
>   Alertmanager StatefulSet + `Prometheus → Alertmanager → Telegram` are a separate path; view/silence alerts in
>   Alertmanager's own UI now. To run alert-ops inside Grafana later, wire the external AM via unified-alerting (not a datasource).

_Historical (2026-06-20, both since removed per the note above):_
- **Jaeger** `url: http://tracing.istio-system.svc.cluster.local:80/jaeger` — the Istio addon served the query API
  under base path **`/jaeger`**; without the suffix Grafana hit the SPA `index.html` ("invalid character '<'" on Test).
- **Alertmanager** `url: http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`,
  `jsonData.implementation: prometheus` — firing alerts were visible in Grafana (routing always stayed Alertmanager→Telegram).

**Proxmox metrics — `prometheus-pve-exporter`** (`k8s/monitoring/pve-exporter.yaml`, ns `monitoring`, NOT meshed):
scrapes the PVE API (read-only `PVEAuditor` token `pve-exporter@pve!monitoring` in Secret `pve-exporter-secret`)
for per-node/VM/CT CPU/mem/disk. Multi-target — ServiceMonitor scrapes `/pve?target=192.168.1.232`. Grafana
dashboard import **#10347**. Token: `pveum user add pve-exporter@pve; pveum aclmod / -user pve-exporter@pve -role
PVEAuditor; pveum user token add pve-exporter@pve monitoring --privsep 0` (copy the `value` UUID — shown once).
Verify: `kubectl exec -n monitoring deploy/pve-exporter -- wget -qO- 'http://localhost:9221/pve?target=192.168.1.232' | grep pve_up`.

**rogueone GPU metrics — `dcgm-exporter`** (B128 — EXTERNAL, on rogueone, NOT a cluster deployment): rogueone
runs `dcgm.nv-hostengine` + `dcgm.dcgm-exporter` (snap) exposing `DCGM_FI_DEV_*` on `:9400`. In-cluster Prometheus
scrapes it as a **static target** (off-cluster → no ServiceMonitor) via the `dcgm-exporter-rogueone` job in
`k8s/monitoring/kube-prometheus-stack-values.yaml` (`192.168.1.230:9400`, label `gpu_host: rogueone`) — the same
pattern as the Ray-worker scrape. Dashboard `k8s/monitoring/dcgm-exporter-dashboard.yaml` (Grafana → **rogueone GPU
(DCGM)**, uid `dcgm-exporter`); fault/thermal alerts `k8s/monitoring/dcgm-gpu-alerts.yaml` (`GpuXidError` critical,
`GpuHighTemp` warning). The target **flaps down when rogueone (a laptop) sleeps — expected, not a GPU fault**. It
carries no dedicated down alert: the blanket `TargetDown` net already covers it (a per-service down alert would be
redundant — see `alert-coverage.yaml`). `TargetDown` does page on a long sleep, identical to the existing
`ray-worker-rogueone` target on the same box — a known, tolerated page, not new noise.

Enable the exporter (once, on rogueone — the host engine is already running):
```
[rogueone] sudo snap start --enable dcgm.dcgm-exporter
[rogueone] curl -s localhost:9400/metrics | grep -E 'DCGM_FI_DEV_(GPU_TEMP|XID_ERRORS|GPU_UTIL|FB_USED) '
```
The second line is the **fail-closed check**: `DCGM_FI_DEV_XID_ERRORS` and `DCGM_FI_DEV_GPU_TEMP` MUST appear or the
alerts are blind — if `XID_ERRORS` is absent, add it to the exporter's metrics CSV (`-f`/`DCGM_EXPORTER_COLLECTORS`)
and restart. Once metrics flow, verify in-cluster: the `dcgm-exporter-rogueone` job is `UP` in Prometheus targets and
the **rogueone GPU (DCGM)** dashboard populates.

## Phase 4 — Loki (logs) + Tempo (traces) → unified Grafana; Jaeger retired ✅ (2026-06-21, B48)

Completes the LGTM stack. All three pillars now in Grafana (metrics + logs + traces).
- **Loki** (logs): `grafana/loki` 6.55.0, **SingleBinary**, storage → MinIO (`loki-chunks`/`loki-ruler`),
  `k8s/loki/loki-values.yaml`. Collector = **Alloy** DaemonSet (`grafana/alloy` 1.10.0, `k8s/loki/alloy-values.yaml`)
  → pushes pod logs to `loki:3100`. Grafana **Loki** datasource. View: Explore / **Logs Drilldown**.
- **Tempo** (traces): `grafana/tempo` 1.24.4, monolithic, storage → MinIO (`tempo-traces`), `k8s/tempo/tempo-values.yaml`.
  **zipkin receiver** :9411 ← Istio mesh tracing. Grafana **Tempo** datasource (:3200). View: Explore / **Traces Drilldown**.
- **Istio → Tempo:** repointed the mesh tracing provider (`istio-install.yaml` extensionProvider `tempo` →
  `tempo.monitoring.svc:9411` + `telemetry.yaml`). Apply with `istioctl install -f istio-install.yaml -y` (grab
  istioctl: `curl -sL https://istio.io/downloadIstio | ISTIO_VERSION=1.30.1 sh -`).
- **Kiali → Tempo:** `kiali.yaml` tracing `provider: tempo`, `internal_url: http://tempo.monitoring.svc:3200`, `use_grpc: false`.
- **Jaeger retired:** deleted the addon (`kubectl delete deploy,svc,sa,cm -n istio-system -l app=jaeger`) + ingress +
  the Jaeger Grafana datasource. `jaeger.weyland.lab` is gone.

### Gotchas
- **MinIO creds:** Loki/Tempo S3 creds via env from Secret `loki-minio` (copy from the working `aidlc-kb-minio-secret` —
  a wrong key → `InvalidAccessKeyId` crashloop). Loki uses the AWS-SDK env fallback; Tempo uses `config.expand-env=true`
  + `${AWS_*}`.
- **Loki SingleBinary:** `loki.commonConfig.replication_factor: 1` is mandatory (chart default 3 crashes); memberlist
  warnings are harmless.
- **Tempo "empty ring" Rate/Error panels** (FIXED B49, 2026-08-08): the metrics-generator produced 0 series. TWO
  gotchas — (1) `metricsGenerator.enabled: true` + Prometheus `enableRemoteWriteReceiver: true` enable the COMPONENT
  but NOT the processors; you also need `tempo.overrides.defaults.metrics_generator.processors: [service-graphs,
  span-metrics, local-blocks]` (grafana/tempo 1.24.4) or it generates nothing. **Verify the OUTPUT** —
  `tempo_metrics_generator_registry_active_series` > 0 and `traces_spanmetrics_*` present — NOT just the config.
- **istioctl** isn't on mother by default — download it (matching the mesh version, 1.30.1) to apply meshConfig changes.

---

## Phase 5 — App-level OpenTelemetry tracing → Tempo OTLP ✅ (2026-08-08, B49 thread b)

The Istio mesh already emits service-to-service spans (zipkin → Tempo). Phase 5 adds **app-INTERNAL** spans from the
Python services, exported OTLP → Tempo, so a trace shows what happens *inside* a request/op, not just the hop.
- **weyland-tool-server** (FastAPI): `opentelemetry-instrumentation-fastapi` + `-httpx` in `main.py::_init_otel(app)`
  → per-request spans. service.name `weyland-tool-server`.
- **weyland-dagster** (batch): `weyland_pipeline/_otel.py` — the `@traced_load` decorator on the 8 store-loaders emits
  ONE COARSE span per dataset (`<store>_load:<dataset>`, e.g. `clickhouse_load:usda_fooddata`). service.name
  `weyland-dagster` (distinct from the mesh's `dagster-user-code.weyland`). Shows which dataset/store in a hydrate is slow.
- **Wiring (both):** opt-in via `OTEL_EXPORTER_OTLP_ENDPOINT=http://tempo.monitoring.svc:4318` in the k8s env (unset =
  no-op). **HTTP OTLP (:4318), NOT gRPC (:4317)** — the meshed→unmeshed hop hits an http2-framing snag over gRPC. With
  Phase-4's metrics-generator processors on, these spans also produce **span-metrics** → a RED dashboard per service.
- **Gotchas:** Dagster's multiprocess executor runs each op in a subprocess that exits when done → use
  **SimpleSpanProcessor** (Batch drops unflushed spans on exit). Do NOT auto-instrument the DB drivers — query-level
  spans explode into millions on a 17M-row hydrate; keep spans COARSE (per-op/dataset).
- **Verify:** `sum by (span_name) (traces_spanmetrics_calls_total{service="weyland-dagster"})` shows the
  `<store>_load:<dataset>` spans; `rate(tempo_receiver_accepted_spans{receiver=~".*otlp.*"}[5m])` > 0 = app spans reach Tempo.

---

### Grafana rebuilt from git — application-level rehearsal (B273, first run 2026-12-14)

Grafana's state is reproducible ([dr.md](../dr.md) row "Grafana"): dashboards and datasources are provisioned from git,
users come back through Keycloak SSO. This proves a rebuild serves what live serves:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/grafana-restore-rehearsal.sh
```

It runs the live `monitoring-grafana` pod template in a throwaway pod on mother, with every image pinned to the digest
live runs. Its `grafana.db` volume is EMPTY, so the dashboards and datasources can only come from the ConfigMaps the
sidecars load (live's read-only service account). Its labels are its own, so live's Service never routes to it. It
can reach only the API server, DNS, the monitoring namespace and TimescaleDB.
`scripts/lib/grafana-restore-rehearsal/grafana_facts.sh` runs inside live's Grafana and inside the copy, each with its
own admin environment. The copy passes when it has live's dashboards and datasources by uid, and every datasource's
health check (a real query against its backend) passes. That also proves the sealed TimescaleDB password still
connects.

`--break` gives the TimescaleDB datasource a wrong password and must FAIL on its health check.

Not rebuilt, by design: annotations, preferences, and the Grafana MCP's service-account token (the owner re-mints it;
dr.md row "Grafana" has the command).

**First run, 2026-12-14:** FAIL. The rebuild served 47 of live's 50 dashboards. Three had been imported by hand
through the UI in June and existed only in `grafana.db`, which has no backup:
- Istio Control Plane and Istio Mesh, missed when the Istio Service and Workload dashboards moved to git on 2026-11-09;
- Proxmox via Prometheus.

They were exported to git with their uids kept (`k8s/monitoring/istio-mesh-dashboards.yaml`,
`pve-exporter-dashboard.yaml`). A dashboard made in the UI is lost on a rebuild until it is exported to git like these.

**Re-run, 2026-12-14** (after the export synced): REHEARSAL OK, 50 of 50 dashboards and 5 of 5 datasources, all
healthy. `--break`: FAIL on the TimescaleDB datasource's health check.

## Operational reference
```
# pod status
kubectl --namespace monitoring get pods -l "release=monitoring"
# Grafana admin password — we use the grafana-admin Secret (NOT the chart default monitoring-grafana)
kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d ; echo
# Grafana access: https://grafana.weyland.lab (Traefik TLS) — no port-forward needed
# installed chart version (pin it on every upgrade)
helm list -n monitoring
# Telegram chat id (to add another chat): message the bot, then
curl -s "https://api.telegram.org/bot<TOKEN>/getUpdates" | jq '.result[].message.chat.id'
```

---

## Known limitations (deliberate, documented)

Two things B5 intentionally does **not** cover. Both are reversible — revisit only if the need shows up.

### 1. Prometheus UI is not TLS-fronted
Only **Grafana** (`grafana.weyland.lab`) is ingressed. To reach the raw Prometheus UI (`Status > Targets`,
ad-hoc PromQL) use the `prometheus-lan` NodePort (`k8s/monitoring/prometheus-lan.yaml`; read-only, admin API off):
```
http://192.168.1.243:30909
```
Day-to-day this is fine — Grafana is the dashboard view and covers status checks. If a browsable Prometheus
is ever wanted, add a Traefik Ingress mirroring `grafana-ingress.yaml`.

### 2. Traefik metrics are descoped
The ingress controller is **not** scraped. This is a risk/value call specific to k3s, not an oversight:
- **Riskiest change path.** Traefik is deployed by the k3s `helm-controller`, not a manifest we own —
  `kubectl edit` gets reverted on reconcile. The supported route is a `HelmChartConfig` in
  `/var/lib/rancher/k3s/server/manifests/` on the mother node (enable `metrics.prometheus` + a metrics
  entrypoint/port). A bad value can wedge the helm-controller mid-reconcile.
- **Highest blast radius.** Every `*.weyland.lab` UI (Grafana, Dagster, n8n, chat, Headlamp, Filestash,
  APISIX dashboard) rides Traefik. A failed reconcile takes them **all** down at once — including the
  Grafana you'd use to notice. The four data-plane emitters each fail in isolation.
- **Low marginal value, partly redundant.** Ingress request/latency metrics are nice-to-have at lab scale;
  **APISIX already provides gateway-layer request telemetry** (same kind of signal). What we'd actually
  alert on (node/mem/disk, pod restarts, a DB down) is fully covered by Phase 1 + the four emitters.

**To add it later:** drop a `HelmChartConfig` overriding the k3s Traefik chart values, then a ServiceMonitor
selecting the `traefik` service in `kube-system`. Validate the values before letting the helm-controller
reconcile (it's the front door for every UI).

## Phase 5 — log alerts via the Loki ruler (B51) ✅ (2026-06-21)

Alert on **log patterns** (not just metrics) by enabling Loki's **ruler** → the **same Alertmanager → Telegram**
pipeline as Phase 2a. One alert system for metrics + logs (shared routing/silencing/grouping); no second
alerting stack. Chosen over Grafana-managed alerts precisely to keep one pipeline.

### 1. Ruler config + rules mount (in `k8s/loki/loki-values.yaml`)
- `loki.rulerConfig`: `storage.type: local` + `storage.local.directory: /rules`, `rule_path: /tmp/loki-rules`,
  `alertmanager_url: http://monitoring-kube-prometheus-alertmanager.monitoring.svc.cluster.local:9093`,
  `enable_alertmanager_v2: true`.
- `singleBinary.extraVolumes`/`extraVolumeMounts`: mount the `loki-rules` ConfigMap at **`/rules/fake`** — the
  single-tenant dir the ruler scans (`auth_enabled: false` → tenant literally `fake`). The chart's own
  rules-sidecar path in SingleBinary is fiddly; mounting our own ConfigMap is deterministic.

### 2. Rules (in `k8s/loki/loki-rules-configmap.yaml`)
Prometheus-style alerting rules with **LogQL** exprs, e.g. `WeylandErrorLogSpike`:
`sum(count_over_time({namespace="weyland"} |~ ` + "`(?i)(error|exception|traceback)`" + ` [5m])) > 100`.
Threshold is a tunable noise floor (a busy debug session hit ~114 — start at 100, adjust to your baseline).

### 3. Apply
```bash
kubectl apply -f ~/lab/weyland-platform/k8s/loki/loki-rules-configmap.yaml
helm upgrade loki grafana/loki -n monitoring -f ~/lab/weyland-platform/k8s/loki/loki-values.yaml --version 6.55.0
kubectl rollout restart statefulset/loki -n monitoring     # forces an immediate rule reload
```

### 4. Validate
`kubectl logs -n monitoring loki-0 -c loki | grep -iE 'ruler|rule file|alertmanager'` → expect
`ruler up and running` + `updating rule file file=/tmp/loki-rules/fake/<file>` + the query executing. A firing
rule reaches the **Weyland Alerts** Telegram chat (same receiver as metric alerts); it auto-**resolves** when
the count falls back under threshold (a resolved ping confirms the resolution path too). Add rules under
`groups:` → re-apply + restart.
