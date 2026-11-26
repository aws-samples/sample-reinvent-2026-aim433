#!/usr/bin/env bash
# One-time preparation for the AIM433 Task Governance demo.
#   ./setup.sh           preflight checks + node pool labels + ConfigMaps + S3 "model" + image pre-pull
#   ./setup.sh --check   preflight checks only (no changes)
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK_ONLY=false; [[ "${1:-}" == "--check" ]] && CHECK_ONLY=true

# ---------------------------------------------------------------------------
banner "Preflight"
for b in kubectl aws jq envsubst python3; do command -v "$b" >/dev/null || die "missing tool: $b"; done
info "kube context: $(kubectl config current-context)"
kubectl get --raw /readyz >/dev/null || die "cannot reach the EKS API server"

for crd in hyperpodpytorchjobs.sagemaker.amazonaws.com \
           inferenceendpointconfigs.inference.sagemaker.aws.amazon.com \
           workloads.kueue.x-k8s.io clusterqueues.kueue.x-k8s.io; do
  kubectl get crd "$crd" -o name >/dev/null 2>&1 || die "CRD not installed: $crd"
done
info "CRDs: HyperPod training operator, HyperPod inference operator, Kueue ... ok"

for pc in inference-priority training-priority fine-tuning-priority experimentation-priority; do
  kubectl get workloadpriorityclass "$pc" -o name >/dev/null 2>&1 || die "missing WorkloadPriorityClass $pc (check the Task Governance cluster policy)"
done
info "priority classes ... ok"

for pair in "$NS_A:$LQ_A" "$NS_B:$LQ_B" "$NS_C:$LQ_C"; do
  kubectl get localqueue -n "${pair%%:*}" "${pair#*:}" -o name >/dev/null 2>&1 || die "missing LocalQueue ${pair#*:} in ${pair%%:*}"
done
info "team namespaces + local queues ... ok"

repo="${IMAGE#*/}"; repo="${repo%%:*}"; tag="${IMAGE##*:}"
aws ecr describe-images --region "$AWS_REGION" --repository-name "$repo" --image-ids imageTag="$tag" >/dev/null \
  || die "image not found in ECR: $IMAGE"
info "image ${repo}:${tag} ... ok"
aws s3api head-bucket --bucket "$MODEL_BUCKET" --region "$AWS_REGION" >/dev/null || die "cannot access bucket $MODEL_BUCKET"
info "bucket ${MODEL_BUCKET} ... ok"

# Command substitution (not process substitution) so a failed or timed-out kubectl call
# stops the script instead of silently producing a short list. Node names contain no
# spaces, so word splitting is safe. bash 3.2 compatible (no mapfile).
NODE_LIST=$(kubectl get nodes -l "node.kubernetes.io/instance-type=${INSTANCE_TYPE}" --request-timeout=120s \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}') \
  || die "kubectl get nodes failed (API unreachable or timed out); re-run setup.sh"
GPU_NODES=()
for n in $(printf '%s\n' "$NODE_LIST" | sort); do GPU_NODES+=("$n"); done
info "${#GPU_NODES[@]} ${INSTANCE_TYPE} node(s):"
for n in "${GPU_NODES[@]:-}"; do info "  - ${n}"; done
(( ${#GPU_NODES[@]} >= 4 )) || die "need 4 ${INSTANCE_TYPE} nodes (16 GPUs), found ${#GPU_NODES[@]}"
(( ${#GPU_NODES[@]} == 4 )) || warn "more than 4 nodes found: only 4 get a pool label, the demo math assumes 16 GPUs"

# Any GPU already held by non-demo pods breaks the 16-GPU story (e.g. a GPU Space).
for n in "${GPU_NODES[@]:0:4}"; do
  used=$(kubectl get pods -A --field-selector="spec.nodeName=${n},status.phase!=Succeeded,status.phase!=Failed" -o json \
    | jq '[.items[] | select(.metadata.labels["app.kubernetes.io/part-of"] != "aim433-demo")
           | [.spec.containers[].resources.requests["nvidia.com/gpu"] // "0" | tonumber] | add] | add // 0')
  [[ "$used" == "0" ]] && info "node $n: 0 GPUs used by non-demo pods" \
    || warn "node $n has ${used} GPU(s) used by non-demo pods; the demo needs all 16 free"
done

$CHECK_ONLY && { banner "Preflight passed (no changes made)"; exit 0; }

# ---------------------------------------------------------------------------
banner "Label node pools (${POOL_LABEL})"
# Quota decides admission; it does not pick nodes. Two labelled pools keep placement
# deterministic: 4-GPU pods use the multi-gpu pool, 1-GPU pods use the single-gpu pool.
for i in 0 1; do run kubectl label node "${GPU_NODES[$i]}" "${POOL_LABEL}=${POOL_MULTI}" --overwrite; done
for i in 2 3; do run kubectl label node "${GPU_NODES[$i]}" "${POOL_LABEL}=${POOL_SINGLE}" --overwrite; done

banner "Workload script ConfigMap (training jobs)"
for ns in "$NS_A" "$NS_B" "$NS_C"; do
  kubectl create configmap aim433-gpu-hold -n "$ns" --from-file=gpu_hold.py="${DEMO_DIR}/common/gpu_hold.py" \
    --dry-run=client -o yaml \
    | kubectl label --local -f - app.kubernetes.io/part-of=aim433-demo -o yaml \
    | kubectl apply -f -
done

banner "Inference 'model' artifact on S3"
run aws s3 cp "${DEMO_DIR}/common/gpu_hold.py" "s3://${MODEL_BUCKET}/${MODEL_PREFIX}/gpu_hold.py" --region "$AWS_REGION"
printf 'AIM433 demo model: gpu_hold.py serves /ping and /invocations and holds one GPU.\n' \
  | aws s3 cp - "s3://${MODEL_BUCKET}/${MODEL_PREFIX}/README.txt" --region "$AWS_REGION"

banner "Pre-pull the workload image on the GPU nodes"
kapply "${HERE}/prepull-daemonset.yaml"
info "image is ~13 GB compressed; first pull can take 5-10 minutes per node"
kubectl rollout status daemonset/aim433-image-prepull -n default --timeout=30m

banner "Setup complete"
run kubectl get nodes -l "node.kubernetes.io/instance-type=${INSTANCE_TYPE}" -L "${POOL_LABEL}"
show_hint "./00-setup/show-config.sh        # walk through quotas and priorities" \
          "python3 ./tools/tg_board.py --watch  # keep this open in a second terminal" \
          "./phase-0-baseline/run.sh           # pre-stage before the session"
