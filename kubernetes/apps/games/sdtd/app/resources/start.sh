#!/bin/bash
# The server container (cm2network/steamcmd, uid 1000). Builds
# serverconfig.xml from the game's own copy plus every SDTD_CFG_<Property>
# variable, runs the server, and on SIGTERM saves the world and shuts it down
# over telnet before the kubelet's grace period runs out.
set -euo pipefail

server=/opt/sdtd/install/server
config=/tmp/serverconfig.xml

# The HelmRelease's env first, then the variant's file, which wins.
set -a
# shellcheck source=/dev/null
. "/config/variants/$SDTD_VARIANT.conf"
set +a

# The replacements are quoted: since bash 5.2 an unquoted & in one stands for
# the matched text (patsub_replacement), which would turn < into <lt;.
xml_escape() {
  local s=$1
  s=${s//'&'/'&amp;'}
  s=${s//'<'/'&lt;'}
  s=${s//'>'/'&gt;'}
  s=${s//'"'/'&quot;'}
  printf '%s' "$s"
}

# Each override replaces the property's line, or adds one when the game ships
# it commented out (UserDataFolder). A name the game's file does not mention
# at all is a typo, and stops the start rather than being ignored.
cp "$server/serverconfig.xml" "$config"
while IFS='=' read -r var _; do
  name=${var#SDTD_CFG_}
  if ! grep -q "name=\"$name\"" "$server/serverconfig.xml"; then
    echo "start: $var: serverconfig.xml has no property $name" >&2
    exit 1
  fi
  value=$(xml_escape "${!var}")
  NAME=$name LINE="	<property name=\"$name\" value=\"$value\"/>" awk '
    $0 ~ "^[[:space:]]*<property[[:space:]]+name=\"" ENVIRON["NAME"] "\"" { next }
    /<\/ServerSettings>/ { print ENVIRON["LINE"] }
    { print }
  ' "$config" >"$config.new"
  mv "$config.new" "$config"
  case $name in
    *Password) echo "start: $name set" ;;
    *) echo "start: $name = ${!var}" ;;
  esac
done < <(env | grep -o '^SDTD_CFG_[A-Za-z0-9_]*=' | sort -u)

cd "$server"
export LD_LIBRARY_PATH=.
# BepInEx (Undead Legacy ships it) loads through Doorstop, preloaded into the
# game. These are the variables the mod's run_bepinex.sh would set: that
# script needs `file`, which this image lacks, and its server wrapper sends
# the game's log to a file instead of stdout.
if [ "${SDTD_BEPINEX:-false}" = true ]; then
  export DOORSTOP_ENABLED=1
  export DOORSTOP_TARGET_ASSEMBLY=$server/BepInEx/core/BepInEx.Preloader.dll
  export LD_LIBRARY_PATH=$server/doorstop_libs:$LD_LIBRARY_PATH
  export LD_PRELOAD=libdoorstop_x64.so
fi
./7DaysToDieServer.x86_64 -logfile /dev/stdout -quit -batchmode -nographics \
  -dedicated -configfile="$config" &
pid=$!

# The telnet console listens on loopback only while TelnetPassword is empty,
# which is how this file leaves it. `shutdown` saves before it exits;
# `saveworld` first is a cheap second copy of that.
stop() {
  echo "start: stopping, saving the world first"
  if exec 3<>/dev/tcp/127.0.0.1/8081; then
    printf 'saveworld\nshutdown\n' >&3
  else
    kill -TERM "$pid"
  fi
  wait "$pid" || true
  exit 0
}
trap stop TERM INT

wait "$pid"
