# Cilium

## Addresses

The LoadBalancer pool (`app/networking.yaml`) shares `10.10.40.0/24` with real
hosts. A Service that gets a host's address is announced over BGP and takes its
traffic, so these are left out of the pool:

| Address | Used by |
| --- | --- |
| `.1` | the gateway |
| `.2` to `.5` | UniFi reservations: `.2` `idrac.internal`, `.4` `nas.internal`, `.5` `tank.internal` |
| `.21` to `.39` | fixed addresses: `.21` to `.26` the Talos nodes, `.30` the workstation |
| `.250` to `.254` | UniFi's DHCP range |

`.20` stays in the pool on purpose: it is the Talos VIP and the kube-api Service.

## What pods may not reach

`app/infra-egress.yaml` keeps pods away from the machines that run the house:
iDRAC, the two NAS boxes, the Management VLAN and the gateway's admin ports. Pod
traffic leaves with the node's address, which those machines trust, so an app
that is taken over could otherwise reach their logins.

These pods are left out of the rules because they need one of them:

| Pod | Needs |
| --- | --- |
| `idrac-fan-controller`, `ipmi-exporter` | iDRAC, IPMI on 623/udp |
| `nut-exporter` | tank, 3493 |
| `blackbox-exporter-lan` | ping to all three, and tank's NFS |
| `homepage` | the web page of nas, and the gateway |
| `unifi-dns`, `unifi-network`, `unpoller` | the gateway |

- **The policies only deny**, and say `enableDefaultDeny: false`. Without that,
  every pod in the cluster would lose all its outgoing traffic.
- **A deny wins over any allow**, so an exception has to be left out of the
  selector. An allow rule does not help.
- **Nodes are not covered** by the address rules, while `policy-cidr-match-mode`
  is unset in Cilium's settings.
- **Host network traffic is not covered:** NFS mounts and the Talos UPS client
  work as before.
- **On the gateway**, DNS, UDP and ping stay open. Home Assistant also has an
  address on the IoT VLAN itself, which these rules do not see.

To see what is being dropped for a pod:

```sh
pod=the-pods-name; ns=its-namespace
node=$(kubectl -n "$ns" get pod "$pod" -o jsonpath='{.spec.nodeName}')
cilium=$(kubectl -n kube-system get pod -l k8s-app=cilium \
  --field-selector spec.nodeName="$node" -o name)
kubectl -n kube-system exec "$cilium" -- cilium-dbg monitor --type drop
```

## Changing the datapath mode

`bpf.datapathMode` is a setting for all nodes at once, and an agent refuses to
start in one mode next to pods of the other. So move the nodes one at a time: a
`CiliumNodeConfig` with the new mode for that node, then a reboot. Change the
HelmRelease only when every node has moved.
