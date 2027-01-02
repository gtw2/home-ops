# games-on-whales

Moonlight game streaming from the RTX 3090, built on
[Fenrir](https://github.com/games-on-whales/fenrir), Games on Whales'
Kubernetes operator for [Wolf](https://games-on-whales.github.io/wolf/). The
card is in the tower, an i7-12700K and the cluster's GPU node. A paired
Moonlight client sees the Apps in its person's Profile. Launching one
starts a pod for it on the GPU node, and wolf encodes that pod's display with
NVENC and streams it. Several people can stream at once, each in their own
session on the one card.

Live since 2026-12-02. The NVIDIA settings come from
[rothgar/homelab-flux](https://github.com/rothgar/homelab-flux/tree/main/clusters/wrtk8s/fenrir),
which streams from an RTX 3060 on Talos with the same Fenrir code.

## How it fits together

```
Moonlight ──47984/47989──▶ moonlight-proxy ── Pairing/Profile/App ──▶ operator
   │                                                                    │
   │                                              Lobby + StatefulSet <profile>-<app>
   │                                                                    ▼
   └──RTSP 48010, RTP/UDP──▶ wolf-agent pod ◀── Wayland/Pulse sockets ── session pod
                             (wolf + DRA agent)       (via CDI)          (Steam, …)
```

All on the GPU node, on the host network.

| Piece | What it does |
| --- | --- |
| `moonlight-proxy` | GameStream HTTP/HTTPS: pairing, app list, launch. Records each client as a `Pairing`. |
| `operator` | Turns a launch into a `Lobby` and a StatefulSet built from the App's pod template. |
| `wolf-agent` / `wolf` | The compositor and NVENC encoder, one per node, shared by every session. |
| `wolf-agent` / `agent` | A DRA driver, `wolf.dra.io`. It publishes lobby slots, and gives each session pod its lobby's Wayland and PulseAudio sockets through CDI. |
| `image-prepull` | Keeps the session images (Steam, Prism Launcher) on the node so a launch beats the proxy's 25s deadline. |
| `gpu-guard` | Not Fenrir: takes the 3090's model off the card while anyone streams, and holds each session pod at a scheduling gate until it has. See "Sharing the card with a model". |

Images and CRDs are pinned to [axolotlite/fenrir](https://github.com/axolotlite/fenrir)
`3f75c1aa`: upstream's unreleased DRA rework
([games-on-whales/fenrir#56](https://github.com/games-on-whales/fenrir/pull/56))
plus fixes. Renovate is told to leave the three Fenrir images alone (see
"Upgrading").

### Choices that are not obvious

- **DRA only, no NVIDIA device plugin.** The 3090 reaches pods only as a
  `gpu.nvidia.com` claim. wolf and every session pod share one claim,
  `wolf-gpu` (`resourceclaim.yaml`), so they share the card. A device plugin
  as well would advertise the same GPU twice, and the scheduler would think
  there is room when there is not.
- **Host network, not a LoadBalancer.** Moonlight connects RTSP to the
  address it paired with and takes only the port from the launch reply, so
  the proxy and wolf must share an IP. Clients add the **GPU node's IP**. It
  also keeps GameStream's UDP off a BGP hop.
- **CDI specs go to `/var/cdi/dynamic`.** containerd here reads only
  `/var/cdi/static` and `/var/cdi/dynamic` (`talos/machineconfig.yaml.j2`).
  Both the NVIDIA driver (through a post-render patch, since its chart
  hardcodes `/var/run/cdi`) and wolf-agent (`CDI_DIR`) write there.
- **Four NVIDIA fixes, all from the reference.** Leaving any of them out
  breaks the stream:
  1. `video_producer_buffer_caps` is CUDA memory (`deviceclass.yaml`).
     Otherwise there is a black screen.
  2. libglvnd's `10_nvidia.json` is mounted in, because the DRA driver does
     not inject it. Otherwise EGL falls back to Mesa and wolf panics.
  3. `GBM_BACKENDS_PATH=/usr/lib/gbm` is set. Otherwise the DMABuf
     negotiation fails.
  4. wolf runs `:stable`. The `sha-d6d41de` that the Fenrir examples pin
     panics on NVIDIA.
- **Steam libraries are on the node's NVMe** (`openebs-hostpath`), one per
  Profile. A session pod can only run on this node anyway, and a library can
  be downloaded again. No backups.
- **The 3090 has no AV1 encoder** (NVENC AV1 starts with Ada). Set Moonlight
  clients to HEVC. A client that asks for AV1 would get wolf's software
  encoder.

## Node requirements

These belong to the Talos phase, not this directory: `talos/nodes/tower.yaml`
and the `nvidia` profile, with the steps in `docs/talos.md` ("Adding the GPU
node"). They are listed here because everything above assumes them.

The node is the i7-12700K tower (ASUS TUF Gaming Z690-Plus WiFi D4, 128GB
DDR4), with the 3090 in its x16 slot. It is not an MS-01, so it gets its own
Talos profile.

- **BIOS:** leave the iGPU off, as it is today. The 3090 is then the only
  render node, `renderD128`, which `ks.yaml` assumes.
- **Network:** the one 10G SFP+ port (Intel 82599), not the MS-01s' two 10G
  ports in LACP. The onboard 2.5G is not used.
- **Disks:** the 1TB 970 EVO Plus is the system disk. The 4TB Lexar NM790,
  the old workstation's OS disk, is the `local-hostpath` volume that holds
  the Steam libraries (`disk.model == "Lexar SSD NM790 4TB"`), wiped just
  before the install. It is the drive model that dropped out on the
  Framework, so the `nvidia` schematic carries the same NVMe power-state
  workaround (`nvme_core.default_ps_max_latency_us=0`, see
  `talos/cluster.yaml`). The 2TB 970 EVO Plus is unused. Rook's
  `devicePathFilter` matches only the U.2 drives (`MZQL21T9HCJR`), so it
  leaves all three alone.
- **Extensions:** the Intel schematic's `intel-ucode`, `nfsrahead` and
  `nut-client` (`i915` is not needed with the iGPU off), plus
  `siderolabs/nvidia-open-gpu-kernel-modules-production` (the reference uses
  `nonfree-kmod-nvidia-production`, and either drives a 3090),
  `siderolabs/nvidia-container-toolkit-production`, and `siderolabs/uinput`,
  `siderolabs/uhid` and `siderolabs/joydev` for controllers.
- **Kernel modules:** `nvidia`, `nvidia_uvm`, `nvidia_drm`, `nvidia_modeset`,
  `uinput`, `uhid` and `joydev`. None is autoloaded, and an extension only
  ships its module. wolf uses uhid to emulate PS5 controllers.
- **Sysctl:** `user.max_user_namespaces` above 0. Talos turns user
  namespaces off, and Steam refuses to start without them.
  `talos/machineconfig.yaml.j2` already sets it to `11255` on every node.
- **Label:** `node.kubernetes.io/gpu-vendor: nvidia`. This is what everything
  here selects on. It sits under the prefix NodeRestriction allows (see
  `docs/talos.md`).
- **Taint:** `nvidia.com/gpu=present:NoSchedule`. It keeps everything else off
  the gaming node. The NVIDIA chart tolerates it by default, and
  `RuntimeClass/nvidia` adds the toleration to any pod that uses it.

node-exporter, smartctl-exporter, the log collector and spegel tolerate any
`NoSchedule` taint, so they run on the node. The Ceph CSI node plugins
tolerate only the Framework's `llm-workload` taint, so they do not. Nothing
here mounts Ceph, so that is fine for this app.

## Enabling

One step at a time, each with a check before the next.

1. **This PR merged.** The GPU plumbing is in and does nothing yet.

   ```sh
   kubectl get deviceclass gpu.nvidia.com
   kubectl -n kube-system get ds dra-driver-nvidia-gpu-kubelet-plugin generic-device-plugin   # DESIRED 0
   ```

2. **The node joins with the requirements above.** Then:

   ```sh
   kubectl get node <node> -L node.kubernetes.io/gpu-vendor
   kubectl -n kube-system get pods -o wide | grep -E 'dra-driver-nvidia|generic-device-plugin'
   kubectl get resourceslices -o wide | grep gpu.nvidia.com                         # one 3090
   kubectl get node <node> -o jsonpath='{.status.allocatable.devic\.es/uinput}'     # 10
   ```

   Then find the 3090's render node, which `WOLF_RENDER_NODE` in `ks.yaml`
   must name. With the iGPU off it should be `renderD128`, as it is on this
   hardware under Arch today:

   ```sh
   talosctl -n <node-ip> get pcidevices | grep -i nvidia        # the 3090's PCI address
   talosctl -n <node-ip> ls -l /dev/dri/by-path                  # that address -> renderD12X
   ```

   Then prove that a pod gets the card through DRA:

   ```sh
   kubectl apply -f - <<'EOF'
   apiVersion: resource.k8s.io/v1
   kind: ResourceClaim
   metadata: {name: gpu-smoke, namespace: default}
   spec:
     devices:
       requests:
         - name: gpu
           exactly: {deviceClassName: gpu.nvidia.com}
   ---
   apiVersion: v1
   kind: Pod
   metadata: {name: gpu-smoke, namespace: default}
   spec:
     runtimeClassName: nvidia
     restartPolicy: Never
     resourceClaims: [{name: gpu, resourceClaimName: gpu-smoke}]
     containers:
       - name: smi
         image: ubuntu:24.04
         command: [nvidia-smi]
         resources: {claims: [{name: gpu}]}
   EOF
   kubectl -n default logs gpu-smoke        # the 3090, its driver version
   kubectl -n default delete pod/gpu-smoke resourceclaim/gpu-smoke
   ```

3. **Uncomment `./games-on-whales/ks.yaml`** in `../kustomization.yaml`,
   correcting `WOLF_RENDER_NODE` first if step 2 said otherwise.

   ```sh
   flux -n games get ks | grep games-on-whales                                  # both Ready
   kubectl -n games get deploy -l app.kubernetes.io/name=games-on-whales      # 3/3 ready
   kubectl get resourceslices -o wide | grep wolf.dra.io                       # one slice for the node
   kubectl get resourceslices -o json | jq '.items[] | select(.spec.driver=="wolf.dra.io") | .spec.devices[].capacity'   # slots: MAX_LOBBIES
   kubectl -n games logs deploy/games-on-whales-wolf-agent -c wolf | grep 'Using .* encoder'
   ```

   wolf publishes one shared `lobby-pool` device whose `slots` capacity is
   `MAX_LOBBIES`, not one device per lobby. The last check should say
   `Using h264 encoder: nvcodec` and `Using h265 encoder: nvcodec`: NVENC.
   If those say `x264`/`x265`, wolf cannot see CUDA, and every stream would
   be software-encoded. AV1 is `aom`, in software, on the 3090: its NVENC
   has no AV1, which is why clients are steered to HEVC. (Seen this way on
   2026-12-02.)

4. **Pair and stream.** See below. Launch Test Ball first, then Steam, then
   try a controller in Big Picture (see "Gamepads").

## Pairing a device, adding a person

1. In Moonlight, add the GPU node by IP, `10.10.40.26`: discovery (mDNS)
   does not cross VLANs. The client must be allowed into the Infra zone on
   the GameStream ports: TCP 47984, 47989 and 48010, and UDP 47999, 48100
   and 48200 (wolf's defaults, and what the node listened on 2026-12-02).
   Keep 48984 and 48989 closed: they are wolf's own GameStream ports, which
   nothing uses under Fenrir (the proxy answers instead, and the agent
   reaches wolf through its unix socket). The workstation is allowed by MAC
   through UniFi's "Workstation to Infra", and WireGuard clients through the
   two "Game streaming from VPN" policies (see "Remote players"). Devices on
   Default, Wifi or the IoT network need a policy of their own first, like
   the ROG Ally's "Game streaming from mobile-sky" (TCP and UDP): matched by
   its hardware MAC, to `10.10.40.26` on the ports above only. Bazzite's Wi-Fi
   uses a randomized MAC by default, so the Ally's home Wi-Fi connection is
   pinned to the hardware one (`nmcli connection modify <name>
   802-11-wireless.cloned-mac-address permanent`).

   Then pair. The proxy waits only **30 seconds** for the PIN, so follow its
   log *before* clicking the host in Moonlight:
   `kubectl -n games logs deploy/games-on-whales-moonlight-proxy -f --since=1s`.
   Pairing prints a "PENDING PAIR REQUEST!" URL; open it straight from the
   terminal and enter Moonlight's PIN. Treat the URL as a credential.
2. `kubectl -n games get pairings` shows the new Pairing. Add it under
   `spec.pairings` in that person's Profile (`app/profile.yaml`) as
   `- name: <pairing>` (an object, like `apps`) and commit.
   Flux owns the Profile, so a `kubectl edit` does not stick.
3. A new person gets a new Profile: copy `greg`, rename it, and list their
   Apps. Leave out `poe2` and `steam-mods`, which mount Greg's own library,
   and `steam-matt`, which mounts Matt's.
   Their Steam library is created on their first launch. Each library is
   sized at 400Gi on the 4TB disk (not enforced), so plan on up to nine
   people. Each Prism Launcher volume adds 20Gi, so nine people with both
   come to about 3,780GiB, a little more than the disk's ~3,700GiB: plan on
   eight if everyone plays Minecraft too.

   The Steam App is sized for Greg: it requests 6 CPUs and has no CPU limit,
   so a game compiling shaders can use the whole node. To keep someone else's
   games from slowing his stream, let them launch `steam` once, which creates
   their library, then give them a copy of `steam-matt` with its own name and
   `id` and their PVC as the `claimName`, and list that instead.

### Remote players

People outside the LAN come in through the UniFi gateway's WireGuard server,
one client per device, on a tunnel that routes only the GPU node. Two gateway
policies, "Game streaming from VPN (TCP)" and "(UDP)", let every WireGuard
client reach `10.10.40.26` on the GameStream ports above and nothing else on
it. They were added on 2026-12-19 and sit above "Block new VPN to Infra",
which would otherwise drop the connections. The tunnel's `AllowedIPs` is the
client's own setting and limits nothing: the gateway's policies decide what a
WireGuard client can reach.

1. In UniFi, add a WireGuard client for the device and download its config.
2. Run `task games:wireguard-share CONF=<download> EMAIL=<their address>`.
   It routes only `10.10.40.26/32`, drops the DNS line (a resolver at home
   would be unreachable through that tunnel), saves the result to 1Password
   as "WireGuard - <name>", and prints a share link only that address can
   open. It then deletes the download, which holds their private key.
   1Password cannot share files, so it is a note. `task --summary
   games:wireguard-share` lists the options.
3. On a laptop or desktop, they paste the note into the WireGuard app (Add
   empty tunnel). A phone or tablet imports from a QR code instead: add
   `QR=true` and let them scan your screen during the pairing call, from a
   device other than the one they are calling on.
4. Pair over the tunnel as above.

## Gamepads

This Fenrir build hands a session pod only wolf's Wayland and PulseAudio
sockets (`pkg/dra/cdi.go`). Keyboard and mouse reach Steam over Wayland. A
Moonlight controller, though, is a virtual device wolf creates in its own pod,
so without help Steam never sees it. Confirmed 2026-12-02:
- wolf made "Wolf X-Box One (virtual) pad" (`event8`, `js0`), and the node's
  udev marked it a joystick;
- the Steam pod had no `/dev/input` at all.

`devic.es/uinput` doesn't help: it lets Steam *create* devices, not see wolf's.

Upstream wolf on Docker solves this itself. It runs `mknod` for each new pad
inside the app container and sends that container a synthetic udev event
("fake-udev"), all under a `c 13:* rmw` device rule. Until Fenrir does the same,
a workaround is in place. Every piece carries the comment
`gamepad-workaround`, so `git grep -n gamepad-workaround` lists them all:

1. **Talos, `nvidia` profile** (`talos/machineconfig.yaml.j2`). udev rules
   taken from wolf's `85-wolf.rules` make wolf's virtual devices readable by
   Steam's non-root user. The kernel creates them root-only (`0600`); the rules
   set `0666`.
2. **The Steam App**, and the Path of Exile 2, Steam (mods) and `steam-matt`
   Apps copied from it (`app/apps.yaml`):
   - `privileged: true`, the only way a pod can open devices that appear after
     it started;
   - the node's live `/dev/input`, mounted over the pod's own;
   - `SDL_JOYSTICK_DISABLE_UDEV=1`, so SDL finds a new pad by watching
     `/dev/input`, instead of waiting for udev events that never reach the pod.

**The cost.** Every Steam session, everyone's, runs privileged on `tower`.
The node is dedicated (tainted), wolf is already privileged there, and Steam
itself still runs as the non-root `retro`. Even so, a compromised game could
reach the host more easily than from an unprivileged pod.

**What it covers.** Xbox-style pads, which wolf creates by default, as evdev
devices. Not DualSense emulation, whose `/dev/hidraw*` node lives outside
`/dev/input`.

**Handheld clients (Bazzite, SteamOS).** Start Moonlight from Game Mode, as a
non-Steam game. Steam then hands it a virtual Xbox pad, and wolf makes "Wolf
X-Box One (virtual) pad". Started from Desktop Mode, Steam's desktop layout
turns the controls into mouse and keyboard, so Big Picture still responds but
no pad reaches wolf: games and Moonlight's quit combo (Select + Start + L1 +
R1) see no controller. Both seen on the ROG Ally on 2026-12-20.

**Testing it.**
1. Apply the Talos rule: `task talos:apply-node NODE=tower`.
2. Let Flux roll out the App.
3. Launch Steam, then connect or reconnect the controller in Moonlight, so
   wolf creates the pad with both changes live.
4. Check that it appears in Big Picture under Settings → Controller.

**Reverting, once Fenrir hands pads to session pods itself.** Look for
`/dev/input` devices or udev events for session pods in Fenrir's release notes
or its `pkg/dra/cdi.go`. Then:

1. Remove every `gamepad-workaround` piece (`git grep -n gamepad-workaround`)
   and merge. Reverting the commit that added the workaround
   (`git log -S gamepad-workaround` finds it) covers Talos and the Steam App,
   but the Path of Exile 2, Steam (mods) and `steam-matt` Apps copied the App
   pieces later.
2. Run `task talos:apply-node NODE=tower`. The udev rule is Talos config, which
   Flux does not apply.
3. Relaunch Steam, and check that a pad still works with the unprivileged pod.

## Audio

wolf runs one PulseAudio for everyone and gives each session its own sink,
named in the session's `PULSE_SINK`. Most games follow it. Games that use FMOD
(7 Days to Die) play to PulseAudio's default sink instead, which is the oldest
one. If that belongs to another player, or was left over from an earlier
stream, the game is silent for whoever is playing it. Seen twice:
- 2026-12-22: wolf had crashed and left a dead lobby's sink behind;
- 2026-12-28: a sink from an earlier stream of the same client was still
  there, with no crash.

`app/resources/audio-sink.sh` corrects this in the Steam Apps (`steam`,
`steam-matt`, `poe2`, `steam-mods`). It starts with the session, watches for
new streams, and moves any that came from its own pod to its own sink. Prism
Launcher doesn't have it.

Its lines in the session's log start with `audio-sink:`, for each stream it
moved or could not move. No line means that every stream was already in the
right place. To see where the sound goes:

    kubectl -n games exec <session pod> -- sh -c \
      'echo $PULSE_SINK; pactl list short sinks; pactl list short sink-inputs'

The second column of the last list is the sink each stream plays to.

Tested 2026-12-28 on a workstation, with this Steam image, wolf's PulseAudio
and two sessions at once: streams moved within about 10 ms, and only their own
session's. Not yet tested: a real game, or two people streaming.

## Path of Exile 2 and Exiled Exchange 2

The `poe2` App, titled "Path of Exile 2", runs the game with
[Exiled Exchange 2](https://github.com/Kvan7/Exiled-Exchange-2) (EE2), the
price-check overlay the workstation uses. Only the `greg` Profile lists it.
Launching it starts Steam's Big Picture, which goes straight into the game
(`steam://rungameid/2694490`), and EE2 starts next to it.

**Why a second App.** The Steam App runs in Gamescope, which shows one window
at a time, so an overlay can never draw over the game. This App runs the same
image under Sway (`RUN_SWAY=1`). Sway still makes the game fullscreen. EE2's
overlay is an override-redirect X11 window, and Sway 1.9 draws those above
fullscreen windows (`render_unmanaged` in its fullscreen path).

**The library.** It mounts the Steam App's PVC, `steam-data-greg-steam-0`,
instead of getting its own, so the game, Steam's login and EE2's files are all
in one place. Don't run both Apps at once: that would put two Steam clients
on the same home directory.

**EE2 itself** (`app/resources/`):
- `exiled-exchange-2.sh` downloads the pinned AppImage on the first launch,
  checks its sha256, and keeps it at
  `~/.local/share/exiled-exchange-2-appimage/` on the library volume. EE2's
  own updater takes over from there, as on the workstation. It runs EE2 on
  X11 (`--ozone-platform=x11`), as the workstation's launcher does.
- `90-exiled-exchange-2.conf` is mounted into `/etc/sway/config.d/`. The
  image's Sway config includes that directory, and the file starts the
  launcher and the raiser below.
- `exiled-exchange-2-raise.py` keeps EE2's overlay at the top of the X
  stacking order (see "Clicks" below).

Settings are kept under `~/.config/exiled-exchange-2/` on the same volume.
On the first run, pick the league in EE2's settings, or copy
`apt-data/config.json` over from the workstation.

**Clicks.** At first the overlay showed but every click went to the game.
Two things sent them there, and both had to go (found and fixed 2026-12-02;
clicks and a price check then worked):
- **Wine's pointer grab.** Wine clips the cursor to a fullscreen foreground
  window on a single monitor, whatever PoE2's own "confine mouse" option says
  (win32u `clip_fullscreen_window`). It does that with an active X pointer
  grab, and X delivers every click to the grabbing client. The launcher sets
  `GrabPointer=N` for `PathOfExileSteam.exe` in the Proton prefix's
  `user.reg` when the entry is missing. It can only do that while Wine isn't
  running, so on a library where PoE2 has never run, it takes effect from the
  second session.
- **X stacking.** Xwayland sends a click to the topmost X window under the
  pointer. Sway restacks the game above everything each time it focuses it,
  and EE2 never raises its overlay. The raiser puts the overlay back on top
  after every restack. While EE2 is idle, its overlay takes no input, so the
  game doesn't lose any clicks.

The Sway snippet also turns pointer constraints off. Under Sway 1.9 a
constraint stops the cursor moving over the open overlay. It was off when
clicks first worked, and PoE2 never locks the cursor.

**Typing.** Sway lets a window take keyboard focus by itself only while its
own app is focused. EE2 therefore can't pull focus from the game, so click
into an EE2 panel before typing in it. The hotkeys are grabbed on Xwayland,
so they work while the game has focus.

**Testing it.**
1. In Moonlight, launch "Path of Exile 2". Big Picture opens, then the game.
2. Shift+Space toggles EE2's overlay over the game.
3. Hover an item, hold Ctrl and press D: the price check shows while Ctrl is
   held. Ctrl+Alt+D opens it locked, so it stays open to click in. (These
   are the workstation's settings; a fresh EE2 config may differ.)
4. Click in the overlay, close it, reopen it, and click again. The game is
   restacked on every focus change, so the reopen is what tests the raiser.
5. If any of these does nothing, read EE2's output in the session pod's log,
   `kubectl -n games logs greg-poe2-0`. Sway passes its children's output
   through. On the first launch, EE2 shows up only after the download:
   `exiled-exchange-2: downloading` with no `installed` line yet means it is
   still running or has failed, and curl's error says which.

## Mods: Gale and Prism Launcher

Two Apps for modded games. Neither has streamed yet.

| App | Title | Runs | Storage |
| --- | --- | --- | --- |
| `steam-mods` | Steam (mods) | Steam's desktop library under Sway, with [Gale](https://github.com/Kesomannen/gale) beside it and Firefox for sign-ins | Greg's Steam library, so `greg` only |
| `prism` | Prism Launcher | [Prism Launcher](https://prismlauncher.org), for Minecraft | its own volume per Profile, `prism-data-<profile>-prism-0` |

### Steam (mods)

Built like the Path of Exile 2 App: Sway rather than Gamescope, so several
windows share the screen; Greg's own library; and a launcher from
`app/resources/`. As with that App, don't run it beside Steam or Path of
Exile 2, which would put two Steam clients on one home directory.

Steam opens to its desktop library, not Big Picture, with Gale tiled beside
it. Alt+Enter opens a terminal (kitty), Alt+B opens Firefox, Alt+F toggles
fullscreen on the focused window, and Alt+F4 closes it.

**Gale.** `gale.sh` downloads the pinned AppImage (1.24.0, checked against
GitHub's sha256) on the first launch, keeps it at
`~/.local/share/gale-appimage/` on the library volume, and runs it unpacked,
since the pod has no FUSE. Gale's own data, its profiles and their mods, is
in `~/.local/share/com.kesomannen.gale` on the same volume. Its profile codes
work in r2modman too, so a mod set can be shared either way.

**Firefox, for sign-ins.** Gale's profile sync signs in with Discord in a
browser, and some mods can only be downloaded from one. `firefox.sh` installs
the pinned release (162.0.2, checked against Mozilla's sha256) as the session
starts, to `~/.local/share/firefox-app/` on the library volume; after that
Firefox updates itself. Its profile, with any saved logins, is on the same
volume, in `~/.config/mozilla`. Policies turn off telemetry and studies.

1. Open Firefox once with Alt+B and get past its welcome screen. Gale gives a
   sign-in one minute, and that screen covers the page.
2. In Gale, click Sync off > Sign in with Discord, and log in.
3. When Firefox asks to open the link with "Gale link", click Open Link. That
   hands the login to the running Gale. If the minute ran out ("Auth callback
   timed out"), click Sign in with Discord again.

The same link handler takes `ror2mm://` links, which Thunderstore's install
buttons use. Firefox runs in the same privileged container as Steam, with the
same open network access ("Gamepads", `app/networkpolicy.yaml`), so keep it
for mod sites and sign-ins rather than general browsing.

Tested 2026-12-22 in this image on a workstation, with a stand-in for Gale's
login server: Gale's button, Firefox, and the link back all worked. Not yet
tested: Discord's own login page, or Firefox on the 3090.

**Valheim through Gale.** Valheim runs natively, so BepInEx has to be
preloaded into it (Doorstop, through `LD_PRELOAD`). The script that does it
is `start_game_bepinex.sh`, from the BepInExPack_Valheim mod. Once:
1. In Gale, pick Valheim and make (or import) a profile with your mods.
   BepInExPack_Valheim comes in as a dependency of any of them. A profile
   with no mods has no pack, and Gale won't launch it modded.
2. In Steam, set Valheim's Properties > Launch Options to
   `./start_game_bepinex.sh %command%`.
3. Launch from Gale, not from Steam.

On each launch, Gale copies the pack's script and Doorstop's libraries into
the game folder. It then runs
`steam -applaunch 892970 --doorstop-enabled true --doorstop-target-assembly <profile>/BepInEx/core/BepInEx.Preloader.dll`,
and the script reads exactly those two flags. Gale picks those flag names
from the pack's `.doorstop_version` (4.6.0), which it installs into the
profile with the rest of the pack. Without that file it would pass Doorstop
3's `--doorstop-enable`/`--doorstop-target`, which the script ignores. Gale
doesn't set the launch option itself; there is no code for it in 1.24.0.

This comes from reading Gale 1.24.0's source and BepInExPack_Valheim
5.4.2360 (2026-12-19), not from a run. Also untested: what a launch that
doesn't come through Gale does while the option is set, from here or from
the Steam App. The script then looks for BepInEx in the game folder, where
Gale doesn't put it. Clear the option to play unmodded.

The cluster's Valheim server loads BepInEx too, with its mod list commented
out. Mods that run on both sides need the same versions on both.

**7 Days to Die.** No manager supports it, and its mods are plain folders.
The Linux client reads `~/.local/share/7DaysToDie/Mods`. From the terminal,
download a mod with curl and unpack it with
`python3 -m zipfile -e <mod>.zip ~/.local/share/7DaysToDie/Mods/`; the image
has no unzip. Overhauls such as Undead Legacy and Darkness Falls are
different:
- they go into the game folder;
- they need the game on the branch they target (Properties > Game Versions &
  Betas), which changes it for every App on this library;
- they start without EAC.

None of this is tested on the client yet.

### Prism Launcher

Games on Whales' `prismlauncher` image, under Sway as that image expects. It
needs neither Steam's sandbox nor gamepads, so it runs unprivileged with the
default capabilities, with keyboard and mouse over Wayland. It has the GPU
through `wolf-gpu`, like the Steam Apps. Any Profile can list it, and each
gets its own volume, for Prism's instances, Java runtimes and Microsoft login.

- **First launch:** sign in with the Microsoft account that owns Minecraft,
  from Prism's Accounts page. The login stays on the volume.
- **Java:** the image ships OpenJDK 8, 17 and 21, and Prism can download
  others.
- **Memory:** Prism gives each instance a 4096MB heap by default, set per
  instance. The pod's limit is 16Gi.
- **The Create server:** it runs the CurseForge pack `just-create-smp-2`
  (Minecraft 1.21.1, NeoForge), with no pack version pinned. In Prism, use
  Add Instance > CurseForge, find the pack, and pick the version the server
  logged at its start.

## Known issues

From upstream, the reference and the Fenrir source, not yet seen here:

- **Gamepads need a workaround** under this Fenrir build. See "Gamepads"
  above for what it changes and how to revert it.

- **The Steam App always locks the pointer** (`GAMESCOPE_MODE` in
  `app/apps.yaml`), because Dune: Awakening's camera otherwise stops at the
  screen edge. Gamescope then treats all motion as relative, so direct touch
  from a phone may land off target. Use Moonlight's trackpad mode there. The
  Apps that run under Sway are not affected.
- **One live session per Profile.** Resuming a Profile's stream from a second
  device crashes wolf, which then crash-loops. Quit on one device before
  starting on another. To recover, restart wolf-agent and delete the Lobby.
- **CPU requests limit how many can play at once.** With the model off the
  card, the node has about 15.8 CPUs left for sessions (2026-12-26). Greg's
  Steam Apps and `steam` request 6 each, `steam-matt` 2, so two at 6 leave
  room for one at 2, not for a third at 6. A launch that does not fit stays
  Pending (`Insufficient cpu`) and Moonlight shows an error. Give more people
  a capped App like `steam-matt`, or lower `requests.cpu`.
- **Moonlight "Resume" fails, and repeated launch/cancel can return HTTP 500**
  for a while: the client-side API rate limit runs dry. The fixes are open
  upstream as [#67](https://github.com/games-on-whales/fenrir/pull/67) and
  [#66](https://github.com/games-on-whales/fenrir/pull/66) and are not in
  these images. Quit and relaunch rather than resume.
- **Validation is thin.** A bad App template fails silently. The reason is in
  `kubectl -n games logs deploy/games-on-whales-operator`.
- **wolf sometimes crashes.** Restart the wolf-agent pod.
- **Certificate rotation re-pairs everyone.** The certificate lasts ten
  years. If it is ever renewed, restart wolf-agent and re-pair the clients.
- **DLSS under Proton is not set up.** The Talos NVIDIA extension leaves out
  the `nvngx.dll` bridge. The reference links a workaround.

## Sharing the card with a model

While nobody is streaming, the 3090 serves a model: Muse Glimmer 1.5 30B,
which clients call as `muse-glimmer-1.5-30b` through LiteLLM. When someone launches an App in
Moonlight, the model leaves the card before the game starts. When the last
session is quit, it comes back.

The model lives with the others, in
`llm/litellm/app/muse-glimmer-1.5-30b-qengine.yaml` (Service
`llm/llama-3090`; the other options are in the kustomization beside it). Its claim template, `tower-gpu`, is beside the
Framework's in `llm/llmkube/app/resourceclaim.yaml`. What moves it off the
card is here in `gpu-guard/`, reconciled by its own Kustomization,
`games-on-whales-gpu-guard` in `ks.yaml`. The guard's access to `llm` is
`llm/litellm/app/gpu-guard-rbac.yaml`.

**How it gets the card.** wolf-agent runs all the time, and `wolf-gpu`
allocates the whole 3090 to it for as long as it does (wolf alone used
40MiB of VRAM, 2026-12-04). An ordinary claim from `llm` would stay Pending,
even with the card idle. `tower-gpu` is an admin-access claim: it is
allocated a device another claim holds, and the scheduler does not count it
as using it. `llm` opts in with the `resource.kubernetes.io/admin-access`
label (`llm/kustomization.yaml`), as `observability` does for the GPU
exporter. So nothing in the scheduler keeps the model and a game apart. The
guard does.

**How it leaves.** `gpu-guard` (`gpu-guard/gpu-guard.yaml`, script in
`gpu-guard/resources/gpu-guard.sh`) checks every 2s:
- **A Lobby exists:** it sets `spec.suspend: true` on `llm/llama-3090`.
  llmkube scales the model's Deployment to zero, and the pod's exit frees the
  VRAM. A Lobby is created at launch and outlives a client that disconnects
  without quitting, so it tracks the game, not the stream.
- **A session pod is gated:** every session pod is created behind the
  scheduling gate `games-on-whales.io/await-vram`
  (`gpu-guard/mutatingadmissionpolicy.yaml`), so it cannot start on a card the
  model still holds. The guard removes the gate once the model has no pod
  left, normally a few seconds after the launch: the Lobby, which starts the
  suspend, exists before its pod does. If a model pod is still listed after
  40s, the guard removes the gate anyway. The kubelet kills the process
  within 30s of llmkube deleting the pod, so what is left by then is a stuck
  object. The timeout stays above those 30s, so a slow exit costs a launch
  rather than starting a game beside the model. The exception is llmkube
  being down: then nothing deletes the pod, and the game starts beside the
  model.
- **No Lobby for 60s:** it sets `suspend: false`. The grace keeps a quick
  relaunch from starting a 19GiB load into VRAM the next game needs.
- **It resumes only what it suspended.** An annotation,
  `games-on-whales.io/suspended-by-gpu-guard`, marks that. To keep the model
  off by hand, patch `suspend: true` yourself; the guard leaves it alone:
  `kubectl -n llm patch inferenceservices.inference.llmkube.dev llama-3090 --type=merge -p '{"spec":{"suspend":true}}'`.
  `suspend: false` gives it back to the guard.

A launch has 25s (moonlight-proxy's wait for the Session's stream URL), and
session pods have been Ready 1-7s after they were created (Prometheus, the 30
days to 2026-12-04). A launch that runs out of time waiting on the model
shows an error in Moonlight. The Lobby stays, and the next launch picks it
up.

`spec.suspend` must never be set in the manifest, or Flux would own it and
put the model back on every reconcile.

The model runs at `llmkube-batch` priority (100, `preemptionPolicy: Never`),
so it can never preempt a session pod. A request in flight when a session
starts fails, and LiteLLM does not retry it
(`model_group_retry_policy` in `llm/litellm/app/litellmproxy.yaml`).

**When the guard is down,** session pods stay gated and every launch fails.
`kubectl -n games get pods -l app=direwolf-worker` shows them as
`SchedulingGated`. Release one by hand (the pod is `<profile>-<app>-0`):

```sh
kubectl -n games patch pod <profile>-<app>-0 --type=strategic \
  -p '{"spec":{"schedulingGates":[{"$patch":"delete","name":"games-on-whales.io/await-vram"}]}}'
```

The policy fails open: when the API server cannot run it, the pod is created
without the gate.

**Turning it off.** Comment out the 3090's active model in
`llm/litellm/app/kustomization.yaml`. The guard then finds no
InferenceService and releases each gate as soon as the model's pod is gone.
To remove the guard as well, comment out `games-on-whales-gpu-guard` in
`ks.yaml`, and then `./gpu-guard-rbac.yaml`. Keep that order. A guard
without its access to `llm` holds every launch at the gate, and a model
without its guard stays on the card through a game.

**Why not Fenrir.** Fenrir creates one claim per Lobby, for a `wolf.dra.io`
slot (wolf's Wayland and PulseAudio sockets), and none for the GPU. The
pinned build evicts nothing. Upstream's draft
[games-on-whales/fenrir#68](https://github.com/games-on-whales/fenrir/pull/68)
would have the operator taint the node `NoExecute` while a session runs.
Its author has not run it on a cluster yet, and it isn't in these images.
That taint also evicts every pod on the node that doesn't tolerate it. On
the tower (2026-12-04) only Cilium and spegel tolerate `NoExecute`. It would
evict the NVIDIA DRA kubelet plugin, generic-device-plugin (uinput for
controllers), the GPU exporter, node-exporter, smartctl-exporter and the log
collector, as well as wolf-agent, moonlight-proxy and the pre-pull, which
#68 expects you to give a toleration. Suspending one InferenceService
touches nothing else. If #68 ships in a build this app runs, the guard can
go, once everything that must stay on the node tolerates its taint.

The guard follows shrinedogg's
[gpu-arbiter-operator](https://github.com/shrinedogg/gpu-arbiter-operator):
scale the model to zero while a session pod exists, and gate session pods
until it has gone. That repository has no license, so nothing here is copied
from it. It also scales a Deployment directly, which llmkube would undo.

**Consumable capacity, the alternative.** The driver can let several claims
share the card (`featureGates.ConsumableShares: true` and
`consumableShares` on the NVIDIA chart). It is alpha in the driver (v0.5.1);
the Kubernetes side, `DRAConsumableCapacity`, is on (beta) in 1.37. Each
claim then reserves part of the 24GB, and the scheduler packs claims onto
the card while they fit. It is accounting, not enforcement, so the guard
would still be needed, and it would recreate `wolf-gpu` with an explicit
`capacity.requests.memory`, restarting wolf. The admin-access claim gets
the same result with neither.

### Testing it

Not yet run. The VRAM figures in `llm/litellm/app/qwen4-35b-a3b.yaml` are
estimates from the architecture, and llama.cpp's Qwen4 support was a day old
when this was written.

1. After the merge, the first start downloads ~30GiB into
   `llmkube-tower-cache` on the tower's NVMe. If `llmkube` reconciles before
   `cluster-apps` has labelled `llm`, `tower-gpu` is refused once and goes in
   on the next try.

   ```sh
   flux -n llm get ks llmkube litellm
   flux -n games get ks games-on-whales-gpu-guard
   kubectl -n llm get inferenceservices.inference.llmkube.dev llama-3090 -w
   kubectl -n games logs deploy/gpu-guard -f
   ```

2. Once it is Ready, check that it is on the GPU, then measure what it uses
   and replace the estimates in `llm/litellm/app/qwen4-35b-a3b.yaml`:

   ```sh
   kubectl -n games exec deploy/games-on-whales-wolf-agent -c wolf -- \
     nvidia-smi --query-gpu=memory.used,memory.total --format=csv
   kubectl -n llm logs -l inference.llmkube.dev/service=llama-3090 | grep -i -E 'CUDA0|offloaded|KV'
   ```

3. Ask `qwen4-35b-a3b` something in Open WebUI.
4. Launch Test Ball in Moonlight. The guard logs `suspending`, then
   `<pod> waits for llama-3090 to leave the card`, then
   `ungating <pod> after Ns`. Check that the stream starts, and note N: it is
   what the gate adds to every launch. `nvidia-smi` should show the VRAM
   back near 40MiB before the game loads.
5. Quit Test Ball. 60s later the guard logs `resuming`, and the model is
   Ready again from the local cache.
6. Optional: start a long request, then launch. It should fail at once, not
   after a retry.

## What the tiles say

`app/prometheusrule.yaml` turns the card's state into words. homepage's "Right
now" tiles show the text and the Games and AI dashboard reads the number, so a
new state needs an entry in the rule and in `app/dashboard/games-and-ai.json`.

| Value | State | Meaning |
| --- | --- | --- |
| 1 | playing | somebody is watching the stream |
| 2 | left running | nobody has watched for 5 minutes, and the model stays off the card |
| 3 | in between | no video yet, or the video just stopped |
| 4, 5, 6 | AI working, idle, loading | the model has the card |
| 7 | nothing loaded | the card is free |
| 8 | off | the node is not ready |

"Off" beats everything, because the other metrics lag behind it, and a session
beats the model.

## Upgrading

The three Fenrir images (`ghcr.io/axolotlite/fenrir/*`, a moving `:main`
tag) and the CRD commit in `ks.yaml` change together, by hand. Renovate is
disabled for those images. Read the image's
`org.opencontainers.image.revision` label, pin the CRDs to that commit, and
take all three digests from the same build. wolf, Steam and the pre-pull
images are Renovate's as usual. When Steam's digest moves, the pre-pull
DaemonSet and the App must move together, or a launch pulls cold.

## Turning it off

Comment `./games-on-whales/ks.yaml` back out. Flux prunes the release, but
keeps the CRDs (`prune: false`) and the Profiles (prune disabled), and so the
Steam libraries the Profiles own. Before deleting any of those by hand,
cancel the sessions and look at the owner references.
