#!/bin/sh
set -eu
exec python3 - <<'PY'
import multiprocessing as mp
import os
import signal
import time

seconds = 60
memory_mib = 512
workers = max(1, (os.cpu_count() or 2) - 1)

def cpu_load():
    value = 1
    while True:
        for _ in range(100000):
            value = (value * 1664525 + 1013904223) & 0xffffffff

def memory_load():
    buf = bytearray(memory_mib * 1024 * 1024)
    while True:
        for offset in range(0, len(buf), 4096):
            buf[offset] = (buf[offset] + 1) & 255

def stop(signum, frame):
    raise KeyboardInterrupt

def run_worker(target):
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    target()

signal.signal(signal.SIGTERM, stop)
processes = []
context = mp.get_context("fork")
try:
    print(f"CPU + RAM: {workers} CPU workers, {memory_mib} MiB, {seconds}s", flush=True)
    print("Press Ctrl+C to stop.", flush=True)
    for target in [cpu_load] * workers + [memory_load]:
        process = context.Process(target=run_worker, args=(target,), daemon=True)
        process.start()
        processes.append(process)
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if any(not p.is_alive() for p in processes):
            raise RuntimeError("A load worker exited unexpectedly")
        time.sleep(min(0.5, max(0, deadline - time.monotonic())))
except KeyboardInterrupt:
    print("\nStopping test.", flush=True)
finally:
    for process in processes:
        if process.is_alive():
            process.terminate()
    for process in processes:
        process.join(timeout=2)
        if process.is_alive():
            process.kill()
            process.join()
    print("Load workers stopped.", flush=True)
PY
