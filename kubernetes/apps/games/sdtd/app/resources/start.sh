#!/bin/bash
# The server container (cm2network/steamcmd, uid 1000). Builds
# serverconfig.xml from the game's own copy, ../settings.conf and the
# deployment's SDTD_CFG_<Property> variables, runs the server, and on SIGTERM
# saves the world and shuts it down over telnet before the kubelet's grace
# period runs out.
set -euo pipefail

server=/opt/sdtd/install/server
config=/tmp/serverconfig.xml
settings=/config/settings.conf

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

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

# settings.conf: Name=value lines, the value literal to the end of the line.
# Lines before the first [section] apply to every variant; the running
# variant's own section comes after them, so it wins.
declare -A value=() from=()
section=
n=0
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n + 1))
  line=$(trim "${line%$'\r'}")
  case $line in
    '' | '#'*) continue ;;
    '['*']')
      section=${line:1:${#line}-2}
      if [ ! -f "/config/variants/$section.conf" ]; then
        echo "start: settings.conf:$n: no variant named $section" >&2
        exit 1
      fi
      continue
      ;;
    *=*) ;;
    *)
      echo "start: settings.conf:$n: not Name=value: $line" >&2
      exit 1
      ;;
  esac
  name=$(trim "${line%%=*}")
  if [[ ! $name =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]; then
    echo "start: settings.conf:$n: not a property name: $name" >&2
    exit 1
  fi
  if [ -z "$section" ] || [ "$section" = "$SDTD_VARIANT" ]; then
    value[$name]=$(trim "${line#*=}")
    from[$name]="settings.conf:$n"
  fi
done <"$settings"

# The deployment's own properties, SDTD_CFG_<Property> in the HelmRelease's
# env and in sdtd-secret: what the Service, the probes and the shutdown below
# depend on. settings.conf can't change them.
while IFS='=' read -r var _; do
  name=${var#SDTD_CFG_}
  if [ -n "${from[$name]:-}" ]; then
    echo "start: ${from[$name]}: $name is the deployment's ($var)" >&2
    exit 1
  fi
  value[$name]=${!var}
  from[$name]=$var
done < <(env | grep -o '^SDTD_CFG_[A-Za-z0-9_]*=' | sort -u)

# With anything but A to Z in its SandboxCode, V3.5 starts, throws on the
# code, and never loads the world: a server that is never ready (local test,
# 2026-12-19). A short or cut code is no such trouble: it drops the
# incomplete part, and the log's "Sandbox Options:" shows what applied.
if [ -n "${value[SandboxCode]+set}" ] && [[ ! ${value[SandboxCode]} =~ ^[A-Z]+$ ]]; then
  echo "start: ${from[SandboxCode]}: SandboxCode takes the letters A to Z only" >&2
  exit 1
fi

# Each property replaces its line, or adds one when the game ships it
# commented out (UserDataFolder). A name the branch's own file does not
# mention at all is a typo, or one another branch has, and stops the start
# rather than being ignored.
cp "$server/serverconfig.xml" "$config"
while IFS= read -r name; do
  [ -n "$name" ] || continue
  if ! grep -q "name=\"$name\"" "$server/serverconfig.xml"; then
    echo "start: ${from[$name]}: serverconfig.xml on ${SDTD_BRANCH:-public} has no property $name" >&2
    exit 1
  fi
  NAME=$name LINE="	<property name=\"$name\" value=\"$(xml_escape "${value[$name]}")\"/>" awk '
    $0 ~ "^[[:space:]]*<property[[:space:]]+name=\"" ENVIRON["NAME"] "\"" { next }
    /<\/ServerSettings>/ { print ENVIRON["LINE"] }
    { print }
  ' "$config" >"$config.new"
  mv "$config.new" "$config"
  case $name:${value[$name]:+set} in
    *Password:set) echo "start: $name set (${from[$name]})" ;;
    *) echo "start: $name = ${value[$name]} (${from[$name]})" ;;
  esac
done < <(printf '%s\n' "${!value[@]}" | sort)

# Where Epic's library keeps the server's ID (helmrelease.yaml).
mkdir -p "$XDG_DATA_HOME"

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

# Runs the game until it exits, with any extra arguments. Its log goes
# through sed, which keeps a copy of the line it quits on when Epic refuses:
# it exits 0 then, as after a normal shutdown.
refused=/tmp/epic-refused
run() {
  exec {log}> >(
    unset LD_PRELOAD LD_LIBRARY_PATH
    exec sed -u "/Error starting dedicated server: Failed initializing cross platform user/w $refused"
  )
  logger=$!
  ./7DaysToDieServer.x86_64 -logfile /dev/stdout -quit -batchmode -nographics \
    -dedicated -configfile="$config" "$@" >&"$log" 2>&1 &
  pid=$!
  exec {log}>&-
  wait "$pid"
}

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
  wait "$logger" || true
  exit 0
}
trap stop TERM INT

code=0
run || code=$?
wait "$logger" || true
# Epic refuses new servers at times (every start on 2026-12-28), and the game
# then quits rather than wait. Run without Epic instead of crash looping. The
# next start tries Epic again.
if [ -s "$refused" ]; then
  echo "start: Epic refused the sign-in, starting without it: Steam players only"
  code=0
  run -crossplatform=None -serverplatforms=Steam,LAN \
    -EACEnabled=false -ServerAllowCrossplay=false || code=$?
  wait "$logger" || true
fi
exit "$code"
