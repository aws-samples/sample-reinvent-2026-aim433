#!/usr/bin/env python3
"""AIM433 Task Governance board: one terminal view of quotas, borrowing, queue state and
GPU placement for the three demo teams. Read-only (only `kubectl get`).

  python3 tools/tg_board.py              # print once
  python3 tools/tg_board.py --watch      # refresh every 3s (Ctrl-C to quit)
  python3 tools/tg_board.py --watch 5 --all

Reads the same variables as env.sh (NS_A/NS_B/NS_C, INSTANCE_TYPE, POOL_LABEL, GPUS_PER_NODE).
"""
import argparse
import json
import os
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

NS = [os.environ.get("NS_A", "hyperpod-ns-team-a"),
      os.environ.get("NS_B", "hyperpod-ns-team-b"),
      os.environ.get("NS_C", "hyperpod-ns-team-c")]
INSTANCE_TYPE = os.environ.get("INSTANCE_TYPE", "ml.g5.24xlarge")
POOL_LABEL = os.environ.get("POOL_LABEL", "aim433-demo/pool")
GPUS_PER_NODE = int(os.environ.get("GPUS_PER_NODE", "4"))
GPU = "nvidia.com/gpu"

# letter, ANSI SGR color: A blue, B orange (256-color 208), C green
TEAM = {NS[0]: ("A", "34"), NS[1]: ("B", "38;5;208"), NS[2]: ("C", "32")}
USE_COLOR = sys.stdout.isatty()
_node_cache = {"t": 0.0, "nodes": []}


def c(text, code):
    return f"\033[{code}m{text}\033[0m" if USE_COLOR else str(text)


def bold(t):
    return c(t, "1")


def dim(t):
    return c(t, "2")


def kubectl_json(*args):
    try:
        out = subprocess.run(["kubectl", *args, "-o", "json", "--request-timeout=20s"],
                             capture_output=True, text=True, timeout=30, check=True).stdout
        return json.loads(out)
    except Exception:
        return {"items": [], "_error": True}


def nodes():
    """[(name, pool)] for the governed instance type. Uses table output (small payload), cached 30s."""
    if time.time() - _node_cache["t"] < 30 and _node_cache["nodes"]:
        return _node_cache["nodes"]
    try:
        out = subprocess.run(["kubectl", "get", "nodes", "-l", f"node.kubernetes.io/instance-type={INSTANCE_TYPE}",
                              "-L", POOL_LABEL, "--no-headers", "--request-timeout=20s"],
                             capture_output=True, text=True, timeout=30, check=True).stdout
        res = []
        for line in out.splitlines():
            f = line.split()
            if f:
                res.append((f[0], f[5] if len(f) > 5 else "-"))
        # multi-gpu pool first, then single-gpu, then unlabelled
        order = {os.environ.get("POOL_MULTI", "multi-gpu"): 0, os.environ.get("POOL_SINGLE", "single-gpu"): 1}
        res.sort(key=lambda x: (order.get(x[1], 2), x[0]))
        _node_cache.update(t=time.time(), nodes=res)
    except Exception:
        pass
    return _node_cache["nodes"]


def qty(v):
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return 0


def pod_gpus(spec):
    return sum(qty(ct.get("resources", {}).get("requests", {}).get(GPU, 0)) for ct in spec.get("containers", []))


def cq_gpu(cq):
    spec = {"nominal": 0, "limit": None}
    for rg in cq.get("spec", {}).get("resourceGroups", []):
        for fl in rg.get("flavors", []):
            if fl["name"] == INSTANCE_TYPE:
                for r in fl.get("resources", []):
                    if r["name"] == GPU:
                        spec["nominal"] = qty(r.get("nominalQuota"))
                        spec["limit"] = qty(r["borrowingLimit"]) if "borrowingLimit" in r else None
    used = borrowed = 0
    for fl in cq.get("status", {}).get("flavorsUsage", []):
        if fl["name"] == INSTANCE_TYPE:
            for r in fl.get("resources", []):
                if r["name"] == GPU:
                    used, borrowed = qty(r.get("total")), qty(r.get("borrowed"))
    st = cq.get("status", {})
    return spec, used, borrowed, st.get("pendingWorkloads", 0), st.get("admittedWorkloads", 0)


def wl_info(wl, pods_by_name):
    spec, st = wl.get("spec", {}), wl.get("status", {})
    conds = {x["type"]: x for x in st.get("conditions", [])}
    gpus = sum(ps.get("count", 1) * pod_gpus(ps.get("template", {}).get("spec", {})) for ps in spec.get("podSets", []))
    owner = (wl["metadata"].get("ownerReferences") or [{}])[0]
    name = owner.get("name", wl["metadata"]["name"])
    kind = owner.get("kind", "")
    if kind == "Pod":
        pod = pods_by_name.get(name)
        rs = ((pod or {}).get("metadata", {}).get("ownerReferences") or [{}])[0]
        name = f"{rs.get('name', 'pod').rsplit('-', 1)[0]} / {name.rsplit('-', 1)[-1]}" if rs.get("kind") == "ReplicaSet" else name
        kind = "replica"
    elif kind == "HyperPodPyTorchJob":
        kind = "hp-job"
    prio = spec.get("priorityClassName") or (spec.get("priorityClassRef") or {}).get("name") or "-"
    prio = f"{prio.replace('-priority', '')}({spec.get('priority', '?')})"

    def true(t):
        return conds.get(t, {}).get("status") == "True"

    detail, scol = "", "0"
    if true("Finished"):
        state = "Finished"
    elif true("Admitted"):
        state, scol = "Admitted", "32"
    elif true("Evicted") or true("Preempted"):
        state, scol = "Requeued", "33"
        detail = conds.get("Preempted", {}).get("message") or conds.get("Evicted", {}).get("message", "")
    else:
        state, scol = "Pending", "33"
        detail = conds.get("QuotaReserved", {}).get("message", "")
    return {"name": name, "kind": kind, "prio": prio, "pval": spec.get("priority", 0), "gpus": gpus,
            "state": state, "scol": scol, "finished": true("Finished"), "detail": short_reason(detail)}


def short_reason(msg):
    if not msg:
        return ""
    parts = [p.strip() for p in msg.replace(";", ",").split(",")]
    hits = [p for p in parts if INSTANCE_TYPE in p or "borrowing limit" in p or "Preempted" in p or "reclaim" in p]
    out = "; ".join(hits) if hits else msg
    return out if len(out) <= 110 else out[:107] + "..."


def age(ts):
    try:
        t = datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        s = int((datetime.now(timezone.utc) - t).total_seconds())
        return f"{s}s" if s < 120 else f"{s // 60}m"
    except Exception:
        return "?"


def collect():
    with ThreadPoolExecutor(max_workers=12) as ex:
        f_cq = ex.submit(kubectl_json, "get", "clusterqueues")
        f_wl = {ns: ex.submit(kubectl_json, "get", "workloads", "-n", ns) for ns in NS}
        f_pod = {ns: ex.submit(kubectl_json, "get", "pods", "-n", ns) for ns in NS}
        f_ev = {ns: ex.submit(kubectl_json, "get", "events", "-n", ns, "--field-selector", "reason=Preempted") for ns in NS}
        f_nodes = ex.submit(nodes)
        return (f_cq.result(), {k: v.result() for k, v in f_wl.items()}, {k: v.result() for k, v in f_pod.items()},
                {k: v.result() for k, v in f_ev.items()}, f_nodes.result())


def render(show_all):
    cqs, wls, pods, evs, node_list = collect()
    out = []
    total = len(node_list) * GPUS_PER_NODE
    now = time.strftime("%H:%M:%S")

    # ---- per-team quota table -------------------------------------------------
    cq_by_ns = {}
    for cq in cqs.get("items", []):
        for ns in NS:
            if cq["metadata"]["name"] == f"{ns}-clusterqueue":
                cq_by_ns[ns] = cq
    fmt = "{:<8}{:>10}{:>14}{:>6}{:>8}{:>10}{:>16}{:>9}"
    rows, in_use = [], 0
    for ns in NS:
        letter, col = TEAM[ns]
        if ns not in cq_by_ns:
            rows.append("  " + c(f"Team {letter}  (no ClusterQueue {ns}-clusterqueue)", col))
            continue
        spec, used, borrowed, pending, _ = cq_gpu(cq_by_ns[ns])
        in_use += used
        lim = spec["limit"]
        mx = spec["nominal"] + lim if lim is not None else "-"
        idle = max(0, spec["nominal"] - used)
        bar = c("■" * (used - borrowed), col) + c("▲" * borrowed, col + ";1") + dim("□" * idle)
        line = fmt.format(f"Team {letter}", spec["nominal"], "unlimited" if lim is None else lim, mx,
                          used, borrowed, idle, pending)
        rows.append("  " + c(line, col) + "   " + bar)
    pct = f"{100 * in_use / total:.0f}%" if total else "-"
    out.append(bold(f"AIM433 · Task Governance board · {INSTANCE_TYPE} pool · {now}"))
    out.append(f"  GPUs in use (admitted quota): {bold(f'{in_use}/{total}')}  ({pct})")
    out.append("")
    out.append("  " + dim(fmt.format("TEAM", "GUARANTEE", "BORROW LIMIT", "MAX", "IN USE", "BORROWED", "IDLE GUARANTEE", "PENDING")
                          + "   ■ own ▲ borrowed □ idle guarantee"))
    out.extend(rows)

    # ---- node placement ------------------------------------------------------------
    out.append("")
    out.append(dim("  NODES"))
    slots = {n: [] for n, _ in node_list}
    for ns in NS:
        letter, col = TEAM[ns]
        for p in pods[ns].get("items", []):
            node = p.get("spec", {}).get("nodeName")
            g = pod_gpus(p.get("spec", {}))
            if node in slots and g and p.get("status", {}).get("phase") in ("Pending", "Running"):
                term = bool(p["metadata"].get("deletionTimestamp"))
                job = (p["metadata"].get("labels", {}).get("aim433-demo/job")
                       or p["metadata"]["name"].rsplit("-", 2)[0])
                slots[node].append((letter, col, g, term, job))
    on_nodes = 0
    for n, pool in node_list:
        cells, jobs = [], {}
        for letter, col, g, term, job in sorted(slots[n], key=lambda s: (s[0], s[3], s[4])):
            sym = letter.lower() if term else letter
            cells += [c(sym, col + ("" if not term else ";2"))] * g
            key = (job + (" terminating" if term else ""), col)
            jobs[key] = jobs.get(key, 0) + g
            on_nodes += g
        cells += [dim("·")] * max(0, GPUS_PER_NODE - len(cells))
        desc = ", ".join(c(f"{j}({g})", col) for (j, col), g in jobs.items())
        tag = {os.environ.get("POOL_MULTI", "multi-gpu"): "m",
               os.environ.get("POOL_SINGLE", "single-gpu"): "s"}.get(pool, "-")
        out.append(f"  {n:<30} {dim(tag)} [{' '.join(cells)}]  {desc}")
    out.append(dim(f"  pods holding GPUs on nodes: {on_nodes}/{total}"))

    # ---- workloads -------------------------------------------------------------------
    out.append("")
    # PRIORITY width fits the longest value, "experimentation(10)" (19 chars), plus padding.
    out.append("  " + dim(f"{'WORKLOADS (Kueue)':<50} {'PRIORITY':<22} {'GPUs':>4}  {'STATE':<9} DETAIL"))
    for ns in NS:
        letter, col = TEAM[ns]
        pods_by_name = {p["metadata"]["name"]: p for p in pods[ns].get("items", [])}
        items = [wl_info(w, pods_by_name) for w in wls[ns].get("items", [])]
        items = [i for i in items if show_all or (i["gpus"] > 0 and not i["finished"])]
        items.sort(key=lambda i: (-i["pval"], i["name"]))
        for i in items:
            label = f"{letter} {i['kind']:<7} {i['name']}"[:50]
            state = f"{i['state']:<9}"
            out.append(f"  {c(f'{label:<50}', col)} {i['prio']:<22} {i['gpus']:>4}  "
                       f"{c(state, i['scol'])} {dim(i['detail'])}")

    # ---- preemption events ---------------------------------------------------------------
    events = []
    for ns in NS:
        for e in evs[ns].get("items", []):
            ts = e.get("lastTimestamp") or e.get("eventTime") or e["metadata"].get("creationTimestamp", "")
            events.append((ts or "", ns, e.get("involvedObject", {}).get("name", ""), e.get("message", "")))
    events.sort(reverse=True)
    if events:
        out.append("")
        out.append(dim("  RECENT PREEMPTIONS"))
        for ts, ns, obj, msg in events[:6]:
            letter, col = TEAM[ns]
            m = msg if len(msg) <= 100 else msg[:97] + "..."
            out.append(f"  {age(ts):>4} ago  {c(letter, col)} {obj[:45]:<45} {dim(m)}")
    if cqs.get("_error"):
        out.append(c("  ! kubectl calls are failing or slow (check credentials / API reachability)", "31"))
    return "\n".join(out)


def main():
    global USE_COLOR
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--watch", nargs="?", const=3.0, type=float, help="refresh interval in seconds (default 3)")
    ap.add_argument("--all", action="store_true", help="include finished and non-GPU workloads")
    ap.add_argument("--no-color", action="store_true")
    a = ap.parse_args()
    if a.no_color:
        USE_COLOR = False
    if a.watch is None:
        print(render(a.all))
        return
    try:
        while True:
            frame = render(a.all)
            sys.stdout.write("\033[H\033[2J" + frame + "\n")
            sys.stdout.flush()
            time.sleep(a.watch)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
