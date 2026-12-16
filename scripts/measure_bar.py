"""Read-only macOS sampling. CPU columns are shares of all logical CPU time."""
import ctypes as ct
import datetime
import json
import pathlib
import plistlib
import statistics
import subprocess
import sys
import tempfile
import time

root = pathlib.Path(__file__).resolve().parents[1] / "build/artifacts/perf"
root.mkdir(parents=True, exist_ok=True)
out = pathlib.Path(tempfile.mkdtemp(prefix=datetime.datetime.now().strftime("impact-%Y%m%d-%H%M%S-"), dir=root))
print("Diagnostics", out, flush=True)
lib = ct.CDLL("/usr/lib/libproc.dylib")
cores = int(subprocess.check_output(["sysctl", "-n", "hw.logicalcpu"]))
duration = int(sys.argv[1]) if len(sys.argv) > 1 else 60

def gpu():
    devices = plistlib.loads(subprocess.check_output(["ioreg", "-a", "-r", "-c", "IOAccelerator", "-d", "1"]))
    return max((d["PerformanceStatistics"]["Device Utilization %"] for d in devices
                if "Device Utilization %" in d.get("PerformanceStatistics", {})), default=None)

def read():
    result = {}
    lines = subprocess.check_output(["ps", "-p", targets, "-o", "pid=,time=,comm="]).decode(errors="replace")
    for line in lines.splitlines():
        pid, elapsed, path = line.split(None, 2)
        name = path.rsplit("/", 1)[-1]
        if name not in ("WindowServer", "LiquidScope", "LiquidSmoke", "LiquidBar"):
            continue
        cpu = sum(float(x) * 60**i for i, x in enumerate(reversed(elapsed.split(":"))))
        # rusage_info_v0 starts with a 16-byte UUID followed by 64-bit counters.
        buf = (ct.c_uint64 * 12)()
        footprint = buf[9] if lib.proc_pid_rusage(int(pid), 0, ct.byref(buf)) == 0 else None
        result[name] = [pid, cpu, footprint]
    return time.monotonic(), result

try:
    targets = ",".join(subprocess.check_output(
        ["pgrep", "-x", "LiquidBar|LiquidScope|LiquidSmoke|WindowServer"], text=True).split())
    start, initial = read()
    data = []
    for n in range(1, duration + 1):
        time.sleep(max(0, start + n - time.monotonic()))
        now, values = read()
        data.append(dict(seconds=now-start, processes=values, gpu=gpu()))
    summary = {}
    for name, (pid, cpu, _) in initial.items():
        samples = [d["processes"].get(name) for d in data]
        if not all(s and s[0] == pid for s in samples):
            continue
        memory = [s[2] / 1048576 for s in samples if s[2] is not None]
        summary[name] = dict(mac_cpu_pct=round(100*(samples[-1][1]-cpu)/(now-start)/cores, 3),
                             median_footprint_mib=round(statistics.median(memory), 1) if memory else None,
                             peak_footprint_mib=round(max(memory), 1) if memory else None)
    gpu_samples = [d["gpu"] for d in data if d["gpu"] is not None]
    summary["device_gpu_mean_pct"] = round(statistics.mean(gpu_samples), 2) if gpu_samples else None
    print(summary)
    (out/"results.json").write_text(json.dumps(dict(cores=cores, initial=initial, samples=data, summary=summary), indent=2))
except Exception as exc:
    (out/"error.txt").write_text(type(exc).__name__)
    raise
