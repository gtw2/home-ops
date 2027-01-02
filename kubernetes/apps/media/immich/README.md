# immich

```
app/   the server, machine learning, settings and network rules
db/    changes to the database from components/cnpg
```

## The database user

`immich` is a superuser. Immich needs that only to update the `vchord` extension
when the image brings a newer one. Without it, Immich drops its search indexes,
fails the update and does not start.

It is a risk: a superuser can run programs in the database container, which can
read the backup credentials that all clusters share. To take the right away, let
CloudNativePG update `vchord` through a Database resource, and change its version
in the same commit as the image in
`database/cloudnative-pg/catalog/clusterimagecatalog.yaml`.

## What it may reach

Immich decodes photos and videos that people upload, so a harmful file could run
code in the pod. `app/networkpolicy.yaml` allows only what it needs. Nothing on
the internet is open to the server:

- The browser fetches the map, not the server, and place names come with the
  image.
- The version check is off; Renovate does that.
- No workflow plugin is set up. One that calls out needs a rule.

Look for blocked connections on the pod's node:

```sh
kubectl -n kube-system exec <cilium pod> -- cilium-dbg monitor --type drop
```
