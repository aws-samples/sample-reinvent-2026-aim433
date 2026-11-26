# AIM433 Task Governance demo: shared settings.
# Source this file before running any phase:  source demo-1/env.sh
# Every value can be overridden by exporting it before sourcing.

# --- AWS / cluster -----------------------------------------------------------
: "${AWS_REGION:=us-west-2}"
: "${HP_CLUSTER_NAME:=my-hyperpod-cluster}"           # SageMaker HyperPod cluster name
: "${INSTANCE_TYPE:=ml.g5.24xlarge}"                  # GPU pool governed by the quotas
: "${GPUS_PER_NODE:=4}"                               # ml.g5.24xlarge = 4 x A10G

# --- Container image (must contain python3, torch and hyperpodrun) -----------
# Must be in ECR in the same region. Replace the placeholder account ID and repository.
: "${IMAGE:=111122223333.dkr.ecr.us-west-2.amazonaws.com/hyperpod-pytorch:latest}"

# --- "Model" location for HyperPod Inference (S3, same region) ---------------
# setup.sh uploads common/gpu_hold.py here; the inference operator mounts it at /opt/ml/model.
: "${MODEL_BUCKET:=amzn-s3-demo-bucket}"
: "${MODEL_PREFIX:=aim433-demo/gpu-hold-model}"

# --- Team namespaces / queues (created by Task Governance) -------------------
: "${NS_A:=hyperpod-ns-team-a}"
: "${NS_B:=hyperpod-ns-team-b}"
: "${NS_C:=hyperpod-ns-team-c}"
: "${LQ_A:=${NS_A}-localqueue}"
: "${LQ_B:=${NS_B}-localqueue}"
: "${LQ_C:=${NS_C}-localqueue}"

# --- Demo-only node pools ----------------------------------------------------
# Quota is not placement. To keep the demo deterministic, setup.sh labels the 4 GPU
# nodes into two pools: 4-GPU pods (training, RLHF) go to "multi-gpu", 1-GPU pods
# (inference replicas, sweeps, dev jobs) go to "single-gpu".
: "${POOL_LABEL:=aim433-demo/pool}"
: "${POOL_MULTI:=multi-gpu}"
: "${POOL_SINGLE:=single-gpu}"

# --- Workload behaviour --------------------------------------------------------
: "${HOLD_SECONDS:=14400}"   # training-style jobs exit after this (4h covers rehearsal + session)
: "${GPU_MEM_GB:=4}"         # GPU memory each process allocates (visible in nvidia-smi / DCGM)
: "${BUSY_PCT:=20}"          # % of each second spent on matmuls, so dashboards show non-zero util

export AWS_REGION HP_CLUSTER_NAME INSTANCE_TYPE GPUS_PER_NODE IMAGE MODEL_BUCKET MODEL_PREFIX \
       NS_A NS_B NS_C LQ_A LQ_B LQ_C POOL_LABEL POOL_MULTI POOL_SINGLE \
       HOLD_SECONDS GPU_MEM_GB BUSY_PCT

DEMO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" && pwd)"
export DEMO_DIR
