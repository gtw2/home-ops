# Sentinel

Bootstrap the OVH VPS (`40.160.90.34`, Vint Hill VA) that fronts the cluster's
Towonel agents and runs the out-of-cluster Gatus.

Ansible prepares the host and starts `doco-cd`. `doco-cd` then reconciles the
Compose stacks under `docker/sentinel/` from this repo, its own included (see
[How doco-cd updates itself](#how-doco-cd-updates-itself)). Ansible is for
things that cannot come from git: host packages, the firewall, and the two
rendered secret files.

## Run it

Two terminals. The first holds a port-forward open for the whole run:

```bash
task sentinel:connect      # terminal 1, leave it running
```

```bash
task sentinel:deps         # terminal 2, once
task sentinel:check        # dry run, changes nothing
task sentinel:apply
```

`sentinel:check` and `sentinel:apply` both refuse to start if the forward is
down or `OP_CONNECT_TOKEN` is unset, so a forgotten terminal fails immediately
rather than halfway through provisioning.

## Why the port-forward

The playbook's 1Password lookups do NOT use the `op` CLI - there is no account
configured on this machine and none is needed. `community.general.onepassword`
reads `OP_CONNECT_HOST` and `OP_CONNECT_TOKEN` straight from the environment and
talks to the same 1Password Connect server external-secrets already uses.

That server is `ClusterIP`-only, so it is unreachable from a workstation without
help. `task sentinel:connect` forwards it to `localhost:8080`, which is what
`OP_CONNECT_HOST` in `.secrets.env` points at. Exposing Connect permanently via
an HTTPRoute would remove the forward, at the cost of putting the secrets API on
the LAN - not worth it for something run this rarely.

`.secrets.env` is gitignored and loaded by mise (`_.file`). Regenerate it any
time with:

```bash
task sentinel:secrets && exec $SHELL
```

The shell reload matters: mise reads that file when the environment is built, so
a freshly written token is not visible to an already-open shell.

Items are in the **`homeops`** vault. `SECRET_DOMAIN` does not come from
1Password at all - it is decrypted from
`kubernetes/components/common/sops/cluster-secrets.sops.yaml`, and mise already
exports `SOPS_AGE_KEY_FILE`, so that needs no extra setup.

## What is rendered, not committed

| Path on the VPS | From | Holds |
|---|---|---|
| `/opt/sentinel/env` | sops + 1Password | `SECRET_DOMAIN`, hub public URL, edge addresses, ACME email |
| `/opt/gatus/secrets.yaml` | 1Password | Pushover credentials, Alertmanager heartbeat token |

Both are mode `0400`. Every Compose stack reads the first via `env_file`.

## After the first run

Read the hub's operator key and store it in 1Password as item `towonel`, field
`TOWONEL_API_KEY` — this is what the Kubernetes operator authenticates with:

```bash
ssh ubuntu@40.160.90.34
sudo docker exec towonel-hub cat /data/operator.key
```

It is the account-level key, not an invite token: the operator provisions
invites itself.

## How doco-cd updates itself

`docker/sentinel/.doco-cd/docker-compose.app.yaml` is deployed by `doco-cd`
itself, as the `doco-cd` deployment in `docker/sentinel/.doco-cd.yaml`. A
merged change to it, such as a Renovate image bump, rolls out at the next
hourly poll like any other stack:

1. `doco-cd` starts a successor container from the new file beside itself.
2. If the successor reports healthy within the deployment's timeout (3m), the
   old container hands over and is removed.
3. If it does not, the successor is removed and the old container keeps
   running. That commit is not retried until another commit arrives.

The playbook runs Compose for `doco-cd` only when no `doco-cd` container has
`SELF_UPDATE_ENABLED=true`, which means a new host or one recovering from a
manual start. Otherwise a `task sentinel:apply` leaves `doco-cd` alone. Either
way it creates the `doco-cd_data` volume if it is missing: the Compose file
declares it external, and Compose never creates an external volume.

There is no fixed container name. Each update counts up from `doco-cd-app-1`:

```bash
sudo docker ps --filter label=com.docker.compose.project=doco-cd
sudo docker compose -p doco-cd logs -f
```

`compose -p` needs no Compose file. Following the project rather than one
container ID also picks up the successor when a handover starts it.

Before you change its Compose file:

- **Keep the project name `doco-cd` and the service name `app`.** It finds its own
  container by them, and would otherwise start a second one.
- **Set no `container_name`.** It would then stop before the successor is healthy.
- **Do not go back to an image before 0.124** without the old health check
  (`/doco-cd healthcheck`), because `/healthcheck` is not in it.

## Adding a tunnelled game server

Two steps:

1. `towonel.io/*` annotations on the Service in `kubernetes/` - the opt-in, the
   protocol, and the public port
2. a matching `ports:` line in `docker/sentinel/01-towonel/docker-compose.yaml`

There is deliberately **no ufw rule to add**. Docker publishes a port with a
DNAT in `nat/PREROUTING` and an ACCEPT in `FORWARD` ahead of ufw's chains, so a
published port never reaches the INPUT chain ufw governs - a `ufw allow` beside
it does nothing. The `ports:` list is the real control, and ufw here covers only
what Docker does not publish (sshd).

Step 2 fails silently if forgotten - the server is simply unreachable through the
edge - so `scripts/check-towonel-ports.py` cross-checks the two and runs in CI on
any change under `kubernetes/` or `docker/sentinel/`. Run it locally any time:

```bash
python3 scripts/check-towonel-ports.py
```

The tunnel's `extraHostnames` is wildcarded to the gaming domain, so there is no
third place to update.

## Back up

`/opt/towonel/data` — `operator.key`, `invite_hash.key`, `hub.db`, `node.key`.
Losing these means re-enrolling every agent. `doco-cd` keeps its generated
webhook secret in `/opt/doco-cd`; it is regenerable.
