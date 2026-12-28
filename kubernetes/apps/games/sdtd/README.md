# sdtd: 7 Days to Die

A dedicated server installed by SteamCMD (app 294420) and run as uid 1000.
There is no LinuxGSM and no root entrypoint. Public through towonel as
`sdtd.<gaming domain>:26900`, controlled from warden.

## How it starts

One pod, four containers, in order:

| Container | Image | Does |
| --- | --- | --- |
| `install` | cm2network/steamcmd | Installs or updates the variant's Steam branch, and downloads its zip sources, checked by sha256. |
| `fetch` | alpine/git | Fetches its git sources at their pinned commit. |
| `mods` | python | Builds the server folder from the branch and the sources, if either changed. |
| `app` | cm2network/steamcmd | Builds `serverconfig.xml` from `app/settings.conf` ("Settings") and runs the server. On SIGTERM it saves the world and shuts down. |

So every start is also an update. A warden Stop then Start brings the server
to the latest build of its branch.

| Volume | Holds | Backup |
| --- | --- | --- |
| `sdtd-install` (100Gi) | Steam branches, sources' cache, the server folder | none: downloaded again |
| `sdtd-data` (20Gi) | `UserDataFolder`: saves, generated worlds, `serveradmin.xml`; the server's Epic ID, in `epic/` | kopiur, as `sdtd-data@games:/data` |

`sdtd-install` is laid out as:

```
steam/<branch>/        SteamCMD's install of each branch a variant uses, untouched
cache/zip/<sha256>     zip sources
cache/git/<commit>/    git sources, as plain trees
server/                what runs: the branch, plus the variant's sources
server/.sdtd-stamp     what server/ was built from
```

`server/` starts as hard links to every file of `steam/<branch>`, which takes
seconds and no space. The sources are then copied over it, and each path is
unlinked before it is written, so nothing reaches the branch. The game never
wrote into the branch's files in the local tests. It does write into mod
folders, though (Darkness Falls' world caches and its Custom Game Options),
which is why sources are copied rather than linked from the cache.

`mods` rebuilds `server/` only when the branch's build, the variant's list or
`SDTD_STOCK_MODS`, or `mods.py` itself changes. A rebuild resets anything the
game wrote under `server/`, including Darkness Falls' Custom Game Options
(`Mods/1-CustomGameOptions/SaveData`). Saves are not there and are never
touched. To force a rebuild:

```sh
kubectl -n games exec deploy/sdtd -- rm /opt/sdtd/install/server/.sdtd-stamp
kubectl -n games rollout restart deploy/sdtd
```

Branches and sources stay as long as some variant lists them, so switching
back downloads nothing. What no variant lists any more is deleted on the next
start.

## Variants

`SDTD_VARIANT` in `app/helmrelease.yaml` picks a pair of files in
`app/variants/`: `<variant>.conf` and `<variant>.mods`, the list of sources.
(Not `.env`: the repository ignores `*.env`, to keep secrets out.) The
`.conf` file is read by bash, over the HelmRelease's env, and can set:
- `SDTD_BRANCH`: the Steam branch (`public` if unset);
- `SDTD_STOCK_MODS=false`: drop the game's own mods (see "Mods");
- `SDTD_BEPINEX=true`: preload BepInEx through Doorstop, as Undead Legacy
  needs.

A variant's game settings, its save name among them, are its section of
`app/settings.conf` ("Settings").

EasyAntiCheat is off on every variant, in the shared part of
`settings.conf`: the game's Linux client can't join a server with it on
(found joining, 2026-12-19).

| Variant | Branch | Sources | Players install |
| --- | --- | --- | --- |
| `vanilla` | `public` | none | nothing |
| `modded` | `public` | XML modlets, server-only DLLs | nothing |
| `undead-legacy` | `v2.6` | Undead Legacy 2.7.40 (zip, 7GB) | the same, on v2.6, without EAC |
| `darkness-falls` | `v1.4` | Darkness Falls V6 (git, 10GB) | the same, on v1.4, without EAC |

The two overhauls are the ones vinanrra's image installs. Its docs list
Ravenhearst, War of the Walkers and Age of Oblivion as "planned" only.

Each variant has its own `GameName`, in `app/settings.conf`, which names the
save (`Saves/<GameWorld>/<GameName>`). Switching variants therefore starts or
resumes that variant's world and leaves the others alone. Undead Legacy moves
its saves one level down, to `UndeadLegacy/Saves/...`, beside an
`UndeadLegacy/XmlCache` (20MB each on a fresh world); both are still in the
data volume.

To add a variant, add its two files and list both in `app/kustomization.yaml`
under `sdtd-variants`.

**Branches.** Players' games follow `public`, and the game only lets a player
join a server on exactly their version. That's why `vanilla` and `modded` stay
on `public`: they update when the players do. An overhaul names the version it
supports, and players pick the same branch in Steam, under the game's
Properties > Game Versions & Betas. Every release from v1.4 on has a branch
(`v3.5.0`, `v3.4.0`, ..., `v2.6`, `v1.4`), plus `latest_experimental`. To list
them:

```sh
podman run --rm docker.io/cm2network/steamcmd:steam-trixie \
  ./steamcmd.sh +login anonymous +app_info_update 1 +app_info_print 294420 +quit \
  | grep -A2 '"v[0-9]'
```

## Settings

`app/settings.conf` holds the game's settings: `serverconfig.xml`'s
properties, one a line, as `Name=value`. Lines before the first `[section]`
apply to every variant. A `[<variant>]` section applies while that variant
runs, and wins over them. The file lists the common properties at the game's
defaults, commented out: remove the `#` from one and change it. Merging a
change restarts the server through Reloader, and `start.sh` saves the world
before it stops.

On every start, `start.sh` builds `serverconfig.xml` from:
1. the game's own file on the variant's branch, which has a comment on every
   property:
   `kubectl -n games exec deploy/sdtd -c app -- cat /opt/sdtd/install/server/serverconfig.xml`;
2. `settings.conf`: the shared lines, then the variant's section;
3. the deployment's own properties, `SDTD_CFG_<Property>` in the
   HelmRelease's env (`ServerPort`, `ServerVisibility`, the telnet ones,
   `UserDataFolder`), and `ServerPassword` from 1Password. The Service, the
   probes and the shutdown depend on these, so `settings.conf` can't set
   them.

It logs each property it sets, and where from. It stops the start, naming
the line, on:
- a name the branch's `serverconfig.xml` doesn't have;
- a `[section]` that isn't a variant;
- a property the deployment sets;
- a `SandboxCode` with anything but the letters A to Z.

**Gameplay on V3.** V3.0 moved 30 gameplay properties (`GameDifficulty`,
`XPMultiplier`, `DayNightLength`, the `BloodMoon` ones, `LootAbundance`, ...)
out of `serverconfig.xml` and into one `SandboxCode`. It encodes V3's 150
sandbox options, which the game's `Data/Config/sandbox_overrides.xml` lists.
`vanilla` and `modded` run V3. The overhauls' v2.6 and v1.4 still have the
properties one by one, and no `SandboxCode`, so their sections list those
instead.

To make a code, in the game: New Game > Sandbox Options, set the options, and
Copy Code. Then set `SandboxCode=` in the variant's section. A third-party
web tool, the [7d2d.net generator](https://7d2d.net/7-days-to-die-sandbox-code-generator),
also builds and decodes codes. The server shows what a code means:
- every start logs `Sandbox Code:` and, under `Sandbox Options:`, each option
  that differs from its default, such as
  `Option RangedDamage: 9/150% (default: 7/100%)`;
- the console's `gso` shows the running world's (`gso true`: all of them).

Codes follow the game's list of options. The generator's page says V3.0
codes decode to other values on V3.1 and later. `vanilla` and `modded`
follow `public`, so after an update that changes the sandbox options, check
the log's `Sandbox Options:` and make the code again.

From local tests on V3.5.0 (2026-12-19), each on one save:
- A changed code applies to an existing world at its next start, and the
  world is kept.
- The old properties don't work on V3. `XPMultiplier` was read in, then
  reset by the sandbox when the world loaded. `start.sh` refuses them on
  `public` anyway, since its file has none.
- A code with any character but A to Z makes the game throw and never load
  the world, a server that's never ready. `start.sh` refuses one. A cut-off
  code does no harm: the incomplete part is dropped, and the log shows what
  applied.
- The game's default code, `AAAJABJACJADJARFBNC`, is "Adventurer": 150%
  damage dealt to enemies, blocks and terrain, 75% damage taken, and
  zombies that jog, not run, toward smells.

## Mods

A `.mods` file has one source per line, with fields separated by spaces.
Lines starting with `#` are comments.

```
<name> <kind> <pin> <url> [<from> [<to>]]
```

- `name` is only for the logs.
- `kind` is `zip` or `git`.
- `pin` makes the source immutable:
  - for a zip, its sha256. The download is checked against it and cached
    under it. Get it with `curl -sL '<url>' | sha256sum`.
  - for git, the full commit id. git checks every object against it, which is
    why Darkness Falls is fetched rather than downloaded as a zip: Azure
    DevOps builds a zip anew each time, with that moment's timestamps, so its
    checksum never repeats.
- `url` is where to get it. rar and 7z are not supported.
- `from` is the path inside the source to copy: a folder, or one file.
  Leave it out, or give `.`, for all of it.
- `to` is where that lands in the server folder: `Mods` if left out, `.` for
  the server's top.

A folder merges into what is already there, and a file replaces the game's
copy. Several lines can share one archive, which is downloaded once. Paths
can't contain spaces, or leave their folder through `..`.

| Source shape | Line ends with |
| --- | --- |
| a modlet zip with `MyMod/ModInfo.xml` at its top | nothing: all of it into `Mods` |
| a zip with an extra folder, `MyMod-1.2/MyMod/ModInfo.xml` | `MyMod-1.2` |
| an overhaul with its mods under `Mods/` | `Mods Mods` |
| a zip laid out as the game folder (Undead Legacy) | `. .` |

Every folder that lands in `Mods/` must contain `ModInfo.xml`, spelled
exactly so, because Linux is case-sensitive. `mods` stops the start rather
than build a server with one that doesn't. That is usually a zip with one
folder too many, which `from` fixes.

The game ships mods of its own in `Mods/`: `0_TFP_Harmony` (the loader that
DLL mods need), `TFP_CommandExtensions` and `Xample_MarkersMod`, plus
`TFP_MapRendering` and `TFP_WebServer` on v1.4 and v2.6. They stay unless the
variant sets `SDTD_STOCK_MODS=false`, as Darkness Falls does: its install
guide deletes the game's `Mods/`, and it brings its own `0_TFP_Harmony`.

**Which variant a mod belongs in.**
- **`modded`:** XML-only modlets, and DLL mods that run only on the server.
  The server loads DLL mods, and players need nothing.
- **An overhaul:** anything with new models, sounds or UI, and any mod that
  players must also run. That makes it a variant of its own, as
  `undead-legacy` and `darkness-falls` are.

## Overhauls

Every player installs the same version of the mod, on the same game branch,
and plays without EAC:
- **Undead Legacy**: <https://ul.subquake.com/info/how-to-install>. Copy the
  whole zip into the game folder, and start `7DaysToDie` rather than the EAC
  launcher.
- **Darkness Falls**: the README in its repository. Replace the game's `Mods`
  folder with the repository's, and start without EAC.
- sphereii's 7D2D Mod Launcher offers both: Undead Legacy's download page
  links it, and Darkness Falls ships a launcher file
  (`DarknessFallsV6LauncherFile.xml`).

To update one, change its pin, and for a zip its URL as well, then have
players update to the same version. Undead Legacy warns that saves from
before 2.7.35 may break on update.

How it's set up and what changed from vinanrra's scripts:
- **Undead Legacy.** The zip comes from its download page's "Mirror" link (on
  Dropbox). The main links go through Nexus Mods and ModDB, which need a
  browser. `start.sh` sets the four variables BepInEx's `run_bepinex.sh`
  would; that script needs `file`, which the image lacks, and the mod's
  server wrapper would send the log to a file. Its guide and vinanrra's image
  also add a `libdl.so.2` mapping to Mono's config. That wasn't needed:
  BepInEx and the mod loaded without it. It reads options of its own from
  `serverconfig.xml` (`RecipeFilter`, `WanderingHordeFrequency`, ...), but
  `settings.conf` can't set them: `start.sh` refuses names the game's own
  file lacks. They keep the mod's defaults.
- **Darkness Falls.** Its worlds stay in
  `Mods/0-DarknessFallsCore/Worlds`, where the game finds them. vinanrra's
  image also copies them into `Data/Worlds`, which Darkness Falls' own
  Prevent Default Worlds Folder mod then hides. Its own `serverconfig.xml`
  changes four values from the game's. Its section of `settings.conf` sets
  three: `GameDifficulty` 2, `MaxSpawnedZombies` 100, and its world,
  `DFalls-Navezgane`. The fourth, EAC off, is shared by every variant.

## Connecting

The server is unlisted (`ServerVisibility` 0). Steam would advertise the
address the server reaches it from, which is the house's own address, not
towonel's, and no port is forwarded there. Players connect by address instead:
Join a Game > Connect to IP, with `sdtd.<gaming domain>` and port 26900.

Not yet tested:
- whether the game's dialog accepts a hostname. If it doesn't, give it the
  address that name resolves to.
- whether anyone can join an overhaul. On v1.4 and v2.6, Epic's backend
  refuses the server's session ("Failed registering session on backend:
  MissingFeature"), with EAC on or off, mods or none; V3.5.0 registers. The
  server starts and runs regardless. Whether a client can still join by
  address is the first thing to try.

The join password is in 1Password, item `sdtd`, field `SERVER_PASSWORD`.
warden shows it on the panel.

Ports: TCP 26900 and UDP 26900-26902, as the game documents. In the local
tests, every branch bound TCP 26900 and UDP 26902 (LiteNetLib, the game
traffic). UDP 26900 was bound always on v1.4 and v2.6, but on V3.5.0 only at
`ServerVisibility` 1. v2.6 also binds UDP 11000, which the game doesn't
document; it isn't forwarded.

## Epic sign-in

The game signs in to Epic Online Services on every start, and quits if it
can't. A server without an ID asks Epic for one. Epic's library keeps it in
`epic/.eos_sdk` on the data volume (`XDG_DATA_HOME`) and looks there first, so
a restart needs no new one. Don't delete `epic/` to fix a sign-in: the server
would be new to Epic again.

Epic refuses new servers at times: every start on 2026-12-28, with `Failed
creating DeviceId: OperationWillRetry` and `NoLoginTicket` in the log.
`start.sh` then runs the game again without Epic, and logs `start: Epic
refused the sign-in`. The next start tries Epic again. While it runs without
Epic:
- only Steam players can join. With crossplay off (`ServerAllowCrossplay`,
  the game's default) console players can't join in either mode.
- players keep their characters. The server files them under the Epic ID each
  player's game sends, in both modes (V3.5.0's code; not tried by joining).
- nothing checks that Epic ID, so a player with the join password and a
  changed game could pose as another. Steam IDs are still checked: name
  admins by those ("Admin").

## warden

warden can Start and Stop the server and shows its state from Kubernetes.
There is no player count: the server answered no A2S query on any port at
`ServerVisibility` 0 or 1 (local test, 2026-12-19). Listing it publicly might
change that, but would advertise the house's address.

## Admin

Telnet is on, with an empty password. In that state the game listens on
127.0.0.1:8081 only, which is how the shutdown reaches it. To reach the
console from a workstation:

```sh
kubectl -n games port-forward deploy/sdtd 8081:8081
telnet 127.0.0.1 8081      # then: help, lp (list players), saveworld, ...
```

`TelnetPassword` stays empty: the HelmRelease fixes it, with the other
telnet properties. With a password the game listens on every address, and
the shutdown would then have to log in.

To make someone an admin, run `admin add Steam_<steamid64> 0` from the
console. A name or entity id also works while they're online, but stores
their Epic ID, which isn't always checked ("Epic sign-in").
The game writes it to `serveradmin.xml` in the data volume.

## Checked locally on 2026-12-19

Measured with podman, one container per step, as uid 1000.

**Vanilla, V3.5.0 (build 27247313)**, using a `test` variant that listed a
hand-made modlet and an overhaul-style archive (before the git sources and the
built server folder):
- **Install:** SteamCMD installed 16GB. A second run reports "already up to
  date", which `install.sh` also treats as success.
- **Mods:**
  - Both archives were downloaded, checked and unpacked, and the game's own
    mods were left alone.
  - The modlet's change appeared in the save's `ConfigsDump`.
  - Switching to `vanilla` removed exactly the test mods.
- **Startup:** "StartGame done" came at 24s on Navezgane, using 1.9GB.
  `UserDataFolder` put the save under `/opt/sdtd/data`.
- **Config:** a password with `&<">` in it survived into `serverconfig.xml`
  intact. bash 5.2 needs the escape's replacements quoted, as `start.sh`
  notes.
- **Shutdown:** SIGTERM led to saveworld and shutdown over telnet,
  SaveAndCleanupWorld, and exit 0 within 2s.

**Darkness Falls**, v1.4 (build 17990043), at commit `75e868ec`:
- The fetch, a shallow fetch of the one commit, gave a 10GB tree.
- `mods` dropped the game's five mods and copied in Darkness Falls' 5,872
  files.
- "StartGame done" came at 78s, on `DFalls-Navezgane`, using 2.8GB idle.
- The errors besides headless shader warnings are the mod's own:
  - its lawn tractor mod includes a `blocks.a21.tmpl.xml` that the
    repository doesn't ship, so it logs "No Darkness Falls support yet!";
  - seven of its `blocks.xml` patches name v1.4 blocks that don't exist.
- The shutdown saved the world (22MB).

**Undead Legacy 2.7.40**, v2.6 (build 22422094):
- `mods` wrote the zip's 3,618 files over the branch.
- BepInEx 5.4.23.5 preloaded through Doorstop, and its chainloader loaded the
  mod.
- "StartGame done" came at 46s, using 2.7GB idle.
- The shutdown saved over telnet, as for vanilla.

**Settings** (the same day), with `start.sh` against each branch's own
`serverconfig.xml` (V3.5.0, v2.6, v1.4) and a stub server:
- each variant's file built with the repository's `settings.conf`, and was
  valid XML;
- each refusal above stopped the start, naming the line;
- `&<>"`, `$HOME`, an `=` in a value, spaces around `=` and CRLF line ends
  came through as written.

Then the real V3.5.0 server, through `start.sh`, with `ServerMaxPlayerCount=4`
and `SandboxCode=AAAJ` in `[vanilla]`. It ran with 4 slots and that code, and
SIGTERM still saved and exited 0 in 2s.

The test volume was btrfs, where copies are reflinks. So `mods` took 1-4s
there; on Ceph it is a real copy of 7-10GB, once per change.

Not checked locally: a player joining, the towonel path, and kopiur.

**Epic sign-in**, 2026-12-28, V3.5.0 (build 27247313), while Epic refused
every start:
- `start.sh` ran the game again without Epic, and "StartGame done" came 28s
  after the first start. SIGTERM then saved the world and exited within 2s.
- A trace showed the game look for its ID in
  `epic/.eos_sdk/keychain/<product>/device_id/credential`. It writing one
  there, and signing in with it again, waits for Epic to give one.
