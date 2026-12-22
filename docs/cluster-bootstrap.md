# Cluster bootstrap: what a rebuild from git does not bring back (B273, 2026-12-14)

Argo CD rebuilds every app from git (row "Cluster config" in [dr.md](dr.md)). This list is everything else on the
live cluster, with how each comes back. `scripts/check-cluster-bootstrap.py` reads the live cluster (Prometheus's
kube-state-metrics and Argo's API; neither holds a Secret's value). It FAILs on:
- any object that is not Argo-tracked, owned by another object, or matched by a row here;
- an `installed` row whose runbook does not name the object;
- an `installed` row that matches nothing live.

Without a row, a namespace an Argo app deploys into, a StatefulSet's claim (`<template>-<statefulset>-<n>`) and a
dynamically provisioned `pvc-<uuid>` volume all count as generated.

- **generated**: recreated by something that IS rebuilt (Kubernetes, an operator, a chart, a CI run). No step.
- **orphan**: left over on purpose; a rebuild drops it, and nothing needs it.
- **installed**: made by hand. A rebuild must re-run the linked step, in roughly this order: k3s, then the
  SealedSecrets key, then Argo, then Istio, then the hand-made Secrets.

`Match` is `Kind/namespace/name` (cluster-scoped kinds have an empty namespace) with `*` globs.

| Match | Class | How it comes back |
|---|---|---|
| `ConfigMap/*/kube-root-ca.crt` | generated | Kubernetes writes it into every namespace |
| `ConfigMap/*/istio-ca-root-cert` | generated | istiod writes it into every namespace |
| `ConfigMap/*/istio-ca-crl` | generated | istiod writes it into every namespace |
| `Secret/*/sh.helm.release.v1.*` | generated | Helm's record of a release; written by each Helm install or Argo-rendered chart |
| `Service/woodpecker/wp-hsvc-*` | generated | Woodpecker, one per running pipeline |
| `ConfigMap/weyland/store-rehydrate-rehearsal` | generated | `scripts/store-rehydrate-rehearsal.sh`, only while a store rehearsal runs; deleted on exit |
| `NetworkPolicy/weyland/store-rehydrate-rehearsal` | generated | `scripts/store-rehydrate-rehearsal.sh`, only while a store rehearsal runs; deleted on exit |
| `ConfigMap/weyland/pg-app-restore-rehearsal` | generated | `scripts/pg-app-restore-rehearsal.sh`, only while an application rehearsal runs; deleted on exit |
| `NetworkPolicy/weyland/pg-app-restore-rehearsal` | generated | `scripts/pg-app-restore-rehearsal.sh`, only while an application rehearsal runs; deleted on exit |
| `Secret/weyland/pg-app-restore-rehearsal` | generated | `scripts/pg-app-restore-rehearsal.sh`, only while an application rehearsal runs; deleted on exit |
| `Secret/woodpecker/wp-*-step-secret` | generated | Woodpecker, one per pipeline step |
| `PersistentVolumeClaim/woodpecker/wp-*-default` | generated | Woodpecker, one workspace per pipeline |
| `PersistentVolumeClaim/jupyterhub/claim-*` | generated | JupyterHub's spawner, one per user (empty after a rebuild; notebooks are backed up per [dr.md](dr.md)) |
| `Deployment/data-mesh/weyland-flink` | generated | the Flink operator, from the Argo-tracked FlinkDeployment `weyland-flink` |
| `Service/data-mesh/weyland-flink-rest` | generated | the Flink operator, from FlinkDeployment `weyland-flink` |
| `ConfigMap/data-mesh/*weyland-flink*` | generated | the Flink operator, from FlinkDeployment `weyland-flink` |
| `ConfigMap/data-mesh/autoscaler-*` | generated | the Flink operator's autoscaler state |
| `StatefulSet/monitoring/alertmanager-monitoring-*` | generated | the Prometheus operator, from the Argo-tracked Alertmanager |
| `StatefulSet/monitoring/prometheus-monitoring-*` | generated | the Prometheus operator, from the Argo-tracked Prometheus |
| `Service/monitoring/*-operated` | generated | the Prometheus operator |
| `ConfigMap/monitoring/prometheus-*-rulefiles-*` | generated | the Prometheus operator, from the Argo-tracked PrometheusRules |
| `Service/kube-system/monitoring-kube-prometheus-kubelet` | generated | the Prometheus operator's kubelet Service |
| `Secret/monitoring/monitoring-kube-prometheus-admission` | generated | the kube-prometheus-stack chart's admission-webhook Job |
| `Secret/istio-system/istio-ca-secret` | generated | istiod's self-signed mesh CA, made at first start (workload identities reissue) |
| `ConfigMap/istio-system/istio-leader` | generated | istiod's leader election |
| `ConfigMap/istio-system/istio-namespace-controller-election` | generated | istiod's leader election |
| `ConfigMap/istio-system/istio-ip-autoallocate` | generated | istiod |
| `*/kube-system/*` | installed | [k3s server on mother](runbooks/k3s.md) (k3s's own add-ons: coredns, traefik, metrics-server, local-path) |
| `Namespace//kube-public` | installed | [k3s server on mother](runbooks/k3s.md) |
| `Namespace//kube-node-lease` | installed | [k3s server on mother](runbooks/k3s.md) |
| `Namespace//default` | installed | [k3s server on mother](runbooks/k3s.md) |
| `Service/default/kubernetes` | installed | [k3s server on mother](runbooks/k3s.md) |
| `*/argocd/argocd-*` | installed | [Argo's Helm install](runbooks/argocd.md) (`argocd-secret`, `argocd-redis` and `argocd-initial-admin-secret` are made by the chart) |
| `Deployment/istio-system/istiod` | installed | [istioctl install](runbooks/service-mesh-istio.md) |
| `Service/istio-system/istiod*` | installed | [istioctl install](runbooks/service-mesh-istio.md) |
| `ConfigMap/istio-system/istio` | installed | [istioctl install](runbooks/service-mesh-istio.md) |
| `ConfigMap/istio-system/istio-sidecar-injector` | installed | [istioctl install](runbooks/service-mesh-istio.md) |
| `ConfigMap/istio-system/values` | installed | [istioctl install](runbooks/service-mesh-istio.md) |
| `Secret/*/weyland-wildcard-tls` | installed | [mkcert wildcard, copied per namespace](runbooks/secrets.md) |
| `Secret/*/weyland-mkcert-ca` | installed | [mkcert CA, copied per namespace](runbooks/secrets.md) |
| `Secret/data-mesh/datahub-secret` | installed | [DataHub's Postgres password](runbooks/datahub.md) |
| `Secret/data-mesh/lightdash-secret` | installed | [Lightdash's secret](runbooks/lightdash.md) |
| `Secret/port-agent/port-agent-creds` | installed | [Port agent credentials](runbooks/port-agent-easy-button.md) |
| `Secret/weyland/weyland-guard-admin` | installed | [guard admin token](runbooks/guardrails.md) |
| `Secret/weyland/grafana-mcp-token` | installed | [Grafana MCP's Viewer token](runbooks/mcp-fleet.md) |
| `Secret/weyland/weyland-operator-mcp` | installed | [the operator's MCP client secret](runbooks/mcp-fleet.md) |
| `Secret/woodpecker/woodpecker-secret` | installed | [Woodpecker's agent secret and GitHub app](runbooks/woodpecker.md) |
| `PersistentVolumeClaim/woodpecker/ci-cache-maven` | installed | [mother's CI caches, hand-applied](runbooks/woodpecker.md) |
| `PersistentVolumeClaim/woodpecker/ci-cache-trivy` | installed | [mother's CI caches, hand-applied](runbooks/woodpecker.md) |
| `ConfigMap/weyland/apisix-dashboard-config` | installed | [made by `deploy-apisix.sh`](runbooks/apisix.md) |
| `Secret/weyland/bifrost-realm-vk` | installed | [the `realm-llm` virtual key, from Bifrost](runbooks/mcp-gateway.md) |
| `PersistentVolumeClaim/data-mesh/data-prerequisites-kafka-controller-0` | orphan | the retired DataHub Kafka's disk (row "orphan" in [dr.md](dr.md)); Redpanda replaced it |
| `Service/istio-system/zipkin` | orphan | left by the retired Jaeger add-on (selector `app=jaeger`, no pods); Tempo receives the mesh's traces |
| `Secret/istio-system/observability-auth` | orphan | the basic-auth login Keycloak forward-auth replaced; no Ingress uses its Middleware |
| `Secret/data-mesh/datahub-encryption-secrets` | generated | the DataHub chart's pre-install hook, with a NEW random key each time; by design nothing depends on it ([datahub.md](runbooks/datahub.md), "Keep NO UI Secrets") |
| `Secret/data-mesh/datahub-auth-secrets` | installed | [DataHub's system client and token keys](runbooks/datahub.md) (the chart's `provisionSecrets` is off; Argo still lists an old hook copy) |
