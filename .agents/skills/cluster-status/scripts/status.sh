#!/usr/bin/env bash
# Prints the state of the whole cluster, problems only. Read-only, a few seconds.
# A check that could not run says FAILED, which is not the same as healthy.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)

check() { # <order> <title> <command...>
  local file="$out/$1" title=$2 text
  shift 2
  if text=$("$@" 2>&1); then
    [ -z "$text" ] || [ "$text" = "(no result)" ] && text="none"
  else
    text="FAILED: $(grep -v memcache.go <<<"$text" | tail -n 2)"
  fi
  printf '== %s\n%s\n' "$title" "$text" >"$file"
}
prom() { "$here/prom.sh" "$1"; }
# Prints a number only if it is above the limit. No number at all is a failure, not health.
above() { # <limit> <query>
  local value
  value=$(prom "$2") || { echo "$value"; return 1; }
  value=${value%%[[:space:]]*}
  [[ $value =~ ^[0-9.]+$ ]] || { echo "Prometheus has no data for this"; return 1; }
  awk -v v="$value" -v l="$1" 'BEGIN { if (v > l) print v }'
}
nodes() {
  kubectl get nodes --request-timeout=20s -o json | jq -r '.items[] |
    select((.status.conditions[] | select(.type == "Ready").status) != "True" or .spec.unschedulable) |
    "\(.metadata.name) not ready or cordoned"'
}
postgres() {
  kubectl get clusters.postgresql.cnpg.io -A --request-timeout=20s -o json | jq -r '.items[] |
    select(.status.readyInstances != .spec.instances) |
    "\(.metadata.namespace)/\(.metadata.name): \(.status.readyInstances // 0) of \(.spec.instances) ready, \(.status.phase)"'
}
secrets() {
  kubectl get externalsecrets -A --request-timeout=20s -o json | jq -r '.items[] |
    select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not) |
    "\(.metadata.namespace)/\(.metadata.name)"'
}

check 1 "Firing alerts" prom 'ALERTS{alertstate="firing",alertname!~"Watchdog|InfoInhibitor"}' &
check 2 "Nodes with a problem" nodes &
# Not ready now and 10 minutes ago: for a few minutes after every merge, many are not ready.
check 3 "Flux resources not ready for 10 minutes" prom 'count by (kind,exported_namespace,name) (flux_resource_info{ready!="True",suspended!="True"}) and count by (kind,exported_namespace,name) (flux_resource_info{ready!="True",suspended!="True"} offset 10m)' &
check 4 "Pods not ready for 10 minutes" prom 'max by (namespace,pod) (kube_pod_status_ready{condition="false"} == 1 and kube_pod_status_ready{condition="false"} offset 10m == 1 unless on (namespace,pod) kube_pod_owner{owner_kind="Job"})' &
check 5 "Restarts in the last 24 hours" prom 'sum by (namespace,pod) (increase(kube_pod_container_status_restarts_total[24h])) > 0.5' &
check 6 "Ceph: 1 is a warning, 2 an error" above 0 'max(ceph_health_status)' &
check 7 "Backups that fail" prom 'kopiur_snapshot_consecutive_failures > 0' &
check 8 "Hours since the oldest last backup, if over 2" above 2 'max((time()-kopiur_policy_last_backup_success_timestamp_seconds)/3600)' &
check 9 "Postgres clusters with a problem" postgres &
check a "Secrets that do not sync" secrets &
wait
cat "$out"/?
rm -r "$out"
