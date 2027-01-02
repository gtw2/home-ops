# network-policy

Keeps the game servers away from the rest of the cluster and the LAN. They take
traffic straight from the internet, run third-party builds, and mostly run
without hardening, so one that is taken over should reach nothing else.

Only outgoing traffic is limited. Players, Prometheus and warden get in as
before.

## What it covers

Every pod deployed with app-template in `games`, so a new game is covered
without an entry here. If it needs something in the cluster, it fails at its
first start and gets a rule. Not covered:

| App | Why | Its own policy |
|---|---|---|
| `romm` | needs Postgres, Dragonfly and Authentik | `romm/app/networkpolicy.yaml` |
| `filebrowser` | has no login, and game servers may reach each other | none |
| `dune-console` | needs Dune's database and the API server | `dune/console/networkpolicy.yaml` |
| `games-on-whales` | needs the API server | `games-on-whales/app/networkpolicy.yaml` |

Backup jobs and anything not deployed with app-template are not covered either.

## When a game cannot reach something

Look for dropped connections on the node that runs the game:

```sh
kubectl -n kube-system exec <cilium pod> -- cilium-dbg monitor --type drop
```
