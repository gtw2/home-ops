# games-on-whales

Moonlight game streaming from the RTX 3090, built on
[Fenrir](https://github.com/games-on-whales/fenrir), Games on Whales'
Kubernetes operator for [Wolf](https://games-on-whales.github.io/wolf/). The
card stays where it is: the i7-12700K tower, the workstation today, joins the
cluster as the GPU node. A paired Moonlight client sees the Apps in its
person's Profile. Launching one
starts a pod for it on the GPU node, and wolf encodes that pod's display with
NVENC and streams it. Several people can stream at once, each in their own
session on the one card.

**Disabled.** `./games-on-whales/ks.yaml` stays commented out in
`../kustomization.yaml` until the tower is in the cluster. The GPU
plumbing it depends on (`kube-system/nvidia-gpu-dra-driver`,
`kube-system/generic-device-plugin`) is enabled and inert: both select only
nodes labelled `node.kubernetes.io/gpu-vendor=nvidia`, and none is yet.

Nothing here has streamed on this cluster yet. The NVIDIA settings come from
[rothgar/homelab-flux](https://github.com/rothgar/homelab-flux/tree/main/clusters/wrtk8s/fenrir),
which streams from an RTX 3060 on Talos with the same Fenrir code. Treat the
first launch as the test.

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
| `image-prepull` | Keeps the Steam image on the node so a launch beats the proxy's 25s deadline. |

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
`NoSchedule` taint, so they run on the node. The Ceph CSI node plugins and
drm-exporter tolerate only the Framework's `llm-workload` taint, so they do
not. Nothing here mounts Ceph, so that is fine for this app.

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
   reaches wolf through its unix socket). Only the workstation is allowed today, by
   MAC through UniFi's "Workstation to Infra"; other devices (Default, Wifi,
   the IoT TVs, WireGuard) need a policy of their own first.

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
   Apps. Their Steam library is created on their first launch. Each library
   is sized at 400Gi on the 4TB disk (not enforced), so plan on up to nine
   people.

### Remote players

People outside the LAN come in through the UniFi gateway's WireGuard server,
one client per device, on a tunnel that routes only the GPU node. A gateway
policy must first let WireGuard clients reach `10.10.40.26` on the GameStream
ports above; none does yet. The tunnel's `AllowedIPs` is the client's own
setting and limits nothing: the gateway's policies decide what a WireGuard
client can reach.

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
2. **The Steam App**, and the Path of Exile 2 App copied from it
   (`app/apps.yaml`):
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
   but the Path of Exile 2 App copied the App pieces later.
2. Run `task talos:apply-node NODE=tower`. The udev rule is Talos config, which
   Flux does not apply.
3. Relaunch Steam, and check that a pad still works with the unprivileged pod.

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

## Known issues

From upstream, the reference and the Fenrir source, not yet seen here:

- **Gamepads need a workaround** under this Fenrir build. See "Gamepads"
  above for what it changes and how to revert it.

- **One live session per Profile.** Resuming a Profile's stream from a second
  device crashes wolf, which then crash-loops. Quit on one device before
  starting on another. To recover, restart wolf-agent and delete the Lobby.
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

## Sharing the card with other workloads

Today the card is shared only inside this namespace: everything that names
`wolf-gpu` time-slices on it, with no limit on memory. A ResourceClaim is
namespaced, so an LLM in `llm` cannot join it.

The way to share across namespaces is the driver's consumable capacity
(`featureGates.ConsumableShares: true` and `consumableShares: memory` on the
NVIDIA chart; alpha in the driver, and the Kubernetes side is on by default
from 1.36). Each claim then reserves
an amount of the 24GB, and the scheduler packs claims onto the one GPU while
they fit. It is accounting, not enforcement. Turning it on also means
`wolf-gpu` must request an explicit `capacity.requests.memory`. A claim
without one takes all of the memory and leaves no room for anything else.

"AI only when nobody is gaming" needs something to evict the model when a
session starts, as the workstation's gpu-guard did for `qwen3.6-35b-a3b`.
Upstream's draft [#68](https://github.com/games-on-whales/fenrir/pull/68)
adds this: it taints the node `NoExecute` while a session is live. Serving a
model from the 3090 in the cluster is a follow-up. The workstation setup is
retired when the tower becomes this node, and `llm/README.md` ("The 3090")
keeps what it taught.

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
