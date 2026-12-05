#!/bin/sh
# gpu-guard: keeps the tower's model off the 3090 while anyone is streaming.
#
# A Lobby exists from the moment Moonlight launches an App until that
# session is quit, and it is what holds the GPU: a client that disconnects
# without quitting leaves its game running in the Lobby. So:
# - any Lobby: suspend the InferenceService (llmkube scales its Deployment to
#   zero, and the pod's exit frees the VRAM);
# - no Lobby for GRACE seconds: resume it, but only if this guard suspended
#   it. The annotation MARK records that, so a suspend set by hand stays.
#
# Each session pod starts behind the scheduling gate GATE
# (../mutatingadmissionpolicy.yaml), and this guard removes it once the
# model has no pod left that can hold VRAM, or after GATE_TIMEOUT either way.
#
# Losing the model mid-request fails that request, by design. LiteLLM does
# not retry it (llm/litellm/app/litellmproxy.yaml), so the client sees the
# failure at once rather than after a retry against a Service with no pods.
set -u

GAME_NS=${GPU_GUARD_GAME_NAMESPACE:?}
MODEL_NS=${GPU_GUARD_MODEL_NAMESPACE:?}
ISVC=${GPU_GUARD_INFERENCE_SERVICE:?}
INTERVAL=${GPU_GUARD_INTERVAL:-2}
# How long the card must stay free before the model comes back. A session
# quit and relaunched (a crashed game, a Profile switching Apps) would
# otherwise start a 19GiB load into VRAM that the next game then needs.
GRACE=${GPU_GUARD_GRACE:-60}
# The longest a session pod waits for the model to leave. Normally a few
# seconds: the Lobby, which starts the suspend, exists before its pod does,
# and llama-server exits on SIGTERM. Once llmkube has deleted the model's
# pod, the kubelet kills the process within 30s (the pod's default grace;
# llmkube does not expose it), so a model pod still listed at 40s is a stuck
# object rather than a process on the card. Keep it above those 30s: any
# lower, and a slow exit would start a game beside the model, which is what
# the gate is for. A launch has 25s, so one held to the timeout fails in
# Moonlight, and the next launch picks up the same Lobby. If llmkube is down,
# nothing deletes the pod, and the game does start beside the model at 40s.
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
    # holders: the model's pods that can still have the card. A Succeeded or
    # Failed pod (one a node restart left behind) holds nothing. A pod object
    # outlives its process, so once none is left the driver has the VRAM back.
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
        # No InferenceService: the model is turned off. Nothing to suspend,
        # and gated pods go as soon as no model pod is left. (One that exists
        # prints at least the space between the two fields.)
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
