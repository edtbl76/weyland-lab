# k3s server on mother (rebuild step 1)

mother is the k3s server (control plane) of the weyland cluster; timberback joins it as an agent
([timberback.md](timberback.md), step 8). This is the first step of a cluster rebuild from git. Everything a rebuild
must do by hand, in order, is in [cluster-bootstrap.md](../cluster-bootstrap.md): k3s, then the SealedSecrets key
([secrets.md](secrets.md)), then Argo ([argocd.md](argocd.md)), then Istio ([service-mesh-istio.md](service-mesh-istio.md)),
then the hand-made Secrets.

## What is installed (read from the live node, 2026-12-14)

- **Version** `v1.35.5+k3s1` (the node's `kubeletVersion`). Install the SAME version: timberback's agent is pinned to
  mother's, and a newer server would also change the bundled add-ons.
- **Config** `/etc/rancher/k3s/config.yaml` = `nodes/mother/host/rancher/k3s/config.yaml` in git: `max-pods=250` and
  the memory reserves and eviction threshold. The node's recorded args (`k3s.io/node-args`) match it exactly.
- **k3s's own add-ons**, in `kube-system`: coredns, Traefik (with `traefik-crd`), metrics-server, the `local-path`
  provisioner and StorageClass, and Traefik's `svclb-traefik-*` DaemonSet. They come back with the install. The
  Traefik override (`HelmChartConfig/traefik`, `k8s/traefik/traefik-config.yaml`) is Argo's app `traefik-config`.
- **Kubernetes's own objects**: the namespaces `default`, `kube-system`, `kube-public` and `kube-node-lease`, and the
  `kubernetes` Service in `default`.
- Swap stays off on the host (the config's comment explains the 2026-07-21 outage).

## Install

[mother]
```
sudo mkdir -p /etc/rancher/k3s && sudo cp /home/edwardmangini/IdeaProjects/weyland/nodes/mother/host/rancher/k3s/config.yaml /etc/rancher/k3s/config.yaml && curl -sfL https://get.k3s.io | sudo INSTALL_K3S_VERSION=v1.35.5+k3s1 sh -s - server
```

Then confirm the node is Ready and runs the version above: `kubectl get node mother -o wide`.

A new server has a new join token and a new cluster CA: re-join timberback with
[timberback.md](timberback.md) step 8, and replace any kubeconfig copied from the old cluster
(`/etc/rancher/k3s/k3s.yaml` on mother; its CA and the `k3s-serving` certificate are new).
