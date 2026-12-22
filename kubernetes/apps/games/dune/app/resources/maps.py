"""Runs map servers, in Funcom's server image. Each map is a server process
of its own with its own player port.

  maps.py --ports 7790 Survival_1
      Runs the maps named, and exits when one does.
  maps.py --ports 7791-7797 --on-demand Overmap
      Also starts any other map when a player travels to it, and stops it once
      it has been empty for DUNE_MAP_IDLE_SECONDS.

On demand is what Funcom's Kubernetes operators do in its own appliance: the
Director asks them for a map and queues the player, for up to five minutes,
until the map's server has registered itself in the database. There is no
operator here, so services.sh passes on the Director's log line about it.
"""

import argparse
import os
import pathlib
import re
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time

SERVER = pathlib.Path("/home/dune/server")
BINARY = SERVER / "DuneSandbox/Binaries/Linux/DuneSandboxServer-Linux-Shipping"
SAVED = SERVER / "DuneSandbox/Saved"
SETTINGS = pathlib.Path("/config/settings")
TRAVEL_FILE = pathlib.Path("/travel/requests")
READY = pathlib.Path("/tmp/ready")

POLL_SECONDS = 5
# Between maps, whose port is this far above the player port.
IGW_OFFSET = 100
STOP_SECONDS = 100

SECRETS = [
    "FLS_TOKEN", "PGPASSWORD", "SERVER_PASSWORD", "ADMIN_PASSWORD",
    "RMQ_HTTP_TOKEN_AUTH_SECRET", "DUNE_COMMANDS_TOKEN",
]

# What Unreal puts before a message: [time][frame][...][...].
STAMP = re.compile(r"^(\[[^]]*\])+")

TRAVEL = re.compile(r"Received travel request for \d+ player\(s\) to (\w+)")

environment = {}
stopping = threading.Event()


def log(message):
    print(f"maps: {message}", flush=True)


def load_environment():
    """world.env, which prepare.py wrote for the shell too."""
    for line in pathlib.Path("/run/dune/world.env").read_text().splitlines():
        key, _, value = line.partition("=")
        environment[key] = shlex.split(value)[0]
    environment.update(os.environ)
    # The server keeps its user settings here, and the image is read-only.
    environment["HOME"] = "/tmp/home"


def write_config():
    """Settings the servers read from files, so that no secret is on a command
    line, which the server prints to its log."""
    env = environment
    config = SAVED / "Config/LinuxServer"
    config.mkdir(parents=True, exist_ok=True)
    os.umask(0o077)
    (config / "Engine.ini").write_text(f"""\
[FuncomLiveServices]
ServiceAuthToken={env["FLS_TOKEN"]}
DefaultFlsEnvironment=retail
ServerCommandsAuthToken={env["DUNE_COMMANDS_TOKEN"]}

[OnlineSubsystem]
ServerName={env["DUNE_WORLD_ID"]}
DatacenterId={env["DUNE_REGION"]}

[ConsoleVariables]
Bgd.ServerDisplayName="{env["DUNE_WORLD_NAME"]}"
Bgd.ServerLoginPassword="{env["SERVER_PASSWORD"]}"
""")
    # Funcom's DefaultGame.ini ships the same admin password to everyone.
    (config / "Game.ini").write_text(f"""\
[DuneDatabaseInterfacePSQL]
DatabaseHost={env["PGHOST"]}:{env["PGPORT"]}
DatabaseName={env["PGDATABASE"]}
DatabaseUser={env["PGUSER"]}
DatabasePassword={env["PGPASSWORD"]}

[AdminSetting.Global]
RequiresAdminPassword=True
Password_Admin={env["ADMIN_PASSWORD"]}
""")

    # The game's settings (app/settings). The server reads them from the
    # user's Unreal folder; Funcom's image links that to Saved/UserSettings.
    user = pathlib.Path(env["HOME"]) / ".config/Epic/Unreal Engine/Engine/Config"
    user.mkdir(parents=True, exist_ok=True)
    for file in SETTINGS.glob("*.ini"):
        shutil.copyfile(file, user / file.name)


def query(sql):
    """Rows of the game database, or None while it can't be read."""
    result = subprocess.run(
        ["psql", "-XAtq", "-F", "\t", "-v", "ON_ERROR_STOP=1", "-c", sql],
        check=False, env=environment, capture_output=True, text=True,
    )
    if result.returncode:
        log(f"database: {result.stderr.strip()}")
        return None
    return [line.split("\t") for line in result.stdout.splitlines()]


def wait_for(port, name):
    while not stopping.is_set():
        try:
            socket.create_connection(("127.0.0.1", port), timeout=2).close()
            return
        except OSError:
            log(f"waiting for {name}")
            stopping.wait(2)


def brokers():
    """Which start of the brokers this is; each writes its own id."""
    return [
        pathlib.Path(f"/run/dune/broker-{name}").read_text() for name in ("admin", "game")
    ]


class Map:
    def __init__(self, name, partition, port):
        self.name, self.port = name, port
        self.used = time.monotonic()
        env = environment
        self.process = subprocess.Popen(
            [BINARY, "DuneSandbox", name,
             f"-PartitionIndex={partition}",
             f"-FarmRegion={env['DUNE_REGION']}",
             f"-ServerName={env['DUNE_WORLD_ID']}",
             f"-MultiHome={env['POD_IP']}",
             f"-ExternalAddress={env['DUNE_EXTERNAL_ADDRESS']}",
             f"-IGWBindAddress={env['POD_IP']}",
             f"-Port={port}", f"-IGWPort={port + IGW_OFFSET}",
             "-RMQGameTlsEnabled=true",
             "--RMQGameHostname=127.0.0.1", f"--RMQGamePort={env['DUNE_RMQ_GAME_PORT']}",
             "--RMQAdminHostname=127.0.0.1", "--RMQAdminPort=5672",
             "-stdout", "-FullStdOutLogOutput"],
            cwd=SERVER, env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
        )
        threading.Thread(target=self.copy_output, daemon=True).start()
        log(f"{name}: started on port {port}")

    def copy_output(self):
        """The server prints the URLs of its failed requests to Funcom, with
        the token in them, and this output goes to VictoriaLogs. It also
        repeats itself: 440,000 lines in the seconds it took to stop after its
        broker crashed (local test, 2026-12-22). Repeats are counted instead."""
        secrets = [environment[key] for key in SECRETS if environment.get(key)]
        last, repeats = None, 0
        for line in self.process.stdout:
            message = STAMP.sub("", line)
            if message == last:
                repeats += 1
                continue
            if repeats:
                print(f"[{self.name}] (repeated {repeats} more times)", flush=True)
            last, repeats = message, 0
            for secret in secrets:
                line = line.replace(secret, "[redacted]")
            print(f"[{self.name}] {line}", end="", flush=True)

    def running(self):
        return self.process.poll() is None

    def stop(self):
        if self.running():
            self.process.terminate()

    def wait(self, deadline):
        try:
            self.process.wait(max(0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            log(f"{self.name}: did not stop in time, killing it")
            self.process.kill()


class Travel:
    """Maps that players asked to travel to since the last look."""

    def __init__(self):
        # What is already there was asked of an earlier run.
        self.offset = TRAVEL_FILE.stat().st_size if TRAVEL_FILE.exists() else 0

    def requests(self):
        if not TRAVEL_FILE.exists():
            return set()
        with TRAVEL_FILE.open("rb") as file:
            file.seek(self.offset)
            data = file.read()
        # Up to the last full line; the rest is read next time.
        data = data[: data.rfind(b"\n") + 1]
        self.offset += len(data)
        return set(TRAVEL.findall(data.decode(errors="replace")))


def ports(text):
    first, _, last = text.partition("-")
    return range(int(first), int(last or first) + 1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ports", type=ports, required=True)
    parser.add_argument("--on-demand", action="store_true")
    parser.add_argument("maps", nargs="+")
    args = parser.parse_args()

    for number in (signal.SIGTERM, signal.SIGINT):
        signal.signal(number, lambda *_: stopping.set())
    READY.unlink(missing_ok=True)
    load_environment()
    write_config()
    idle_seconds = int(environment.get("DUNE_MAP_IDLE_SECONDS", "900"))

    partitions = None
    while partitions is None and not stopping.is_set():
        partitions = query(
            "select map, partition_id from dune.world_partition where dimension_index = 0"
        )
        if partitions is None:
            stopping.wait(POLL_SECONDS)
    partitions = dict(partitions or [])
    unknown = [name for name in args.maps if name not in partitions]
    if unknown and not stopping.is_set():
        sys.exit(f"maps: this build has no map {', '.join(unknown)}")

    wait_for(5672, "the admin broker")
    wait_for(int(environment["DUNE_RMQ_GAME_PORT"]), "the game broker")
    wait_for(8080, "the text router")

    started = None if stopping.is_set() else brokers()

    running, status = {}, 0
    # Maps the other container runs: a request for one is not ours to serve.
    elsewhere = set(environment.get("DUNE_MAPS_ELSEWHERE", "").split())
    travel = Travel() if args.on_demand else None

    def start(name):
        used = {each.port for each in running.values()}
        free = [port for port in args.ports if port not in used]
        if not free:
            log(f"{name}: not started, every port is in use")
            return
        running[name] = Map(name, partitions[name], free[0])

    if not stopping.is_set():
        for name in args.maps:
            start(name)

    while not stopping.wait(POLL_SECONDS):
        for name, server in list(running.items()):
            if server.running():
                continue
            code = server.process.returncode
            log(f"{name}: exited with {code}")
            del running[name]
            if name in args.maps:
                # Kubernetes restarts the container, with its backoff.
                status = code or 1
                stopping.set()
        if not stopping.is_set() and brokers() != started:
            # A map server never reconnects to a broker that restarted: it
            # keeps running, cut off from the others, and logs the same error
            # hundreds of times a second (local test, 2026-12-22).
            log("a broker restarted, so the maps start over")
            status = 1
            stopping.set()
        if stopping.is_set():
            break

        rows = query(
            "select p.map, f.connected_players from dune.world_partition p"
            " join dune.farm_state f using (server_id)"
            " join dune.active_server_ids a using (server_id)"
            " where f.ready and f.alive"
        )
        if rows is None:
            continue
        players = {name: int(count) for name, count in rows}
        if all(name in players for name in args.maps):
            if not READY.exists():
                log("ready")
                READY.touch()
        else:
            READY.unlink(missing_ok=True)

        if not travel:
            continue
        now = time.monotonic()
        for name in travel.requests():
            if name in running:
                running[name].used = now
            elif name in partitions and name not in elsewhere:
                log(f"{name}: a player is travelling there")
                start(name)
        for name, server in list(running.items()):
            if players.get(name):
                server.used = now
            elif name not in args.maps and now - server.used > idle_seconds:
                log(f"{name}: empty for {idle_seconds}s, stopping it")
                server.stop()

    READY.unlink(missing_ok=True)
    for server in running.values():
        server.stop()
    deadline = time.monotonic() + STOP_SECONDS
    for server in running.values():
        server.wait(deadline)
    return status


if __name__ == "__main__":
    sys.exit(main())
