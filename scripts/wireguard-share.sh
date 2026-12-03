#!/usr/bin/env bash
# Hands one person their WireGuard tunnel for game streaming, from a client
# config downloaded from UniFi's WireGuard server. Run by
# `task games:wireguard-share` (.taskfiles/games), which documents the inputs.
#
# The config is narrowed to the game-streaming host, saved to 1Password as a
# Secure Note and shared to the person's email. 1Password cannot share files or
# Document items, hence a note. The download holds the person's private key, so
# it is deleted at the end unless KEEP=true.
set -euo pipefail

# .secrets.env, loaded by mise and the root Taskfile for the sentinel playbook,
# sets these to point op at the cluster's 1Password Connect server. The note
# belongs in your own account, and Connect refuses item list and share.
unset OP_CONNECT_HOST OP_CONNECT_TOKEN

conf=${CONF/#\~/$HOME}
host=${GAMESTREAM_HOST:?}
email=${EMAIL:?}
expires=${EXPIRES:-7d}
name=${NAME:-$(basename "$conf" .conf)}

[[ -f $conf ]] || { echo "No such file: $conf" >&2; exit 1; }
[[ $email == *@* ]] || { echo "EMAIL is not an address: $email" >&2; exit 1; }

# Private to this user. XDG_RUNTIME_DIR is a tmpfs, so the key stays off disk;
# the /tmp fallback may be on disk, and a killed run leaves the copy behind.
umask 077
tmp=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/wireguard-share.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

# UniFi's download routes everything through home (AllowedIPs 0.0.0.0/0) and
# may set DNS to the gateway. Route only the streaming host instead, so the
# person's other traffic stays on their own connection, and drop DNS: with
# only that host in the tunnel, a resolver at home would be unreachable and
# their lookups would fail while it is up.
tr -d '\r' <"$conf" | awk -v host="$host" '
  /^[[:space:]]*DNS[[:space:]]*=/ { next }
  /^[[:space:]]*AllowedIPs[[:space:]]*=/ {
    if (!done++) print "AllowedIPs = " host "/32"
    next
  }
  { print }
  END { if (!done) exit 3 }
' >"$tmp/tunnel.conf" || { echo "$conf has no AllowedIPs line: is it a WireGuard client config?" >&2; exit 1; }

count() { grep -c -i -E "^[[:space:]]*$1" "$tmp/tunnel.conf" || true; }
for check in '\[Interface\]' '\[Peer\]' 'PrivateKey[[:space:]]*=' 'Endpoint[[:space:]]*='; do
  if [[ $(count "$check") != 1 ]]; then
    echo "$conf: expected exactly one line matching ${check//\\/}; is it a single-peer client config?" >&2
    exit 1
  fi
done

# The WireGuard apps ignore # comments, so the note can be pasted whole.
{
  echo "# Game streaming tunnel for $name."
  echo "# Windows or macOS: in the WireGuard app, choose Add empty tunnel,"
  echo "# replace its text with all of this, then Save and Activate."
  echo "# Then add the host $host in Moonlight."
  cat "$tmp/tunnel.conf"
} >"$tmp/note.txt"

title="WireGuard - $name"

# One note per device. A second note under the same title would hold a
# different private key, with nothing to say which one was shared. Look in
# every vault, and leave the choice to the operator: a new download for the
# same device replaces the old note, while another device needs another NAME.
existing=$(op item list --tags wireguard --format json | jq -r --arg title "$title" '[.[] | select(.title == $title) | .id] | join(" ")')
if [[ -n $existing ]]; then
  echo "1Password already has \"$title\" (item $existing)." >&2
  echo "If this download replaces that device's tunnel, archive the old note first: op item delete <id> --archive" >&2
  echo "If it is another device, pass NAME=<name>." >&2
  exit 1
fi

jq -n --arg title "$title" --rawfile note "$tmp/note.txt" '{
  title: $title,
  category: "SECURE_NOTE",
  tags: ["wireguard", "games-on-whales"],
  fields: [{id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain", value: $note}]
}' >"$tmp/item.json"

vault_args=()
[[ -n ${VAULT:-} ]] && vault_args=(--vault "$VAULT")
id=$(op item create "${vault_args[@]}" --format json - <"$tmp/item.json" | jq -r .id)

share_args=(--emails "$email" --expires-in "$expires")
[[ ${VIEW_ONCE:-false} == true ]] && share_args+=(--view-once)
link=$(op item share "$id" "${vault_args[@]}" "${share_args[@]}")

endpoint=$(awk -F'=' 'tolower($1) ~ /^[[:space:]]*endpoint[[:space:]]*$/ { gsub(/[[:space:]]/, "", $2); print $2 }' "$tmp/tunnel.conf")
address=$(awk -F'=' 'tolower($1) ~ /^[[:space:]]*address[[:space:]]*$/ { gsub(/[[:space:]]/, "", $2); print $2 }' "$tmp/tunnel.conf")
cat <<EOF
Tunnel:   $name (address $address, endpoint $endpoint, routes only $host/32)
1Password: "$title" (item $id)
Share link for $email, expires in $expires$([[ ${VIEW_ONCE:-false} == true ]] && echo ", one view"):
  $link
EOF

if [[ ${QR:-false} == true ]]; then
  echo
  echo "Scan this with the WireGuard app on their phone or tablet (Add, then Scan from QR code)."
  echo "It contains their private key: clear the terminal afterwards."
  qrencode -t ansiutf8 <"$tmp/tunnel.conf"
fi

if [[ ${KEEP:-false} != true ]]; then
  rm -- "$conf"
  echo "Deleted $conf: 1Password holds the config now."
fi
