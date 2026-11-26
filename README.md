# AIM433: Maximize GPU utilization across training and inference on HyperPod

This repository contains the Task Governance demo from the AWS re:Invent 2026 chalk talk **AIM433**. The first part of this README summarizes the session. The second part explains how to run the demo on your own Amazon SageMaker HyperPod cluster.

- [Part 1: The session](#part-1-the-session)
- [Part 2: The demo](#part-2-the-demo)
  - [Scenario](#1-scenario)
  - [Repository layout](#2-repository-layout)
  - [Prerequisites](#3-prerequisites)
  - [Configure your environment](#4-configure-your-environment)
  - [Prepare the cluster](#5-prepare-the-cluster)
  - [Watch the results](#6-watch-the-results)
  - [Run the phases](#7-run-the-phases)
  - [Reset and cleanup](#8-reset-and-cleanup)
  - [Command cheat sheet](#9-command-cheat-sheet)
  - [Troubleshooting](#10-troubleshooting)

---

# Part 1: The session

| | |
| --- | --- |
| **Session code** | AIM433 (chalk talk, level 400) |
| **Title** | Maximize GPU utilization across training and inference on HyperPod |
| **Speakers** | [Giuseppe Angelo Porcelli](https://www.linkedin.com/in/giuporcelli/), Principal ML Specialist SA, AI Platforms<br>[Rama Thamman](https://www.linkedin.com/in/ramathamman/), Sr. Manager, AI Platforms |
| **Event** | AWS re:Invent 2026, Monday, Nov 30, 3:00 PM - 4:00 PM PST |

**Abstract.** SageMaker HyperPod can serve as a unified GPU pool for data processing, training, post-training, and inference, without re-platforming. Through whiteboarding and demos, the session covers how to raise GPU utilization across workloads and multiple teams on shared clusters using advanced scheduling. It also shows how SageMaker Studio gives AI practitioners a single place to iterate on generative AI development, with team isolation. The goal is to leave with practical patterns for running the full model lifecycle on resilient, shared infrastructure.

## Narrative

The talk follows a customer through three stages of growth. Each stage introduces a pain point that the next segment solves:

1. **One team, one workload, one cluster.** Simple, but expensive.
2. **Multiple teams and workload types on the cluster.** GPUs sit idle between jobs and utilization is low.
3. **A shared, governed platform.** GPUs move between training and inference based on demand, and utilization goes up.

The opening question is: *"How many of you have GPUs sitting idle right now while someone else in your company is waiting in a queue for GPUs?"* GPU clusters are expensive, yet utilization is often 30-40%. The usual causes are dedicated clusters per team, no sharing between training and inference, and no reclamation of idle capacity. The session's target is to raise utilization towards 80% on a single resilient platform.

## Segment 1: HyperPod as a unified GPU pool

A single team trains a foundation model on its own cluster. The GPUs are idle during data preparation, between training runs, and after training finishes, because data preparation, interactive development, and inference run on different infrastructure.

HyperPod on Amazon EKS combines Kubernetes orchestration with AI-specific capabilities, so one cluster can run the whole model lifecycle with shared storage between stages:

- **HyperPod training operator** for PyTorch distributed training jobs.
- **HyperPod inference operator** for model serving endpoints.
- **HyperPod Spaces** for interactive development and experimentation.
- **Ray on HyperPod** for running the generative AI lifecycle with Ray.
- **No re-platforming.** It's standard Kubernetes, so teams bring their existing containers, Helm charts, and PyTorch scripts, and can add open-source operators.

**Resilience** is what makes it safe to pack GPUs harder:

- The health monitoring agent reboots or replaces faulty nodes automatically.
- Deep health checks cover GPU, network, and storage, not only the node heartbeat.
- Training jobs restart automatically on healthy nodes and can resume from the last checkpoint.

**Two orchestrators.** HyperPod runs with either Slurm or Amazon EKS, with the same health checks, node replacement, and checkpoint-resume. Slurm fits large-scale, tightly coupled pretraining (HPC-style and gang scheduling, MPI) and is familiar to research teams. EKS fits post-training, inference, and interactive development, and provides the fine-grained governance covered next. Many customers also run pretraining on HyperPod EKS.

## Segment 2: Multi-team sharing and isolation

The organization grows to a training team, an alignment/RLHF team, and a product team running inference. Each wants its own cluster, but separate clusters cost more and add operational overhead. The answer is one cluster with per-team isolation:

```
Identity Center → Per-team Domains → Namespace isolation → Shared cluster
                                          |
                              RBAC + Access Entries scope
                              each team to their namespace
```

- IAM Identity Center federated with the corporate identity provider (for example Entra ID or Okta).
- One SageMaker domain per team, with a Studio experience tailored to that team.
- Network policies to isolate workloads at the network level.
- Two access paths, Studio and CLI, both scoped to the team namespace.
- Shared storage with POSIX isolation (for example `/fsx/TeamA`, `/fsx/TeamB`), with each pod's security context set to the team's POSIX identity.
- Cost and usage reporting with Kubecost.

## Segment 3: From sharing to efficiency with HyperPod Task Governance

Teams are isolated, but utilization is still low. The example uses a 16-GPU cluster shared by three teams whose peak needs add up to 26 GPUs. A static split (for example with Kubernetes `ResourceQuota`) sized for steady state plus the inference peak reaches about 55% utilization over a week.

That number looks better than reality, because utilization only counts GPUs that were busy, not work that couldn't run:

```
Demand for the week (GPU-days)                      92
  Served by the static split                        62
  Not served:
    Team A sweep     (4 GPUs × Mon–Wed, Sun)        16
    Team C RLHF run  (8 GPUs Thu–Fri, got 1)        14
Demand served                                       62 / 92 = 67%
```

A better metric multiplies the two:

```
                 GPU-days used     GPU-days served
Effective  =  ─────────────────  ×  ─────────────────
                GPU-days owned     GPU-days requested
```

The first factor penalizes idle GPUs and the second penalizes blocked work. The static split scores 55% × 67% ≈ **37%**, in line with the 30-40% from the opening.

**HyperPod Task Governance** is managed [Kueue](https://kueue.sigs.k8s.io/) for HyperPod. It adds:

- **Priority classes**, so pending tasks are admitted by priority.
- **Compute allocations per team**: a guaranteed quota (the floor a team always gets), a borrow limit (how much more it can take when others are idle), and preemption rules.
- **Fair share**, so that when teams compete for idle GPUs, a higher weight gets a larger share.

The live demo in [Part 2](#part-2-the-demo) shows these mechanisms on a 16-GPU cluster. With Task Governance, the same week plays out like this:

- **Mon–Wed:** Team B uses 1 of its 6 GPUs and Team C 1 of its 2, so 6 GPUs are lendable. Team A borrows 4 for its sweep.
- **Thu–Fri:** Team A's run has finished, so its 8 GPUs are lent. Team C's RLHF run takes 8 (2 own + 6 borrowed). Team B's spike stays inside its own 6.
- **Sat:** Team A starts its next run on its own 8 GPUs. Team C's RLHF run has already finished, so nothing is preempted.

**Takeaways from this segment:**

- You stop over-provisioning per team and over-subscribe the cluster safely, because governance decides which workload gets which GPU and when.
- Guarantee what must never be preempted, and borrow for everything else. Production inference shouldn't run on borrowed compute: anything above the guarantee is best effort, so size the guarantee from your SLA.
- Quota is not placement. Quota controls admission, and Kubernetes scheduling still decides where pods land. The demo uses node pools so that multi-GPU jobs always find free nodes. In production, consider bin-packing in the scheduler to avoid fragmentation.

## Segment 4: The practitioner experience with SageMaker Studio

Data scientists don't want to write YAML. SageMaker Studio sits on top of the governed platform:

1. Sign in to Studio through IAM Identity Center.
2. Land in a team-specific domain with a HyperPod-focused UI.
3. Launch a HyperPod Space (JupyterLab or Code Editor on a GPU node).
4. Space templates are configured by the platform team and scoped to the team namespace.

Studio and `kubectl` share the same namespace, quota, and RBAC. Researchers iterate without learning Kubernetes, and platform teams keep control.

## Key takeaways

1. **One cluster, full lifecycle.** Stop running separate clusters for training and inference. HyperPod unifies them, with resilience built in.
2. **Share safely with governance.** Namespaces and RBAC give isolation, and Task Governance gives utilization. Design principle: *guarantee what must never be preempted, borrow for everything else.*
3. **Meet practitioners where they are.** Studio for data scientists, `kubectl` for platform engineers, and the same governed platform underneath.

If your effective GPU utilization is below 50%, Task Governance can raise it without buying more GPUs.

**Further reading:**

- [SageMaker HyperPod task governance](https://docs.aws.amazon.com/sagemaker/latest/dg/sagemaker-hyperpod-eks-operate-console-ui-governance.html)
- [Amazon SageMaker HyperPod documentation](https://docs.aws.amazon.com/sagemaker/latest/dg/sagemaker-hyperpod.html)
- [Kueue documentation](https://kueue.sigs.k8s.io/docs/)

---

# Part 2: The demo

The demo runs the Segment 3 scenario on a HyperPod EKS cluster with 16 GPUs (4 nodes × 4 GPUs) shared by three teams. Each phase changes the cluster state within seconds and shows one Task Governance behavior: borrowing, reclaim, the borrow limit, and preemption.

All workloads are real HyperPod workloads that hold GPUs but do no useful work:

- **Training, sweeps, RLHF, and dev jobs** are `HyperPodPyTorchJob` objects (HyperPod training operator) launched with `hyperpodrun`.
- **Inference** is an `InferenceEndpointConfig` (HyperPod inference operator) that serves `GET /ping` and `POST /invocations` and holds one GPU per replica.
- Every process runs [`common/gpu_hold.py`](common/gpu_hold.py). It allocates 4 GB of GPU memory and runs matrix multiplications for 20% of each second, so `nvidia-smi` and Grafana/DCGM dashboards show real activity.

## 1. Scenario

### Task Governance configuration

| Team | Namespace | Guaranteed GPUs | Borrow limit | Max reachable | Fair-share weight | Preempt within team |
| --- | --- | --- | --- | --- | --- | --- |
| Team A (training) | `hyperpod-ns-team-a` | 8 | 4 | 12 | 50 | LowerPriority |
| Team B (inference) | `hyperpod-ns-team-b` | 6 | 2 | 8 | 100 | LowerPriority |
| Team C (RLHF) | `hyperpod-ns-team-c` | 2 | 6 | 8 | 50 | LowerPriority |

Priority classes: `inference` 100, `training` 75, `fine-tuning` 50, `experimentation` 10. Fair share is enabled. Section [4.2](#42-create-the-task-governance-configuration) shows how to create this configuration.

### Expected state per phase

| Phase | Action | Team A | Team B | Team C | Cluster |
| --- | --- | --- | --- | --- | --- |
| 0 Baseline | Pre-staged workloads | 8 own (training) | 1 (1 replica) | 1 (dev) | **10/16** |
| 1 Borrowing | A submits 4 × 1-GPU sweeps | 12 = 8 own + 4 borrowed | 1 | 1 | **14/16** |
| 2 Reclaim | B scales 1 → 6 replicas | 9 = 8 + 1 borrowed, 3 sweeps requeued | 6 | 1 | **16/16** |
| 3 Lending | A finishes, C pauses dev, C submits 8-GPU RLHF | 0 | 6 | 8 = 2 own + 6 borrowed | **14/16** |
| 4 Borrow limit | C submits a 1-GPU dev job | 0 | 6 | 8, plus 1 **pending** | **14/16** (2 free) |
| 5 Lender returns | A submits a new 8-GPU run | 8 own | 6 (untouched) | 1 (dev admitted), RLHF requeued | **15/16** |

### Node placement

Quota decides admission. It doesn't choose nodes. To make placement deterministic, `setup.sh` labels the 4 GPU nodes into two pools with the label `aim433-demo/pool`:

| Pool | Nodes | Who runs there |
| --- | --- | --- |
| `multi-gpu` | 2 nodes (8 GPUs) | 4-GPU pods: Team A training, Team C RLHF |
| `single-gpu` | 2 nodes (8 GPUs) | 1-GPU pods: Team B replicas, Team A sweeps, Team C dev jobs |

Without the pools, the scheduler could spread 1-GPU pods across all four nodes. An 8-GPU job (2 × 4 GPUs) could then pass the quota check but find no two fully free nodes to run on.

## 2. Repository layout

```
.
├── README.md                      this file
├── env.sh                         all settings (region, cluster, image, bucket, namespaces, pools)
├── common/gpu_hold.py             the workload: "train" mode (hyperpodrun) and "serve" mode (HTTP)
├── tools/
│   ├── lib.sh                     helpers: render/apply manifests, wait for pods/replicas
│   └── tg_board.py                live terminal board (read-only)
├── 00-setup/
│   ├── setup.sh                   preflight checks, node pool labels, ConfigMaps, S3 "model", image pre-pull
│   ├── show-config.sh             read-only: priorities, quotas, Kueue ClusterQueues/LocalQueues
│   └── prepull-daemonset.yaml
├── phase-0-baseline/              team-a-training.yaml, team-b-inference.yaml, team-c-dev.yaml, run.sh
├── phase-1-borrowing/             team-a-sweep.yaml (rendered 4×), run.sh
├── phase-2-reclaim/               run.sh (kubectl patch + scale)
├── phase-3-lending/               team-c-rlhf.yaml, run.sh
├── phase-4-borrow-limit/          team-c-dev-2.yaml, run.sh
├── phase-5-lender-returns/        team-a-training-run2.yaml, run.sh
└── 99-cleanup/cleanup.sh
```

Run every script from the repository root, for example `./phase-1-borrowing/run.sh`. Each `run.sh` prints each command before running it, waits until the expected pods are running, prints the Kueue state, and ends with a **Show next** block with the talking point and the next command.

Manifests use `${VAR}` placeholders from `env.sh`, and the scripts render them with `envsubst`. To apply a manifest by hand:

```bash
source env.sh
envsubst < phase-0-baseline/team-a-training.yaml | kubectl apply -f -
```

## 3. Prerequisites

| Item | Requirement |
| --- | --- |
| Cluster | A SageMaker HyperPod cluster orchestrated by Amazon EKS |
| GPU pool | 4 nodes with 4 GPUs each (16 GPUs), all of the same instance type. The demo was built on `ml.g5.24xlarge` (4 × NVIDIA A10G). The phase math assumes exactly 16 GPUs. |
| Add-ons | HyperPod Task Governance, HyperPod training operator, HyperPod inference operator, Mountpoint for Amazon S3 CSI driver (used by the inference operator) |
| Container image | An image in Amazon ECR, in the same Region, that contains `python3`, `torch` with CUDA, and `hyperpodrun` (installed with the `hyperpod-elastic-agent` Python package). A HyperPod PyTorch training image works. |
| S3 bucket | A bucket in the same Region for the inference "model" (`gpu_hold.py`). The inference operator's IAM role must be able to read it. |
| Local tools | `kubectl`, AWS CLI v2, `jq`, `envsubst` (from `gettext`), `python3`. The scripts work with the default macOS bash 3.2. |
| Permissions | A kubeconfig and AWS credentials that can create objects in the three team namespaces, label nodes, create a DaemonSet in `default`, write to the S3 bucket, and read the ECR image |

**Free GPUs.** The demo needs all 16 GPUs in the pool to be free. Stop any other GPU job or Space running on those nodes. `setup.sh --check` warns if it finds non-demo pods holding GPUs on the pool nodes.

## 4. Configure your environment

### 4.1 Set the variables

All settings live in [`env.sh`](env.sh). The cluster name, image, and bucket defaults are placeholders, so override them. Export the values before running any script (every script sources `env.sh`, which only sets a variable if it isn't already set):

```bash
export AWS_REGION=us-west-2
export HP_CLUSTER_NAME=<your-hyperpod-cluster-name>
export INSTANCE_TYPE=ml.g5.24xlarge          # your 4-GPU instance type
export IMAGE=<account>.dkr.ecr.<region>.amazonaws.com/<repo>:<tag>
export MODEL_BUCKET=<your-bucket>
```

Other variables you can change:

| Variable | Default | Purpose |
| --- | --- | --- |
| `MODEL_PREFIX` | `aim433-demo/gpu-hold-model` | S3 prefix for the inference "model" |
| `NS_A`, `NS_B`, `NS_C` | `hyperpod-ns-team-a/b/c` | Team namespaces created by Task Governance |
| `LQ_A`, `LQ_B`, `LQ_C` | `<namespace>-localqueue` | Kueue LocalQueue per team |
| `POOL_LABEL` | `aim433-demo/pool` | Node label used for the two pools |
| `HOLD_SECONDS` | `14400` (4 hours) | How long training-style jobs run before exiting |
| `GPU_MEM_GB` | `4` | GPU memory each process allocates |
| `BUSY_PCT` | `20` | Share of each second spent on matrix multiplications |

Point `kubectl` at the cluster's EKS control plane:

```bash
EKS_ARN=$(aws sagemaker describe-cluster --cluster-name "$HP_CLUSTER_NAME" --region "$AWS_REGION" \
  --query 'Orchestrator.Eks.ClusterArn' --output text)
aws eks update-kubeconfig --name "${EKS_ARN##*/}" --region "$AWS_REGION"
```

### 4.2 Create the Task Governance configuration

The scripts expect the cluster policy and the three team compute allocations from [section 1](#task-governance-configuration). You can create them in the SageMaker AI console (**HyperPod clusters → your cluster → Policies**) or with the AWS CLI.

**Cluster policy** (priority classes and fair share). Task Governance creates a Kueue `WorkloadPriorityClass` named `<name>-priority` for each class, and the manifests reference those names.

```bash
CLUSTER_ARN=$(aws sagemaker describe-cluster --cluster-name "$HP_CLUSTER_NAME" --region "$AWS_REGION" \
  --query ClusterArn --output text)

aws sagemaker create-cluster-scheduler-config --region "$AWS_REGION" \
  --name aim433-cluster-policy \
  --cluster-arn "$CLUSTER_ARN" \
  --scheduler-config '{
    "PriorityClasses": [
      {"Name": "inference",       "Weight": 100},
      {"Name": "training",        "Weight": 75},
      {"Name": "fine-tuning",     "Weight": 50},
      {"Name": "experimentation", "Weight": 10}
    ],
    "FairShare": "Enabled"
  }'
```

**Compute allocations** (one per team). Each allocation creates the namespace `hyperpod-ns-<team>` and its LocalQueue.

```bash
create_quota() {  # team guaranteed borrow_limit fair_share_weight
  aws sagemaker create-compute-quota --region "$AWS_REGION" \
    --name "$1-hyperpod" \
    --cluster-arn "$CLUSTER_ARN" \
    --compute-quota-config "{
      \"ComputeQuotaResources\": [{\"InstanceType\": \"$INSTANCE_TYPE\", \"Accelerators\": $2}],
      \"ResourceSharingConfig\": {
        \"Strategy\": \"LendAndBorrow\",
        \"AbsoluteBorrowLimits\": [{\"InstanceType\": \"$INSTANCE_TYPE\", \"Accelerators\": $3}]
      },
      \"PreemptTeamTasks\": \"LowerPriority\"
    }" \
    --compute-quota-target "{\"TeamName\": \"$1\", \"FairShareWeight\": $4}" \
    --activation-state Enabled
}

create_quota team-a 8 4 50
create_quota team-b 6 2 100
create_quota team-c 2 6 50
```

Check the result, in both the SageMaker API view and the Kueue objects it generates:

```bash
./00-setup/show-config.sh
```

## 5. Prepare the cluster

Run the preflight check first. It makes no changes:

```bash
./00-setup/setup.sh --check
```

It checks the local tools, API server access, the HyperPod and Kueue CRDs, the priority classes, the team LocalQueues, the ECR image, the S3 bucket, the number of GPU nodes, and whether any non-demo pod holds a GPU on those nodes.

Then run the setup, ideally at least an hour before you want to run the demo:

```bash
./00-setup/setup.sh
```

The setup makes these changes:

1. Labels the 4 GPU nodes. The first two (sorted by name) get `aim433-demo/pool=multi-gpu`, and the other two get `single-gpu`.
2. Creates the ConfigMap `aim433-gpu-hold` (containing `gpu_hold.py`) in each team namespace. The training jobs mount it at `/aim433`.
3. Uploads `gpu_hold.py` to `s3://$MODEL_BUCKET/$MODEL_PREFIX/`. The inference operator mounts it at `/opt/ml/model`.
4. Starts the DaemonSet `default/aim433-image-prepull`, which pulls the image on every GPU node so pods start in seconds during the demo. A large image can take 5-10 minutes per node the first time. Leave the DaemonSet running so the image stays cached.

Do one full run (phases 0-5, then cleanup) to warm everything up and confirm that each phase matches the [expected state](#expected-state-per-phase).

### Stage the baseline

Start Phase 0 about 30 minutes before you present:

```bash
./99-cleanup/cleanup.sh          # if anything is left over from a previous run
./phase-0-baseline/run.sh        # 10/16 GPUs in use
```

The inference endpoint takes the longest, a few minutes, because the operator also provisions a load balancer and TLS certificate. Training-style jobs exit after `HOLD_SECONDS` (default 4 hours). If you stage earlier than that, raise the value.

Before you start, confirm that:

- [ ] The board shows 10/16, with Team A 8, Team B 1, and Team C 1, all admitted.
- [ ] No workloads are pending in the three team namespaces.
- [ ] The SageMaker AI console is open on the cluster, if you want to show the managed view.

## 6. Watch the results

Use two terminals and, optionally, the console:

| Window | What runs there | Why |
| --- | --- | --- |
| **Terminal 1: board** | `python3 tools/tg_board.py --watch` | Live view per team: guarantee, in use, borrowed, idle guarantee, pending; a GPU-to-node map; workloads with priority and pending reason; recent preemptions |
| **Terminal 2: driver** | `./phase-N-.../run.sh` and the "Show" commands below | Runs each phase |
| **Browser: SageMaker AI console** | HyperPod cluster → **Tasks** and **Policies** tabs | The managed view of the same state |

Board legend: `■` own guarantee, `▲` borrowed, `□` idle guarantee (lendable). In the node map, a letter shows which team holds each GPU, a lowercase letter means the pod is terminating, and `·` is a free GPU.

```bash
python3 tools/tg_board.py --watch        # refresh every 3 s
python3 tools/tg_board.py --watch 2      # faster refresh
python3 tools/tg_board.py                # print once
python3 tools/tg_board.py --all          # also show finished and CPU-only workloads (e.g. Spaces)
```

If you'd rather use raw Kubernetes views, run these in another terminal:

```bash
kubectl get workloads -A -w | grep -E 'team-(a|b|c)'          # admissions and evictions as they happen
watch -n2 'kubectl get clusterqueues'                          # pending workloads per team
kubectl get events -A --field-selector reason=Preempted -w    # preemptions only
```

The HyperPod Task Governance dashboards in Grafana show the same information, if you have them set up.

### Console walkthrough

In the SageMaker AI console, open **HyperPod clusters → your cluster**:

1. **Overview / Instance groups:** the GPU instance group with 4 instances × 4 GPUs = 16 GPUs, and Task Governance enabled.
2. **Policies → Cluster policy:** the priority classes (inference 100, training 75, fine-tuning 50, experimentation 10) and fair share enabled.
3. **Policies → Compute allocations:** `team-a-hyperpod`, `team-b-hyperpod`, and `team-c-hyperpod`, with guaranteed accelerators, the Lend and Borrow strategy, the absolute borrow limit, preemption within the team, and the fair-share weight.
4. **Tasks:** keep this tab open during the phases. It lists tasks per namespace with status and priority.

## 7. Run the phases

### Phase 0: baseline

**Run:** `./phase-0-baseline/run.sh`

| Workload | Kind | GPUs | Priority | Pool |
| --- | --- | --- | --- | --- |
| `team-a-training` | HyperPodPyTorchJob, 2 × 4 GPUs | 8 | `training-priority` | multi-gpu |
| `team-b-endpoint` | InferenceEndpointConfig, 1 replica | 1 | `inference-priority` | single-gpu |
| `team-c-dev` | HyperPodPyTorchJob, 1 × 1 GPU | 1 | `fine-tuning-priority` | single-gpu |

Every workload joins Task Governance through two labels:

```yaml
labels:
  kueue.x-k8s.io/queue-name: hyperpod-ns-team-a-localqueue   # which team's quota
  kueue.x-k8s.io/priority-class: training-priority           # which priority
```

**Show:**

```bash
kubectl get hyperpodpytorchjobs -n hyperpod-ns-team-a
kubectl get inferenceendpointconfig team-b-endpoint -n hyperpod-ns-team-b
kubectl get workloads -n hyperpod-ns-team-a
```

**Board:** 10/16. Team B shows 5 idle-guarantee GPUs (`□`) and Team C shows 1.

**Takeaway:** 6 GPUs are idle, 5 in Team B's guarantee and 1 in Team C's. With a static split they would stay idle.

### Phase 1: borrowing

**Run:** `./phase-1-borrowing/run.sh`

This submits `team-a-sweep-1` through `team-a-sweep-4` (1 GPU each, `experimentation-priority`).

**What happens:** Team A's 8-GPU guarantee is fully used by training. The sweeps fit within Team A's borrow limit of 4, and the cohort has 6 unused GPUs, so Kueue admits all four as borrowed workloads.

**Show:**

```bash
kubectl get workloads -n hyperpod-ns-team-a
kubectl get clusterqueue hyperpod-ns-team-a-clusterqueue \
  -o jsonpath="{.status.flavorsUsage[?(@.name=='ml.g5.24xlarge')].resources[?(@.name=='nvidia.com/gpu')]}"
# -> {"borrowed":"4","name":"nvidia.com/gpu","total":"12"}
```

Replace `ml.g5.24xlarge` with your `INSTANCE_TYPE` if it differs.

**Board:** Team A `■■■■■■■■▲▲▲▲`, in use 12, borrowed 4. The cluster is at 14/16. The console Tasks tab shows the four sweeps running in `hyperpod-ns-team-a`.

**Takeaway:** Team A's sweeps run on idle GPUs from Team B's guarantee, admitted automatically as borrowed capacity.

### Phase 2: the owner reclaims its guarantee

**Run:** `./phase-2-reclaim/run.sh`. You can pass the replica count, for example `./phase-2-reclaim/run.sh 6`.

The script runs two commands:

```bash
kubectl patch inferenceendpointconfig team-b-endpoint -n hyperpod-ns-team-b --type merge -p '{"spec":{"replicas":6}}'
kubectl scale deployment/team-b-endpoint -n hyperpod-ns-team-b --replicas=6
```

**What happens:** Each inference replica is its own Kueue workload with priority 100. Team B needs 5 more GPUs, all within its guarantee of 6. Two are free. For the other 3, Kueue reclaims Team B's lent capacity by preempting 3 of Team A's borrowed sweeps. Team A's training isn't touched because it runs on Team A's own guarantee.

**Show:**

```bash
kubectl get pods -n hyperpod-ns-team-b -w                       # new replicas: SchedulingGated -> Running
kubectl get events -n hyperpod-ns-team-a --field-selector reason=Preempted
kubectl get workloads -n hyperpod-ns-team-a                      # 3 sweeps no longer admitted
kubectl get hyperpodpytorchjobs -n hyperpod-ns-team-a            # the jobs still exist: requeued, not lost
```

To show the endpoint is a real service, call it. The response says which replica answered:

```bash
POD=$(kubectl get pods -n hyperpod-ns-team-b -l "$(kubectl get inferenceendpointconfig team-b-endpoint -n hyperpod-ns-team-b -o jsonpath='{.status.selector}')" -o name | head -1)
kubectl exec -n hyperpod-ns-team-b "$POD" -- curl -s -X POST localhost:8080/invocations -d '{"inputs":"hello"}'
```

**Board:** Team B `■■■■■■`, Team A at 9 (1 borrowed), and 3 sweeps marked **Requeued** with a "reclamation within the cohort" reason. The cluster is at 16/16.

**Takeaway:** Team B asked for GPUs within its own guarantee, so it got them back, and borrowed work yielded.

### Phase 3: lending after training ends

**Run:** `./phase-3-lending/run.sh`

The script runs these steps in this order:

```bash
kubectl delete hyperpodpytorchjobs -n hyperpod-ns-team-a -l aim433-demo/role=sweep   # all sweeps, including the requeued ones
kubectl delete hyperpodpytorchjob team-a-training -n hyperpod-ns-team-a              # the run "finished"
kubectl delete hyperpodpytorchjob team-c-dev -n hyperpod-ns-team-c                   # Team C pauses its dev job
envsubst < phase-3-lending/team-c-rlhf.yaml | kubectl apply -f -                      # 8-GPU RLHF, fine-tuning priority
```

> **Order matters.** If you delete training first, Kueue re-admits the requeued sweeps on Team A's freed guarantee before Team C can use it.

**What happens:** Team C's RLHF job asks for 8 GPUs: 2 own plus 6 borrowed, exactly Team C's maximum. The 2 multi-gpu nodes are now empty, so both 4-GPU pods start.

**Show:**

```bash
kubectl get workloads -n hyperpod-ns-team-c
kubectl get clusterqueue hyperpod-ns-team-c-clusterqueue \
  -o jsonpath="{.status.flavorsUsage[?(@.name=='ml.g5.24xlarge')].resources[?(@.name=='nvidia.com/gpu')]}"
# -> borrowed 6, total 8
kubectl logs -n hyperpod-ns-team-c -l aim433-demo/job=team-c-rlhf --tail=3 --prefix
```

**Board:** Team C `■■▲▲▲▲▲▲`, Team A at 0 with 8 idle-guarantee GPUs (`□`). The cluster is at 14/16.

**Takeaway:** Team C has a guarantee of 2 GPUs and runs on 8: 2 own plus 6 borrowed from Team A's idle guarantee.

### Phase 4: queued at the borrow limit

**Run:** `./phase-4-borrow-limit/run.sh`

This submits `team-c-dev-2` (1 GPU, `fine-tuning-priority`).

**What happens:** 2 GPUs are free on the single-gpu nodes, but Team C is already at 8 (2 + 6). Kueue won't admit the job. It also won't preempt Team C's own RLHF run, because the dev job has the same priority, not a higher one.

**Show the pending reason:**

```bash
kubectl get workloads -n hyperpod-ns-team-c
kubectl get localqueue -n hyperpod-ns-team-c                 # PENDING WORKLOADS = 1
WL=$(kubectl get workloads -n hyperpod-ns-team-c -o json | jq -r '.items[] | select(.metadata.ownerReferences[0].name=="team-c-dev-2") | .metadata.name')
kubectl describe workload "$WL" -n hyperpod-ns-team-c        # look for "borrowing limit ... exceeded"
kubectl get pods -n hyperpod-ns-team-c -l aim433-demo/job=team-c-dev-2   # no pods yet, or SchedulingGated
```

**Board:** `team-c-dev-2` is **Pending** with *"borrowing limit for nvidia.com/gpu in flavor ml.g5.24xlarge exceeded"*. The node map shows 2 free GPUs (`·`). The console Tasks tab shows the task as Pending.

**Takeaway:** The dev job stays pending although 2 GPUs are free, because Team C is at its borrow limit. The limit stops one team from taking over the cluster.

### Phase 5: the lender comes back

**Run:** `./phase-5-lender-returns/run.sh`

This submits `team-a-training-run2` (2 × 4 GPUs, `training-priority`).

**What happens:**

1. Team A asks for 8 GPUs, all within its guarantee. Only 2 are free.
2. Kueue reclaims the GPUs Team A lent out. Team C is the only team borrowing, so its RLHF workload (8 GPUs, 6 borrowed) is preempted. Team B's 6 replicas aren't touched because they all run within Team B's guarantee.
3. The RLHF pods terminate, the 2 multi-gpu nodes free up, and Team A's training starts.
4. Team C is now at 0, under its guarantee, so the pending `team-c-dev-2` from Phase 4 is admitted on the 2 free single-gpu GPUs.
5. The RLHF job goes back to the queue. It stays pending, because readmitting it would need 6 borrowed GPUs and none are free.

> The team ClusterQueues use `queueingStrategy: BestEffortFIFO`. That is why `team-c-dev-2` can be admitted ahead of the older RLHF workload: when the workload at the head of the queue doesn't fit, Kueue tries the next one. With `StrictFIFO`, the RLHF job would block the queue and `team-c-dev-2` would stay pending.

**Show:**

```bash
kubectl get events -n hyperpod-ns-team-c --field-selector reason=Preempted
kubectl get workloads -n hyperpod-ns-team-a
kubectl get workloads -n hyperpod-ns-team-c          # dev-2 admitted, rlhf not admitted
kubectl get hyperpodpytorchjobs -n hyperpod-ns-team-c
kubectl get pods -n hyperpod-ns-team-b               # still 6/6 Running, same pod ages as Phase 2
```

**Board:** Team A 8 own, Team B 6 own, Team C 1 own, for 15/16 with no borrowing. RLHF shows **Requeued**, and the preemption list shows `team-c-rlhf`.

**Takeaway:** Team C's RLHF job is requeued and restarts when capacity frees up. Jobs on borrowed GPUs can be preempted, so they should checkpoint often to resume where they left off.

> `gpu_hold.py` doesn't write checkpoints, so in this demo a requeued job restarts from step 0. Real jobs should resume from their last checkpoint.

## 8. Reset and cleanup

```bash
./99-cleanup/cleanup.sh          # delete every demo job and the endpoint; keep the setup for the next run
./phase-0-baseline/run.sh        # stage the baseline again
./99-cleanup/cleanup.sh --all    # when you're done: also remove node labels, ConfigMaps, the pre-pull DaemonSet, and the S3 prefix
```

Cleanup only deletes objects labelled `app.kubernetes.io/part-of=aim433-demo`. It doesn't touch Spaces, quotas, or other workloads. If you created the Task Governance configuration only for this demo, delete it separately in the console or with `aws sagemaker delete-compute-quota` and `aws sagemaker delete-cluster-scheduler-config`.

## 9. Command cheat sheet

```bash
# Quotas and usage per team
kubectl get clusterqueues
kubectl get clusterqueue hyperpod-ns-team-a-clusterqueue -o json | jq '.status.flavorsUsage[] | select(.name=="ml.g5.24xlarge")'
kubectl get localqueues -A

# Workloads (one per HyperPodPyTorchJob, one per inference pod)
kubectl get workloads -n hyperpod-ns-team-a
kubectl describe workload <name> -n <ns>             # admission and preemption history
kubectl get workloads -A -w | grep team-

# HyperPod objects
kubectl get hyperpodpytorchjobs -A
kubectl describe hyperpodpytorchjob team-a-training -n hyperpod-ns-team-a
kubectl get inferenceendpointconfig -n hyperpod-ns-team-b
kubectl describe inferenceendpointconfig team-b-endpoint -n hyperpod-ns-team-b

# Preemptions
kubectl get events -A --field-selector reason=Preempted --sort-by=.lastTimestamp

# Where the GPUs are
kubectl get nodes -l node.kubernetes.io/instance-type=ml.g5.24xlarge -L aim433-demo/pool
kubectl get pods -n hyperpod-ns-team-a -o wide

# Workload logs
kubectl logs -n hyperpod-ns-team-a -l aim433-demo/job=team-a-training --tail=5 --prefix
kubectl exec -n hyperpod-ns-team-a <pod> -- nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv

# SageMaker API view
aws sagemaker list-compute-quotas --cluster-arn <arn> --region "$AWS_REGION"
aws sagemaker describe-compute-quota --compute-quota-id <id> --region "$AWS_REGION"
```

## 10. Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `setup.sh --check` reports a missing `WorkloadPriorityClass` or LocalQueue | The Task Governance cluster policy or compute allocations don't exist or use other names | Create them as in [section 4.2](#42-create-the-task-governance-configuration), or set `NS_*` and `LQ_*` to match your names |
| Workload admitted, but pod stuck `Pending` ("Insufficient nvidia.com/gpu") | A non-demo pod holds a GPU, or pods from the previous phase are still terminating | Run `./00-setup/setup.sh --check`, wait about 15 s for terminations, then check `kubectl get pods -A -o wide \| grep <node>` |
| Workload not admitted and no reason shown | Wrong `queue-name` label, or the LocalQueue is missing in that namespace | Run `kubectl get localqueue -n <ns>` and compare it with the manifest label |
| Pod in `ContainerCreating` for minutes | Image not cached on that node | Check the pre-pull DaemonSet: `kubectl rollout status ds/aim433-image-prepull -n default` |
| Inference endpoint stuck in `DeploymentInProgress` | S3 mount, load balancer, or certificate still provisioning, or the model prefix is missing | Run `kubectl describe inferenceendpointconfig team-b-endpoint -n hyperpod-ns-team-b`, then `aws s3 ls s3://$MODEL_BUCKET/$MODEL_PREFIX/` |
| Phase 2 evicted fewer or more than 3 sweeps | The Phase 1 state wasn't exactly 14/16 | Reset and stage again. The phase math assumes the exact state in each phase table. |
| Phase 3: a sweep comes back after training is deleted | Training was deleted before the sweeps | Delete the sweeps (`-l aim433-demo/role=sweep`) and run Phase 3 again |
| Phase 5: Team A training gets only 1 of 2 pods running | RLHF pods are still terminating | Wait about 15 s (`terminationGracePeriodSeconds: 15`) |
| Board shows "kubectl calls are failing or slow" | API server unreachable, expired credentials, or VPN | Refresh credentials, or use the console Tasks tab |

If you present this demo live, record one full run of the board terminal and take screenshots of the console Tasks tab at Phases 1, 2, 4, and 5 as a backup.
