#!/bin/sh
# Runs one of Funcom's services in its own image's files (helmrelease.yaml).
# Everything binds 127.0.0.1 except the game broker and the map servers.
set -eu

set -a
. /run/dune/world.env
set +a

wait_for() {
  until nc -z 127.0.0.1 "$1"; do
    echo "services: waiting for $2"
    sleep 2
  done
}

# Which start of the brokers this is; each writes its own id (broker, below).
brokers() {
  cat /run/dune/broker-admin /run/dune/broker-game
}

# Runs a service with its secrets taken out of its output, which goes to
# VictoriaLogs. Our own (prepare.py, SECRETS) are removed by value: the
# gateway prints the database's URL and the Funcom token, the Director the join
# password whenever it reports to Funcom. The logins that the Director and the
# text router make up are only known by the words before them. The Director's
# travel requests are also copied to /travel, where maps.py waits for them.
run() {
  : "${DUNE_SECRETS:?}"
  # /tmp outlives the container, so a restart finds the last one's.
  rm -f /tmp/output
  mkfifo /tmp/output
  started=$(brokers)
  awk '
    function hide(line, secret,   out, at) {
      while ((at = index(line, secret))) {
        out = out substr(line, 1, at - 1) "[redacted]"
        line = substr(line, at + length(secret))
      }
      return out line
    }
    BEGIN {
      count = split(ENVIRON["DUNE_SECRETS"], names, " ")
    }
    /Received travel request/ && travel { print >> travel; close(travel) }
    {
      for (i = 1; i <= count; i++)
        if (ENVIRON[names[i]] != "") $0 = hide($0, ENVIRON[names[i]])
      gsub(/(using password |Password for [a-z]+: |credentials: [^ ]+ \/ |Password=|with value |ServiceAuthToken: |RmqSecret": |[?&]code=)[^ ;&]+/, "[redacted]")
      print
      fflush()
    }
  ' travel="${TRAVEL_FILE:-}" /tmp/output &
  filter=$!
  "$@" >/tmp/output 2>&1 &
  service=$!
  # Killed after 10s: none of them keeps state, and the gateway ignores the
  # signal while it waits to retry a request to Funcom.
  trap 'kill -TERM "$service"; (sleep 10; kill -KILL "$service") 2>/dev/null &' TERM INT
  # Not every client reconnects to a broker that restarted (maps.py), so
  # everything that uses one starts over with it.
  while sleep 5; do
    if [ "$(brokers)" != "$started" ]; then
      echo "services: a broker restarted, so this starts over"
      kill -KILL "$service"
      break
    fi
  done &
  code=0
  wait "$service" || code=$?
  # The trap ends the first wait; this one is for the service itself.
  while kill -0 "$service" 2>/dev/null; do
    code=0
    wait "$service" || code=$?
  done
  wait "$filter" || true
  exit "$code"
}

# Runs the rabbitmqctl commands the web console asks for (../../console), which
# is how it sends messages to the servers. A request is a file with the
# arguments, each ending in a NUL; the reply is the output, with the exit
# status on the last line.
console_commands() {
  # Nobody waits any more for what was asked of an earlier start.
  rm -f /link/broker/*
  # rabbitmqctl listens too while it runs: not on the pod's address either.
  export RABBITMQ_CTL_ERL_ARGS="-kernel inet_dist_use_interface {127,0,0,1}"
  while sleep 1; do
    for request in /link/broker/*.request; do
      [ -e "$request" ] || continue
      reply="${request%.request}"
      code=0
      xargs -0 rabbitmqctl <"$request" >"$reply.new" 2>&1 || code=$?
      printf '\nexit %s\n' "$code" >>"$reply.new"
      rm -f "$request"
      mv "$reply.new" "$reply.reply"
    done
  done
}

broker() { # name, distribution port
  export RABBITMQ_NODENAME="$1@localhost" RABBITMQ_DIST_PORT="$2"
  cat /proc/sys/kernel/random/uuid >"/run/dune/broker-$1"
  # Its data only has to live as long as the pod.
  export HOME=/tmp RABBITMQ_MNESIA_BASE=/tmp/rabbitmq RABBITMQ_LOGS=-
  # Makes the script exec Erlang, which then gets the stop signal itself.
  export RUNNING_UNDER_SYSTEMD=true
  # Erlang's own ports, which would otherwise listen on the pod's address.
  export ERL_EPMD_ADDRESS=127.0.0.1
  export RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS="-kernel inet_dist_use_interface {127,0,0,1}"
  export PATH="/opt/rabbitmq/sbin:/opt/erlang/bin:/opt/openssl/bin:$PATH"
  if [ "$1" = game ]; then
    console_commands &
  fi
  exec rabbitmq-server
}

# The Director and the text router read .NET configuration keys, the gateway
# its own names for the same settings.
settings() {
  export FuncomLiveServices__ServiceAuthToken="$FLS_TOKEN"
  export FuncomLiveServices__DefaultFlsEnvironment=retail
  export FuncomLiveServices__RmqTlsEnabled=true
  export FuncomLiveServices__BattlegroupAuthorizationPreset=BattlegroupInternal
  export BATTLEGROUP="$DUNE_WORLD_ID" BATTLEGROUP_NAME="$DUNE_WORLD_ID"
  export BATTLEGROUP_DISPLAY_NAME="$DUNE_WORLD_ID" BATTLEGROUP_TITLE="$DUNE_WORLD_NAME"
  export BATTLEGROUP_REGION_NAME="$DUNE_REGION" BATTLEGROUP_LANGUAGE=en-US
  export HOST_DATACENTER_ID="$DUNE_REGION" HOST_DATACENTER_IP_ADDRESS="$DUNE_EXTERNAL_ADDRESS"
  export Database__address="$PGHOST" Database__port="$PGPORT" Database__name="$PGDATABASE"
  export Database__user="$PGUSER" Database__password="$PGPASSWORD"
  # No diagnostics socket: it lets anything in the container attach a debugger
  # to a process that holds the database password.
  export DOTNET_EnableDiagnostics=0 DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=true
  # Without this the text router logs six lines for every broker operation.
  export Logging__LogLevel__Microsoft=Warning
}

case "$1" in
rmq-admin)
  broker admin 25672
  ;;
rmq-game)
  broker game 25673
  ;;
text-router)
  settings
  wait_for 5672 "the admin broker"
  wait_for "$DUNE_RMQ_GAME_PORT" "the game broker"
  cd /Tools/Battlegroups/TextRouter/TextRouter
  export ASPNETCORE_URLS=http://127.0.0.1:8080
  run ./TextRouter -fls retail \
    --RMQGameHostname 127.0.0.1 --RMQGamePort "$DUNE_RMQ_GAME_PORT" \
    --RMQAdminHostname 127.0.0.1 --RMQAdminPort 5672
  ;;
director)
  settings
  wait_for 8080 "the text router"
  TRAVEL_FILE=/travel/requests
  cd /Tools/Battlegroups/Director/BattlegroupDirector
  export ASPNETCORE_URLS=http://127.0.0.1:8081
  run ./Director -fls retail \
    --RMQGameHostname 127.0.0.1 --RMQGamePort "$DUNE_RMQ_GAME_PORT" \
    --RMQAdminHostname 127.0.0.1 --RMQAdminPort 5672
  ;;
gateway)
  settings
  wait_for 8080 "the text router"
  cd /Tools/Battlegroups/GatewayService
  export DuneDatabaseInterfacePSQL_DatabaseHost="$PGHOST:$PGPORT"
  export DuneDatabaseInterfacePSQL_DatabaseName="$PGDATABASE"
  export DuneDatabaseInterfacePSQL_DatabaseUser="$PGUSER"
  export DuneDatabaseInterfacePSQL_DatabasePassword="$PGPASSWORD"
  export OnlineSubsystem_ServerName="$DUNE_WORLD_ID" OnlineSubsystem_DatacenterId="$DUNE_REGION"
  export gateway_display_name="$DUNE_WORLD_NAME" PYTHONUNBUFFERED=1
  # The address players' clients are told to reach the game broker on.
  run python3 -m service -c service/configs/service.conf \
    --RMQGameHostname="$DUNE_EXTERNAL_ADDRESS" --RMQGamePort="$DUNE_RMQ_GAME_PORT"
  ;;
*)
  echo "services: unknown service $1" >&2
  exit 1
  ;;
esac
