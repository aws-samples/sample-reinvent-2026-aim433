#!/usr/bin/env bash
# Phase 4: Team C submits a 1-GPU dev job. It stays pending although 2 GPUs are free,
# because Team C is at its max (2 guaranteed + 6 borrowed = 8).
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

banner "Phase 4: queued at the borrow limit"
kapply "${HERE}/team-c-dev-2.yaml"
sleep 8

run kubectl get workloads -n "$NS_C"
banner "Pending reason (Kueue)"
WL=$(kubectl get workloads -n "$NS_C" -o json \
  | jq -r '.items[] | select(.metadata.ownerReferences[]?.name == "team-c-dev-2") | .metadata.name' | head -1)
if [[ -n "$WL" ]]; then
  kubectl get workload "$WL" -n "$NS_C" -o json \
    | jq -r '.status.conditions[]? | select(.type == "QuotaReserved") | "\(.reason): \(.message)"'
  show_hint "kubectl describe workload ${WL} -n ${NS_C}   # full event history"
else
  warn "workload for team-c-dev-2 not found yet; retry: kubectl get workloads -n ${NS_C}"
fi
run kubectl get localqueue "$LQ_C" -n "$NS_C"
show_hint \
  "The dev job stays pending although 2 GPUs are free: Team C is at its borrow limit, which stops one team from taking over the cluster." \
  "Next: ./phase-5-lender-returns/run.sh"
