#!/usr/bin/env bash
# Phase 0 (pre-staged before the session): 10 of 16 GPUs in use.
#   Team A training 8 GPUs (training) | Team B 1 inference replica (inference) | Team C 1 dev job (fine-tuning)
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

banner "Phase 0: baseline (pre-stage)"
kapply "${HERE}/team-a-training.yaml" "${HERE}/team-b-inference.yaml" "${HERE}/team-c-dev.yaml"

wait_pods_running "$NS_A" "aim433-demo/job=team-a-training" 2 900
wait_pods_running "$NS_C" "aim433-demo/job=team-c-dev" 1 900
wait_iec_ready "$NS_B" team-b-endpoint 1 1200

banner "Phase 0 ready: 10/16 GPUs in use, 6 idle"
run kubectl get workloads -n "$NS_A"
run kubectl get workloads -n "$NS_B"
run kubectl get workloads -n "$NS_C"
show_hint \
  "Console: SageMaker > HyperPod clusters > ${HP_CLUSTER_NAME} > Tasks / Policies" \
  "python3 ./tools/tg_board.py --watch" \
  "6 GPUs are idle: 5 in Team B's guarantee and 1 in Team C's. With a static split they would stay idle." \
  "Next: ./phase-1-borrowing/run.sh"
