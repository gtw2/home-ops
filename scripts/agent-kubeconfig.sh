#!/usr/bin/env bash
# Writes kubeconfig.agent, the read-only cluster login for local agents. Needs the admin one.
# Usage: agent-kubeconfig.sh [duration]. kubernetes/apps/observability/local-agents/README.md
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

tmp=$(mktemp kubeconfig.agent.XXXXXX)
trap 'rm -f "$tmp"' EXIT

grant=$(kubectl --kubeconfig kubeconfig --namespace observability \
  create token local-agent --duration="${1:-2160h}" --output json)
kubectl --kubeconfig kubeconfig config view --raw --minify --flatten --output json |
  GRANT=$grant jq '{
    apiVersion, kind, clusters,
    users: [{name: "local-agent", user: {token: (env.GRANT | fromjson | .status.token)}}],
    contexts: [{name: "local-agent", context: {cluster: .clusters[0].name, user: "local-agent"}}],
    "current-context": "local-agent"
  }' >"$tmp"

# Try it before it replaces a login that works.
kubectl --kubeconfig "$tmp" get nodes --output name >/dev/null
for right in "get secrets" "delete pods" "create pods --subresource=exec"; do
  # shellcheck disable=SC2086
  answer=$(kubectl --kubeconfig "$tmp" auth can-i $right --all-namespaces 2>/dev/null || true)
  [[ $answer == no ]] || { echo "Not written: may it '$right'? The cluster says '$answer'."; exit 1; }
done

mv "$tmp" kubeconfig.agent
echo "kubeconfig.agent works until $(jq -r .status.expirationTimestamp <<<"$grant")"
