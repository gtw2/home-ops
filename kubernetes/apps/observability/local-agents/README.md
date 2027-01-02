# local-agents

A read-only login to the cluster for agents that run on a workstation, such as Pi
with a local model. Without it they use the repository's `kubeconfig`, which is
cluster admin.

## Use it

Once, and again when the login expires after 90 days:

```sh
task kubernetes:agent-kubeconfig                  # or DURATION=720h
```

This writes `kubeconfig.agent` in the root of the repository, which git ignores.
Then start any agent like this, from anywhere in the repository:

```sh
mise -E agent exec -- pi
```

`-E agent` loads `.mise.agent.toml` on top of `.mise.toml`, also for every command
that the agent starts. If `kubeconfig.agent` is missing, `kubectl` has no cluster at
all; it does not fall back to admin.

## What the agent can do

| | |
| --- | --- |
| Yes | Read everything but Secrets, read logs, ask Prometheus |
| No | Read Secrets, change anything, open a shell in a pod, forward a port, reach another Service through the API server |
| Also gone | The Talos login, the SOPS key's path and the 1Password Connect token |

The two ClusterRoles are the ones that the `kubectl` and `flux` MCP servers use. One
of them grows by itself when an operator brings read rights of its own, and a login
that exists gets those too. The task refuses to write a login with any right from the
"No" row, so run it again after adding an operator if you want to be sure.

## What it does not stop

The agent runs as you, so it can still open your files. `kubeconfig`, `age.key`,
`talosconfig` and `.secrets.env` are in this repository's folder, and your GitHub
login is in your home folder. This keeps an agent from breaking something by mistake. It is no protection
from one that goes looking for another login.

## Take it back

```sh
kubectl -n observability delete serviceaccount local-agent
```

This ends every login made so far, within seconds. Flux makes the account again
within the hour, and the old logins stay dead.
