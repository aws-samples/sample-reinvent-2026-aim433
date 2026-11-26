#!/usr/bin/env bash
# Read-only: print the Task Governance configuration the demo relies on, in two views:
#   1) the SageMaker API (what the console shows)   2) the Kueue objects it generates.
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"

CLUSTER_ARN=$(aws sagemaker describe-cluster --cluster-name "$HP_CLUSTER_NAME" --region "$AWS_REGION" --query ClusterArn --output text)
info "cluster: ${HP_CLUSTER_NAME} (${CLUSTER_ARN})"

banner "Cluster policy: priority classes + fair share (SageMaker API)"
SCHED_ID=$(aws sagemaker list-cluster-scheduler-configs --cluster-arn "$CLUSTER_ARN" --region "$AWS_REGION" \
  --query 'ClusterSchedulerConfigSummaries[0].ClusterSchedulerConfigId' --output text)
aws sagemaker describe-cluster-scheduler-config --cluster-scheduler-config-id "$SCHED_ID" --region "$AWS_REGION" \
  --query 'SchedulerConfig' --output json \
  | jq -r '"FairShare: \(.FairShare)   IdleResourceSharing: \(.IdleResourceSharing // "n/a")",
           (.PriorityClasses | sort_by(-.Weight)[] | "  \(.Weight)\t\(.Name)")'

banner "Compute allocations on ${INSTANCE_TYPE} (SageMaker API)"
printf '%-8s %-11s %-14s %-11s %-10s %-14s %s\n' TEAM GUARANTEED STRATEGY BORROW-MAX MAX-REACH PREEMPT-TEAM FAIR-SHARE-WEIGHT
for id in $(aws sagemaker list-compute-quotas --cluster-arn "$CLUSTER_ARN" --region "$AWS_REGION" \
              --query 'ComputeQuotaSummaries[].ComputeQuotaId' --output text); do
  aws sagemaker describe-compute-quota --compute-quota-id "$id" --region "$AWS_REGION" --output json \
  | jq -r --arg it "$INSTANCE_TYPE" '
      ([.ComputeQuotaConfig.ComputeQuotaResources[] | select(.InstanceType == $it) | .Accelerators][0] // 0) as $g
    | ([.ComputeQuotaConfig.ResourceSharingConfig.AbsoluteBorrowLimits[]? | select(.InstanceType == $it) | .Accelerators][0] // "pct") as $b
    | [.ComputeQuotaTarget.TeamName, $g, .ComputeQuotaConfig.ResourceSharingConfig.Strategy, $b,
       (if ($b|type) == "number" then $g + $b else "-" end),
       .ComputeQuotaConfig.PreemptTeamTasks, .ComputeQuotaTarget.FairShareWeight] | @tsv' \
  | awk -F'\t' '{printf "%-8s %-11s %-14s %-11s %-10s %-14s %s\n", $1,$2,$3,$4,$5,$6,$7}'
done | sort

banner "Kueue view: WorkloadPriorityClasses"
run kubectl get workloadpriorityclasses

banner "Kueue view: ClusterQueues (one per team, same cohort)"
kubectl get clusterqueues -o json | jq -r --arg it "$INSTANCE_TYPE" '
  ["CLUSTERQUEUE","COHORT","GPU-NOMINAL","GPU-BORROW-LIMIT","WEIGHT","RECLAIM","WITHIN-CQ"],
  (.items[] | select(.metadata.name | startswith("hyperpod-ns-"))
   | ([.spec.resourceGroups[].flavors[] | select(.name == $it) | .resources[] | select(.name == "nvidia.com/gpu")][0]) as $r
   | [.metadata.name, (.spec.cohortName // .spec.cohort // "-"), ($r.nominalQuota // "0"), ($r.borrowingLimit // "unlimited"),
      (.spec.fairSharing.weight // "1"), .spec.preemption.reclaimWithinCohort, .spec.preemption.withinClusterQueue])
  | @tsv' | column -t

banner "Kueue view: LocalQueues (what jobs reference via kueue.x-k8s.io/queue-name)"
run kubectl get localqueues -A
