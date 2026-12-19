"""Third init container (python, uid 1000). Builds server/, the folder the
game runs from, out of the variant's Steam branch and its sources.

Every file of the branch is hard-linked into server/, which takes seconds and
no space; the sources are then copied over it. A path is unlinked before it is
written, so nothing written to server/ reaches steam/<branch>.

server/ is rebuilt only when something it is built from changes: the branch's
build, the variant's list or settings below, or this script. Deleting
server/.sdtd-stamp forces a rebuild. README.md, "Mods", has the list format.
"""

import hashlib
import os
import re
import shutil
import subprocess
import sys
import time
import zipfile
from pathlib import Path, PurePosixPath

INSTALL = Path("/opt/sdtd/install")
VARIANTS = Path("/config/variants")
SERVER = INSTALL / "server"
STAMP = ".sdtd-stamp"


def log(msg):
    print(f"mods: {msg}", flush=True)


def fail(msg):
    print(f"mods: {msg}", file=sys.stderr, flush=True)
    sys.exit(1)


def variant_env(path):
    """The settings as install.sh and start.sh see them: bash reads the
    variant's file over the container's environment."""
    out = subprocess.run(
        ["bash", "-c", 'set -a; . "$1"; env -0', "_", str(path)],
        check=True,
        capture_output=True,
    ).stdout.decode()
    return dict(item.split("=", 1) for item in out.split("\0") if "=" in item)


def rel_path(text, where):
    """A path inside a source or the server folder, as its parts."""
    path = PurePosixPath(text)
    if path.is_absolute() or ".." in path.parts:
        fail(f"{where}: {text} leaves its folder")
    return path.parts  # "." gives (), the top


def read_list(path):
    sources = []
    if not path.exists():
        return sources
    for number, line in enumerate(path.read_text().splitlines(), 1):
        fields = line.split()
        if not fields or fields[0].startswith("#"):
            continue
        where = f"{path.name}:{number}"
        if not 4 <= len(fields) <= 6 or fields[1] not in ("zip", "git"):
            fail(f"{where}: expected <name> zip|git <pin> <url> [<from> [<to>]]")
        name, kind, pin, _url, *rest = fields
        source = rel_path(rest[0] if rest else ".", where)
        target = rel_path(rest[1] if len(rest) > 1 else "Mods", where)
        sources.append((name, kind, pin, source, target))
    return sources


def put(write, target):
    """Writes one file at target, never through a link into the branch."""
    if target.is_dir() and not target.is_symlink():
        fail(f"{target} is a folder in the server, not a file")
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists() or target.is_symlink():
        target.unlink()
    write(target)


def copy_zip(archive, source, target, name):
    """Copies `source` (a folder, a file, or () for all) out of a zip."""
    written = []
    with zipfile.ZipFile(archive) as zf:
        for info in zf.infolist():
            parts = rel_path(info.filename, f"{name}: {archive.name}")
            if parts[: len(source)] != source:
                continue
            dest = target.joinpath(*parts[len(source) :])
            if info.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
                continue

            def write(path, info=info):
                with zf.open(info) as src, open(path, "xb") as dst:
                    shutil.copyfileobj(src, dst, 1 << 20)
                # Zips made on Windows carry no Unix mode; their files are
                # read by the game, never run, so 644 does.
                mode = (info.external_attr >> 16) & 0o777
                os.chmod(path, mode or 0o644)

            put(write, dest)
            written.append(dest)
    return written


def copy_of(src):
    return lambda path: shutil.copy2(src, path, follow_symlinks=False)


def copy_tree(root, source, target):
    """Copies `source` (a folder, a file, or () for all) out of a git tree."""
    start = root.joinpath(*source)
    if start.is_symlink() or not start.is_dir():
        if not start.exists() and not start.is_symlink():
            return []
        put(copy_of(start), target)
        return [target]
    written = []
    for dirpath, dirnames, filenames in os.walk(start):
        here = Path(dirpath)
        dest = target / here.relative_to(start)
        dest.mkdir(parents=True, exist_ok=True)
        links = [d for d in dirnames if (here / d).is_symlink()]
        dirnames[:] = [d for d in dirnames if d not in links]
        for entry in filenames + links:
            put(copy_of(here / entry), dest / entry)
            written.append(dest / entry)
    return written


def build(new, steam, settings, sources):
    subprocess.run(["cp", "-al", "--", str(steam), str(new)], check=True)

    if settings["SDTD_STOCK_MODS"] == "false":
        for entry in (new / "Mods").iterdir():
            log(f"removing the game's {entry.name}")
            if entry.is_dir() and not entry.is_symlink():
                shutil.rmtree(entry)
            else:
                entry.unlink()

    mods = new / "Mods"
    for name, kind, pin, source, target in sources:
        dest = new.joinpath(*target)
        if kind == "zip":
            written = copy_zip(INSTALL / "cache/zip" / pin, source, dest, name)
        else:
            written = copy_tree(INSTALL / "cache/git" / pin, source, dest)
        if not written:
            fail(f"{name}: {'/'.join(source) or '.'} is not in it, or is empty")
        # The game loads a folder in Mods/ only if it holds ModInfo.xml,
        # spelled so; a missing one is usually a zip with one folder too
        # many, which the list's <from> column fixes.
        folders = {
            p.relative_to(mods).parts[0]
            for p in written
            if p.is_relative_to(mods) and len(p.relative_to(mods).parts) > 1
        }
        for folder in sorted(folders):
            if not (mods / folder / "ModInfo.xml").is_file():
                fail(f"{name}: Mods/{folder} has no ModInfo.xml")
        log(f"{name}: {len(written)} files into {'/'.join(target) or '.'}")


def main():
    variant = os.environ["SDTD_VARIANT"]
    env = variant_env(VARIANTS / f"{variant}.conf")
    branch = env.get("SDTD_BRANCH", "public")
    settings = {"SDTD_STOCK_MODS": env.get("SDTD_STOCK_MODS", "true")}
    if settings["SDTD_STOCK_MODS"] not in ("true", "false"):
        fail("SDTD_STOCK_MODS must be true or false")

    steam = INSTALL / "steam" / branch
    manifest = (steam / "steamapps/appmanifest_294420.acf").read_text()
    buildid = re.search(r'"buildid"\s+"(\d+)"', manifest).group(1)
    listfile = VARIANTS / f"{variant}.mods"
    sources = read_list(listfile)

    stamp = hashlib.sha256()
    for part in (
        variant,
        branch,
        buildid,
        repr(sorted(settings.items())),
        listfile.read_text() if listfile.exists() else "",
        Path(__file__).read_text(),
    ):
        stamp.update(hashlib.sha256(part.encode()).digest())
    stamp = stamp.hexdigest()

    current = SERVER / STAMP
    if current.is_file() and current.read_text().strip() == stamp:
        log(f"server/ is already {variant} on {branch} build {buildid}")
        return

    # The old folder goes first, so a rebuild never needs room for two. The
    # stamp is written last: a build cut short has none, and is redone.
    log(f"building server/: {variant} on {branch} build {buildid}")
    started = time.monotonic()
    shutil.rmtree(SERVER, ignore_errors=True)
    build(SERVER, steam, settings, sources)
    (SERVER / STAMP).write_text(stamp + "\n")
    log(f"built in {time.monotonic() - started:.0f}s")


main()
