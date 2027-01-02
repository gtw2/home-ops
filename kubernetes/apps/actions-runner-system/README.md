# GitHub runners

Runners for this repository's workflows, in the cluster.

## Treat every job as hostile

The repository is public. For a pull request, GitHub runs the workflow file from
the pull request itself, so a fork can remove any check in `.github/workflows`
and send its own job here. Whatever the runner's pod can do, a stranger can do.

- **Kubernetes:** nothing. No Role is bound to its ServiceAccount, and the token
  is not mounted.
- **Talos:** `os:operator`, the smallest role that can pull images, for
  `image-pull.yaml`. It cannot read files, change a node's config or fetch the
  kubeconfig. It can reboot nodes, stop Talos services, capture traffic and take
  etcd snapshots.

A workflow with a `container:` needs to create pods, so it cannot run here. The
chart's role for that (`templates/kube_mode_role.yaml`) can read Secrets, and this
namespace holds the GitHub App's private key. Give such jobs a second runner in a
namespace of its own, for trusted workflows only.
