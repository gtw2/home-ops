#!/bin/bash
# Exiled Exchange 2, the PoE2 price-check overlay, for the Path of Exile 2 App
# (../apps.yaml). Sway starts it from 90-exiled-exchange-2.conf, as retro, in
# the session pod. It is the workstation's launcher (dotfiles,
# desktop/.local/bin/exiled-exchange-2) adapted to the pod.
set -euo pipefail

# Fetched only when the library volume has no copy yet. After that, EE2's own
# updater replaces the file in place, as on the workstation, so this pin only
# decides the first install.
version=0.16.3
sha256=6801c510b7652fb71c729cc05bd44e1c5d616430274064cb2ed0e89d2d024f64

dir="$HOME/.local/share/exiled-exchange-2-appimage"
app="$dir/Exiled-Exchange-2.AppImage"
if [ ! -s "$app" ]; then
  # The game starts without waiting for this, so the overlay is simply absent
  # until the download ends. These lines tell "still downloading" from
  # "failed" in the pod log; curl and sha256sum print their own errors.
  echo "exiled-exchange-2: downloading ${version} to $dir" >&2
  mkdir -p "$dir"
  curl -fsSL --retry 3 -o "$app.part" \
    "https://github.com/Kvan7/Exiled-Exchange-2/releases/download/v${version}/Exiled-Exchange-2-${version}.AppImage"
  echo "${sha256}  $app.part" | sha256sum -c --quiet -
  chmod +x "$app.part"
  mv "$app.part" "$app"
  echo "exiled-exchange-2: installed ${version}" >&2
fi

# Wine clips the cursor to any fullscreen foreground window on a single
# monitor, PoE2's "confine mouse" setting aside (win32u, clip_fullscreen_window),
# with an X pointer grab that sends every click to the game, the open overlay
# included. GrabPointer=N turns that off for PoE2's exe only. Wine rewrites
# user.reg from memory when it exits, so the entry goes in only while no
# wineserver runs, as at the start of a session. A library that has never
# run PoE2 has no prefix yet: the entry then goes in at the next session.
reg="$HOME/.steam/steam/steamapps/compatdata/2694490/pfx/user.reg"
if [ -f "$reg" ] && ! pgrep -f 'bin/wineserver' >/dev/null &&
  ! grep -qiF 'AppDefaults\\PathOfExileSteam.exe\\X11 Driver]' "$reg"; then
  printf '\n[Software\\\\Wine\\\\AppDefaults\\\\PathOfExileSteam.exe\\\\X11 Driver] %s\n"GrabPointer"="N"\n' \
    "$(date +%s)" >>"$reg"
  echo "exiled-exchange-2: set GrabPointer=N for PoE2 in its Proton prefix" >&2
fi

# EE2's overlay (electron-overlay-window) and hotkeys are X11-only, and PoE2
# under Proton is an Xwayland client of this Sway. As a Wayland client EE2
# would have no X11 window to overlay, and Electron would register the hotkeys
# through the desktop portal, where nothing answers. Kvan7/Exiled-Exchange-2#1031.
unset ELECTRON_OZONE_PLATFORM_HINT OZONE_PLATFORM
export GDK_BACKEND=x11
export XDG_SESSION_TYPE=x11

# The pod has no FUSE, so the AppImage unpacks itself to /tmp on each start
# and runs from there. Its runtime deletes that copy when EE2 exits (unless
# NO_CLEANUP is set). A copy left by a killed session goes with the container.
export APPIMAGE_EXTRACT_AND_RUN=1

exec "$app" --ozone-platform=x11
