#!/usr/bin/env bash
# Shared helpers for the AIM433 demo scripts. Sourced by every phase script.
set -euo pipefail

_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../env.sh
source "${_LIB_DIR}/../env.sh"

# Only these variables are substituted in manifests, so any other "$" stays untouched.
_SUBST_VARS='${AWS_REGION} ${INSTANCE_TYPE} ${IMAGE} ${MODEL_BUCKET} ${MODEL_PREFIX}
${NS_A} ${NS_B} ${NS_C} ${LQ_A} ${LQ_B} ${LQ_C}
${POOL_LABEL} ${POOL_MULTI} ${POOL_SINGLE}
${HOLD_SECONDS} ${GPU_MEM_GB} ${BUSY_PCT} ${SWEEP_ID}'

: "${SWEEP_ID:=1}"
export SWEEP_ID

c_bold=$'\033[1m'; c_dim=$'\033[2m'; c_cyan=$'\033[36m'; c_yel=$'\033[33m'; c_red=$'\033[31m'; c_off=$'\033[0m'

banner() { printf '\n%s== %s ==%s\n' "${c_bold}${c_cyan}" "$*" "${c_off}"; }
info()   { printf '%s>> %s%s\n' "${c_dim}" "$*" "${c_off}"; }
warn()   { printf '%s!! %s%s\n' "${c_yel}" "$*" "${c_off}"; }
die()    { printf '%sxx %s%s\n' "${c_red}" "$*" "${c_off}" >&2; exit 1; }

# Show the command, then run it (so the audience sees exactly what was typed).
run() { printf '%s$ %s%s\n' "${c_bold}" "$*" "${c_off}"; "$@"; }

# render FILE -> manifest on stdout with demo variables substituted.
render() { envsubst "${_SUBST_VARS}" < "$1"; }

# kapply FILE [FILE...] -> render + kubectl apply.
kapply() {
  local f
  for f in "$@"; do
    printf '%s$ kubectl apply -f %s%s\n' "${c_bold}" "${f#"${DEMO_DIR}"/}" "${c_off}"
    render "$f" | kubectl apply -f -
  done
}

# wait_pods_running NS SELECTOR COUNT [TIMEOUT_S]
wait_pods_running() {
  local ns=$1 sel=$2 want=$3 timeout=${4:-600} t=0 n
  info "waiting for ${want} running pod(s) in ${ns} (${sel}) ..."
  while :; do
    n=$(kubectl get pods -n "$ns" -l "$sel" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
    [[ "$n" -ge "$want" ]] && { info "ok: ${n} running"; return 0; }
    (( t >= timeout )) && { warn "timeout after ${timeout}s (${n}/${want} running)"; return 1; }
    sleep 5; t=$((t + 5))
  done
}

# wait_pods_gone NS SELECTOR [TIMEOUT_S]
wait_pods_gone() {
  local ns=$1 sel=$2 timeout=${3:-300} t=0 n
  while :; do
    n=$(kubectl get pods -n "$ns" -l "$sel" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    [[ "$n" -eq 0 ]] && return 0
    (( t >= timeout )) && { warn "timeout: ${n} pod(s) still present in ${ns} (${sel})"; return 1; }
    sleep 3; t=$((t + 3))
  done
}

# Label selector of the pods behind an InferenceEndpointConfig (from its scale subresource).
iec_selector() { kubectl get inferenceendpointconfig "$2" -n "$1" -o jsonpath='{.status.selector}' 2>/dev/null || true; }

# wait_iec_ready NS NAME READY_REPLICAS [TIMEOUT_S]
wait_iec_ready() {
  local ns=$1 name=$2 want=$3 timeout=${4:-900} t=0 sel n state
  info "waiting for ${want} ready replica(s) of ${ns}/${name} ..."
  while :; do
    sel=$(iec_selector "$ns" "$name")
    state=$(kubectl get inferenceendpointconfig "$name" -n "$ns" -o jsonpath='{.status.state}' 2>/dev/null || true)
    n=0
    if [[ -n "$sel" ]]; then
      n=$(kubectl get pods -n "$ns" -l "$sel" -o json \
          | jq '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] | length')
    fi
    [[ "$n" -ge "$want" ]] && { info "ok: ${n} ready (state=${state:-?})"; return 0; }
    (( t >= timeout )) && { warn "timeout after ${timeout}s (${n}/${want} ready, state=${state:-?})"; return 1; }
    sleep 5; t=$((t + 5))
  done
}

# Print the "show the audience" block at the end of a phase.
show_hint() {
  printf '\n%sShow next:%s\n' "${c_bold}" "${c_off}"
  local l
  for l in "$@"; do printf '  %s\n' "$l"; done
}
