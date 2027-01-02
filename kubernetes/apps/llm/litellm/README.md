# litellm

The proxy in front of every model, and the models it serves. What runs where is
in the [llm README](../README.md).

```
app/litellmproxy.yaml   the proxy's settings
app/httproute*.yaml     who can reach it
app/*-gufo.yaml, app/qwen*.yaml, app/muse-*.yaml   one file per model and engine
app/models/             names for backends that do not change with the swap
app/virtualkeys/        one key per client
app/dashboard/          Grafana dashboards
```

## Who can reach what

`litellm.${SECRET_DOMAIN}` is split by path:

- **The model API** (`/v1/chat/completions`, `/v1/models` and so on) is public
  and needs a key, so coding tools work from anywhere. To publish another path,
  add it to the list in `httproute.yaml`.
- **`/health/liveliness`** is public without a key, for the Gatus check.
- **Everything else**, the admin UI included, answers only at home and on the
  VPN.
- **`/metrics`** is refused. It needs no login and shows email addresses, client
  addresses and key names. Prometheus reads it from the Service.

The routes are written by hand because `LiteLLMProxy`'s own `spec.route` makes
one route for every path. Do not name one `litellm`: the operator deletes any
route with the proxy's name.

## Changing a model

`app/kustomization.yaml` lists the options, with one active for each machine:

| File | Machine | Engine | Size |
|---|---|---|---|
| `nemochonk-nano-gufo.yaml` | Framework | gufo | 56GiB |
| `qwen3.8-flash-next-gufo.yaml` | Framework | gufo | 104GiB |
| `qwen3.6-35b-a3b.yaml` | Framework | llama.cpp | 23GiB |
| `muse-glimmer-1.5-30b-qengine.yaml` | 3090 | QEngine | about 40GiB of RAM |
| `qwen4-35b-a3b-strata.yaml` | 3090 | Strata | 64 to 96GiB of RAM |
| `qwen4-35b-a3b.yaml` | 3090 | llama.cpp | about 20GiB of RAM |

To swap, or to go back, move the comment in the kustomization. Keep the files:
the weights stay on the node's disk, so nothing downloads again.

Clients ask for a model by its real name, so change these in the same commit:

- kritika: `review` and `confidence` in its HelmRelease, and the fallbacks in
  `.kritika.yaml`
- memini and Open WebUI's task model
- OpenCode: `opencode/app/resources/opencode.json`
- the `models` of the keys in `app/virtualkeys/`
- for the 3090, `model_group_retry_policy` in `app/litellmproxy.yaml`
- for the Framework, the conversation agent in Home Assistant's UI, which git
  does not cover ([Voice](../README.md#voice))
- for the Framework, Pi's settings on the workstation, which git does not cover
  either ([local-agents](../../observability/local-agents/README.md#a-model-for-pi))

Flash-Next also needs the BIOS memory carve-out at its minimum
([docs/talos.md](../../../../docs/talos.md)). It keeps the node at about 92% of
its memory, so it needs a Silence for `NodeMemoryHighUtilization` on `framework`.

### The Framework

NemoChonk Nano against Flash-Next, at low effort on gufo 0.46.0. Flash-Next's
two `task llm:eval` scores are from 0.45.0:

| | NemoChonk | Flash-Next |
|---|---|---|
| one request | 84 tok/s | 70 tok/s |
| two at once, together | 122 tok/s | 87 tok/s |
| 90k-token prompt and 800 tokens of answer | 42s | 61s |
| `task llm:eval` | 85% | 85% |
| `task llm:eval HARD=true` | 85% | 80% |
| 3 old bugs, each in OpenCode, Pi and Hermes | 7 of 9 in 60 min | 7 of 9 in 83 min |
| kritika's scoring requests answered | 12 of 24 | 24 of 24 |
| GPU memory | 68GiB | 94GiB |

NemoChonk is there for coding agents. It thinks too long to score reviews for
kritika: half the requests reached the token limit without an answer.

Before trusting a speed test on gufo, search the start of its log for "streaming
routed experts". It means the model is being read from the SSD.

### The 3090

Muse Glimmer on QEngine against Qwen4 on Strata:

| | Glimmer | Qwen4 |
|---|---|---|
| `task llm:eval` | 90% | 92 to 93% |
| one request | 205 to 266 tok/s | 205 to 231 tok/s |
| two at once, each | 144 to 150 tok/s | 119 to 123 tok/s |
| back to a cached chat of 7,000 words | 0.05s | 1.3s |
| reading 12,000 new words | 8.7s | 8.9s |
| start to Ready | 13s | 111s |
| gone after a delete | 1.5s | 4s |

QEngine reads long prompts one after the other, 55s for each of two at 120k
tokens. Glimmer also runs on Strata, at about half the speed and without finding
earlier chats when it has more than one slot.

Strata gives Qwen4 four slots of 262144 tokens, because its context cache is in
system RAM. Do not go past 262144: the engine warns that the model never saw
positions beyond that.

Qwen4 on llama.cpp fills the card. VRAM in MiB:

| Context | 131072 | 262144 |
|---|---|---|
| weights | 18655 | 18655 |
| context | 1831 | 3531 |
| compute buffers | 542 | 941 |
| CUDA runtime | 518 | 675 |
| free at peak, of 24576 | 2983 | 671 |

It writes 122 tok/s on a short prompt, 59 at 135k tokens and 44 at 218k.

## Metrics

`app/prometheusrule.yaml` gives every engine's metrics the same `llm:*` names.
The engine panels of the Local AI and Games and AI dashboards and homepage read
those, so a new engine is added there and nowhere else. Until then they are
empty. Local AI's panels about the proxy read LiteLLM's own metrics.

llama.cpp and gufo leave reused tokens out of their prompt count; Strata and
QEngine include them. Three things are left out because the engines mean
different things by them: speed (take it from LiteLLM), memory used, and time to
the first token.

## Dashboards

The ones from [joryirving/home-ops](https://github.com/joryirving/home-ops) are
copies, edited here. Changes made to them:

- The datasource is this cluster's, `prometheus`.
- `llama-server` lost three panels that query logs, and gained a row for the
  Framework's GPU.

Left out: `llm-rocm-node` (nothing here exports `amdgpu_*`), `llm-nvidia-node`,
`vllm`, and the two cost dashboards, which need a UniFi PDU.

## A key for a friend

Copy this to `app/virtualkeys/friend-<name>.yaml` and add it to the
kustomization there. To revoke the key, delete the file and its entry.

One request at a time is the limit that matters: gufo has four sessions, and one
agent could hold them all. Name the models, so a friend does not get new ones by
default.

```yaml
---
apiVersion: litellm.home-operations.com/v1alpha1
kind: LiteLLMVirtualKey
metadata:
  name: friend-<name>
spec:
  proxyRef: litellm
  keyAlias: friend-<name>
  secretName: litellm-key-friend-<name>
  secretKey: api-key
  models:
    - nemochonk-nano
  maxParallelRequests: 1
  rpmLimit: 30
---
apiVersion: external-secrets.io/v1alpha1
kind: PushSecret
metadata:
  name: friend-<name>
spec:
  secretStoreRefs:
    - name: onepassword-connect
      kind: ClusterSecretStore
  selector:
    secret:
      name: litellm-key-friend-<name>
  data:
    - match:
        secretKey: api-key
        remoteRef:
          remoteKey: litellm
          property: LITELLM_FRIEND_<NAME>_API_KEY
```
