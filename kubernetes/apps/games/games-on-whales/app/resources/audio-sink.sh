#!/bin/bash
# Moves a session's sound to its own sink: README.md, "Audio". Sourced as root before Steam starts;
# the watcher runs as the user, so no file of root's lands in its home.
if [ "$(id -u)" = 0 ]; then
  gosu "$UNAME" bash "${BASH_SOURCE[0]}" &
  return 0
fi

export LC_ALL=C

# Moves this pod's streams, and only this pod's, to its sink. Every session
# shares wolf's PulseAudio, and a stream carries the hostname it came from.
move_streams() {
  local sink id name
  sink=$(pactl -f json list short sinks |
    jq --arg name "$PULSE_SINK" '.[] | select(.name == $name) | .index')
  if [ -z "$sink" ]; then
    echo "audio-sink: PulseAudio has no sink '$PULSE_SINK'"
    return
  fi
  pactl -f json list sink-inputs |
    jq -r --arg host "$HOSTNAME" --argjson sink "$sink" '.[]
      | select(.sink != $sink and .properties["application.process.host"] == $host)
      | "\(.index) \(.properties["application.process.binary"])"' |
    while read -r id name; do
      if pactl move-sink-input "$id" "$PULSE_SINK"; then
        echo "audio-sink: moved $name to this session's sink"
      else
        echo "audio-sink: could not move $name to this session's sink"
      fi
    done
}

# Checks on connecting, on every new stream, and at least every 30 seconds in
# case a stream was missed or could not be moved. The outer loop reconnects.
while true; do
  move_streams
  checked=$SECONDS
  pactl subscribe | while read -r -t 30 event || [ $? -gt 128 ]; do
    if [[ $event == *"'new' on sink-input"* ]] || ((SECONDS - checked >= 30)); then
      move_streams
      checked=$SECONDS
    fi
  done
  sleep 5
done
