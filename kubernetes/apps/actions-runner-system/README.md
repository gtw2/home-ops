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

A workflow with a `container:` needs to create pods. Give it a Role in this
namespace with the rules from the chart's `templates/kube_mode_role.yaml`, never
cluster-admin, and turn `automountServiceAccountToken` back on.
