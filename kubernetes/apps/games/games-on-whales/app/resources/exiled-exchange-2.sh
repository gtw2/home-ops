#!/bin/bash
# Starts Exiled Exchange 2, the price-check overlay, in the Path of Exile 2 App. README.md, "Path
# of Exile 2 and Exiled Exchange 2"
set -euo pipefail

# Only for the first install. After that the program updates itself.
version=0.16.3
sha256=6801c510b7652fb71c729cc05bd44e1c5d616430274064cb2ed0e89d2d024f64

dir="$HOME/.local/share/exiled-exchange-2-appimage"
app="$dir/Exiled-Exchange-2.AppImage"
if [ ! -s "$app" ]; then
  # The game does not wait for this. The lines tell "still downloading" from "failed" in the log.
  echo "exiled-exchange-2: downloading ${version} to $dir" >&2
  mkdir -p "$dir"
  curl -fsSL --retry 3 -o "$app.part" \
    "https://github.com/Kvan7/Exiled-Exchange-2/releases/download/v${version}/Exiled-Exchange-2-${version}.AppImage"
  echo "${sha256}  $app.part" | sha256sum -c --quiet -
  chmod +x "$app.part"
  mv "$app.part" "$app"
  echo "exiled-exchange-2: installed ${version}" >&2
fi

# Stops Wine from sending every click to the game. Wine overwrites this file when it exits, so
# write it only while Wine is not running. README.md, "Clicks"
reg="$HOME/.steam/steam/steamapps/compatdata/2694490/pfx/user.reg"
if [ -f "$reg" ] && ! pgrep -f 'bin/wineserver' >/dev/null &&
  ! grep -qiF 'AppDefaults\\PathOfExileSteam.exe\\X11 Driver]' "$reg"; then
  printf '\n[Software\\\\Wine\\\\AppDefaults\\\\PathOfExileSteam.exe\\\\X11 Driver] %s\n"GrabPointer"="N"\n' \
    "$(date +%s)" >>"$reg"
  echo "exiled-exchange-2: set GrabPointer=N for PoE2 in its Proton prefix" >&2
fi

# The overlay and its hotkeys work only on X11 (Kvan7/Exiled-Exchange-2#1031).
unset ELECTRON_OZONE_PLATFORM_HINT OZONE_PLATFORM
export GDK_BACKEND=x11
export XDG_SESSION_TYPE=x11

# The pod has no FUSE, so the AppImage unpacks itself to /tmp on each start.
export APPIMAGE_EXTRACT_AND_RUN=1

exec "$app" --ozone-platform=x11
