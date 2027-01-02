#!/bin/bash
# Starts Gale, the mod manager, beside Steam in the Steam (mods) App. README.md, "Mods"
set -euo pipefail

# Fetched only when the library volume has no copy yet, so this pin decides
# the first install. The sha256 is GitHub's digest for the release asset.
version=1.24.0
sha256=eab2467a8818c5738bc25ca82d3cf4e919ec8063c0f1c033994850618e9fab54

dir="$HOME/.local/share/gale-appimage"
app="$dir/Gale.AppImage"
if [ ! -s "$app" ]; then
  # Steam does not wait for this. The lines tell "still downloading" from "failed" in the log.
  echo "gale: downloading ${version} to $dir" >&2
  mkdir -p "$dir"
  curl -fsSL --retry 3 -o "$app.part" \
    "https://github.com/Kesomannen/gale/releases/download/${version}/Gale_${version}_amd64.AppImage"
  echo "${sha256}  $app.part" | sha256sum -c --quiet -
  chmod +x "$app.part"
  mv "$app.part" "$app"
  echo "gale: installed ${version}" >&2
fi

# The pod has no FUSE, so the AppImage unpacks itself (264MB) to /tmp on each
# start and runs from there, as Exiled Exchange 2 does in the poe2 App.
export APPIMAGE_EXTRACT_AND_RUN=1

# A link, when gale-link.desktop starts this.
exec "$app" "$@"
