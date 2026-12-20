# cloudnative-pg

## S3 Configuration

Backups go to Garage through the Barman Cloud plugin (`cluster/objectstore.yaml`):
the `postgresql` bucket, with the `cnpg-key` access key stored in the 1Password
item `garage-cnpg`. Creating the bucket and key is covered in
[the Garage readme](../../storage/garage/readme.md#buckets-and-keys).

## Restores

Every Cluster restores from the folder it archives to: its `bootstrap.recovery`
source is an external cluster with the same ObjectStore and `serverName` as the
Barman Cloud plugin. CloudNativePG reads `bootstrap` only when it creates a
Cluster, so this does nothing to a running database. When a Cluster is
rebuilt, CloudNativePG restores the latest base backup from that folder,
replays the archived WAL, and archives on into the same folder in a new
timeline. The empty-archive check would refuse a folder that already holds
backups, so each Cluster sets `cnpg.io/skipEmptyWalArchiveCheck: enabled`.

| Cluster            | Namespace        | ObjectStore       | Folder (`serverName`) |
| ------------------ | ---------------- | ----------------- | --------------------- |
| `postgres17`       | `database`       | `postgres-garage` | `postgres-pg18-v1`    |
| `immich17`         | `media`          | `immich-garage`   | `immich-pg18-v1`      |
| `kritika-postgres` | `kritika-system` | `kritika-garage`  | `kritika-postgres-v1` |

The restore stops at the last archived WAL file. Before a planned rebuild,
archive the current one:

```sh
kubectl cnpg psql <cluster> -n <namespace> -- -c 'select pg_switch_wal();'
```

A Cluster created for the first time has no backup to restore. Create it with
`bootstrap.initdb` and without the annotation, so that the empty-archive check
still guards its folder. Once the first base backup exists, change it to
`recovery` and add the annotation.

Never run a second Cluster that archives to a live Cluster's folder, such as a
restore test. Give a test Cluster its own `serverName`, and restore it from
the live folder through its external cluster.

## Major upgrades

`pg_upgrade` restarts the timeline at 1, so each Postgres major archives to a
folder of its own: `postgres-pg18-v1` and `immich-pg18-v1` began at the upgrade
to 18. In the change that raises the major, point the plugin's `serverName`,
the recovery source and the external cluster at the new folder together. Then
take a base backup as soon as the upgrade completes; until it does, a rebuild
has nothing to restore:

```sh
kubectl cnpg backup <cluster> -n <namespace> --method plugin --plugin-name barman-cloud.cloudnative-pg.io
```
