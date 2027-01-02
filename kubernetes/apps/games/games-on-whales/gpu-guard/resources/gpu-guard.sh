#!/bin/sh
# Takes the model off the 3090 while a Lobby exists, and brings it back only if this guard took it
# off. ../../README.md, "Sharing the card with a model"
set -u

GAME_NS=${GPU_GUARD_GAME_NAMESPACE:?}
MODEL_NS=${GPU_GUARD_MODEL_NAMESPACE:?}
ISVC=${GPU_GUARD_INFERENCE_SERVICE:?}
INTERVAL=${GPU_GUARD_INTERVAL:-2}
# Seconds without a Lobby before the model returns, so that a quick relaunch does not meet it while
# it loads.
GRACE=${GPU_GUARD_GRACE:-60}
# The longest a session pod waits for the model to leave. Keep it above the 30s that a pod may take
# to stop, or the game can start beside the model.
GATE_TIMEOUT=${GPU_GUARD_GATE_TIMEOUT:-40}
MARK=games-on-whales.io/suspended-by-gpu-guard
GATE=games-on-whales.io/await-vram
RES=inferenceservices.inference.llmkube.dev
LOBBIES=lobbies.direwolf.games-on-whales.github.io
SESSION_PODS=app=direwolf-worker
MODEL_PODS=inference.llmkube.dev/service=$ISVC

# kubectl's stderr, kept apart from what it prints: a warning read as output
# would look like a Lobby and hold the model off for good.
ERR=/tmp/gpu-guard.err

idle_since=
# "<pod uid> <epoch>" per gated session pod: when this guard first saw it.
gated_since=
failures=0

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

patch() {
    kubectl -n "$MODEL_NS" patch "$RES" "$ISVC" --type=merge \
        --field-manager=gpu-guard -p "$1" >/dev/null 2>"$ERR" ||
        { log "patch failed: $(cat "$ERR")"; return 1; }
}

# A gate can only be removed. $patch: delete takes out this one by name and
# leaves any other gate the pod has.
ungate() {
    log "ungating $1 $2"
    kubectl -n "$GAME_NS" patch pod "$1" --type=strategic \
        --field-manager=gpu-guard \
        -p "{\"spec\":{\"schedulingGates\":[{\"\$patch\":\"delete\",\"name\":\"$GATE\"}]}}" \
        >/dev/null 2>"$ERR" ||
        { log "ungating $1 failed: $(cat "$ERR")"; return 1; }
}

log "watching Lobbies in $GAME_NS for $MODEL_NS/$ISVC (every ${INTERVAL}s, grace ${GRACE}s, gate timeout ${GATE_TIMEOUT}s)"
while :; do
    # holders: the model's pods that can still have the card. A pod object outlives its process, so
    # once none is left the memory is free.
    if ! lobbies=$(kubectl -n "$GAME_NS" get "$LOBBIES" -o name 2>"$ERR") ||
        ! sessions=$(kubectl -n "$GAME_NS" get pods -l "$SESSION_PODS" \
            -o 'jsonpath={range .items[*]}{.metadata.name} {.metadata.uid} {.spec.schedulingGates[*].name}{"\n"}{end}' 2>"$ERR") ||
        ! state=$(kubectl -n "$MODEL_NS" get "$RES" "$ISVC" --ignore-not-found \
            -o "jsonpath={.spec.suspend} {.metadata.annotations.games-on-whales\.io/suspended-by-gpu-guard}" 2>"$ERR") ||
        ! holders=$(kubectl -n "$MODEL_NS" get pods -l "$MODEL_PODS" \
            --field-selector=status.phase!=Succeeded,status.phase!=Failed -o name 2>"$ERR"); then
        failures=$((failures + 1))
        log "cannot read state ($failures): $(cat "$ERR")"
        # A guard that cannot read the API cannot protect a stream. Exit, so
        # the restart count shows it, rather than loop quietly forever.
        [ "$failures" -ge 30 ] && exit 1
        sleep "$INTERVAL"
        continue
    fi
    failures=0
    # Unmarked, state is "true " or "false ": $(...) strips trailing
    # newlines, not spaces, so marked is then empty.
    suspended=${state%% *}
    marked=${state#* }

    if [ -z "$state" ]; then
        # No InferenceService: the model is turned off, so there is nothing to suspend. (One that
        # exists prints at least a space.)
        idle_since=
    elif [ -n "$lobbies" ]; then
        idle_since=
        if [ "$suspended" != true ]; then
            log "suspending $ISVC for: $(echo "$lobbies" | tr '\n' ' ')"
            patch "{\"metadata\":{\"annotations\":{\"$MARK\":\"true\"}},\"spec\":{\"suspend\":true}}"
        fi
    elif [ "$suspended" = true ] && [ "$marked" = true ]; then
        now=$(date +%s)
        if [ -z "$idle_since" ]; then
            idle_since=$now
            log "no Lobby left; resuming $ISVC in ${GRACE}s"
        fi
        if [ $((now - idle_since)) -ge "$GRACE" ]; then
            log "resuming $ISVC"
            patch "{\"metadata\":{\"annotations\":{\"$MARK\":null}},\"spec\":{\"suspend\":false}}" &&
                idle_since=
        fi
    fi

    now=$(date +%s)
    seen=
    while read -r pod uid gates; do
        case " $gates " in
            *" $GATE "*) ;;
            *) continue ;;
        esac
        since=$(echo "$gated_since" | awk -v uid="$uid" '$1 == uid { print $2 }')
        if [ -z "$since" ]; then
            since=$now
            [ -n "$holders" ] && log "$pod waits for $ISVC to leave the card"
        fi
        seen="$seen$uid $since
"
        if [ -z "$holders" ]; then
            ungate "$pod" "after $((now - since))s"
        elif [ $((now - since)) -ge "$GATE_TIMEOUT" ]; then
            ungate "$pod" "after ${GATE_TIMEOUT}s; $ISVC still has $(echo "$holders" | tr '\n' ' ')"
        fi
    done <<EOF
$sessions
EOF
    gated_since=$seen
    sleep "$INTERVAL"
done
