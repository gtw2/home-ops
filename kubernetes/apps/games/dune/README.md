# dune: Dune: Awakening

Funcom's self-hosted server (Steam app 4754530), run without Funcom's own
appliance. Public through towonel, controlled from warden and from a web
console on the LAN, `https://dune-console.<domain>`.

Players find it by name (`DUNE_WORLD_NAME`) under the **Experimental** tab of
the server browser, and enter the join password. Client and server have to run
the same build.

## Before the first deploy

1. Get a self-hosting token from <https://account.duneawakening.com>.
2. Create the 1Password item `dune` with `FLS_TOKEN`, `SERVER_PASSWORD`,
   `ADMIN_PASSWORD` and `CONSOLE_OIDC_CLIENT_SECRET`, a long random value for
   the web console's login. It has to exist before the merge: warden's
   ExternalSecret reads `SERVER_PASSWORD` too, and authentik's the client
   secret. Each stops syncing altogether without its field.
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
| `updates` | Asks Steam for the latest build when the console wants to know |

| Data | Where | Backup |
| --- | --- | --- |
| The world: characters, bases, everything | `dune-postgres` | Barman, `dune/pg17` |
| Funcom's package and the unpacked images | `dune-payload` (30Gi) | none: downloaded again |
| The game's settings, and the console's own files | `dune-console` (10Gi, CephFS) | kopiur |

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

The game's settings are changed in the console (Maps, Modifiers), for every map
or for one. They are not in Git: the console keeps them on its volume, in
`runtime/generated/gameplay-profile.ini`. Saving writes three files per map to
`link/settings/<map>`, and `maps.py` copies them when that map starts, so a
change needs a restart of the map. The console offers it when saving.

The console writes them when it starts, too. Until it has, a map gets Funcom's
own `UserServerCustomSettings.ini`, which has the default values, and `maps.py`
says so in its log.

The world's name, the join password and the ports are not settings: they stay
in `app/helmrelease.yaml` and 1Password, and are ignored in the console.

## The console

[dune-awakening-selfhost-docker](https://github.com/Red-Blink/dune-awakening-selfhost-docker)
runs the whole game in Docker and has a web console. Only the console is used
here, as it was released. [dune-console](https://github.com/gtw2/dune-console)
builds the image and replaces the two programs the console works through,
`docker` and the project's `dune` script. Its README says how, and which files
the two sides leave each other in `link/`.

It reaches the server in three ways:

- `dune-postgres`, as the world's owner. The console adds tables of its own and
  a trigger on `dune_exchange_fulfilled_orders`, for its market history.
- The Kubernetes API, to scale the Deployment `dune` to 0 or 1 and nothing else.
- `link/` on the console's volume, which the server's pod mounts too. `maps.py`
  stops and starts single maps from there, the game broker's container runs the
  console's `rabbitmqctl` commands (`services.sh`), and `updates` asks Steam for
  the latest build (`updates.sh`). It has a token for commands to the servers
  too, but not the Funcom token.

The login is authentik's, for `authentik Admins` only: Envoy asks for it
(`console/securitypolicy.yaml`), and the console's own is switched off. Whoever
logs in can do anything to the world, and the console's log does not say who it
was. After 12 hours it shows its own sign-in form, which accepts nothing: reload
the page. It is on `envoy-internal` only, has no way to the internet, and no
other pod can reach it.

What does not work, although the console has buttons for it:

- Updating the console, reinstalling the game's files, automatic updates, the
  server's name, mode and token, restoring a backup, ports, memory and swap, map
  modes, more than one Hagga Basin or Deep Desert, and schedules. They fail with
  a message. A token pasted there is written to the console's volume and never
  used, so do not.
- Recording chat, which needs the broker's management interface.
- Logs are in Grafana. How much memory maps use, and the number of running maps
  on the Maps page, stay at 0.
- "Funcom/FLS: Ready" on the home page says nothing: nobody checks it.
- Before it deletes anything from the world it takes a dump, in `Backups`.
  Those are never cleaned up. To restore one, use `pg_restore` by hand; for the
  whole world, see "Going back".

Restarting one map leaves the others running and the pod in its Service. It took
98s for Hagga Basin in a local test with nobody on.

Renovate offers new versions of the console here, as a new tag or digest in
`console/helmrelease.yaml`. By then dune-console's CI has tried them against a
stand-in for this server. Merging one restarts the console, not the server.

## Updates

Every start is also an update, so a restart brings the server to Funcom's latest
build. Do that when Funcom releases one: until then, updated clients cannot
join. Nothing restarts it by itself.

The console shows whether there is a new build (Updates), and Apply Game Update
restarts the server when there is. It does nothing while Steam cannot be reached,
since the server could not start again. A warden Restart does the same without
asking first. Neither warns the players.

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

Joining works too (2026-12-22). Not tested: memory use with players on.

The console, locally on 2026-12-22 with v1.4.82, the real server and a stand-in
for the Kubernetes API: opening every page, changing a setting for one map and
restarting only that one, restarting everything, a broadcast that both maps
received, a dump, and the commands it has to refuse. The update check was tried
against Steam, and the update itself only with a stand-in for the server. Not
tested: anything with a player on, so items, kicks and vehicles, and deleting a
base.

Its login, locally on 2026-12-22 with Envoy v1.40.2 and a stand-in for
authentik: logging in, an expired login, and a broadcast that pages of other
sites tried to send with the login of an open browser. None got through.
