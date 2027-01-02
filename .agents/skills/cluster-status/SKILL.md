---
name: cluster-status
description: Use when asked how the cluster or an app is doing, what is broken, why something is down, slow or restarting, or whether backups, storage, databases or Flux are healthy. Has a read-only script for the whole cluster, tested Prometheus queries, and where to look next for one app.
---

# Cluster status

Everything here only reads. Do not restart, delete or change anything to find out
more; say what you found and what you would do, and ask.

Run the commands from the root of this repository, because `kubectl` gets its
config there.

`Forbidden` means that you have the read-only login. That is on purpose: never look
for another kubeconfig or login. Tell the user what you could not read.

## The whole cluster

```sh
.agents/skills/cluster-status/scripts/status.sh
```

It prints ten checks. `none` is healthy. `FAILED` means the check did not run, so
say that you do not know. If every check says `FAILED`, you have no access to the
cluster.

Report what is wrong first, then one line for the rest. Not worth a mention:

- One restart in 24 hours of a pod that is ready now.
- Game servers in `games` with 0 replicas. They are off until somebody starts one.
- NemoChonk or Glimmer missing during a game stream: the card is lent to the game.

## One app

An app's Kustomization, HelmRelease and folder usually have the same name:
`kubernetes/apps/<namespace>/<app>/`. Read its `README.md` first if it has one.

```sh
kubectl -n <namespace> get pods -o wide
kubectl -n <namespace> describe pod <pod>
kubectl -n <namespace> logs <pod> --tail=100
kubectl -n <namespace> logs <pod> --previous --tail=100
kubectl -n <namespace> get events --sort-by=.lastTimestamp
flux -n <namespace> get helmreleases
```

| You see | Look at |
| --- | --- |
| `Pending` | the events in `describe pod`: no memory, no GPU, or a volume that does not attach |
| `CrashLoopBackOff` | the log with `--previous` |
| `OOMKilled` in `describe pod` | the memory limit and the comment beside it |
| `CreateContainerConfigError` | a Secret that is missing: `kubectl -n <namespace> get externalsecrets` |
| Ready, but it cannot reach something | a network policy: `kubernetes/apps/games/network-policy/README.md` shows how to see dropped connections |
| Broke after a merge | the `checking-a-rollout` skill |

Never read a Secret, and never read or decrypt `*.sops.yaml`.

## Prometheus

```sh
.agents/skills/cluster-status/scripts/prom.sh '<query>'
```

| Question | Query |
| --- | --- |
| Is an app running? | `max by (namespace,deployment,statefulset) (kube_deployment_status_replicas_available{deployment=~".*plex.*"} or kube_statefulset_status_replicas_ready{statefulset=~".*plex.*"})` |
| How full is the storage, in percent? | `100*max(ceph_cluster_total_used_bytes)/max(ceph_cluster_total_bytes)` |
| Memory of each node, in percent | `max by (kubernetes_node) (100*(1-node_memory_MemAvailable_bytes/node_memory_MemTotal_bytes))` |
| Who uses the most memory, in GB? | `topk(5, sum by (namespace,pod) (container_memory_working_set_bytes{container!=""}))/1e9` |
| When was each app last backed up, in hours? | `(time()-kopiur_policy_last_backup_success_timestamp_seconds)/3600` |

`flux_resource_info` is huge: always put `count by (...)` around it.
