# Talos configuration

Machine configs are rendered from a Jinja template by minijinja. There is no
talhelper in this path.

```
talos/
  machineconfig.yaml.j2   # the whole config, both roles
  cluster.yaml            # cluster-wide values (versions, subnets, schematic)
  nodes/talos-N.yaml      # per-node values — 4 scalars plus role
  talsecret.sops.yaml     # PKI + tokens, SOPS/age encrypted
  nut.sops.yaml           # NUT client password, SOPS/age encrypted
```

Context is merged from those four sources at render time. Secrets are piped
straight from `sops` into minijinja and never written to disk.

## Usage

```sh
task talos:render     NODE=talos-1     # print the rendered config
task talos:validate                    # render + talosctl validate, all nodes
task talos:diff-node  NODE=talos-1     # dry-run against the live node
task talos:apply-node NODE=talos-1     # apply (MODE=auto by default)
task talos:upgrade-node NODE=talos-1   # Talos upgrade, version + schematic from cluster.yaml
```

`talos:diff-node` before `talos:apply-node`, always. An empty diff means the
node already matches the repo.

## Why talhelper was dropped

talhelper switches its output format at `talosVersion` 1.14+, emitting the
multi-document config instead of v1alpha1. Two problems followed.

**It cannot round-trip an existing cluster's etcd encryption.** talhelper
generates `KubeEtcdEncryptionConfig` with the secretbox key named `key1` and no
`identity` provider. Talos, deriving the same secret from v1alpha1
`secretboxEncryptionSecret`, names it `key2` and adds an `identity` fallback.
Secretbox resolves keys by name, so every secret this cluster has ever written
becomes undecryptable — kube-apiserver fails readiness with `no matching key was
found for the provided Secretbox transformer`.

**That document cannot be overridden.** A patch setting its name, providers and
resources to distinctive probe values has no effect at all, while patches to
`KubeAPIServerConfig`, `KubeProxyConfig` and `KubeAdmissionControlConfig` in the
same file apply normally. talhelper regenerates it from `talsecret` after
patches run.

Pinning `talosVersion` back to 1.13.10 kept v1alpha1 output, but talhelper then
refuses the pairing outright once Kubernetes moves ahead:

```
version of Kubernetes 1.37.0 is too new to be used with Talos 1.13.10
```

which left the repo unable to generate any config at all.

A template has no version-gated behaviour and no authority over its own output,
so neither failure is reachable. The per-node cost is low: the bond, VLAN, VIP
and volume topology is identical on every node, and only four scalars vary —
disk serial, hostname, and the two bond addresses.

Worth knowing: `HostnameConfig.auto` is deliberately omitted. It conflicts with
a static `hostname`, and Talos serialises the unset enum back out as
`auto: false`, which it will not accept as input — so a config read off a live
node is not directly re-appliable without dropping that field.

## Bootstrap

```sh
task bootstrap:talos-secrets   # once, ever — generates talsecret.sops.yaml
task bootstrap:talosconfig     # generates clusterconfig/talosconfig
task bootstrap:talos           # both of the above, then apply + bootstrap
```

`talosctl gen secrets` emits exactly the shape `machineconfig.yaml.j2` consumes
(`cluster.*`, `secrets.*`, `trustdinfo.*`, `certs.*`) — the same bundle format
talhelper used, so no conversion is involved.

`talos-secrets` is guarded by a `status:` check and will not overwrite an
existing `talsecret.sops.yaml`. Regenerating it against a live cluster would
mint a new PKI and orphan every node and every encrypted secret.

`talosconfig` is safe to re-run at any time: it reissues the admin client
certificate from the same CA, so previously issued configs keep working. The
endpoints are derived from whichever `nodes/*.yaml` have `controlPlane: true`.

Note both tasks pass secrets via process substitution as an *argument*
(`--with-secrets <(sops -d ...)`). The `< <(...)` stdin-redirect form hangs
under task's shell interpreter.

## Hardware profiles

Nodes select a `profile` in `nodes/<node>.yaml`, which picks the Image Factory
schematic and the network topology:

| profile  | hardware                        | network                                    |
| -------- | ------------------------------- | ------------------------------------------ |
| `intel`  | Intel NUC-class, dual NIC       | 10G LACP `bond0` + 2.5G mgmt `bond1` (VLAN 5), VLANs 20/90, MTU 9000 |
| `amd-ai` | Framework Desktop, Strix Halo   | single onboard NIC, one-link `bond0`, MTU 9000 |
| `nvidia` | i7-12700K tower, RTX 3090       | 10G SFP+ only, one-link `bond0`, MTU 9000 |

Kernel cmdline args live in the **schematic**, not machineconfig — Talos 1.14's
multi-document config covers sysctl/sysfs/modules only. Changing a kernel arg
mints a new schematic id and needs a Talos upgrade to take effect.

## Adding the AI worker

`framework` is a Framework Desktop (Ryzen AI Max, 128GB unified memory) dedicated
to AI workloads. Three values in `nodes/framework.yaml` must come off the real
hardware before it can be applied — boot it in maintenance mode and read them:

```sh
talosctl -n <maintenance-ip> get disks   # -> installDiskSerial
talosctl -n <maintenance-ip> get links   # -> primaryNic (permanentAddr of the onboard NIC)
```

The third is `address`, currently scaffolded as `10.10.40.25/24`.

Notes on the profile:

- **Dedicated by taint.** `llm-workload=true:NoSchedule`, so only tolerating
  pods land here and the GTT-pinned memory is not contended. Labels are
  `topology.kubernetes.io/gpus: amd` (the workload selector) and
  `node-role.kubernetes.io/rocm-worker: "true"`, matching the reference Strix
  Halo node. The backend choice lives in the llama.cpp container image, not
  here — the `amdgpu` extension provides both `/dev/dri` and `/dev/kfd`, so this
  node config supports Vulkan or ROCm without change.
- **MTU 9000, not 1500.** Ceph's `public_network` and `cluster_network` are both
  `10.10.40.0/24` and every other node runs `bond0` at 9000. A 1500-MTU host on
  that L2 segment has no router in the path to fragment or signal "packet too
  big", so large OSD reads black-hole while small ops keep working. Confirm the
  onboard NIC does jumbo frames.
- **Node labels must sit under `node.kubernetes.io/`.** The NodeRestriction
  admission plugin only lets a kubelet self-set labels from an allowlist:
  `node-role.kubernetes.io/*` is blocked outright and `topology.kubernetes.io/`
  permits only `region`/`zone`. Labels outside that allowlist fail silently from
  the cluster's point of view — Talos retries the patch every ~15s forever and
  `kubectl get node` simply never shows them. `node.kubernetes.io/*` is allowed,
  which is why the Intel nodes' `node.kubernetes.io/gpu` works.
- **Memory split is a BIOS decision, not a kernel-arg one.** The BIOS setting
  is **Advanced → iGPU Memory Configuration → Custom → 512MiB** (since
  2026-10-14), and it is not in this repo, so a BIOS reset or board swap
  silently undoes it. Enter setup with F2 from a cold power-on;
  `talosctl reboot` is too quick to catch. With it, `mem_info_vram_total`
  reads 0.5GiB, `mem_info_gtt_total` 124GiB and node allocatable 122.6GiB, and
  the GPU allocates GTT dynamically from the ~124GiB system pool up to
  `ttm.pages_limit=32505856` (124GiB).

  It shipped as a 96GiB carve-out, which left the OS ~31GiB and capped GTT at
  that too. `qwen3.8-flash-next-gufo.yaml` cannot fit under that (its weights
  exceed 96GiB) and the llama.cpp option could not afford a second slot.

  The cost: kubelet counts GTT as free memory, because hipMalloc'd GTT is not
  charged to any cgroup, so allocatable overstates what is left by however
  much the model holds (~89-95GiB). The `llm-workload` taint keeps other pods
  off, and the `OOMConfig` below sees GTT pressure where kubelet does not.
  `amdgpu.gttsize` also now warns as deprecated in favour of
  `ttm.pages_limit`.
- **The `OOMConfig` is not optional.** amdgpu GTT pins system RAM the kernel
  OOM-killer cannot reclaim, so a runaway GPU pod deadlocks the node while Talos
  stays healthy — which means the hardware watchdog never fires. The userspace
  OOM manager kills the heaviest user pod under sustained memory PSI pressure
  instead.
- **Storage consumer only, but model weights are local.** No Ceph OSD — the
  CephCluster `devicePathFilter` targets Samsung MZQL2 drives. Model weights do
  live on a local `local-hostpath` volume on the second NVMe rather than the
  `ceph-block` PVC the plan doc originally specified: a cold GGUF load off Ceph
  is a multi-minute network read (~5.7 min for a 40GB model on 1GbE, ~70s on
  5GbE), and on a tainted single-GPU node the pod is pinned here anyway, so
  ceph-block's "survives reschedule" argument buys little.
- **The NVMe drives must not sleep deeply.** The schematic sets
  `nvme_core.default_ps_max_latency_us=0`. Talos allows four times the usual
  delay, and then the Lexar NM790 can fall into a sleep it does not wake from:
  on 2026-09-09 the one with the models dropped out, and only removing power
  brought it back. The idle drive is the one at risk, because a model is read
  once and then served from memory.
- **The OOM rule has no `memory_max.hasValue()` check,** which is the default.
  GPU pods here all have a memory limit and would score 0, so nothing would be
  killed. If it fires under normal load, raise its threshold, but leave room: set
  too high, the node freezes first.
- **`localHostpathMatch` is a full CEL expression**, single-quoted on render. An
  expression beginning with `!` is a YAML *tag* if emitted bare — talosctl
  accepts it, other parsers reject it, and they do not agree on the value.

Still to do at the Kubernetes layer, separate from machineconfig: the AMD GPU
device plugin (or GPU Operator with driver installation disabled), which
advertises `amd.com/gpu` and exposes `/dev/dri` + `/dev/kfd` to pods.

## Adding the GPU node

`tower` is the i7-12700K desktop with the RTX 3090 (ASUS TUF Gaming Z690-Plus
WiFi D4, 128GB DDR4), dedicated to game streaming
(`kubernetes/apps/games/games-on-whales`). It is the workstation today, so it
joins only after the workstation has moved to other hardware. Its values in
`nodes/tower.yaml` were read off the hardware under Arch.

1. **Disks.** All three stay in the tower:
   - the 1TB 970 EVO Plus is the system disk. It is blank, and the installer
     partitions it.
   - the 4TB Lexar NM790 becomes the `local-hostpath` volume that holds the
     Steam libraries. It is the old workstation's OS disk, and it is wiped in
     step 5, once nothing on it is needed. It is the drive model that dropped
     out on the Framework, so the schematic carries the same APST workaround,
     `nvme_core.default_ps_max_latency_us=0`.
   - the 2TB 970 EVO Plus (wiped 2026-11-28) matches nothing, so Talos leaves
     it blank.
2. **Register the schematic.** The `nvidia` id in `cluster.yaml` was computed
   from this definition, and the Image Factory serves installers only for ids
   it has been sent:

   ```sh
   jq -n '{customization: {
     extraKernelArgs: ["-init_on_alloc", "-init_on_free", "-selinux", "apparmor=0",
       "init_on_alloc=0", "init_on_free=0", "intel_iommu=on", "iommu=pt",
       "mitigations=off", "nvme_core.default_ps_max_latency_us=0",
       "security=none", "talos.auditd.disabled=1"],
     systemExtensions: {officialExtensions: ["siderolabs/gvisor",
       "siderolabs/intel-ucode", "siderolabs/joydev", "siderolabs/nfsrahead",
       "siderolabs/nut-client",
       "siderolabs/nvidia-container-toolkit-production",
       "siderolabs/nvidia-open-gpu-kernel-modules-production",
       "siderolabs/uhid", "siderolabs/uinput"]}}}' |
     curl -sS -X POST --data-binary @- https://factory.talos.dev/schematics
   ```

   The reply's `id` should be `c6975427…5f00`. If it is not, the reply is
   right: put it in `cluster.yaml`. Registered on 2026-12-01, when the APST
   argument was added for the Lexar. The earlier ids
   were `7dbdb3c3…2959` (registered 2026-11-30, adding gVisor) and
   `549191d6…23a2` (2026-11-28). The request is kept here as the record of
   what the id stands for.
3. **BIOS.** Leave the iGPU off, as it is today. The 3090 is then the only
   render node, `renderD128`, which `games-on-whales/ks.yaml` assumes. Set
   **Advanced → APM Configuration → Restore AC Power Loss → Power On** so it
   boots by itself when power returns.
4. **Network and power.** Keep it on USW Pro Aggregation p27, the
   workstation's 10G port today: Production native, MTU 9000. Another port
   needs Production as its native VLAN; p23 and p25 are native Servers. Plug
   it into the UPS, and check that ups-main can carry a gaming session of
   about 500W. The 3090 alone is allowed 370W until
   `kube-system/nvidia-power-limit` caps it.
5. **Wipe the Lexar, then boot the installer.** Do it once the workstation
   has moved and nothing on the Lexar is needed: Talos provisions
   `local-hostpath` only on free space and will not overwrite partitions.
   Wiping also leaves nothing on the Lexar to boot, so the firmware can't
   start the old Omarchy instead of Talos after the install. It is the disk
   the old system runs from, so wipe it from a live Linux USB:

   ```sh
   sudo wipefs --all /dev/disk/by-id/nvme-Lexar_SSD_NM790_4TB_NLW513W101389P2202
   ```

   Then boot the installer in maintenance mode from
   `https://factory.talos.dev/image/<id>/v1.14.7/metal-amd64.iso`. It takes
   an address from Production's DHCP range (.250-.254). Confirm the two
   values:

   ```sh
   talosctl -n <maintenance-ip> get disks --insecure   # S59ANM0W416325X is the 1TB 970 EVO Plus; NLW513W101389P2202 the Lexar
   talosctl -n <maintenance-ip> get links --insecure   # 98:b7:85:8a:19:8a is the 82599
   ```

6. **Apply.** `apply-node` targets the node's final address and needs a
   configured node, so the first apply is by hand:

   ```sh
   task talos:render NODE=tower | talosctl -n <maintenance-ip> apply-config --insecure --file /dev/stdin
   ```

   There is no second way in. bond0 is the only configured link, and every
   `talos:` task reaches the node at the `address` in `nodes/tower.yaml`. If
   the node comes up without a network (a wrong MAC or address), the fix is
   at the machine. The installed systemd-boot has no "reset" entry, and the
   ISO only has one when it boots through GRUB (BIOS, not UEFI). So boot a
   live Linux USB and wipe the 1TB:

   ```sh
   sudo wipefs --all /dev/disk/by-id/nvme-Samsung_SSD_970_EVO_Plus_1TB_S59ANM0W416325X
   ```

   With no installation left, the Talos ISO starts in maintenance mode
   again, and the apply can be repeated.

7. **Check.**

   ```sh
   kubectl get node tower -L node.kubernetes.io/gpu-vendor          # Ready, nvidia
   kubectl get node tower -o jsonpath='{.spec.taints}'               # nvidia.com/gpu=present:NoSchedule
   talosctl -n 10.10.40.26 get extensions                            # the NVIDIA modules, the toolkit, uinput, uhid, joydev
   talosctl -n 10.10.40.26 read /proc/modules | grep -E '^(nvidia|uinput|uhid|joydev)'
   talosctl -n 10.10.40.26 ls -l /dev/dri/by-path                    # the 3090 -> renderD128
   talosctl -n 10.10.40.26 get volumestatus | grep local-hostpath    # ready, about 4.0TB: the Lexar
   talosctl -n 10.10.40.26 read /sys/module/nvme_core/parameters/default_ps_max_latency_us   # 0
   ```

   Then continue from "Enabling", step 2, in
   `kubernetes/apps/games/games-on-whales/README.md`.

Notes on the profile:

- **Dedicated by taint.** `nvidia.com/gpu=present:NoSchedule`.
  `RuntimeClass/nvidia` adds the toleration to every pod that uses the card.
  The labels are `node.kubernetes.io/gpu` and
  `node.kubernetes.io/gpu-vendor: nvidia`, under the prefix NodeRestriction
  allows.
- **One 10G link and nothing else.** bond0 is selected by MAC. The onboard
  2.5G (I225-V) is not configured. There is no management bond, no VIP (it
  is a worker), and no VLANs 20/90: multus does not tolerate the taint, so no
  pod that attaches them can land here.
- **No Ceph.** The CephCluster `devicePathFilter` targets the U.2 drives, and
  the Ceph CSI node plugins do not tolerate the taint, so nothing here can
  mount Ceph. The Steam libraries are on `local-hostpath`.
- **Kernel modules.** Talos autoloads none of `nvidia`, `nvidia_uvm`,
  `nvidia_drm`, `nvidia_modeset`, `uinput`, `uhid` or `joydev`, so each has a
  `KernelModuleConfig`. An extension only ships its module, and the uhid and
  joydev READMEs both say to load it explicitly. `user.max_user_namespaces`,
  which Steam needs, is already set on every node.

## Changing a schematic

Extensions and kernel args live in the Image Factory schematic, so adding one
means a new id and a reinstall of each node at the same Talos version.

1. Fetch the current definition, edit it, and POST it back for the new id (the
   comment above `schematics` in `cluster.yaml` has the URLs). Put the id in
   `cluster.yaml`.
2. Per node: `task talos:diff-node`, `task talos:apply-node`, then
   `task talos:upgrade-node`. Wait for Ceph to return to `HEALTH_OK` before
   the next node. Nothing gates that for you on this path.

`apply-node` only records the new installer image; `upgrade-node` is what
installs it. tuppr will not do the second step, because it compares versions
and not schematics. Between the two steps tuppr (0.5.13) refuses to upgrade
that node at all, with `install image ... does not embed the runtime
schematic`, so do not merge a Talos version bump while nodes are half-way.

## Talos access from the cluster

`kubernetesTalosAPIAccess` lists the namespaces that may ask for a Talos
credential and the roles they may ask for. Talos does not match the two: any
listed namespace may ask for any listed role.

| Role | For |
| --- | --- |
| `os:admin` | tuppr, in `system-upgrade` |
| `os:operator` | the GitHub runners, in `actions-runner-system` |
| `os:reader` | the Talos MCP server, in `llm` |

Only Kubernetes RBAC keeps the other two from taking `os:admin`: no
ServiceAccount in `llm` or `actions-runner-system` may create a
`serviceaccounts.talos.dev`. Check that before you give one there more rights.

## Image cleanup

The kubelet removes unused images once `/var` is 65% full, down to 55%. The
defaults (85 and 80) are too late: the Ceph monitors keep their data on `/var`,
and Ceph warns when less than 30% is free. With that warning tuppr upgrades
nothing. In November 2026 old images took up 523GB of 690GB on `talos-2`.

## UPS shutdown

Every node runs the `nut-client` extension: NUT's `upsmon`, logged in to the
NUT server on tank as a secondary. When tank declares a forced shutdown,
`upsmon` runs `/sbin/poweroff`. That is Talos's own init binary, bind-mounted
into the extension, and it asks machined over the node's local socket for an
ordinary graceful shutdown. Nothing holds a Talos API credential, and a node
needs only tank in order to act: not the Kubernetes API, not DNS, not another
node.

The config is the `ExtensionServiceConfig` in `machineconfig.yaml.j2`, fed by
`nutMonitor` and `nutUser` in `cluster.yaml` and `nutPassword` in
`nut.sops.yaml`. Create that file once, from the repo root:

```sh
printf 'nutPassword: %s\n' "$(openssl rand -hex 16)" |
  sops --filename-override talos/nut.sops.yaml --encrypt /dev/stdin \
  > talos/nut.sops.yaml
```

No `talos:` task will render until it exists. tank needs the matching user, in
the TrueNAS UPS service's Extra Users:

```
[talos]
  password = <nutPassword>
  upsmon secondary
```

What decides the timing:

- **When the nodes go is tank's decision alone.** upsmon on a node cannot run
  timers of its own (the extension has no shell, so no `NOTIFYCMD` or
  `upssched`). The nodes go when tank sets the forced-shutdown flag, which its
  Shutdown Mode and Shutdown Timer control.
- **How long a node takes.** `/sbin/poweroff` takes no arguments, so this is
  always the non-forced path: cordon, drain, then stop pods. With every node
  draining at once the PodDisruptionBudgets cannot be satisfied (the CNPG
  primaries allow 0 disruptions, Ceph allows 1), and those evictions retry
  until Talos's fixed 5 minute drain timeout. Read from the 1.14.5 source and
  not yet measured: expect 6-7 minutes from the signal on the Intel nodes, and
  a minute or two on `framework` and `tower`, which run nothing behind a
  budget.
- **What tank waits for.** `SHUTDOWNEXIT no` keeps each node's upsmon logged
  in until Talos stops the service, after the pods are gone. tank's Host Sync
  is how long it waits for those logins to drop before shutting down anyway.
  It has to be longer than the figure above, or NFS disappears under pods that
  are still stopping.

Checks:

```sh
talosctl -n <ip> service ext-nut-client   # STATE Running
talosctl -n <ip> logs ext-nut-client      # no "access denied"
# Logins on tank: 1 for tank itself + 1 per node. bash only, no nc needed.
bash -c 'exec 3<>/dev/tcp/tank.internal/3493; printf "GET NUMLOGINS ups-main\n" >&3; head -1 <&3'
```

`upsmon -c fsd` on tank is the end-to-end test, and it is not a dry run: it
powers off every node and tank itself.

## Open items

- **talhelper bug.** `KubeEtcdEncryptionConfig` should preserve Talos's `key2`
  naming and `identity` provider for pre-1.14 clusters, and should be patchable.
  Not yet filed upstream.
- **Anonymous auth.** talhelper's `KubeAuthenticationConfig` enables anonymous
  access to the health endpoints; this cluster runs `--anonymous-auth=false`.
  Moot now, but it was an unrequested change worth remembering.
