# dune: Dune: Awakening

Funcom's self-hosted server (Steam app 4754530), run without Funcom's own
appliance. Public through towonel, controlled from warden.

Players find it by name (`DUNE_WORLD_NAME`) under the **Experimental** tab of
the server browser, and enter the join password. Client and server have to run
the same build.

## Before the first deploy

1. Get a self-hosting token from <https://account.duneawakening.com>.
2. Create the 1Password item `dune` with `FLS_TOKEN`, `SERVER_PASSWORD` and
   `ADMIN_PASSWORD`. It has to exist before the merge: warden's ExternalSecret
   reads `SERVER_PASSWORD` too, and stops syncing altogether without it.
3. Settle `DUNE_WORLD_SUFFIX` in `app/helmrelease.yaml`. It is part of the
   world's identity and must not change afterwards.

The merge also publishes nine ports on the VPS, so doco-cd recreates
towonel-hub there and every tunnel drops for a moment.

## How it starts

Funcom ships the server as container images inside a Steam package, for a VM
with k3s and Funcom's operators. The images name `registry.funcom.com`, which
does not resolve outside Funcom, so the kubelet cannot pull them. Instead, the
init containers unpack them onto a volume, and every container mounts the
directories of its image over a plain Alpine or Ubuntu.

| Init container | Does |
| --- | --- |
| `install` | Installs or updates the package with SteamCMD. |
| `unpack` | Unpacks its images, if the build changed. |
| `prepare` | Writes the world's identity, the brokers' certificate and the Director's settings to `/run/dune`, in memory. |
| `database` | Installs or migrates the schema with Funcom's `updatedb.py`, and adds the maps' partitions. |

| Container | Is |
| --- | --- |
| `rmq-admin`, `rmq-game` (sidecars) | RabbitMQ: the servers' own bus, and the one players log in to |
| `text-router` (sidecar) | Chat, and logins to both brokers |
| `director` | Sends players to maps |
| `gateway` | Registers the world with Funcom, which lists it |
| `survival` | Hagga Basin, always on |
| `maps` | The Overmap, always on, and the other 36 maps on demand |

| Data | Where | Backup |
| --- | --- | --- |
| The world: characters, bases, everything | `dune-postgres` | Barman, `dune/pg17` |
| Funcom's package and the unpacked images | `dune-payload` (30Gi) | none: downloaded again |

## Maps on demand

In Funcom's setup, an operator starts a map when the Director asks for one.
Here `services.sh` passes on the Director's log line about it ("Received travel
request for ..."), and `maps.py` starts the map while the Director keeps the
player queued, for up to five minutes. Arrakeen took 24s in a local test. The
map stops after `DUNE_MAP_IDLE_SECONDS` with nobody on it.

If a Funcom update rewords that line, travel to anything but Hagga Basin and
the Overmap times out. `maps: <map>: a player is travelling there` in the
`maps` log shows that it works.

Each map takes one of the ports 7791-7797, so seven run at once, the Overmap
included. For more, add ports to the `maps` arguments, the Service and the
towonel compose file.

## Ports

| Port | For |
| --- | --- |
| 31982/tcp | Login and chat (RabbitMQ over TLS) |
| 7790/udp | Hagga Basin |
| 7791-7797/udp | The Overmap and the maps in use |

Clients are told to connect to `DUNE_EXTERNAL_ADDRESS`, one IP for everybody,
on the servers' own port numbers. That is the VPS, so players on the LAN go
through it too.

## Settings

The game's settings are the three files in `app/settings`. A change restarts
the server. They hold the common ones; Funcom's own copies describe them all:

```sh
kubectl -n games exec deploy/dune -c maps -- cat /config/funcom/UserServerCustomSettings.ini
kubectl -n games exec deploy/dune -c maps -- cat /config/funcom/UserEngine.ini
kubectl -n games exec deploy/dune -c maps -- cat /config/funcom/UserGame.ini
```

## Updates

Every start is also an update, so a warden Restart brings the server to
Funcom's latest build. Do that when Funcom releases one: until then, updated
clients cannot join. Nothing restarts it by itself.

## Restarts nobody asked for

Funcom's servers do not survive losing what they depend on, so these restart
every map and disconnect everybody:

- `dune-postgres` switches over or restarts, for instance for a Postgres
  update. The servers exit on purpose when they lose the database.
- A broker restarts. The servers never reconnect to it, so `maps.py` and
  `services.sh` start over instead. It took 97s to be back in a local test.

## The token

`FLS_TOKEN` is valid for about a year. Put its replacement in the same
1Password field. The token also carries the account's HostId, and the world is
`sh-<HostId>-<DUNE_WORLD_SUFFIX>`: a token from another account makes it a
different world to Funcom.

## Going back

There is no going back to an older build: Steam only offers the latest one,
and clients need the same. If an update's migration damages the world, what can
go back is the data. `dune-postgres` can be rebuilt from its backups to a point
before the update; see
[Restores](../../database/cloudnative-pg/readme.md#restores), and set
`recoveryTarget.targetTime` under `bootstrap.recovery` for the point in time.
The next start migrates it again. This has not been tried here.

## Postgres 17

The cluster stays on 17, which Funcom ships. 18 refuses the schema ("partitioned
tables cannot be unlogged"). Before raising `CNPG_MAJOR`, install the schema
into an empty database of the new major.

## What has been tested

Locally on 2026-12-22, with build 2207598-0-shipping, a made-up token and no
network: the rendered pod from an empty database, both permanent maps, travel
to a map on demand, losing the database and a broker, a clean stop, and
that no secret reaches the logs.

Live since 2026-12-22: ready 4 minutes after the first start, download
included, and Funcom accepts the world and both maps. The offline tests had
missed two secrets in the logs, which only show up once Funcom answers.

Not tested: being listed, joining, and memory use with players on.
