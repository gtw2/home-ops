# towonel

Lets players on the internet reach the game servers without opening a port at
home. An agent in the cluster connects out to a VPS in Virginia, and players
connect to the VPS.

```
app/      the operator
config/   the tunnel
dns/      the VPS's own names
```

The VPS runs both halves, the hub (which hands out tunnels) and the edge (which
takes the players). It is set up in `docker/sentinel` and `ansible/sentinel`.

## Why our own hub

Towonel's public hub has edges only in the EU and Canada, a detour for a home in
the US. `region: CA` in `config/tunnel.yaml` does not mean Canada: it only has to
equal `TOWONEL_EDGE_REGION` on the hub, and there is no US value to pick.

## Names

Every tunnelled name is a CNAME to `towonel.${SECRET_DOMAIN}`, written by hand
next to its game server. They must not go through Cloudflare's proxy.

The operator can write DNS records too (`spec.dns`), but that is off. With our
own hub it would also need the edge's address and the annotation that keeps the
records unproxied.

At home, `unifi-dns` answers the same names with the server's LoadBalancer
address, so players in the house skip the detour.

## Moving to another VPS

1. Set up the new VPS first: change both addresses in
   `ansible/sentinel/inventory.yaml` and follow `ansible/sentinel/README.md`.
2. Copy `/opt/towonel/data` from the old one. Without it every agent has to enroll
   again.
3. Only then change both records in `dns/dnsendpoint.yaml`.
4. Dragonwilds and Dune take an address and no name, and an alert rule names the
   VPS too: `git grep` for the old address.
