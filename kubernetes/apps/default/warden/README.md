# warden

The Discord bot that shows the game servers and starts and stops them. Its code
is in [gtw2/warden](https://github.com/gtw2/warden).

```
app/     the bot, its permissions and its network rules
guard/   the limit on what it may scale
```

## Adding a game

Nothing changes here for most games. Put the annotations on the game's own
Service, in its HelmRelease, and remove them to remove the panel:

```yaml
warden.dev/enabled: "true"
warden.dev/control: "true"             # start and stop buttons
warden.dev/game: "valheim"
warden.dev/channels: "steam-servers"   # or minecraft
warden.dev/query-port: "2457"          # leave out if the game answers no status query
warden.dev/password-env: "JOIN_VALHEIM"
```

- **Channels** must be allowed first, so an annotation cannot post just anywhere:
  by name in `allowed_channels` in `app/configmap.yaml`, or by ID in
  `WARDEN_ALLOWED_CHANNEL_IDS`. The bot also needs View Channel and Send
  Messages in the channel on Discord.
- **Passwords** are named, never written out. Add the value to
  `app/externalsecret.yaml`, as `JOIN_*` for players or `QUERYAUTH_*` for status
  queries.
- **Set `replicas: null`** in the game's HelmRelease, or a Helm upgrade starts a
  server that was stopped here. This works only on a Deployment.

## What a stolen bot could do

Start and stop game servers, and read the passwords in its own environment.
Nothing else:

- Its Role covers only `games`. It cannot read Secrets, open a shell, or create
  or delete anything.
- The Role allows any number of replicas, because RBAC cannot limit a value. The
  policy in `guard/` does: this account may only set 0 or 1. The Dune console has
  the same limit, because two servers on one database would ruin the world.
- `guard/` is its own Kustomization that the bot waits for, so the limit is there
  before the permissions are.
- It can reach DNS, the API server, the game servers, and port 443 on the
  internet. Nothing can connect to it.
