---
name: adding-an-app
description: Use when adding a new app or service to the cluster, or a volume, database, login, address, backup or monitoring to one that exists. Gives the files and their order, which component to use for what, what the user has to do first, and the checks before the pull request. For a game server read the game-servers skill too.
---

# Adding an app

Copy the closest app that exists and change it. Do not write one from memory.

| The app | Copy |
| --- | --- |
| Small, with a volume | `kubernetes/apps/media/wizarr` |
| With a Postgres database | `kubernetes/apps/downloads/radarr` |
| With a Redis-compatible store | `kubernetes/apps/games/romm` |
| A game server | `kubernetes/apps/games/valheim` |

## Ask first

- Who should reach it: only the house, or the internet?
- Does it have a login of its own?
- What would be lost if its data were gone?

And tell the user what only they can do: **create the 1Password item and its fields
before the merge.** A field that is missing stops the whole Secret.

## The files

```
kubernetes/apps/<namespace>/<app>/
  ks.yaml                  Flux Kustomization: components, dependsOn, variables
  app/kustomization.yaml   the list of files
  app/helmrelease.yaml     app-template
  app/externalsecret.yaml  only if it has secrets
```

Add `./<app>/ks.yaml` to `kubernetes/apps/<namespace>/kustomization.yaml`. Without
that line nothing happens, and nothing complains.

## Rules

- **Image:** tag and digest, `tag: v1.2.3@sha256:...`. Get the digest from the
  registry, never invent one: `.agents/skills/reviewing-pull-requests/references/registry.md`.
- **No image published?** It gets a repository of its own. No Dockerfiles here.
- **Secrets:** from 1Password with an ExternalSecret, named `<app>-secret`. Never a
  value in the repository, and no new `*.sops.yaml`.
- **Names with the domain** are written `<app>.${SECRET_DOMAIN}`.
- **Telemetry and update checks:** off, if the app has a setting for it.
- **Resources:** a memory limit with room. No CPU limit, and no tight memory limit
  taken from a graph: short peaks do not show there.
- **Security:** not root, `readOnlyRootFilesystem: true`, no capabilities, as far as
  the image allows it.
- **Comments:** two lines at most. More goes into a `README.md` beside the app.
- `${...}` that Flux should not fill in needs
  `kustomize.toolkit.fluxcd.io/substitute: disabled` on that object.

## What it needs

`kubernetes/components/README.md` explains each component and its variables.

| Need | Use |
| --- | --- |
| A volume with backups | component `kopiur/backup`, with `APP` and `KOPIUR_CAPACITY`, and `existingClaim: <app>` |
| Files owned by another user than 1000 | `KOPIUR_PUID` and `KOPIUR_PGID` too, or the backup can be empty without an error |
| Postgres | component `cnpg`. The first deploy is special: `kubernetes/apps/database/cloudnative-pg/readme.md` |
| Redis | component `dragonfly` |
| A page for the house | a route on `envoy-internal` |
| A page for the internet | a route on `envoy-external`. Ask the user, and only with a login |
| A login for an app that has none | component `gateway-login` |
| A restart when a Secret changes | the annotation `reloader.stakater.com/auto: "true"` |
| A tile on the homepage | the `gethomepage.dev/*` annotations on the route |
| An alert when the page is down | internal: a line in `observability/blackbox-exporter/lan/probes.yaml`. External: nothing, gatus finds the route by itself. The annotation `gatus.home-operations.com/endpoint` changes what counts as healthy |
| An alert when an internal page is open to the internet | nothing, gatus does that too |
| The gateway, tank, nas or iDRAC | an exception in `kube-system/cilium/app/infra-egress.yaml`, or it is blocked |

## Before the pull request

```sh
kustomize build kubernetes/apps/<namespace> >/dev/null
kustomize build kubernetes/apps/<namespace>/<app>/app
grep -rn '\${' kubernetes/apps/<namespace>/<app>   # does Flux know each of these?
```

Then open the pull request with a title like `feat(<app>): add <app>`. List what the
user has to do before the merge. Do not merge it. Afterwards: the
`checking-a-rollout` skill.
