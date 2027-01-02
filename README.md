# home-ops

GitOps repository for a home Kubernetes cluster: [Talos Linux](https://www.talos.dev)
nodes, reconciled by [Flux](https://fluxcd.io) from `main`. A merge rolls out within
minutes.

## Nodes

| Node | Hardware | Role |
|---|---|---|
| `talos-1` to `talos-3` | Minisforum MS-01 | control plane and workers |
| `talos-4` | Minisforum MS-01 | worker |
| `framework` | Framework Desktop (Ryzen AI Max / Strix Halo, 128GB) | LLM inference ([`llm`](kubernetes/apps/llm/README.md)) |
| `tower` | i7-12700K with an RTX 3090 | game streaming ([`games-on-whales`](kubernetes/apps/games/games-on-whales/README.md)) and the 3090's model |

Per-node values are in [`talos/nodes/`](talos/nodes); versions, subnets and
schematics are in [`talos/cluster.yaml`](talos/cluster.yaml).

## Layout

```
kubernetes/
  apps/<namespace>/<app>/   ks.yaml (Flux Kustomizations) + app/ (HelmRelease, sources, manifests)
  components/               shared Kustomize components: common, cnpg, dragonfly, igpu, kopiur, zeroscaler
  flux/                     the root Flux Kustomizations and shared sources
talos/                      machine config, rendered from machineconfig.yaml.j2 by minijinja
bootstrap/                  helmfile releases that bring up a fresh cluster until Flux takes over
docker/sentinel/            Compose stacks for the external VPS (doco-cd), not the cluster
ansible/sentinel/           prepares that VPS
scripts/, .taskfiles/       operational tasks; run `task` for the list
```

## Platform

- **Network:** Cilium, Envoy Gateway, external-dns to Cloudflare and UniFi, a
  Cloudflare Tunnel, and Towonel through the sentinel VPS.
- **Storage:** Rook-Ceph (block and filesystem), OpenEBS hostpath, and
  Garage S3. kopiur backs PVCs up to the NAS hourly.
- **Databases:** CloudNativePG, one cluster per app through
  [`components/cnpg`](kubernetes/components/cnpg), and Dragonfly.
- **Secrets:** 1Password via External Secrets; the `*.sops.yaml` files are
  SOPS (age) encrypted.
- **Upgrades:** Renovate opens the pull requests; tuppr upgrades Talos and
  Kubernetes.
- **Observability:** kube-prometheus-stack, VictoriaLogs, Grafana (operator),
  and Gatus on the VPS for an outside view.

## Docs

- [`AGENTS.md`](AGENTS.md): repository conventions
- [`local-agents`](kubernetes/apps/observability/local-agents/README.md): starting an agent with a read-only login instead of the admin one
- [`docs/talos.md`](docs/talos.md): rendering, applying and upgrading Talos config, and adding nodes
- [`docs/rebuild.md`](docs/rebuild.md): rebuilding the cluster from its backups, and testing a restore
- [`kubernetes/apps/llm/README.md`](kubernetes/apps/llm/README.md): models, LiteLLM and the GPUs
- [`kubernetes/apps/games/games-on-whales/README.md`](kubernetes/apps/games/games-on-whales/README.md): game streaming on the tower
- [`kubernetes/apps/games/minecraft/README.md`](kubernetes/apps/games/minecraft/README.md): the Minecraft network
- [`ansible/sentinel/README.md`](ansible/sentinel/README.md): the external VPS
