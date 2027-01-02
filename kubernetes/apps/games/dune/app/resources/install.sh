#!/bin/bash
# First init container. Installs or updates Funcom's package, which holds the server as container
# images in tar files. unpack.py comes next.
set -euo pipefail

steam=/payload/steam
mkdir -p "$steam"

# Ask again first: Steam can say "up to date" for hours after a release, and players need the same
# build. steamcmd's exit status says little, so look for its success line.
log=$(mktemp)
/home/steam/steamcmd/steamcmd.sh +@sSteamCmdForcePlatformType linux \
  +force_install_dir "$steam" +login anonymous +app_info_update 1 \
  +app_update 4754530 +quit | tee "$log"
if ! grep -qE "Success! App '4754530' (fully installed|already up to date)" "$log"; then
  echo "install: steamcmd did not report success" >&2
  exit 1
fi
echo # steamcmd's last line has no newline
echo "install: images $(cat "$steam/images/battlegroup/version.txt")"
