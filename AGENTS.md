# AGENTS.md

GitOps repository for a Talos Linux Kubernetes cluster reconciled by Flux
from `main`: a merge rolls out within minutes.

## Layout

- `kubernetes/apps/<namespace>/<app>/`: `ks.yaml` holds the app's Flux
  Kustomizations (`dependsOn`, `path`, `postBuild`); `app/` holds the
  HelmRelease, its OCIRepository and the rest of its manifests.
- `kubernetes/components/`: shared Kustomize components (`common`, `cnpg`,
  `dragonfly`, `gateway-login`, `igpu`, `kopiur` backups, `zeroscaler`).
- `kubernetes/flux/`: the root Flux Kustomization and shared sources.
- `talos/`: Talos machine config, rendered from `machineconfig.yaml.j2`
  by minijinja (`.taskfiles/talos`).
- `docker/sentinel/`: Compose stacks for the external VPS, not the cluster.
- `.agents/skills/`: step-by-step guides for agents. `.claude/skills` is a
  link to it. Add a skill here when a task keeps coming back.
- `.taskfiles/`, `Taskfile.yaml`: operational tasks. Tools are managed by
  mise (`.mise.toml`).

## Conventions

- Secrets come from 1Password through ExternalSecrets. Files matching
  `*.sops.yaml` are SOPS-encrypted: never decrypt, print or edit them.
- SOPS is only for what has to exist before ExternalSecrets works:
  `cluster-secrets`, the age key (`components/sops-age`), the 1Password
  Connect credentials, and Talos. Do not add new `*.sops.yaml` files under
  `kubernetes/apps`. The age key lives only in `flux-system` and
  `external-secrets`, and child Kustomizations get no default `decryption`.
- `${SECRET_*}` values are substituted by Flux from `cluster-secrets` at
  apply time.
- `cluster-apps` (`kubernetes/flux/cluster/ks.yaml`) gives every app
  Kustomization its `substituteFrom: cluster-secrets`, `deletionPolicy` and
  HelmRelease remediation, so a `ks.yaml` does not repeat them. That patch
  replaces lists instead of merging them: `spec.patches` or extra
  `substituteFrom` entries set in a `ks.yaml` are silently dropped. Maps
  merge, so `postBuild.substitute` works. Put patches in the app's own
  `kustomization.yaml` or a component.
- Images are pinned by tag and digest. Renovate's config is
  `.renovaterc.json5` and `.renovate/`.
- Comments in manifests record why a value was chosen, often from
  measurements (memory, slots, timeouts). Keep them accurate when changing
  the value they describe.
- Commits and PR titles follow Conventional Commits
  (`fix(container): ...`, `chore(renovate): ...`).
