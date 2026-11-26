#!/usr/bin/env bash
# Phase 2: Team B's traffic spike. Scale the inference endpoint 1 -> 6 replicas.
# Team B needs 5 more GPUs, only 2 are free: Kueue reclaims Team B's lent GPUs by
# preempting 3 of Team A's borrowed sweep trials. All 6 replicas are within Team B's guarantee.
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
REPLICAS=${1:-6}

banner "Phase 2: owner reclaims its guarantee"
# With inference operator v3.0 (add-on v1.0.1), changing spec.replicas on the
# InferenceEndpointConfig is accepted but NOT propagated: the operator reconciles
# ("Successfully updated Deployment") yet keeps the Deployment's current replica count,
# most likely because it treats replicas as owned by the autoscaler (an autoScalingSpec
# is defaulted on the CR). Inferred from behaviour, not documented.
# So: record the desired count on the CR (keeps any later reconcile consistent), then
# scale the Deployment the operator created. Each new pod becomes its own Kueue workload.
DEPLOY=$(kubectl get inferenceendpointconfig team-b-endpoint -n "$NS_B" \
  -o jsonpath='{.status.deploymentStatus.name}' 2>/dev/null || true)
DEPLOY=${DEPLOY:-team-b-endpoint}
run kubectl patch inferenceendpointconfig team-b-endpoint -n "$NS_B" --type merge -p "{\"spec\":{\"replicas\":${REPLICAS}}}"
run kubectl scale deployment/"$DEPLOY" -n "$NS_B" --replicas="$REPLICAS"

info "each new replica is its own Kueue workload (priority inference=100) ..."
sleep 5
run kubectl get workloads -n "$NS_B"

wait_iec_ready "$NS_B" team-b-endpoint "$REPLICAS" 600 || true

banner "Who got preempted?"
run kubectl get events -n "$NS_A" --field-selector reason=Preempted --sort-by=.lastTimestamp
run kubectl get workloads -n "$NS_A"
show_hint \
  "Evicted sweep trials are requeued (pending), not lost:  kubectl get hyperpodpytorchjobs -n ${NS_A}" \
  "Team B asked for GPUs within its own guarantee, so it got them back: 3 borrowed sweeps were preempted." \
  "Next: ./phase-3-lending/run.sh"
