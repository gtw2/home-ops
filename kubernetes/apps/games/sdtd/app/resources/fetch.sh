#!/bin/sh
# Second init container (alpine/git, uid 1000). Fetches the variant's git
# sources at their pinned commit into cache/git/<commit>, as plain trees. The
# commit is the checksum: git checks every object it fetches against it.
# Darkness Falls is published this way, and vinanrra's image clones it too.
set -eu

export HOME=/tmp
install=/opt/sdtd/install
variants=/config/variants
cache=$install/cache/git
list=$variants/$SDTD_VARIANT.mods
mkdir -p "$cache"

if [ -f "$list" ]; then
  while read -r name kind pin url _rest; do
    case $name in '' | '#'*) continue ;; esac
    [ "$kind" = git ] || continue
    dest=$cache/$pin
    # The tree is renamed into place once complete, so it is whole if there.
    [ -d "$dest" ] && continue
    echo "fetch: $name at $pin"
    rm -rf "$dest.tmp"
    git init -q "$dest.tmp"
    # Only the one commit, not the history.
    git -C "$dest.tmp" fetch -q --depth 1 "$url" "$pin"
    git -C "$dest.tmp" -c advice.detachedHead=false checkout -q FETCH_HEAD
    head=$(git -C "$dest.tmp" rev-parse HEAD)
    if [ "$head" != "$pin" ]; then
      echo "fetch: $name: got $head, not $pin" >&2
      exit 1
    fi
    rm -rf "$dest.tmp/.git"
    mv "$dest.tmp" "$dest"
  done <"$list"
fi

# Drop trees no variant lists any more, and any a failed fetch left behind.
for dir in "$cache"/*; do
  [ -e "$dir" ] || continue
  pin=${dir##*/}
  if ! awk -v s="$pin" '$1 !~ /^#/ && $2 == "git" && $3 == s { found = 1 } END { exit !found }' \
    "$variants"/*.mods 2>/dev/null; then
    echo "fetch: removing $pin, which no variant lists"
    rm -rf "$dir"
  fi
done
