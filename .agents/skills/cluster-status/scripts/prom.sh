#!/usr/bin/env bash
# Asks Prometheus one PromQL question, through the Kubernetes API. Read-only.
# Usage: prom.sh '<query>'. One line per result: value, then labels.
set -euo pipefail
query=$(jq -rn --arg q "${1:?usage: prom.sh '<query>'}" '$q|@uri')
kubectl get --request-timeout=20s --raw \
  "/api/v1/namespaces/observability/services/prometheus-operated:9090/proxy/api/v1/query?query=$query" |
  jq -r 'if .data.result == [] then "(no result)" else .data.result[] |
    "\(.value[1])\t\(.metric | to_entries | map("\(.key)=\(.value)") | join(" "))" end'
