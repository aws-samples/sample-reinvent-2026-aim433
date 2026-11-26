#!/usr/bin/env bash
# Reset the demo. Only touches objects labelled app.kubernetes.io/part-of=aim433-demo.
#   ./cleanup.sh            delete demo jobs + inference endpoint (keeps setup: labels, ConfigMaps, S3, pre-pull)
#   ./cleanup.sh --all      also remove node pool labels, ConfigMaps, pre-pull DaemonSet and the S3 "model"
source "$(cd "$(dirname "$0")" && pwd)/../tools/lib.sh"
ALL=false; [[ "${1:-}" == "--all" ]] && ALL=true
SEL=app.kubernetes.io/part-of=aim433-demo

banner "Delete demo workloads"
for ns in "$NS_A" "$NS_B" "$NS_C"; do
  run kubectl delete hyperpodpytorchjobs -n "$ns" -l "$SEL" --ignore-not-found --wait=true
done
IEC_SEL=$(iec_selector "$NS_B" team-b-endpoint)   # capture before deletion; pods may not carry our labels
run kubectl delete inferenceendpointconfigs -n "$NS_B" -l "$SEL" --ignore-not-found --wait=true

info "waiting for demo pods to terminate ..."
for ns in "$NS_A" "$NS_B" "$NS_C"; do wait_pods_gone "$ns" "$SEL" 300 || true; done
if [[ -n "$IEC_SEL" ]]; then wait_pods_gone "$NS_B" "$IEC_SEL" 300 || true; fi

if $ALL; then
  banner "Remove setup artifacts"
  run kubectl delete daemonset aim433-image-prepull -n default --ignore-not-found
  for ns in "$NS_A" "$NS_B" "$NS_C"; do run kubectl delete configmap aim433-gpu-hold -n "$ns" --ignore-not-found; done
  for n in $(kubectl get nodes -l "${POOL_LABEL}" --no-headers -o custom-columns=N:.metadata.name); do
    run kubectl label node "$n" "${POOL_LABEL}-"
  done
  run aws s3 rm "s3://${MODEL_BUCKET}/${MODEL_PREFIX}/" --recursive --region "$AWS_REGION"
fi

banner "Remaining GPU workloads in team namespaces"
for ns in "$NS_A" "$NS_B" "$NS_C"; do run kubectl get workloads -n "$ns"; done
show_hint "Re-stage for the next run: ./phase-0-baseline/run.sh"
