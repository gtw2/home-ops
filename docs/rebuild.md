# Rebuilding the cluster

For when the cluster is gone: etcd lost (there are no etcd snapshots), or new
hardware. Everything comes back from this repository, 1Password and the backups
on tank. Flux does most of it in the right order; the work is in getting to
Flux, and in checking that each layer restored data rather than started empty.

What has been tested and what has not is at the [end](#tested-and-not-tested).

> [!CAUTION]
> Step 3 wipes the Ceph disks. Rook clears any disk that belongs to another
> Ceph cluster (`wipeDevicesFromOtherClusters`), and the old one counts. If
> anything on the old cluster might still be saved, do that first.

## What comes back

| Data | From | Loses at most |
| --- | --- | --- |
| App volumes | kopiur, the Kopia repository on tank | about 1 hour |
| Databases | Garage, base backup and WAL | about 1 hour (see below) |
| ownCloud files | Garage, and ocis's own volume | about 1 hour |
| Media, photos, downloads | on tank, never in the cluster | nothing |

Databases archive their WAL every 5 minutes while they are in use, but Garage
can only find what its index knew at the index's last hourly backup. Only when
Garage itself survived is it 5 minutes.

Not backed up, so they start empty: metrics and logs, installed games and
Steam libraries, Sonarr's and Radarr's volumes (their data is in Postgres), and
the creative Minecraft world (`task minecraft:refresh-creative` makes a new one).

## Before you start

- A clone of this repository on `main`, and `mise install` for the tools.
- `age.key` in the root of the clone. Nothing below works without it.
- 1Password and GitHub reachable.
- tank up, with the NFS exports of `/mnt/silo/k8s/kopia` and
  `/mnt/silo/k8s/garage`. If tank is lost too, `nas.internal` has a daily copy
  in `sega/backup/tank/k8s`. It is encrypted, and opens only with the key of
  tank's `silo` pool. Put it back on tank before step 3.
- The UniFi gateway up: it serves DNS for `*.internal` and is the BGP peer.

## 1. Talos

Keep `talos/talsecret.sops.yaml` as it is. It holds the cluster's identity, and
the configs are rendered from it.

Bring every node to maintenance mode. If Talos still answers,
`task talos:reset NODE=<node>` does that. Otherwise boot the installer, as in
[Adding the GPU node](talos.md#adding-the-gpu-node), with the node's own
schematic from `talos/cluster.yaml`.

A node in maintenance mode has an address from DHCP, not its final one, which
is where `task bootstrap:talos` would send its config. So apply by hand, with
the address on the node's console. The DHCP pool has five addresses for six
nodes, so go one at a time, `talos-1` to `talos-3` first:

```sh
task bootstrap:talosconfig
task talos:render NODE=talos-1 | talosctl -n <maintenance-ip> apply-config --insecure --file /dev/stdin
```

## 2. Kubernetes

Once, on one control plane node only:

```sh
talosctl -n 10.10.40.21 bootstrap
talosctl -n 10.10.40.21 kubeconfig . --merge=false --force
kubectl get nodes   # all six listed; NotReady is right, there is no network yet
```

## 3. Flux

```sh
task bootstrap:apps
```

This installs the CRDs, Cilium, CoreDNS, Spegel, cert-manager and Flux, and the
two secrets that have to exist before 1Password works. From here Flux
continues alone. Watch it with:

```sh
flux get kustomizations -A --status-selector ready=false
```

## 4. Check each layer, in this order

Flux waits for most of these itself. A layer that is stuck holds up everything
below it, so look at the first one that is not right.

| | Layer | Check | Right when |
| --- | --- | --- | --- |
| 1 | 1Password | `kubectl get clustersecretstore` | `Valid` |
| 2 | Ceph | `kubectl -n rook-ceph get cephcluster` | `HEALTH_OK` or `HEALTH_WARN` |
| 3 | Kopia repository | `kubectl get clusterrepositories.kopiur.home-operations.com` | `Ready` |
| 4 | Garage | `kubectl -n storage exec deploy/garage -- /garage bucket list` | lists `postgresql` and `ocis-data` |
| 5 | Databases | `kubectl get clusters.postgresql.cnpg.io -A` | all healthy |
| 6 | Apps | `flux get helmreleases -A --status-selector ready=false` | empty |

**Garage is the one to look at closely.** It needs its index, the `garage-meta`
volume, back from Kopia. With an empty index it starts without a single bucket,
although all its blocks are still on tank, and no database can be restored. Do
not create buckets or a layout to get past that: restore the volume. See
[its readme](../kubernetes/apps/storage/garage/readme.md#backups).

**Databases do not wait for Garage.** Their pods fail and retry until it
answers. They should recover within about 5 minutes after that. If one does not,
read the log of its first pod. How they restore is in the
[cloudnative-pg readme](../kubernetes/apps/database/cloudnative-pg/readme.md#restores).

## 5. Look for apps that started empty

A volume whose backup is not found starts empty, so that a new app can be
deployed, and nothing reports it as an error. List them:

```sh
kubectl get restores.kopiur.home-operations.com -A -o json | jq -r '
  .items[] | select(any(.status.claims[]?; .resolved.resolution == "NoSnapshot"))
  | "\(.metadata.namespace)/\(.metadata.name)"'
```

After a rebuild this should print nothing. For anything it does print, stop its
backups the same day. They now save the empty volume every hour, and retention
(24 hourly, 7 daily) pushes the last good backup out within a week:

```sh
flux suspend kustomization <app> -n <namespace>   # or Flux undoes the next line
kubectl -n <namespace> patch snapshotschedules.kopiur.home-operations.com <app> \
  --type merge -p '{"spec":{"schedule":{"suspend":true}}}'
```

Two backups are not named after their Kustomization: `garage-meta` belongs to
`garage`, and `sdtd-data` to `sdtd`. Backups are found by
`<policy>@<namespace>:/data`, so look first for a policy or namespace that was
renamed.

Last, check that new backups are being made: `kubectl get snapshotpolicies.kopiur.home-operations.com -A`
after an hour, and `kubectl get backups.postgresql.cnpg.io -A` for the
databases, which take one as soon as they are up.

## Testing a restore

Both tests leave the app and its backups alone. Delete everything they create
afterwards. Compare the result with the live data: "Completed" only means that
the job ended.

**An app volume.** `Fail` makes a missing backup an error here:

```yaml
apiVersion: kopiur.home-operations.com/v1alpha1
kind: Restore
metadata: { name: restore-test, namespace: media }
spec:
  credentialProjection: { enabled: true }
  policy: { onMissingSnapshot: Fail }
  source: { fromPolicy: { name: tautulli, offset: 0 } }
  target: { populator: {} }
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: restore-test, namespace: media }
spec:
  accessModes: [ReadWriteOnce]
  dataSourceRef: { apiGroup: kopiur.home-operations.com, kind: Restore, name: restore-test }
  resources: { requests: { storage: 15Gi } }   # at least the app's own size
  storageClassName: ceph-block
```

**A database.** It must be in the app's namespace, and must have no `plugins`
entry: that is what would make it archive into the live folder.

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata: { name: sonarr-restore-test, namespace: downloads }
spec:
  instances: 1
  imageCatalogRef: { apiGroup: postgresql.cnpg.io, kind: ClusterImageCatalog, name: postgresql, major: 18 }
  storage: { size: 5Gi, storageClass: openebs-hostpath }
  bootstrap:
    recovery: { source: sonarr-postgres-backup, database: sonarr }
  externalClusters:
    - name: sonarr-postgres-backup
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters: { barmanObjectName: sonarr-postgres, serverName: pg18 }
```

## Tested and not tested

Tested on 2026-12-29:

- An app volume: Tautulli, 31MB in 43 seconds, identical to the live files.
- Databases: Scrob in 51 seconds, and Sonarr (129MB) in 71 seconds, up to the
  last archived WAL file.
- `task bootstrap:apps` against a simulated cluster, without its SOPS step.
- The checks in steps 4 and 5, on the running cluster.

Not tested:

- The whole procedure on real nodes, and how long it takes.
- Step 1: whether the Intel nodes get a DHCP address in maintenance mode, with
  their 10G ports in an LACP bond on the switch.
- Rook taking over the disks of the old cluster.
- Garage starting from a restored index.
- Databases waiting for Garage. The retry is from the CloudNativePG 1.31 source.
