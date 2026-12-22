"""Third init container (Funcom's server image, uid 1000): what the other
containers share through /run/dune, an in-memory emptyDir.

- world.env: this world's identity, and the two secrets its parts share. They
  are derived from the Funcom token, so they stay the same across restarts
  (the gateway registers the brokers' one with Funcom) and need no field of
  their own in 1Password. Also the names of every secret (SECRETS below).
- tls/: a self-signed certificate for the game broker. Clients talk TLS to it
  but do not check who signed it, as in Funcom's own setup.
- /link/world.env: what the web console (../../console) needs to know about the
  world. The one thing here that leaves the pod.
- maps.json, director.ini: the maps this build has and the Director's settings
  for them, read from Funcom's template so an update brings its own.
"""

import base64
import hashlib
import hmac
import json
import os
import pathlib
import re
import shlex
import subprocess
import sys

import yaml

RUN = pathlib.Path("/run/dune")
LINK = pathlib.Path("/link")
TEMPLATE = "/payload/steam/scripts/setup/templates/world-template.yaml"

# The variables whose values services.sh and maps.py take out of the logs. A
# new secret only has to be added here.
SECRETS = [
    "FLS_TOKEN", "PGPASSWORD", "SERVER_PASSWORD", "ADMIN_PASSWORD",
    "RMQ_HTTP_TOKEN_AUTH_SECRET", "DUNE_COMMANDS_TOKEN",
]


def host_id(token):
    """The account's HostId, from the token's payload (a JWT)."""
    try:
        payload = token.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        return re.fullmatch(r"[a-z0-9-]+", claims["HostId"].lower()).group()
    except (AttributeError, IndexError, KeyError, ValueError):
        sys.exit("prepare: FLS_TOKEN is not a self-hosting token from account.duneawakening.com")


def derive(token, purpose):
    return hmac.new(token.encode(), purpose, hashlib.sha512).digest()


def main():
    os.umask(0o077)
    token = os.environ["FLS_TOKEN"]

    # Funcom names a world sh-<HostId>-<six letters>. It must never change:
    # Funcom's services know the world by it.
    world = f"sh-{host_id(token)}-{os.environ['DUNE_WORLD_SUFFIX']}"
    env = {
        "DUNE_WORLD_ID": world,
        "RMQ_HTTP_TOKEN_AUTH_SECRET": base64.b64encode(derive(token, b"brokers")).decode(),
        "DUNE_COMMANDS_TOKEN": derive(token, b"commands").hex(),
        "DUNE_SECRETS": " ".join(SECRETS),
    }
    (RUN / "world.env").write_text(
        "".join(f"{key}={shlex.quote(value)}\n" for key, value in env.items())
    )

    # The names are the console's own. The token is what the servers ask of
    # anyone who sends them commands; the Funcom token stays here.
    for name in ("broker", "hold", "settings", "state", "steam"):
        (LINK / name).mkdir(exist_ok=True)
    # Left by a pod that was killed. No map runs before this one's do.
    for state in (LINK / "state").iterdir():
        state.unlink()
    console = {
        "BATTLEGROUP_ID": world,
        "SERVER_TITLE": os.environ["DUNE_WORLD_NAME"],
        "SERVER_REGION": os.environ["DUNE_REGION"],
        "SERVER_IP": os.environ["DUNE_EXTERNAL_ADDRESS"],
        "DUNE_COMMAND_AUTH_TOKEN": env["DUNE_COMMANDS_TOKEN"],
    }
    new = LINK / "world.env.new"
    new.write_text("".join(f"{key}={shlex.quote(value)}\n" for key, value in console.items()))
    new.replace(LINK / "world.env")

    tls = RUN / "tls"
    tls.mkdir(exist_ok=True)
    result = subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650",
         "-subj", "/CN=dune", "-keyout", tls / "key.pem", "-out", tls / "cert.pem"],
        check=False, capture_output=True, text=True,
    )
    if result.returncode:
        sys.exit(f"prepare: openssl failed: {result.stderr}")

    with open(TEMPLATE) as template:
        spec = yaml.safe_load(template)["spec"]
    maps = [entry["map"] for entry in spec["serverGroup"]["template"]["spec"]["sets"]]
    (RUN / "maps.json").write_text(json.dumps(maps))
    director = spec["utilities"]["director"]["spec"]["configFiles"]["files"]["director.ini"]
    (RUN / "director.ini").write_text(director + "\n")
    print(f"prepare: world {world}, {len(maps)} maps")


if __name__ == "__main__":
    main()
