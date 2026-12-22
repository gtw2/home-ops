"""Second init container (python, uid 1000): unpacks Funcom's images.

registry.funcom.com does not resolve outside Funcom, so the kubelet cannot pull
these images; they exist only as the tar files in the Steam package. Each one
is unpacked to /payload/rootfs/<image>, and the containers mount the
directories they need from there (helmrelease.yaml, persistence.payload).

Runs only when the build changed. The old tree goes first: nothing uses it
while the init containers run, and a second copy would need another 8GB.
"""

import gzip
import json
import os
import pathlib
import shutil
import sys
import tarfile

IMAGES = pathlib.Path("/payload/steam/images/battlegroup")
ROOTFS = pathlib.Path("/payload/rootfs")
STAMP = ROOTFS / ".version"

# Image name -> directories to create, so that the read-only mount of the
# image has somewhere to mount a writable emptyDir.
WANTED = {
    "server": [
        "home/dune/server/DuneSandbox/Saved",
        "home/dune/server/Engine/Saved",
    ],
    "server-bg-director": ["Tools/Battlegroups/Director/BattlegroupDirector/logs"],
    "server-db-utils": [],
    "server-gateway": ["Tools/Battlegroups/GatewayService/logs"],
    "server-rabbitmq": [],
    "server-text-router": ["Tools/Battlegroups/TextRouter/TextRouter/logs"],
}


def remove(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink(missing_ok=True)


def apply_layer(layer, dest):
    with tarfile.open(fileobj=layer, mode="r|") as tar:
        for member in tar:
            name = pathlib.PurePosixPath(member.name)
            # OCI whiteouts: a layer deletes what a lower one added.
            if name.name == ".wh..wh..opq":
                for child in (dest / name.parent).iterdir():
                    remove(child)
                continue
            if name.name.startswith(".wh."):
                remove(dest / name.parent / name.name[4:])
                continue
            if not (member.isdir() or member.isreg() or member.issym() or member.islnk()):
                continue
            target = dest / name
            # A later layer may replace a file, or a symlink, with another.
            if not member.isdir() and (target.is_symlink() or target.exists()):
                remove(target)
            # "tar" refuses to write outside dest. It also drops the owner,
            # which uid 1000 could not set anyway.
            tar.extract(member, dest, filter="tar")
            if member.isdir():
                target.chmod(member.mode | 0o700)


def unpack(archive, dest):
    with tarfile.open(archive) as tar:
        manifest = json.load(tar.extractfile("manifest.json"))
        for name in manifest[0]["Layers"]:
            layer = tar.extractfile(name)
            if layer.read(2) == b"\x1f\x8b":
                layer.seek(0)
                layer = gzip.GzipFile(fileobj=layer)
            else:
                layer.seek(0)
            apply_layer(layer, dest)


def main():
    version = (IMAGES / "version.txt").read_text().strip()
    if STAMP.exists() and STAMP.read_text() == version:
        print(f"unpack: {version} is already unpacked")
        return
    if ROOTFS.exists():
        shutil.rmtree(ROOTFS)
    for image, directories in WANTED.items():
        dest = ROOTFS / image
        dest.mkdir(parents=True)
        unpack(IMAGES / f"{image}.tar", dest)
        for directory in directories:
            (dest / directory).mkdir(parents=True, exist_ok=True)
        print(f"unpack: {image}")
    # Last, so an interrupted run starts over.
    STAMP.write_text(version)
    print(f"unpack: {version} unpacked")


if __name__ == "__main__":
    os.umask(0o022)
    sys.exit(main())
