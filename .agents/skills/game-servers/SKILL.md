---
name: game-servers
description: Use for the game servers in the games namespace (Valheim, 7 Days to Die, Dune, Minecraft, Palworld, Satisfactory, Factorio, Icarus, Enshrouded, Dragonwilds, Windrose) and for game streaming. Covers which are running, starting and stopping, players who cannot connect, updates, settings and mods, and adding a new server.
---

# Game servers

In `kubernetes/apps/games/<game>/`. **Read the game's `README.md` first if it has
one:** sdtd, dune, minecraft, valheim and games-on-whales (streaming) have their own
rules.

## Before you change anything

People play on these. Stopping, restarting, and merging a change to a game that is
running throw everybody out, and may lose the last minutes.

**Always ask the user first, and say who it would affect.** You can see the number of
players only for Minecraft:

```sh
.agents/skills/cluster-status/scripts/prom.sh 'minecraft_players_count'
```

For every other game, ask the user or look at warden's panel in Discord.

## Which are running

```sh
kubectl -n games get deployments,statefulsets
```

`0/0` is off, and normal. `0/1` is starting or broken: the first start of a day can
take minutes, because many download an update first. Read the log:
`kubectl -n games logs deploy/<game> --tail=50`.

## Starting and stopping

Players do this in Discord, with warden's buttons. By hand, after a yes:

```sh
kubectl -n games scale deploy/<game> --replicas=1     # or 0
```

- **Never more than 1.** Two servers on one world destroy it.
- **Minecraft** starts when somebody connects to its name, and stops an hour after
  the last player. Leave it to do that.
- **Do not change `replicas` in the HelmRelease.** It is `null`, so that an update
  does not start a server that somebody stopped.

## Nobody can connect

1. Is it running and ready? Look for the line in the log that says it is open.
2. Does it work in the house but not from outside? Players at home connect directly.
   Players outside come through a VPS (towonel), and every port must be in three
   places: the Service's `ports`, its `towonel.io/<port>.public-port` annotation, and
   `docker/sentinel/01-towonel/docker-compose.yaml`.
3. Does the name lead to the right place? `getent hosts <name>` at home gives
   the server's `10.10.40.x` address.
4. Does the player have the same version and mods as the server?

## Updates, settings and mods

- **Images** are updated by Renovate's pull requests. Merging one restarts the
  server.
- **The game itself:** most update when the server starts. Factorio's version is its
  image, and Minecraft's versions are in its HelmReleases.
- **Dragonwilds** needs more than a restart: see the comment on `refresh-appinfo` in
  its HelmRelease.
- **Settings and mods** are in the repository, in the HelmRelease or beside it. A
  change made inside the pod or in the game's own files is lost or overwritten.

## Adding a game

Read the `adding-an-app` skill, and copy `valheim`. On top of that:

1. **Address:** a free one from `10.10.40.140` up. Taken ones:
   `kubectl get svc -A | grep LoadBalancer`, and `git grep "10.10.40."` for those of
   apps that are not deployed.
2. **Name:** `<game>.${SECRET_GAMING_DOMAIN}`, in the Service annotation (for the
   house) and in `dnsendpoint.yaml` (for everyone else), as in `valheim`.
3. **Ports:** in all three places above. Then
   `uv run --no-project --with pyyaml python scripts/check-towonel-ports.py`
4. **warden:** the annotations in `kubernetes/apps/default/warden/README.md`. The join
   password goes into warden's ExternalSecret.
5. **`replicas: null`** on a Deployment. On a StatefulSet it starts the server at every
   update.
6. **Network:** covered already. If the game needs something in the cluster, it gets a
   rule in `network-policy/`.
7. **Backups:** the `kopiur/backup` component. Check with the user where the world is
   saved, and that this folder is on the volume.
