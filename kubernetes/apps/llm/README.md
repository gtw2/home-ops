# llm

Self-hosted inference on the Framework Desktop (`framework`, Ryzen AI Max /
Strix Halo, 128GB unified memory), fronted by an OpenAI-compatible proxy.
Modelled on [joryirving/home-ops](https://github.com/joryirving/home-ops/tree/main/kubernetes/apps/base/llm),
trimmed to the parts this cluster can actually run today.

```
llmkube/            # operator: Model + InferenceService CRDs, shared model cache,
                    # priority classes, the AMD DRA ResourceClaimTemplate
litellm-operator/   # operator: LiteLLMProxy / LiteLLMModel / LiteLLMVirtualKey CRDs
litellm/app/        # the proxy, its database, and the models it serves
  nemochonk-nano-gufo.yaml # Model + InferenceService + LiteLLMModel, the active model (gufo)
  qwen3.8-flash-next-gufo.yaml  # the alternatives; kustomization.yaml picks one
  qwen3.6-35b-a3b.yaml
  prometheusrule.yaml #   the engines' metrics under shared names (llm:*); a new engine is added here
  models/             #   LiteLLMModel for the backends that are not the Framework's model
  virtualkeys/        #   one API key per consumer; out-of-namespace ones pushed to 1Password
whisper/            # speech-to-text, for Open WebUI's dictation and the voice assistant
kokoro/             # text-to-speech, for the voice assistant
toolhive/           # MCP tooling: the operator, the servers, and the gateway
  crds/ app/          #   operator install, split so CRDs land first
  config/             #   MCPGroup, embedding model, VirtualMCPServer, route
  mcp-servers/        #   one directory per MCP server (kubectl, flux)
```

The split follows the reference: `llmkube/` holds only the operator and
cluster-wide GPU plumbing, and each model's two CRs live in the folder of the
app that consumes them, reconciled by that app's own Kustomization.

## How a request flows

`client -> litellm.${SECRET_DOMAIN} (envoy-external) -> LiteLLMProxy -> llama-strix InferenceService -> Strix Halo iGPU (DRA)`

From the internet only the model API answers: `/v1/chat/completions`,
`/v1/completions`, `/v1/responses`, `/v1/messages` and `/v1/models`, each with a
key. The admin UI and every other path return 403 unless the client is at home
or on the VPN (`litellm/app/httproute.yaml`). Set a coding tool up as "OpenAI
compatible" with the base URL `https://litellm.${SECRET_DOMAIN}/v1`, or as
Anthropic with `https://litellm.${SECRET_DOMAIN}`. A tool's own "LiteLLM" preset
may ask for `/v1/model/info`, which is not public.

Clients ask for a model by its real name (`nemochonk-nano`,
`jina-reranker-v2-base-multilingual`); every name the proxy serves is a
hand-written `LiteLLMModel`. The Services behind them keep hardware or role
names (`llama-strix`, `memini-rerank`), which clients never see.

The GPU is claimed through DRA: the `framework-gpu` ResourceClaimTemplate
requests the `gpu.amd.com` DeviceClass published by the ROCm
`k8s-gpu-dra-driver` DaemonSet in `kube-system`.

## Before the first reconcile

1. **1Password items.** A `litellm` item with `LITELLM_MASTER_KEY` (an `sk-…`
   string), `LITELLM_SALT_KEY`, `LITELLM_CLIENT_ID` / `LITELLM_CLIENT_SECRET`
   (Authentik), and `LITELLM_POSTGRES_DB` / `_USER` / `_PASSWORD`. Nothing
   else — the scaffolded model is a public repo, so no HuggingFace token is
   needed until a gated one is added.
2. **Authentik application** for litellm: redirect URI
   `https://litellm.${SECRET_DOMAIN}/sso/callback`, and a `litellm_role`
   property mapping (`internal_user_viewer` / `proxy_admin`). All three are
   owned by `security/authentik/app/blueprints/litellm.yaml`.
3. **The GGUF filename** in `litellm/app/qwen3.6-35b-a3b.yaml` was verified against
   the repo on 2026-09-07 (~16.5GiB). Re-check it if this sits unapplied for a
   while — unsloth renames quant files between uploads, and a wrong name fails
   at download time, not at apply time.

## Prerequisites that live outside this directory

The Framework is dedicated by `llm-workload=true:NoSchedule`, which also keeps
cluster infrastructure off it unless that infrastructure tolerates the taint:

- `ceph-csi-drivers` — `drivers.{cephfs,rbd}.nodePlugin.tolerations` (added
  with this scaffold). Without it the CSI node plugin never runs on the
  Framework, so no PVC mounts there at all, including the model cache.
- `dragonfly` — the `llm` namespace was added to the cross-namespace
  NetworkPolicy allowlist so the proxy can reach redis.
- Still not tolerating the taint, and out of scope here: spegel (no P2P image
  pulls on that node), node-exporter and the rest of the observability
  DaemonSets (no node metrics from the Framework).

The operator's shared cache is CephFS RWX, since `shared` mode needs one PVC
reachable from anywhere. Weights would therefore stream over the network at
every pod start, so `llama-strix` overrides it with `modelCache.claimName`
pointing at a 500Gi `openebs-hostpath` claim on the Framework's own NVMe
(`nvme1n1p1`, 4.1TB). openebs-hostpath provisions fine on the tainted node: the
localpv helper pod copies the target node's taints into its own tolerations.

## The 3090

`qwen3.6-35b-a3b` used to run on the workstation's RTX 3090: a Compose stack
behind an HAProxy Service (`llama-desk`), up only while the desktop was not
using the GPU. The card has moved into the cluster for game streaming
(`games/games-on-whales`), and that setup is gone. It is in git history under
`docker/workstation/llama-desk/` and `kubernetes/apps/llm/llama-desk/`.
`litellm/app/qwen3.6-35b-a3b.yaml` is the same model on the Framework, one of
its options, not active.

It serves again from the tower (Service `llama-3090`), up only while nobody
is streaming. Three options, one at a time (`litellm/app/kustomization.yaml`):
`muse-glimmer-1.5-30b` on QEngine
(`litellm/app/muse-glimmer-1.5-30b-qengine.yaml`), or `qwen4-35b-a3b` on
Strata (`litellm/app/qwen4-35b-a3b-strata.yaml`) or llama.cpp
(`litellm/app/qwen4-35b-a3b.yaml`). `games/gpu-guard` suspends it while any
Lobby exists; see "Sharing the card with a model" in `games/games-on-whales/README.md`.
What the workstation setup taught, and that setup follows:

- **No retries for it.** LiteLLM never cools down a model group's only
  deployment, so with the global `num_retries` every request retried the dead
  backend first: 5.6-8.1s, against 0.8s without (measured 2026-10-08). Give
  its model `model_group_retry_policy: {<name>: {DefaultRetries: 0}}` in
  `litellm/app/litellmproxy.yaml`. `DefaultRetries` covers every error type,
  including a connection cut mid-request.
- **A server on the CPU still passes `/health`.** Make a lost GPU fail the
  start (llama-server's `--device CUDA0`) rather than serve slowly.
- **No CUDA forward compat on a GeForce card.** llama.cpp's CUDA images ship
  forward-compat libraries that only datacenter GPUs can use. When the image's
  CUDA is newer than the host driver, the toolkit's CDI `enable-cuda-compat`
  hook loads them, and CUDA init fails with error 803. The workstation server
  ran on the CPU that way from 2026-10-08 to 2026-10-29. Pick an image whose
  CUDA the node's driver supports, or disable the hook.

## Adding a model

Drop a `Model` + `InferenceService` + `LiteLLMModel` into `litellm/app/` and
add it to that kustomization. The `LiteLLMModel`'s `modelName` is the model's
real name, lowercase (`qwen3.8-flash-next`), and the server's `--alias` or
`--served-model-name` matches it. Nothing is registered automatically:
`litellm-operator`'s `llmkube.autoRegister` is off, because it can only publish
the InferenceService name, and a Service name cannot hold the dots in a model
name. A backend whose server is defined elsewhere (memini's reranker) keeps
its `LiteLLMModel` in `litellm/app/models/` instead. Then add the name to the
`models` of every scoped key in `litellm/app/virtualkeys/` that should reach
it.

GPU access: reference a template from `llmkube/app/resourceclaim.yaml` as
the model's `resourceClaimTemplateName`: `framework-gpu` for the Framework,
`tower-gpu` for the tower's 3090. `tower-gpu` is an admin-access claim,
because wolf's claim holds the 3090 all the time. The scheduler does not
count it, so it keeps nothing off the card: a model on it stays clear of
games only while `games/gpu-guard` suspends it, and the guard watches one
InferenceService.

## Tools (MCP)

The model can read the cluster itself rather than waiting for someone to paste a
manifest into chat. `toolhive/` runs each MCP server as a pod and aggregates them
behind one endpoint.

```
open-webui -> vmcp-mcp-gateway.llm:4483 -> { kubectl, flux, grafana,
                                             ha, arr, seerr }
```

Both servers are **read-only**, enforced by RBAC rather than by a flag:
`kubectl-mcp-readonly` (aggregation, tracking the built-in `view` role) plus
`kubectl-mcp-readonly-explicit` (everything aggregation misses). Kubernetes
Secrets are excluded from both, as are exec/attach/proxy subresources. `flux-mcp`
binds those same two roles and nothing else, so it can explain why a
Kustomization is failing but cannot suspend, patch or delete one. The upstream
reference also ships a `flux-mcp-write` role; adding it is a deliberate,
separate commit, not an edit to `mcp-servers/flux/rbac.yaml`.

The explicit role names every non-core apiGroup **in this cluster**, generated
from `kubectl api-resources` rather than copied. Regenerate it when a new
operator adds a CRD group, unless that operator ships an
`aggregate-to-view` ClusterRole, in which case the aggregation picks it up for
free.

Tool selection is semantic, and it works by indirection rather than by
filtering `tools/list`. With the optimizer on, the gateway advertises exactly
**two** tools - `find_tool` and `call_tool` - regardless of how many backends
join. The model describes what it wants (`tool_description` plus
`tool_keywords`), gets back the closest `maxToolsToReturn` (8) matches by hybrid
semantic/keyword search, then invokes one through `call_tool`. So the context
cost of adding a backend is zero; the cost is one extra round trip per task.
Turning the optimizer off would expose every backend tool directly instead. The embeddings
come from `toolhive-embed`, a CPU llama.cpp InferenceService on the talos nodes —
it carries no `llm-workload` toleration, so the Framework stays dedicated to
`llama-strix`. `embeddingProvider: openai` names a **wire protocol**, not a
vendor; no key is set, and per the CRD an empty key omits the Authorization
header, which is what a keyless in-cluster endpoint wants.

### The servers

| server | reaches | credential |
|---|---|---|
| `kubectl` | the API server, read-only | ServiceAccount RBAC |
| `flux` | Flux CRs, read-only | the same two ClusterRoles |
| `grafana` | dashboards, datasources, metric/log queries | Grafana Viewer token |
| `ha` | Home Assistant API | long-lived access token |
| `arr` | sonarr, radarr, prowlarr | each app's existing API key |
| `seerr` | overseerr | its existing API key |

Three things about this set are worth knowing before changing it.

**grafana is an `MCPServerEntry`, not an `MCPServer`.** The workload runs in
`observability/mcp-grafana`, next to the Grafana instance, because its
credential is a `GrafanaServiceAccount` token that the grafana-operator mints
into that namespace. Running the server there means the token never has to be
copied into `llm`. toolhive only registers the endpoint. The token is `Viewer`,
so it can read and query but not create or edit, and upstream re-reads it from
file on every request, so operator rotation needs no restart.

**arr and seerr have no published image.** They run `node:24-alpine` with
`npx -y <package>@<exact version>`, so npm is fetched and executed at every pod
start. Versions are pinned exactly, so a hijacked dist-tag cannot slip in, but
this is still third-party code arriving at boot, and npm being unreachable means
the pod does not start. Both run with `automountServiceAccountToken: false` and
hold only their own app's API key - no cluster access - which is what bounds the
blast radius. Replacing them with images built in this repo is the upgrade path
if that trade stops being acceptable.

**`seerr` has three different names.** The app directory is `overseerr`, the
1Password item is `overseerr`, and the Service it creates is `seerr`. All three
are correct in their own context; the MCP server's URL follows the Service and
its ExternalSecret follows the item.

### Before the first reconcile of toolhive

Two 1Password prerequisites.

**`HOMEASSISTANT_TOKEN` on the existing `home-assistant` item** - a Home
Assistant long-lived access token (Profile -> Security -> Long-lived access
tokens). The item already carries `HASS_LATITUDE` and friends but nothing that
authenticates to the API, so `ha-mcp` stays down until this exists. Every other
credential in the table above was already in 1Password and needs nothing.

**Create the 1Password `toolhive` item first**, with `MCP_GATEWAY_API_KEY` set to
a random string. This is not just a convenience: if the ExternalSecret cannot
produce `mcp-gateway-api-keys`, Envoy reports the SecurityPolicy as invalid and
does not enforce it, which would leave `mcp.${SECRET_DOMAIN}` answering
cluster-read queries to anything on the LAN. After reconcile, confirm the policy
actually attached before trusting the route:

```sh
curl -so /dev/null -w '%{http_code}\n' https://mcp.${SECRET_DOMAIN}/mcp   # expect 401
kubectl get securitypolicy -n llm mcp-gateway-api-key -o jsonpath='{.status.conditions}'
```

The route is on `envoy-internal`, not `envoy-external` — this endpoint can read
every non-secret object in the cluster. Promoting it is a one-line `parentRefs`
change, and the API key stays either way.

### Wiring open-webui to it

In git, via `TOOL_SERVER_CONNECTIONS` in
`home-automation/open-webui/app/helmrelease.yaml` - **not** in the admin UI.

`TOOL_SERVER_CONNECTIONS` is nominally a PersistentConfig variable, which would
normally mean env seeds the database once at first boot and is ignored forever
after. That trap does not apply here because that HelmRelease already sets
`ENABLE_PERSISTENT_CONFIG: "false"`, which makes env authoritative on every
start. If that flag is ever flipped back on, this connection stops tracking git
and has to be maintained in the UI instead.

Two details worth knowing, both taken from the v0.11.3 source rather than
guessed: for `type: mcp`, open-webui passes `url` to the MCP client verbatim and
**ignores `path`**, so the `/mcp` suffix belongs in the url; and
`config.enable` must be `true` or the connection is parsed and then silently
skipped. The URL points at the gateway Service directly, so it bypasses envoy
and `auth_type: none` is correct rather than an oversight.

### Adding another MCP server

Create `toolhive/mcp-servers/<name>/` with an `MCPServer` (or `MCPServerEntry`
for something already running elsewhere), `groupRef: mcp-tools`, and its own
ServiceAccount if it needs cluster access. Add a Kustomization to
`toolhive/ks.yaml` depending on `toolhive-config`, which owns the MCPGroup. The
gateway discovers new backends at runtime; tool-name collisions are resolved by
the `{workload}_` prefix.

Everything is written against the `v1beta1` toolhive APIs. `v1alpha1` is still
served but deprecated, and `v1beta1` is the storage version for every kind here.

## Voice

Home Assistant's Assist runs the voice assistant; this directory holds its three
models, all behind LiteLLM. Home Assistant keeps the connection in its own
storage, so a rebuild needs it set up again, in the UI:

1. Add the LiteLLM integration, with `http://litellm.llm.svc.cluster.local:4000`
   and the key `LITELLM_HOME_ASSISTANT_API_KEY` (1Password, item `litellm`).
2. Under it, add a conversation agent (`nemochonk-nano`), speech-to-text
   (`whisper-small.en`) and text-to-speech (`kokoro`, voice `af_heart`).
3. Choose the three in an Assist pipeline whose language is English.

To let it answer questions about the cluster:

4. Add the Model Context Protocol integration, with
   `http://vmcp-voice-gateway.llm.svc.cluster.local:4483/mcp`.
5. Reconfigure the conversation agent: add `voice-gateway` under "AI tools", and
   use these instructions:

```text
Your answer is read out loud: one to three short sentences, no lists, no markdown, round numbers, and say app names instead of full pod names.
You can look at the home Kubernetes cluster with your tools, read-only. Look things up instead of guessing. You cannot change anything in the cluster.
Use as few lookups as you can. After four at most, stop and answer with what you found, and say what you could not find out.
```

`toolhive/voice/` is that gateway: four read-only tools in a group of their own,
so nothing that joins `mcp-tools` reaches the voice assistant. The queries it
should use are in the tool descriptions in `virtualmcpserver.yaml`.

whisper serves an English-only model, whatever language a client asks for, and
Open WebUI's dictation uses the same server.

## Known follow-ups

- No `PrometheusRule` or Grafana dashboards yet; the chart ships dashboards
  (`grafana.dashboards.enabled`) if wanted.
