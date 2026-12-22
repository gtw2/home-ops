#!/bin/bash
# First init container (cm2network/steamcmd, uid 1000). Installs or updates
# Funcom's self-hosting package (Steam app 4754530, 5.2GB), which holds the
# server as container images saved to tar files. unpack.py unpacks them next.
set -euo pipefail

steam=/payload/steam
mkdir -p "$steam"

# app_info_update first: SteamCMD's anonymous app info can lag a new build by
# hours and report "already up to date" meanwhile (as dragonwilds found). Here
# that would lock every player out, since the client and the server have to run
# the same build.
#
# steamcmd's exit status says little; its own success line is the check.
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
