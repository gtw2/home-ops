#!/bin/bash
# The init container: fetches the tools and the repository. ../../README.md
set -euo pipefail
cd /tmp

mise install
mkdir -p /tools/bin
mise bin-paths | while read -r dir; do
  find "$dir" -maxdepth 1 -type f -executable -exec ln -sf -t /tools/bin {} +
done

repo=$HOME/home-ops
if [[ -d $repo/.git ]]; then
  # A session may have left changes there. Those stay, and the repository is then not updated.
  git -C "$repo" pull --ff-only || echo "$repo was not updated"
else
  git clone https://github.com/gtw2/home-ops "$repo"
fi
