#!/bin/bash
# First init container (cm2network/steamcmd, uid 1000). Installs or updates
# the variant's Steam branch of the dedicated server in steam/<branch>, then
# downloads the variant's zip sources into a cache keyed by their sha256.
# fetch.sh fetches its git sources next, and mods.py builds the server folder
# from all three. README.md, "How it starts", has the layout.
set -euo pipefail

install=/opt/sdtd/install
variants=/config/variants
set -a
# shellcheck source=/dev/null
. "$variants/$SDTD_VARIANT.conf"
set +a

# Each branch has its own folder, so switching variants does not download the
# other branch again (V3.5.0 is 16GB, v2.6 16GB, v1.4 12GB).
branch=${SDTD_BRANCH:-public}
steam=$install/steam/$branch
mkdir -p "$steam" "$install/cache/zip"

# app_info_update first: SteamCMD's anonymous app info can lag a new build by
# hours and report "already up to date" meanwhile (as dragonwilds found).
args=(+force_install_dir "$steam" +login anonymous +app_info_update 1
  +app_update 294420 -beta "$branch")
if [ "${SDTD_VALIDATE:-false}" = true ]; then
  args+=(validate)
fi
args+=(+quit)

# steamcmd's exit status says little; its own success line is the check:
# "Success! App '294420' fully installed." after a download, "... already up
# to date." when there was nothing to fetch.
log=$(mktemp)
/home/steam/steamcmd/steamcmd.sh "${args[@]}" | tee "$log"
if ! grep -qE "Success! App '294420' (fully installed|already up to date)" "$log"; then
  echo "install: steamcmd did not report success" >&2
  exit 1
fi
echo # steamcmd's last line has no newline
grep -h '"buildid"' "$steam/steamapps/appmanifest_294420.acf" |
  sed "s/^[[:space:]]*/install: $branch /"

# Zip sources. A list line is `<name> <kind> <pin> <url> [<from> [<to>]]`;
# README.md, "Mods". Several lines can share one archive.
list=$variants/$SDTD_VARIANT.mods
if [ -f "$list" ]; then
  while read -r name kind sum url _; do
    case $name in '' | '#'*) continue ;; esac
    [ "$kind" = zip ] || continue
    file=$install/cache/zip/$sum
    if [ -f "$file" ]; then
      continue
    fi
    echo "install: downloading $name"
    curl -fsSL --retry 3 -o "$file.part" "$url"
    if ! echo "$sum  $file.part" | sha256sum -c --quiet -; then
      rm -f "$file.part"
      echo "install: $name does not match its sha256" >&2
      exit 1
    fi
    mv "$file.part" "$file"
  done <"$list"
fi

# Drop what no variant uses any more. The other variants' branches and
# archives stay, so switching back downloads nothing.
listed_branches=$(for env in "$variants"/*.conf; do
  (
    unset SDTD_BRANCH
    # shellcheck source=/dev/null
    . "$env"
    echo "${SDTD_BRANCH:-public}"
  )
done)
for dir in "$install"/steam/*/; do
  dir=${dir%/}
  [ -d "$dir" ] || continue
  if ! grep -qxF "${dir##*/}" <<<"$listed_branches"; then
    echo "install: removing branch ${dir##*/}, which no variant uses"
    rm -rf "$dir"
  fi
done
for file in "$install"/cache/zip/*; do
  [ -e "$file" ] || continue
  sum=${file##*/}
  if ! awk -v s="$sum" '$1 !~ /^#/ && $2 == "zip" && $3 == s { found = 1 } END { exit !found }' \
    "$variants"/*.mods 2>/dev/null; then
    echo "install: removing archive $sum, which no variant lists"
    rm -f "$file"
  fi
done
