# homepage

Two copies: `app/` is the dashboard at home, `fam/` the page for the family
outside the LAN.

Most tiles of the dashboard come from `gethomepage.dev` annotations on the apps'
routes. `app/configmap.yaml` has the rest.

## The family page

Every tile is written out in `fam/configmap.yaml`. Finding them by annotation
would put the next admin app on the page, and would need a token for the cluster.
It has no widgets, because those need the apps' API keys and this pod holds none.

To add an app:

1. It must be on `envoy-external`.
2. Add the tile in `fam/configmap.yaml`.
3. Allow its port in `fam/networkpolicy.yaml`, or its status dot stays red.

Who may log in is decided in
`security/authentik/app/blueprints/homepage-fam.yaml`.
