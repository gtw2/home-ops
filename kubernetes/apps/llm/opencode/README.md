# opencode

[OpenCode](https://opencode.ai/docs), a coding agent with a web page, at
`https://opencode.${SECRET_DOMAIN}`. It answers questions about the cluster and works
on its own copy of this repository. It cannot change the cluster or push to GitHub.

```
browser -> envoy-internal -> authentik login -> opencode (gVisor) -> LiteLLM -> NemoChonk
```

## Before the first start

Create the 1Password item `opencode` with two fields, each a long random value:

| Field | For |
| --- | --- |
| `OPENCODE_PASSWORD` | OpenCode's own login. You never type it |
| `OPENCODE_OIDC_CLIENT_SECRET` | The authentik login in front of it |

Do this before the merge. authentik reads the second field too, and without the item
its own Secret stops updating.

## The login

Only members of `authentik Admins` get in, at home or on the VPN. Envoy then sends
OpenCode's password along (`app/httproutefilter.yaml`), so there is no second login.
Everyone who gets in sees the same sessions. OpenCode's phone app and its terminal
client cannot use this login; use the page on a phone.

## What it can reach

gVisor keeps a command away from the node. It does not limit the network or the
cluster account, and text that the agent reads can steer it. These do:

| | |
| --- | --- |
| Cluster | The rights of [local-agents](../../observability/local-agents/README.md): read everything but Secrets, change nothing |
| Network | `app/networkpolicy.yaml`: LiteLLM, the Kubernetes API, GitHub, and what the tools are downloaded from |
| Models | `policies` in `app/resources/opencode.json`: only ours. OpenCode brings free models that run at its vendor |
| Files | Its own volume. The repository's admin files are not there |

Inside that, OpenCode does not ask before it runs something (`permissions`).

To let it reach another website, add the host to the network policy. Think about
what the agent could send there.

## The pod

There is no image with OpenCode and `kubectl` in it. So `app/resources/prepare.sh`
downloads the tools from `mise.toml` at every start, about 430MB in 8 seconds, and
checks their signatures. Without GitHub the pod does not start.

It also updates the copy of this repository in `/home/agent/home-ops`, unless changes
in there are in the way. Those stay until you undo them. Sessions are on the same
volume, which is backed up.

Lines about `models.opencode.ai` in the log are harmless: that is its list of other
providers' models, which the network policy blocks.
