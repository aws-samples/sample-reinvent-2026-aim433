#!/usr/bin/env python3
"""AIM433 demo workload: hold GPUs so Task Governance has something to govern.

Modes
  train  Run under `hyperpodrun` (HyperPod training operator). One process per GPU,
         selected by LOCAL_RANK. Logs a step line every LOG_EVERY seconds and exits
         after HOLD_SECONDS.
  serve  Run under the HyperPod inference operator. Starts an HTTP server on PORT
         (GET /ping, POST /invocations) and holds GPU 0 until the pod is stopped.

Environment
  HOLD_SECONDS  train mode only, default 14400
  GPU_MEM_GB    GPU memory to allocate per process, default 4
  BUSY_PCT      0-100, share of each second spent on matmuls, default 20
  LOG_EVERY     seconds between log lines, default 30
  PORT          serve mode only, default 8080

If torch or CUDA is unavailable, the script still runs and keeps the GPU reserved
from the scheduler's point of view; it just doesn't touch the device.
"""
import json
import os
import signal
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOLD_SECONDS = int(os.environ.get("HOLD_SECONDS", "14400"))
GPU_MEM_GB = float(os.environ.get("GPU_MEM_GB", "4"))
BUSY_PCT = max(0, min(100, int(os.environ.get("BUSY_PCT", "20"))))
LOG_EVERY = int(os.environ.get("LOG_EVERY", "30"))
PORT = int(os.environ.get("PORT", "8080"))

HOST = socket.gethostname()
RANK = int(os.environ.get("RANK", "0"))
LOCAL_RANK = int(os.environ.get("LOCAL_RANK", "0"))
WORLD = int(os.environ.get("WORLD_SIZE", "1"))

_stop = threading.Event()
_state = {"steps": 0, "gpu": "none", "started": time.time()}


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] host={HOST} rank={RANK}/{WORLD} {msg}", flush=True)


def _on_signal(signum, _frame):
    # Kueue preemption / kubectl delete -> SIGTERM. Exit fast so GPUs free up quickly.
    log(f"received signal {signum}, releasing GPU and exiting")
    _stop.set()


def hold_gpu(device_index):
    """Allocate GPU memory and run a duty-cycled matmul loop until _stop is set."""
    try:
        import torch  # noqa: PLC0415

        if not torch.cuda.is_available():
            raise RuntimeError("CUDA not available")
        torch.cuda.set_device(device_index)
        _state["gpu"] = torch.cuda.get_device_name(device_index)
        n = int(GPU_MEM_GB * (1024 ** 3) / 4)
        ballast = torch.empty(n, dtype=torch.float32, device="cuda")  # noqa: F841 (kept alive)
        a = torch.randn(2048, 2048, device="cuda")
        b = torch.randn(2048, 2048, device="cuda")
        log(f"holding {_state['gpu']} (cuda:{device_index}), {GPU_MEM_GB} GB allocated, busy={BUSY_PCT}%")
    except Exception as exc:  # torch missing, no GPU visible, etc.
        log(f"GPU not touched ({exc}); holding the reservation only")
        torch, a, b = None, None, None

    while not _stop.is_set():
        tick = time.time()
        if torch is not None and BUSY_PCT > 0:
            while time.time() - tick < BUSY_PCT / 100.0:
                a @ b
            torch.cuda.synchronize()
        _stop.wait(max(0.0, 1.0 - (time.time() - tick)))
        _state["steps"] += 1


def train():
    end = time.time() + HOLD_SECONDS
    worker = threading.Thread(target=hold_gpu, args=(LOCAL_RANK,), daemon=True)
    worker.start()
    log(f"training started, will run for {HOLD_SECONDS}s")
    last = 0.0
    while not _stop.is_set() and time.time() < end:
        if time.time() - last >= LOG_EVERY:
            last = time.time()
            elapsed = int(time.time() - _state["started"])
            log(f"step={_state['steps']} elapsed={elapsed}s gpu={_state['gpu']}")
        _stop.wait(1)
    _stop.set()
    worker.join(timeout=10)
    log("training finished")


class Handler(BaseHTTPRequestHandler):
    def _reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):  # noqa: N802
        if self.path in ("/ping", "/health", "/healthz", "/"):
            self._reply(200, {"status": "ok", "pod": HOST})
        else:
            self._reply(404, {"error": "not found"})

    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length", "0") or 0)
        payload = self.rfile.read(length).decode(errors="replace") if length else ""
        self._reply(200, {
            "pod": HOST,
            "gpu": _state["gpu"],
            "uptime_s": int(time.time() - _state["started"]),
            "echo": payload[:200],
            "message": "AIM433 demo endpoint: this replica is holding one GPU",
        })

    def log_message(self, fmt, *args):
        if self.path != "/ping":  # keep logs readable; health checks are frequent
            log("http " + (fmt % args))


def serve():
    threading.Thread(target=hold_gpu, args=(0,), daemon=True).start()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    log(f"inference server listening on :{PORT}")
    last = 0.0
    while not _stop.is_set():
        if time.time() - last >= LOG_EVERY:
            last = time.time()
            log(f"serving, gpu={_state['gpu']} uptime={int(time.time() - _state['started'])}s")
        _stop.wait(1)
    server.shutdown()


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)
    mode = sys.argv[1] if len(sys.argv) > 1 else "train"
    {"train": train, "serve": serve}.get(mode, train)()
