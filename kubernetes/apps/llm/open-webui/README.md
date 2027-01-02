# open-webui

The chat UI. Its settings are in `app/helmrelease.yaml`, not in the admin UI:
`ENABLE_PERSISTENT_CONFIG: "false"` makes the environment count at every start.

## Sign-in

Everyone signs in through Authentik. Local sign-up is off and the password form
is hidden. Two things to know:

- **Passwords still work.** `/auth?form=signin` shows the form, as the way in
  when Authentik is down. An old local account keeps its password until it is
  deleted under Admin > Users, and a first Authentik login with the same email
  address attaches to it.
- **On an empty database** the first Authentik login becomes the admin, whatever
  their group. After a rebuild, sign in as an admin before friends can reach it.

Otherwise roles and groups come from Authentik at every login. Only
`authentik Admins` become admins, who can use the Cluster tools. Someone in other
groups only is refused, but if Authentik sends no groups at all, an existing
account keeps the role it had. Models are granted to groups in the UI, and those
grants live in the database.

## Memory

The memini filter is a function inside Open WebUI, so its own settings live in
the database:

- `base_url` falls back to `MEMINI_BASE_URL`, but a saved value wins.
- `timeout_ms` defaults to 30000, less than memini's 45s for a slow rerank. Set
  it to about 55000, or a slow search returns no memory at all.
