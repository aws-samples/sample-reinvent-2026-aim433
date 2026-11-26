#!/usr/bin/env bash
# Phase 1: Team A submits 4 x 1-GPU sweep trials (experimentation). They run on idle
# GPUs that belong to other teams' guarantees. Cluster goes 10/16 -> 14/16.
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

banner "Phase 1: borrowing"
for i in 1 2 3 4; do
  SWEEP_ID=$i kapply "${HERE}/team-a-sweep.yaml"
done

wait_pods_running "$NS_A" "aim433-demo/role=sweep" 4 300

banner "Team A: 12 GPUs in use (8 own + 4 borrowed)"
run kubectl get workloads -n "$NS_A"
run kubectl get clusterqueue "${NS_A}-clusterqueue" -o jsonpath="{range .status.flavorsUsage[?(@.name=='${INSTANCE_TYPE}')].resources[?(@.name=='nvidia.com/gpu')]}GPU total={.total} borrowed={.borrowed}{'\n'}{end}"
show_hint \
  "Team A's 4 sweeps run on idle GPUs from Team B's guarantee, admitted automatically as borrowed capacity." \
  "Next: ./phase-2-reclaim/run.sh"
