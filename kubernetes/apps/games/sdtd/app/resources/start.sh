#!/bin/bash
# The server container. Builds serverconfig.xml, runs the server, and on SIGTERM saves the world
# and stops it over telnet. README.md, "Settings"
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

# settings.conf: Name=value, literal to the end of the line. The variant's own section comes after
# the shared part, so it wins.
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

# SDTD_CFG_<Property> from the HelmRelease: what the Service, the probes and the shutdown depend
# on. settings.conf cannot change them.
while IFS='=' read -r var _; do
  name=${var#SDTD_CFG_}
  if [ -n "${from[$name]:-}" ]; then
    echo "start: ${from[$name]}: $name is the deployment's ($var)" >&2
    exit 1
  fi
  value[$name]=${!var}
  from[$name]=$var
done < <(env | grep -o '^SDTD_CFG_[A-Za-z0-9_]*=' | sort -u)

# With anything but A to Z in it, the server starts but never loads the world. A code that is too
# short does no harm.
if [ -n "${value[SandboxCode]+set}" ] && [[ ! ${value[SandboxCode]} =~ ^[A-Z]+$ ]]; then
  echo "start: ${from[SandboxCode]}: SandboxCode takes the letters A to Z only" >&2
  exit 1
fi

# Replaces each property's line, or adds one if the game has it commented out. A name that the file
# does not mention at all is a typo, and stops the start.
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
# BepInEx, for Undead Legacy. Sets what the mod's own run_bepinex.sh would: that script needs
# `file`, which this image lacks, and hides the game's log in a file.
if [ "${SDTD_BEPINEX:-false}" = true ]; then
  export DOORSTOP_ENABLED=1
  export DOORSTOP_TARGET_ASSEMBLY=$server/BepInEx/core/BepInEx.Preloader.dll
  export LD_LIBRARY_PATH=$server/doorstop_libs:$LD_LIBRARY_PATH
  export LD_PRELOAD=libdoorstop_x64.so
fi

# Runs the game until it exits. When Epic refuses it, the game exits with 0, so keep the line that
# says so.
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

# The console listens only inside the pod while TelnetPassword is empty. `shutdown` saves too;
# `saveworld` is a second copy.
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
# Epic sometimes refuses new servers. Run without it instead of restarting forever; the next start
# tries again.
if [ -s "$refused" ]; then
  echo "start: Epic refused the sign-in, starting without it: Steam players only"
  code=0
  run -crossplatform=None -serverplatforms=Steam,LAN \
    -EACEnabled=false -ServerAllowCrossplay=false || code=$?
  wait "$logger" || true
fi
exit "$code"
