#!/usr/bin/env bash
# Phase 3: Team A's run "finishes" (delete training + all sweep trials), Team C pauses
# its dev job, then submits an 8-GPU RLHF run: 2 own + 6 borrowed. Cluster at 14/16.
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

banner "Phase 3: lending after training ends"
# Order matters: delete the sweep trials first (including the requeued ones from Phase 2),
# otherwise they would be re-admitted on Team A's quota the moment training is deleted.
run kubectl delete hyperpodpytorchjobs -n "$NS_A" -l aim433-demo/role=sweep --wait=true
run kubectl delete hyperpodpytorchjob team-a-training -n "$NS_A" --wait=true
run kubectl delete hyperpodpytorchjob team-c-dev -n "$NS_C" --wait=true
info "waiting for GPUs to be released ..."
wait_pods_gone "$NS_A" "app.kubernetes.io/part-of=aim433-demo" 180 || true
wait_pods_gone "$NS_C" "aim433-demo/job=team-c-dev" 180 || true

kapply "${HERE}/team-c-rlhf.yaml"
wait_pods_running "$NS_C" "aim433-demo/job=team-c-rlhf" 2 300

banner "Team C: guarantee 2, running on 8"
run kubectl get workloads -n "$NS_C"
run kubectl get clusterqueue "${NS_C}-clusterqueue" -o jsonpath="{range .status.flavorsUsage[?(@.name=='${INSTANCE_TYPE}')].resources[?(@.name=='nvidia.com/gpu')]}GPU total={.total} borrowed={.borrowed}{'\n'}{end}"
show_hint \
  "Team C has a guarantee of 2 GPUs and runs on 8: 2 own plus 6 borrowed from Team A's idle guarantee." \
  "Next: ./phase-4-borrow-limit/run.sh"
