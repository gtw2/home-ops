#!/usr/bin/env bash
# Shows how far a merge has come for one app. Read-only.
# Usage: rollout.sh <namespace> <app> [full commit], by default main on GitHub.
set -uo pipefail
ns=${1:?usage: rollout.sh <namespace> <app> [commit]}
app=${2:?usage: rollout.sh <namespace> <app> [commit]}
want=${3:-$(gh api repos/{owner}/{repo}/commits/main --jq .sha)}
# Without this, an empty commit would match everything below.
[[ $want =~ ^[0-9a-f]{40}$ ]] || { echo "FAILED: no full commit to look for, got '$want'"; exit 1; }
k() { kubectl --request-timeout=20s "$@"; }
k -n "$ns" get kustomization "$app" -o name >/dev/null 2>&1 ||
  { echo "FAILED: no Kustomization $ns/$app, or no access to the cluster"; exit 1; }
mark() {
  case $1 in
    "") echo "FAILED: the cluster gave no revision" ;;
    *"$want") echo "has the commit" ;;
    *) echo "NOT at the commit: ${1##*:}" ;;
  esac
}

echo "Commit:        $want"
echo "Flux source:   $(mark "$(k -n flux-system get gitrepository flux-system -o jsonpath='{.status.artifact.revision}')")"
echo "Kustomization: $(mark "$(k -n "$ns" get kustomization "$app" -o jsonpath='{.status.lastAppliedRevision}')")"
k -n "$ns" get kustomization "$app" -o json | jq -r '.status.conditions[] | select(.type == "Ready") | "  Ready=\(.status) \(.message)"'
echo "HelmRelease:"
k -n "$ns" get helmrelease "$app" -o name >/dev/null 2>&1 ||
  echo "  FAILED: none with this name. Look in the app's folder for the right one."
k -n "$ns" get helmrelease "$app" -o json 2>/dev/null | jq -r '
  (.status.conditions[] | select(.type == "Ready") | "  Ready=\(.status) \(.message)"),
  (.status.history[:3][] | "  revision \(.version): \(.status), \(.lastDeployed)")'
echo "Pods:"
k -n "$ns" get pods -l "app.kubernetes.io/name=$app" -o json | jq -r '
  if .items == [] then "  none: the app is scaled to 0, or its pods have another name label" else .items[] |
  "  \(.metadata.name) \(.status.phase), started \(.status.startTime)",
  (.spec.containers as $spec | .status.containerStatuses[]? | .name as $name |
    "    \(.name): ready=\(.ready) restarts=\(.restartCount) \($spec[] | select(.name == $name).image)") end'
