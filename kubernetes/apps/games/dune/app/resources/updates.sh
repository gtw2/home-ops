#!/bin/bash
# Container "updates" (cm2network/steamcmd, uid 1000). Tells the web console
# (../../console), which has no way to the internet, whether Funcom has a newer
# build. It installs nothing: a start of the pod does (install.sh).
#
# A request is an empty file in /link/steam. The reply is two build numbers, the
# installed and the latest one, with the exit status on the last line, as for
# the broker's commands (services.sh).
set -uo pipefail
trap 'exit 0' TERM

manifest=/payload/steam/steamapps/appmanifest_4754530.acf

# The first build number in what it reads.
build() { awk -F'"' '$2 == "buildid" { print $4; exit }'; }

# 2s, or 16s when SteamCMD has to update itself first (2026-12-22).
# app_info_update for the same reason as in install.sh.
latest() {
  timeout -k 5 60 /home/steam/steamcmd/steamcmd.sh +login anonymous \
    +app_info_update 1 +app_info_print 4754530 +quit </dev/null 2>&1 |
    sed -n '/"branches"/,$p' | sed -n '/"public"/,$p' | build
}

check() {
  local installed newest
  installed="$(build <"$manifest")"
  newest="$(latest)"
  if [[ ! "$installed" =~ ^[0-9]+$ ]] || [[ ! "$newest" =~ ^[0-9]+$ ]]; then
    echo "Steam did not say which build is the latest"
    return 1
  fi
  echo "$installed $newest"
}

# Nobody waits any more for what was asked of an earlier start.
rm -f /link/steam/*
echo "updates: installed and latest build: $(check)"
while sleep 1; do
  for request in /link/steam/*.request; do
    [ -e "$request" ] || continue
    reply="${request%.request}"
    code=0
    check >"$reply.new" || code=$?
    printf 'exit %s\n' "$code" >>"$reply.new"
    rm -f "$request"
    mv "$reply.new" "$reply.reply"
  done
done
