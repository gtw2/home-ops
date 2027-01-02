# Components

Kustomize components that more than one app uses. An app adds one in its
`ks.yaml`, under `components`, and sets the variables under
`postBuild.substitute`.

| Component | What it adds |
| --- | --- |
| `cnpg` | A Postgres cluster for the app, `${APP}-postgres`. See [`cloudnative-pg/readme.md`](../apps/database/cloudnative-pg/readme.md) |
| `common` | What every namespace gets: the Namespace and `cluster-secrets` |
| [`dragonfly`](#dragonfly) | A Redis-compatible store for the app |
| [`gateway-login`](#gateway-login) | An authentik login for an app that has none |
| [`igpu`, `igpu-spread`](#igpu) | A shared Intel iGPU |
| `kopiur` | Backup and restore of the app's volume |
| `sops-age` | The age key. Only in `flux-system` and `external-secrets` |
| [`zeroscaler`](#zeroscaler) | Scales the app to zero while something it needs is unreachable |

## dragonfly

One Dragonfly per app, at `${APP}-dragonfly.<namespace>.svc:6379`, which always
points at the current master.

```yaml
components:
  - ../../../../components/dragonfly
dependsOn:
  - name: dragonfly # the operator
    namespace: database
postBuild:
  substitute:
    APP: romm
    DRAGONFLY_CLIENT: romm # only when the pods' app.kubernetes.io/name is not APP
```

**Why not one for everybody:** it has no password, so every client of a shared
instance could read, change or delete the other apps' data. Channels are shared
between databases too: RomM and Open WebUI both publish on `socketio`, and
neither can rename it. With one instance per app, the NetworkPolicy is the
access control and there are no credentials to manage.

**Size:** each pod used about 360Mi with almost no data, and asks for 384Mi.
Dragonfly refuses to start with less than 256MiB per thread, so with two threads
the limit stays at 512Mi. Two replicas, so a drain or an upgrade fails over.

**The version check:** once a day Dragonfly reports its version, kernel, memory
size and role to `version.dragonflydb.io`. Its license forbids turning that off
but allows blocking it, so the egress policy does. DNS is blocked too. A snapshot
to S3 would need a rule there.

## gateway-login

Puts an authentik login in front of an app, at Envoy.

| Variable | Meaning |
| --- | --- |
| `APP` | Client ID and application slug in authentik, and the hostname under the domain |
| `LOGIN_ROUTE` | The app's HTTPRoute, by default `${APP}` |
| `LOGIN_SECRET_ITEM` | The 1Password item with the client secret, by default `authentik` |
| `LOGIN_SECRET_FIELD` | The field in it |

Other apps need changes too:

1. Add the field in 1Password **first**. Without it Envoy answers 500, and
   authentik's own Secret stops updating.
2. `security/authentik/app/blueprints/<app>.yaml` decides who may log in. Add it
   to `security/authentik/app/kustomization.yaml`, and its secret to
   `externalsecret.yaml` there.
3. Add the page to `lan-pages-login` in
   `observability/blackbox-exporter/lan/probes.yaml`.

Pods can still reach the app's Service directly, unless a NetworkPolicy stops
them.

## igpu

`igpu` adds a claim template, `${APP}-igpu`, for the Intel iGPU of an MS-01.
Intel only: the NVIDIA and AMD claims are in `games/games-on-whales` and
`llm/llmkube`.

- The app's pods name the template in their `resourceClaims`.
- Its Flux Kustomization depends on `intel-gpu-resource-driver`.
- Its Namespace needs `resource.kubernetes.io/admin-access: "true"`.

The claim is an admin-access one, because the driver gives an ordinary claim to
only one app at a time. The scheduler does not count such claims, so add
`igpu-spread` too. It prefers the node with the fewest iGPU apps, never leaves a
pod Pending for it, and acts only when a pod is scheduled.

## zeroscaler

Scales an app to zero while what it depends on is unreachable, and back to one
when it returns. The signal is blackbox-exporter's `probe_success`, which
prometheus-adapter offers to an HPA.

| Variable | Meaning | Default |
| --- | --- | --- |
| `ZEROSCALER_TARGET` | The Deployment's name | `${APP}` |
| `ZEROSCALER_KIND` | The kind to scale | `Deployment` |
| `ZEROSCALER_JOB_NAME` | The probe's `jobName` | `nfs_probe`, the NAS |
| `ZEROSCALER_METRIC_NAME` | The metric | `probe_success` |
| `ZEROSCALER_SCALE_DOWN_WINDOW` | Seconds the probe must be down first | `0` |

**One target per `jobName`.** The HPA adds up every series of that job, so a
second healthy target keeps the app at one replica forever, without an error or
an event. Give a new probe its own `jobName`. A target you remove still counts for
about 5 minutes.

Most failures of the NAS probe are a single 30s sample, so an app that is slow to
start should set a scale-down window.

It needs the `HPAScaleToZero` feature gate
(`talos/patches/controller/cluster.yaml`).
