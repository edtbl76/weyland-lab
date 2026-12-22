# B6 — MinIO Object Storage (8TB USB → mother VM passthrough)

S3-compatible object storage for the lab (model artifacts, datasets, backups, LLM/data-mesh
artifacts). Backed by an **8TB USB drive physically attached to weyland** (the bare-metal
Proxmox host), with the MinIO partition **passed through to the mother VM** where k3s runs.

Commands run on **weyland** (Proxmox host) or **mother** (k3s VM) as noted.

---

## Storage path (how the bytes flow)

```
Seagate 8TB USB  ──┬─ sda1 (XFS, LABEL=minio)  ──[qm raw passthrough]──►  mother VM: /dev/sda
   on weyland      │                                                       └─ mount /mnt/minio
   (Proxmox host)  │                                                          └─ MinIO data dir (k3s local PV)
                   │
                   └─ sda2 (ext4, LABEL=data)  ──[stays on host]──►  weyland: /mnt/data
                                                                       └─ Music/ + linux-backup/
```

- `sda1` → MinIO (in the VM). `sda2` → Music + Linux backups (on the host).
- Only `sda1` crosses into the VM; `sda2` stays on weyland so it can later be re-exported
  (Samba/NFS) for rogueone backups.

---

## Key decision: raw partition passthrough, NOT Proxmox-managed storage

**Decision (2026-06-10):** the MinIO partition (`sda1`) is handed to the mother VM as a
**raw block device** via `qm set 101 -scsi0 /dev/disk/by-id/...-part1`. Proxmox only records
the device path — it does **not** wrap the disk in a managed storage (no Directory store, no
zvol, no disk image). The XFS filesystem we created on the host *is* the MinIO data store,
seen directly inside the guest.

### Options considered

| Option | What it is | Verdict |
|---|---|---|
| **Raw partition passthrough** (chosen) | `qm set … /dev/disk/by-id/…-part1`; guest gets the bare XFS partition | ✅ Chosen |
| Proxmox-managed storage | Make `sda1` a Directory/LVM/ZFS storage, allocate a VM disk image on it, attach that | ❌ Rejected for this workload |

### Why passthrough (rationale)

1. **Performance on a slow disk.** This drive sustains only ~24 MB/s on writes (measured
   during the Music restore). Wrapping it in a Proxmox storage layer (a raw/qcow2 image on a
   Directory store, or a zvol) stacks a second filesystem/image format on top — more overhead
   and write amplification on a disk that is already the bottleneck. Passthrough is the leanest
   path.
2. **The hypervisor's value-adds are moot or unwanted here.**
   - *Live migration:* impossible regardless — the disk is physically USB-attached to weyland,
     so the VM cannot migrate off weyland with it either way.
   - *Snapshots / vzdump backup:* we do **not** want Proxmox snapshotting or backing up a 4 TB
     object store. MinIO owns its own data; backups belong at the bucket/object layer, not the
     hypervisor. (The passthrough disk is tagged `backup=0` so `vzdump` skips it.)
   - *Thin provisioning:* an object store fills with real bytes — little to thin.
3. **Portability.** The XFS filesystem *is* the MinIO data — unplug the drive and read it on
   any Linux box. No nested image format to extract.

### Consequences accepted

- This disk is **not** visible/managed in the Proxmox storage UI, gets **no** Proxmox
  snapshots, and is **not** in `vzdump` backups. (Acceptable: MinIO data is reproducible
  artifact storage, backed up at the object layer if needed.)
- The mother VM is effectively **pinned to weyland** while this disk is attached (already true
  — the drive is USB-local to weyland).
- Storage management is manual (mount + fstab in the guest), documented below.

---

## Hard dependency: the UAS quirk (drive stalls without it)

The drive is a **Seagate Backup+ Hub** (USB `0bc2:ab38`, internal disk `ST8000DM004`,
WWN `0x5000c500c67e302c`). On the kernel `uas` (USB Attached SCSI) driver it **silently
stalls mid-transfer under sustained load** — the transfer freezes with no error in dmesg or
app logs, and the process dies. This cost hours of debugging during setup.

**Fix (persistent, applied on weyland):** `/etc/modprobe.d/usb-storage-quirks.conf`:
```
options usb-storage quirks=0bc2:ab38:u
```
The `u` (IGNORE_UAS) flag forces the stable bulk-only `usb-storage` transport. Confirm a
healthy bind in dmesg after plugging the drive in:
```bash
dmesg -T | grep -i 'uas\|usb-storage'   # want: "UAS is ignored for this device, using usb-storage instead"
```
Tradeoff: slower (writes ~24–70 MB/s) but does not stall. If a transfer on this drive ever
freezes silently, first check it is not on `uas`. Also watch for
`Cannot enable. Maybe the USB cable is bad?` (flaky-link warning — try a different port/cable).

---

## Disk layout (8TB repartitioned 2026-06-10, GPT)

| Partition | Size | FS | LABEL | UUID | Role |
|---|---|---|---|---|---|
| `sda1` | ~3.9 TiB (4000 GiB) | XFS | `minio` | `d25597f5-357f-4722-8dbf-c8f310b1d242` | MinIO object store (→ mother VM) |
| `sda2` | ~3.4 TiB | ext4 | `data` | `2d5f4cc1-3525-45ae-9b7d-5e51b81b109f` | Music + Linux backups (on weyland host) |

`sda2` ext4 made with `-m 1` (1% root reserve instead of 5%, reclaiming ~135 GB on a pure
data volume). `/mnt/data` holds `Music/` (~500 GB, static) and `linux-backup/` (Timeshift +
DejaDup + rogueone, ~205 GB, hardlink-based).

---

## Setup runbook

### 1. (weyland) UAS quirk — see "Hard dependency" above
Create the modprobe drop-in, then re-plug the drive (no reboot needed):
```bash
echo 'options usb-storage quirks=0bc2:ab38:u' > /etc/modprobe.d/usb-storage-quirks.conf
echo 0bc2:ab38:u > /sys/module/usb_storage/parameters/quirks   # apply to running kernel
# physically unplug + replug the drive, then verify it bound to usb-storage (not uas)
update-initramfs -u -k all   # REQUIRED: usb-storage and uas load from the initramfs at boot
lsinitramfs /boot/initrd.img-$(uname -r) | grep usb-storage-quirks.conf   # must print the file
```
Without the `update-initramfs` step the quirk works only until the next reboot. Found 2026-12-22:
the initramfs (built 2026-05-31) predated the drop-in, so every boot from 2026-07-08 on bound
the drive to `uas`. The host logged 30 `uas_eh_abort_handler` aborts and a device reset on
2026-10-27, and froze silently on 2026-10-25 and 2026-12-22. Check after every host reboot:
`cat /sys/module/usb_storage/parameters/quirks` must print `0bc2:ab38:u`, and
`lsusb -t` must show `Driver=usb-storage` for the Seagate, not `Driver=uas`.

### 2. (weyland) Partition + format
```bash
sgdisk --zap-all /dev/sda
sgdisk -n 1:0:+4000G -t 1:8300 -c 1:minio -n 2:0:0 -t 2:8300 -c 2:data /dev/sda
blockdev --rereadpt /dev/sda            # partprobe is not installed on this host
wipefs -a /dev/sda1 /dev/sda2
mkfs.xfs  -f -L minio /dev/sda1
mkfs.ext4 -F -m 1 -L data /dev/sda2
```

### 3. (weyland) Mount the data partition + persist
```bash
mkdir -p /mnt/data
echo 'UUID=2d5f4cc1-3525-45ae-9b7d-5e51b81b109f /mnt/data ext4 defaults,nofail,x-systemd.device-timeout=30 0 2' >> /etc/fstab
systemctl daemon-reload
mount /mnt/data
```
`nofail` is essential for a USB fstab entry — without it a missing/slow drive drops the host
into emergency mode at boot.

### 4. (weyland) Pass sda1 through to the mother VM (vm 101)
```bash
qm set 101 -scsi0 /dev/disk/by-id/wwn-0x5000c500c67e302c-part1,backup=0
qm config 101 | grep scsi0   # confirm: scsi0: /dev/disk/by-id/wwn-...-part1,backup=0,size=4000G
```
- Uses the **WWN by-id** path (stable hardware id; avoids the `+`/`:` shell-escaping in the
  `usb-Seagate_Backup+_Hub…` name). All of `wwn-…-part1`, `ata-ST8000DM004…-part1`, and
  `usb-Seagate…-part1` point to the same `sda1`.
- `backup=0` keeps `vzdump` from trying to dump the 4 TB store.
- VM 101 is `virtio-scsi-single` with disk hotplug on → the disk appears **live** in the guest,
  no VM restart. Inside the guest it shows as a whole-device XFS (e.g. `/dev/sda`, no partition
  table beneath it) because we passed the host's *partition* through as a raw disk.

### 5. (mother) Mount the MinIO disk + persist
```bash
sudo mkdir -p /mnt/minio
sudo blkid -L minio                     # confirm the guest sees the XFS (e.g. /dev/sda)
echo 'UUID=d25597f5-357f-4722-8dbf-c8f310b1d242 /mnt/minio xfs defaults,nofail,x-systemd.device-timeout=30 0 2' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount /mnt/minio
df -h /mnt/minio
```

### 6. (mother) Deploy MinIO on k3s
Manifests: `nodes/mother/lab/weyland-platform/k8s/minio/` (namespace, pv, pvc, deployment,
service, ingress). Single-drive MinIO, RWO local PV → `/mnt/minio`, `strategy: Recreate`.

**Image:** `alpine/minio:RELEASE.2025-10-15T17-29-55Z` — upstream `minio/minio` was archived
(Oct 2025); `alpine/minio` is the maintained community rebuild of the same last release.

**Secrets (NOT committed):**
```bash
kubectl apply -f ~/lab/weyland-platform/k8s/minio/namespace.yaml
kubectl create secret generic minio-creds -n minio \
  --from-literal=MINIO_ROOT_USER=admin --from-literal=MINIO_ROOT_PASSWORD=weyland_dev_password
kubectl create secret tls weyland-wildcard-tls -n minio \
  --cert=$HOME/certs/weyland-wildcard.pem --key=$HOME/certs/weyland-wildcard-key.pem
kubectl apply -f ~/lab/weyland-platform/k8s/minio/
```

**GOTCHA — non-root write permission:** `alpine/minio` runs as **UID 1000**, but `/mnt/minio`
is `root:root`, so MinIO CrashLoops with `file access denied` creating `/data/.minio.sys`.
Fix: `sudo chown 1000:1000 /mnt/minio` on mother (the deployment pins `runAsUser: 1000`;
`fsGroup` does NOT apply to local PVs, so the on-disk chown is required).

**Validate (functional S3 round-trip):**
```bash
kubectl run mc -it --rm --restart=Never --image=registry.weyland.lab/minio-client:cg-2026-10-22 --overrides='{"spec":{"securityContext":{"runAsUser":0}}}' -n minio --command -- sh
# inside: mc alias set lab http://minio.minio.svc.cluster.local:9000 admin weyland_dev_password
#         mc mb lab/smoke ; echo hi | mc pipe lab/smoke/o ; mc cat lab/smoke/o ; mc rb --force lab/smoke
```

### mc client image — MIRRORED in the lab registry (2026-09-25)
**`minio/mc` no longer exists on Docker Hub** — the whole repository is gone (`repository does not exist`), and
`quay.io/minio/mc` refuses anonymous pulls. The two `mc` CronJobs (`minio/minio-backup`, `data-mesh/lancedb-sync`)
pinned `minio/mc@sha256:a7fe…` and sat in `ImagePullBackOff` from 2026-09-11 to 2026-09-25: **no MinIO backup for
13 days**, and `concurrencyPolicy: Forbid` meant each stuck Job blocked every later run.

They now run `registry.weyland.lab/minio-client:cg-2026-10-22@sha256:f0b1d3d6…` (refreshed from `cg-2026-09-25`) — Chainguard's `mc`
(`cgr.dev/chainguard/minio-client:latest-dev`, the `-dev` variant because the jobs need `sh`) **copied into the lab
registry**, so an upstream deletion can never break the backups again. Chainguard's image runs as uid 65532; the jobs
set `runAsUser: 0` because every file already on the backup PVCs is root-owned (the old image ran as root).

**Refresh the mirror** (new upstream digest → new dated tag → bump both CronJobs' `image:` to the new digest):
```
[rogueone] docker buildx imagetools inspect cgr.dev/chainguard/minio-client:latest-dev
```
```
[rogueone] docker buildx imagetools create -t registry-push.weyland.lab/minio-client:cg-<YYYY-MM-DD> cgr.dev/chainguard/minio-client:latest-dev@<digest>
```
Verify against the live store before bumping (read-only): `mc alias set src http://mother:30990 …` then `mc ls src/tofu-state`.
The push goes to `registry-push.weyland.lab` (since B211 `registry.weyland.lab` is pull-only and refuses a push). Check
the new digest's packages first (`docker run --rm --entrypoint sh <image> -c 'apk list --installed | grep -E "^(mc|ca-certificates-bundle)-"'`).
**Last refresh 2026-10-22** → `cg-2026-10-22` (`sha256:f0b1d3d6…`): `mc` r24 → r27 and `ca-certificates-bundle` r1 → r3 (the
advisories of 2026-10-21/22); proven by an on-demand `minio-backup` run on the new image after the bump.

**Why no CRITICAL alert fired for 13 days.** `ScheduledBackupFailed` (critical) matches `kube_job_status_failed` —
but a pod stuck in `ImagePullBackOff` never FAILS; the Job stays active forever. Only the warning-level
`ScheduledJobStale` / `KubeJobNotCompleted` fired, every 4h, among ~12 standing warnings (~300 Telegram
messages/day). A backup that cannot start must page as loudly as one that fails — **fixed 2026-09-25:** the
backups' `ScheduledJobStale` rule is now `critical` (see pr-lifecycle.md § budgets), so this outage pages on day 2.

### 7. Web UI — Filestash (the MinIO console is dead)
**The MinIO community web console was stripped/removed in 2025** — login fails with a
"network error" by design. Do NOT chase it; `minio.weyland.lab` (console ingress) is a no-op.
Manage MinIO via `mc`/S3 API, and browse via **Filestash** instead.

Manifest: `k8s/minio/filestash.yaml` (`machines/filestash:latest`), at `https://files.weyland.lab`.
Reuses the `weyland-wildcard-tls` secret in the `minio` namespace. Config persists in the
`filestash-data` PVC.

Post-deploy (one-time, in the Filestash admin UI):
1. Set a Filestash admin password.
2. **Storage** → S3 backend; **Authentication Middleware** → `passthrough` → in the attribute
   mapping enter: Access Key `admin`, Secret `weyland_dev_password`,
   **Endpoint** `http://minio.minio.svc.cluster.local:9000`, Region `us-east-1`.
   (No path-style checkbox — Filestash auto-uses path-style when a custom Endpoint is set.)

**GOTCHA — scheme-doubled redirect / phantom NXDOMAIN:** do NOT set `APPLICATION_URL` to a full
URL, and ensure the persisted config's `general.host` is a **bare host** (`files.weyland.lab`,
no `https://`). With a scheme included, Filestash builds `http://https//files.weyland.lab`,
and the browser then tries to resolve a host literally named `https` → `DNS_PROBE_FINISHED_NXDOMAIN`
(which looks like a DNS problem but is not). The value lives in
`/app/data/state/config/config.json` in the PVC (env seeds it once, then the file wins).

## Access (day-to-day)
- **CLI (`mc`) from rogueone:** `mc alias set weyland https://s3.weyland.lab admin weyland_dev_password`,
  then `mc ls/cp/mirror weyland/<bucket>`. (Binary: `dl.min.io/client/mc/release/linux-amd64/mc`.)
- **Web browser:** `https://files.weyland.lab` (Filestash).
- **In-cluster workloads** (Dagster, tool server, etc.): S3 SDK → `http://minio.minio.svc.cluster.local:9000`.
- **External S3 endpoint** (you, from rogueone): `https://s3.weyland.lab` (TLS, trusted mkcert cert).
  Both `s3.weyland.lab` and `files.weyland.lab` need a `192.168.1.243` line in rogueone's `/etc/hosts`.

---

## Backup mirror — restore drill (2026-10-13)

The `minio-backup` CronJob (`k8s/minio/backup.yaml`, 22:30 NY) mirrors the buckets in its `for b in …` list to PVC
`minio-backup` on mother's NVMe. A restore is proven per bucket by a one-off Job that `scripts/minio-restore-drill.sh`
prints: it mounts the backup PVC **read-only**, mirrors `/backup/minio/<bucket>` into a scratch bucket
`restore-drill-<bucket>`, and passes only when the scratch bucket matches the backup exactly (same object count,
`mc diff` empty). The scratch bucket is always removed. It also reports how far the live bucket has moved since the
backup, for information. The image and credentials are read from the CronJob manifest, so the drill cannot drift; the
generator refuses a bucket the CronJob does not mirror.

1. Optional, to drill data newer than last night's run: back up now (mother):
   ```
   kubectl -n minio create job minio-backup-manual-$(date +%s) --from=cronjob/minio-backup
   ```
   Wait for `Complete`: `kubectl -n minio get jobs -l job-name --sort-by=.metadata.creationTimestamp | tail -2`.
2. Run the drill for one bucket (from rogueone; the generator is in the repo):
   ```
   bash /home/edwardmangini/IdeaProjects/weyland/scripts/minio-restore-drill.sh ai-sessions | ssh emangini@mother 'KUBECONFIG=$HOME/.kube/config kubectl create -f -'
   ```
3. Read the verdict (mother): `kubectl -n minio logs -l app=minio-restore-drill,bucket=ai-sessions --tail=5` (drills
   generated before 2026-10-13 15:55 UTC carry the labels on the Job only: `kubectl -n minio logs job/<name>`).
   `DRILL OK bucket=… backup_objects=N restored_objects=N differences=0 …` passes; `DRILL FAIL …` names the cause
   (no backup on the PVC, an empty backup, a leftover scratch bucket, a failed mirror, a count or content mismatch)
   and the Job fails. Record the result in [dr.md](../dr.md) (Last restore test). The Job deletes itself after 24 h.

A real restore uses the same mirror with the live bucket as the target: `mc mirror /backup/minio/<bucket> src/<bucket>`
from a pod that mounts the PVC (the drill's manifest, with `D` set to the bucket). Drill first.

## Backup mirror — application-level rehearsal (B273, first run 2026-12-14)

The restore drill above proves the mirror's BYTES come back. This proves each bucket's own consumer can read the mirror
and gets what it gets from live:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/minio-restore-rehearsal.sh aidlc-kb
```

(or `ai-sessions`, `tofu-state`). It runs one throwaway pod on mother in namespace `minio` with no network. Its
`rclone serve s3` sidecar (`rclone/rclone:1.76.1`, pinned by digest) serves the `minio-backup` mirror read-only as S3,
behind a key made for the run, so no live MinIO credential enters the pod. The consumer reads it:
- `aidlc-kb`, `ai-sessions`: the live Dagster user-code image (by digest) runs the assets' own readers
  (`_read_minio_docs`, `_read_minio_sessions`). Live is read by the same reader, inside live's user-code pod.
- `tofu-state`: OpenTofu 1.12.6 (the version rogueone runs, pinned by digest) runs `tofu state list` on all four
  stacks through an S3 backend. Live is read the same way from rogueone, through MinIO's NodePort 30990.

Both sides print a manifest (keys and hashes, never content), and
`scripts/lib/minio-restore-rehearsal/bucket_facts.py compare` is the verdict:
- the KB must match live exactly;
- every copied session summary must be in live, unchanged or grown since (a later `ended_at`: sessions keep writing);
- each tofu stack must have live's lineage, and at the same serial the same resources.

`--break` serves an EMPTY bucket in place of the mirror and must FAIL. The `mlflow` bucket is proven by MLflow
itself: `scripts/pg-app-restore-rehearsal.sh mlflow` serves its artifacts from this mirror
([mlflow.md](mlflow.md)).

**2026-12-14:**
- `aidlc-kb`: 511 of 511 documents match live.
- `ai-sessions`: 168 copied; 167 match live, 1 grew since and 1 was added since.
- `tofu-state`: 4 of 4 stacks match live, 68 resources.
- Each `--break`: FAIL (KB and sessions: "the copy holds 0"; tofu: "No state file was found").

Two things it found:
- **`tofu init` also installs the providers the STATE references.** With no network that fails, but only after the
  backend is configured, and `tofu state list` needs no providers. So the script gives tofu an empty `-plugin-dir`,
  ignores init's exit code, and requires its "Successfully configured the backend" line instead.
- **Sort in C order before hashing.** GNU `sort` under en_US.UTF-8 orders resource addresses differently from busybox,
  so the same state hashed differently in the pod and on rogueone, and the first run FAILed.

## Replica on timberback (B134, 2026-11-16)

A second MinIO, `minio-replica` (`k8s/minio/replica.yaml`), runs on **timberback**: a second machine, so a USB failure
or a mother failure no longer takes the only copy. The `minio-replica-sync` CronJob (00:25 NY) copies **every**
bucket from the primary (`rogueone-backup` included), into
**versioned** buckets whose lifecycle keeps noncurrent versions for **30 days**: an overwrite or a delete upstream
leaves the previous version restorable for 30 days. After each bucket's `mc mirror` the job runs `mc diff` and fails on
any object that was on the primary **before that bucket's sync started** but is missing or stale on the replica; objects
written or deleted DURING the copy (Loki, Tempo, Langfuse write by the second) are counted (`written-during-sync`,
`deleted-upstream`) and caught by the next run. A strict diff failed on `loki-chunks` (2026-11-16). An empty bucket list or
an unreadable side fails the Job too. Tested locally against real MinIO (empty, normal, live writer, a real miss). A failed or stale run pages critical (`ScheduledBackupFailed`,
`ScheduledJobStale` 26 h). Still the same house: not an off-site copy (`dr.md` gap 5).

In-cluster only: `http://minio-replica.minio.svc.cluster.local:9000`, the primary's credentials (`minio-creds`).

**The core Postgres dumps are NOT a MinIO bucket.** `postgres-backup` writes them as plain files into
`/mnt/minio/backups/pg`, inside MinIO's directory, and MinIO does not list them (the `backups` bucket shows 0 objects). The
`minio-replica-pgdumps` CronJob (00:30 NY, pinned to mother) mounts that directory read-only and mirrors the
`weyland-all-*.sql.gz` files into the replica's versioned `pg-dumps` bucket, then checks every dump's size there. The disk
keeps 7; the replica keeps each rotated-out dump 30 more days. Restore one: `mc cp dst/pg-dumps/weyland-all-<date>.sql.gz .`
(or `--version-id` for a rotated-out one), then the core restore in `runbooks/backups.md`.

The sync Job runs **on timberback** with a 6 GiB limit: the first copy OOM-killed twice at 1 GiB on mother (2026-11-16),
early in `datasets`, whose many small lakeFS objects make `mc mirror` / `mc diff` listings large.

1. **The first full copy (~1 TB) is started by hand**, not left to 00:25 (mother):
   ```
   kubectl -n minio create job minio-replica-first-$(date +%s) --from=cronjob/minio-replica-sync
   ```
   Follow it: `kubectl -n minio logs -f job/<name>`. Pass: the last line is
   `minio replica complete: N bucket(s) mirrored and verified`.
2. **Restore one object, or an older version of it**, from any pod with `mc` and the credentials (the sync Job's image
   and env): `mc ls --versions dst/<bucket>/<key>` lists the history; `mc cp --version-id <id> dst/<bucket>/<key> src/<bucket>/<key>`
   puts that version back on the primary.
3. **Restore drill (first run 2026-11-17, PASSED; re-run 2026-11-17 as a Job, PASSED; repeat after any change to the sync):**
   the one-shot read-only Job `nodes/timberback/checks/minio-replica-drill.yaml` runs all three checks below and fails
   closed (`kubectl apply -f /home/edwardmangini/IdeaProjects/weyland/nodes/timberback/checks/minio-replica-drill.yaml`,
   then `kubectl -n minio logs job/minio-replica-drill`; walkthrough in `docs/demos/backup-restore.md` § MinIO replica).
   By hand: from any pod with `mc` and the credentials (the sync Job's image and env), with `dst` the replica:
   - **a Postgres dump:** `mc cat dst/pg-dumps/<newest>.sql.gz | sha256sum` equals `sha256sum` of the same file in
     `/mnt/minio/backups/pg/` on mother, and `mc cat dst/pg-dumps/<newest>.sql.gz | gzip -t` passes. 2026-11-17:
     `weyland-all-20261117.sql.gz`, sha256 `a6099c51…` on both, gzip OK, `pg_dumpall` header present.
   - **history:** `mc ls -r --versions dst/loki-chunks | grep -m1 " DEL "` finds an object deleted upstream; its older
     version reads back with `mc cat --version-id <id> dst/loki-chunks/<key>` (2026-11-17: 861 bytes, while the current
     read fails as deleted).
   - **an irreplaceable object:** `mc cat src/mlflow/<key> | sha256sum` equals `mc cat dst/mlflow/<key> | sha256sum`
     (2026-11-17: `genre-classifier/.../MLmodel`, `42116172…` on both).
   Record the result in [dr.md](../dr.md).

## Operational notes / gotchas

- **After a weyland reboot or drive re-plug:** the UAS quirk persists (modprobe.d), and the
  host `/mnt/data` re-mounts via fstab. The passthrough (`scsi0` in vm 101's config) persists
  too, so the guest disk returns on the next VM start. If the guest doesn't see it after a live
  re-plug, rescan in the guest: `for h in /sys/class/scsi_host/host*/scan; do echo '- - -' | sudo tee $h; done`.
- **Do not pass the whole `/dev/sda`** to the VM — only `…-part1`. The host keeps `sda2`
  mounted at `/mnt/data`; handing the whole disk to the guest would collide with that.
- **No Proxmox-level backup/snapshot of MinIO data** (by design — see decision above). Back up
  at the bucket/object layer if/when needed.
- **Slow drive:** ~24 MB/s sustained writes. Keep MinIO throughput expectations modest; this is
  a homelab artifact/model store, not a high-IOPS tier. Revisit the drive choice if it bites.
- **To unwind the passthrough:** `qm set 101 --delete scsi0` (then the disk is host-only again).
- **Repairing the MinIO filesystem** (after `XFS (sda): Metadata corruption detected` on mother
  or MinIO `structure needs cleaning`). Repair from the HOST while the mother VM is off, so
  nothing has it mounted and no Argo change is needed. MinIO, and everything on mother, is down
  for the window. Back out first: check that the timberback replica's last sync succeeded.
  ```bash
  # (weyland) VM off and kept off across a host reboot
  qm shutdown 101 --timeout 300 && qm set 101 --onboot 0
  xfs_repair -n /dev/disk/by-id/usb-Seagate_Backup+_Hub_BK_NA9R6S7K-0:0-part1   # dry run, changes nothing
  xfs_repair /dev/disk/by-id/usb-Seagate_Backup+_Hub_BK_NA9R6S7K-0:0-part1      # the repair
  qm set 101 --onboot 1 && qm start 101
  ```
  If `xfs_repair` refuses because the log is dirty, start the VM once so mother mounts and
  replays the log, shut it down again, and re-run. Use `-L` (zeroes the log, loses its pending
  changes) only as a last resort. Files it cannot reattach land in `lost+found`. Written
  2026-12-22 for damage that began 2026-12-06 and touched 20 expired `loki-chunks` objects.

---

## Provenance
Set up 2026-06-10/11. Original drive contents (Music + Linux backups) were staged to
`rpool/usb-stage` on weyland, the drive repartitioned, and the data restored to `sda2`
(file-count verified). Staging reclaimed 2026-06-11 (`zfs destroy rpool/usb-stage`) after
MinIO + Filestash were validated. Data on `sda2` is adequately protected: Music is also backed
up to **Google Cloud**, and the Linux backups are redundant (rogueone holds the originals).
