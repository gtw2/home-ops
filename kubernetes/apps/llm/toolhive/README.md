# toolhive

MCP tools for the models: toolhive runs or registers one server per system and
puts them behind one endpoint.

```
open-webui ------------------------------> vmcp-mcp-gateway.llm:4483 -> the servers below
LAN -> mcp.${SECRET_DOMAIN} (API key) ---^
Home Assistant -> vmcp-voice-gateway.llm:4483 -> grafana and kubectl, four tools
```

```
crds/ app/      the operator, split so that the CRDs land first
config/         the group, the gateway, its route and policies, the embedding model
mcp-servers/    one directory per server
voice/          the voice assistant's own small gateway
```

## Servers

| Server | Reaches | Credential |
|---|---|---|
| `kubectl` | the Kubernetes API, read-only | its ServiceAccount |
| `flux` | Flux resources, read-only | the same two ClusterRoles, which `observability/local-agents` uses too |
| `talos` | talosctl, read-only | a Talos ServiceAccount with `os:reader` |
| `grafana` | dashboards, metric and log queries | a Grafana Viewer token |
| `unifi-network` | the UniFi network, read-only | a view-only UniFi login |
| `ha` | the Home Assistant API | a long-lived access token |
| `arr` | Sonarr, Radarr and Prowlarr | each app's API key |
| `seerr` | Overseerr | its API key |
| `memini` | the memory store | Open WebUI's client key |
| `kubesearch` | public home-ops repositories, outside the cluster | none |

The Home Assistant token is the one credential to make by hand: create a
long-lived access token in Home Assistant (Profile > Security) and put it in
`HOMEASSISTANT_TOKEN` on the 1Password item `home-assistant`. `ha` does not start
without it.

`ha`, `arr`, `seerr` and `memini` can change things; the others cannot.

`grafana`, `memini` and `kubesearch` are an `MCPServerEntry`: they run somewhere
else and are only registered here. `arr` and `seerr` have no published image, so
npm fetches a pinned package at every start, and they do not start without npm.

## Access

The gateways ask for no login themselves, and most servers do not either.
Grafana and Memini want a token, which the gateway adds from their server entry.
Two things decide who reaches a gateway:

- From the LAN, `config/securitypolicy.yaml` checks the `x-api-key` header.
  The key is `MCP_GATEWAY_API_KEY` in the 1Password item `toolhive`. Without
  that Secret Envoy answers 500. After a change, `curl -so /dev/null -w
  '%{http_code}\n' https://mcp.${SECRET_DOMAIN}/mcp` must print 401.
- In the cluster, `config/networkpolicy.yaml` lists who may connect. Only
  callers belong there; replies need no entry.

If a tool fails and its log shows nothing, look for dropped connections with
`cilium-dbg monitor --type drop` in the Cilium pod of the server's node.

## Tool search

The gateway shows a model two tools, `find_tool` and `call_tool`, however many
servers there are. The model describes what it needs, gets the 8 closest
matches, and calls one of them. That costs one more round per task, and keeps
hundreds of tool definitions out of the context.

The index for that search lives in memory. The first session after a start
builds it, which took 3 to 4 minutes at 513 tools, and every session opened
meanwhile builds another copy. The `warmup` container opens that first session
itself and repeats it every 5 minutes.

## Embeddings

`config/toolhive-embed.yaml` runs Qwen3-Embedding-0.6B on the CPU of a Talos
node. Measured on 423 tool descriptions: median 136 tokens, longest 5332.

- **Model:** bge-small-en-v1.5 (512 tokens) and nomic-embed-text-v1.5 (2048)
  were too short for 50 and 12 of them.
- **Slots:** 16 reached 12GiB at peak, against 4GiB idle. 4 slots were too slow
  (1.03 descriptions a second) and 32 would need about 20GiB.
- **After a model change:** check that searches still find the right tool. Wrong
  pooling gives no error. [Memini](../memini/app/helmrelease.yaml) uses the same
  endpoint and expects 1024 dimensions, so check that it still finds memories.

## Voice queries

`voice/virtualmcpserver.yaml` puts ready-made PromQL in the description of
`query_prometheus`. They were tried on NemoChonk with 16 spoken questions.
Without them:

- "Is Ceph healthy" took 10 seconds instead of 2.
- Restarted pods were miscounted.
- One lookup returned more than the model's context holds, which Home Assistant
  reports as an error.

The query for broken pods wants them not ready for 10 minutes and leaves out
jobs. Otherwise pods that are still starting and finished backups look broken.

## Adding a server

1. Create `mcp-servers/<name>/` with an `MCPServer`, or an `MCPServerEntry` for
   something that already runs elsewhere. Both need `groupRef: {name: mcp-tools}`.
2. Add a Kustomization to `ks.yaml` that depends on `toolhive-config`.
3. In an `MCPServerEntry`, use the Service's short name
   (`http://mcp-grafana.observability:8000/mcp`): it rejects names that end in
   `.svc.cluster.local`.

The gateway finds it by itself and prefixes its tools with the server's name.
