#!/bin/bash
# Firefox, for the sign-ins and downloads Gale sends to a browser, in the
# Steam (mods) App (../apps.yaml). It is the default handler for web links
# (mimeapps.list), and Alt+B opens it. README.md, "Mods".
set -euo pipefail

# Fetched only when the library volume has no copy yet, so this pin decides
# the first install; from then on Firefox updates itself in place. The sha256
# is from the release's SHA256SUMS.
version=162.0.2
sha256=3d49013a713e8b3d17782bfc691fc1990f8a29b95c6548b6916b9c7a15106a31

dir="$HOME/.local/share/firefox-app"
app="$dir/firefox/firefox"

# Sway installs it as the session starts (90-firefox.conf), because Gale gives
# a sign-in one minute. A link opened during the install waits for the lock.
mkdir -p "$dir"
exec 9>"$dir/install.lock"
flock 9
if [ ! -x "$app" ]; then
  # These lines tell "still downloading" from "failed" in the pod log; curl
  # and sha256sum print their own errors.
  echo "firefox: downloading ${version} to $dir" >&2
  curl -fsSL --retry 3 -o "$dir/firefox.tar.xz" \
    "https://archive.mozilla.org/pub/firefox/releases/${version}/linux-x86_64/en-US/firefox-${version}.tar.xz"
  echo "${sha256}  $dir/firefox.tar.xz" | sha256sum -c --quiet -
  unpack=$(mktemp -d "$dir/unpack.XXXXXX")
  tar -xJf "$dir/firefox.tar.xz" -C "$unpack"
  mv "$unpack/firefox" "$dir/firefox"
  rmdir "$unpack"
  rm "$dir/firefox.tar.xz"
  echo "firefox: installed ${version}" >&2
fi
# Closed so that Firefox does not inherit the lock and hold it while it runs.
exec 9>&-

if [ "${1:-}" = --install-only ]; then
  exit 0
fi

# Opened from Gale, this inherits the environment of Gale's AppImage, which
# points the loader and GTK at the AppImage's own, older libraries. The image
# sets GTK_IM_MODULE to an input method that only Steam has.
unset LD_LIBRARY_PATH GDK_BACKEND GDK_PIXBUF_MODULE_FILE GIO_EXTRA_MODULES \
  GI_TYPELIB_PATH GSETTINGS_SCHEMA_DIR GTK_DATA_PREFIX GTK_EXE_PREFIX \
  GTK_IM_MODULE GTK_IM_MODULE_FILE GTK_PATH GTK_THEME XDG_DATA_DIRS

exec "$app" "$@"
