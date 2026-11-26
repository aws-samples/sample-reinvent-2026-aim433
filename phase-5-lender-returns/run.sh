#!/usr/bin/env bash
# Phase 5: Team A submits a new 8-GPU training run. Only 2 GPUs are free, so Kueue
# reclaims Team A's lent GPUs by preempting Team C's RLHF run (8 GPUs, 6 borrowed).
# Team B's 6 replicas are untouched (all within its guarantee). Chain reaction: Team C
# drops below its guarantee, so the pending dev job from Phase 4 gets admitted.
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

banner "Phase 5: the lender comes back"
kapply "${HERE}/team-a-training-run2.yaml"

wait_pods_running "$NS_A" "aim433-demo/job=team-a-training-run2" 2 300 || true
wait_pods_running "$NS_C" "aim433-demo/job=team-c-dev-2" 1 300 || true

banner "Preemption + chain reaction"
run kubectl get events -n "$NS_C" --field-selector reason=Preempted --sort-by=.lastTimestamp
run kubectl get workloads -n "$NS_A"
run kubectl get workloads -n "$NS_B"
run kubectl get workloads -n "$NS_C"
run kubectl get hyperpodpytorchjobs -n "$NS_C"
show_hint \
  "Team C's RLHF run is requeued (pending), it restarts when capacity frees up." \
  "Jobs running on borrowed GPUs can be preempted, so they should checkpoint often to resume where they left off." \
  "Final state: A 8 (own) | B 6 (own) | C 1 (own) = 15/16, RLHF queued." \
  "Reset: ./99-cleanup/cleanup.sh"
