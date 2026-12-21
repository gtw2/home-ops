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

| Cluster              | Namespace        | ObjectStore          | Folder in `s3://postgresql/` |
| -------------------- | ---------------- | -------------------- | ---------------------------- |
| `postgres17`         | `database`       | `postgres-garage`    | `postgres-pg18-v1`           |
| `immich17`           | `media`          | `immich-garage`      | `immich-pg18-v1`             |
| `kritika-postgres`   | `kritika-system` | `kritika-postgres`   | `kritika/pg18`               |
| `authentik-postgres` | `security`       | `authentik-postgres` | `authentik/pg18`             |
| `litellm-postgres`   | `llm`            | `litellm-postgres`   | `litellm/pg18`               |
| `grafana-postgres`   | `observability`  | `grafana-postgres`   | `grafana/pg18`               |
| `minecraft-postgres` | `games`          | `minecraft-postgres` | `minecraft/pg18`             |
| `openwebui-postgres` | `llm`            | `openwebui-postgres` | `openwebui/pg18`             |
| `prowlarr-postgres`  | `downloads`      | `prowlarr-postgres`  | `prowlarr/pg18`              |
| `radarr-postgres`    | `downloads`      | `radarr-postgres`    | `radarr/pg18`                |
| `romm-postgres`      | `games`          | `romm-postgres`      | `romm/pg18`                  |
| `scrob-postgres`     | `media`          | `scrob-postgres`     | `scrob/pg18`                 |
| `sonarr-postgres`    | `downloads`      | `sonarr-postgres`    | `sonarr/pg18`                |

Clusters built on the cnpg component (below) archive to
`<app>/pg<major>`.

The restore stops at the last archived WAL file. Before a planned rebuild,
archive the current one:

```sh
kubectl cnpg psql <cluster> -n <namespace> -- -c 'select pg_switch_wal();'
```

A Cluster created for the first time has no backup to restore. Create it with
`bootstrap.initdb` and without the annotation, so that the empty-archive check
still guards its folder. Once the first base backup exists, change it to
`recovery` and add the annotation. For a component cluster, the `initdb`
sub-component does this (below).

Never run a second Cluster that archives to a live Cluster's folder, such as a
restore test. Give a test Cluster its own `serverName`, and restore it from
the live folder through its external cluster. A test Cluster built on the cnpg
component gets its own folder from an `APP` of its own.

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

For a cluster built on the cnpg component, add the next major to the catalog
first, then raise `CNPG_MAJOR`. The folder follows the major
(`<app>/pg<major>`), and CloudNativePG takes the extension images for the new
major from the catalog during `pg_upgrade`.

## The cnpg component

[`components/cnpg`](../../../components/cnpg/) gives an app a CloudNativePG
cluster of its own, `<app>-postgres`, adapted from
[onedr0p's](https://github.com/onedr0p/home-ops/tree/main/kubernetes/components/cnpg).
CloudNativePG creates the database and its owner, both named after the app,
and writes the owner's credentials to the Secret `<app>-postgres-app`, with
the keys `host`, `port`, `dbname`, `user`, `password`, `uri` and `jdbc-uri`
(`host` is the `-rw` service's short name; `fqdn-uri` uses the full one). There is no
superuser, so the app needs no postgres-init container.

The component holds the Cluster (2 instances, synchronous when the standby is
healthy, switchover updates, one instance per node on `openebs-hostpath`), its
ObjectStore and S3 credentials, a PodMonitor and a daily ScheduledBackup. The
image of each major, with its extension images, comes from the `postgresql`
ClusterImageCatalog in [`catalog/`](./catalog/).

The app's Flux Kustomization for its database adds the component and sets the
variables in `postBuild.substitute`:

| Variable        | Required | Default | Meaning                           |
| --------------- | -------- | ------- | --------------------------------- |
| `APP`           | yes      |         | Names the cluster, database, owner and folder; unique across namespaces, as the bucket is shared |
| `CNPG_MAJOR`    | yes      |         | Postgres major, a catalog entry  |
| `CNPG_CAPACITY` | no       | `5Gi`   | Volume size of each instance      |
| `CNPG_MEMORY`   | no       | `1Gi`   | Memory limit of each instance     |

It must depend on `cloudnative-pg-catalog` and
`cloudnative-pg-plugin-barman-cloud` (namespace `database`), so that the
catalog and the plugin exist before the Cluster.

Sub-components:

- `cnpg/vchord` loads VectorChord, with its image from the catalog. A Database
  resource creates the extension.
- `cnpg/initdb` is for the first deploy: it creates an empty database with
  `initdb`. The ScheduledBackup takes a base backup as soon as the cluster
  exists. Remove the sub-component after that, in a second change; until then
  the `PostgresInitdbBootstrap` alert fires.
- `cnpg/import`, listed after `cnpg/initdb`, fills that database from one on
  another cluster (postgres17 by default) with pg_dump and pg_restore, as a
  one-time copy when the cluster is created. It needs `CNPG_IMPORT_DATABASE`,
  `CNPG_IMPORT_USER` (normally the database's owner) and a Secret holding
  that role's password, `CNPG_IMPORT_SECRET` with key `CNPG_IMPORT_SECRET_KEY`;
  `CNPG_IMPORT_HOST` changes the source. Owners and grants aren't copied:
  everything belongs to the new owner. Anything the app writes to the old
  database after the dump is lost, so scale its Deployments to 0 just before
  the change is merged, and keep them there until the Cluster is Ready. A
  `healthCheckExprs` check on the Cluster's `Ready` condition, with the app's
  Kustomization depending on the database's, holds the app back until then;
  its Helm upgrade restores fixed replica counts. An HPA doesn't scale up from
  0, so scale those Deployments back by hand. Remove the sub-component with
  `cnpg/initdb`.

Patch the Cluster by kind, not by name, in the app's own `kustomization.yaml`:
its name is still `${APP}-postgres` when kustomize runs, and the parent
Kustomization's defaults replace a Flux Kustomization's `patches`. kritika's
database does this to keep its own owner Secret.
