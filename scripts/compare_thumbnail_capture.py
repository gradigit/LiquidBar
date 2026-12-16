"""Compare two optimized headless runners using the installed bar as the sole capture target."""
import datetime
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time


def observe():
    listing = subprocess.check_output(["ps", "-p", targets, "-o", "pid=,time=,comm="], text=True)
    result = {}
    for line in listing.splitlines():
        pid, duration, path = line.split(None, 2)
        seconds = sum(float(x) * 60**i for i, x in enumerate(reversed(duration.split(":"))))
        result[pid] = (Path(path).name, seconds)
    return result


if __name__ == "__main__":
    a, b = sys.argv[1:]
    root = Path(__file__).resolve().parents[1] / "build/artifacts/perf"
    root.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix=datetime.datetime.now().strftime("capture-%Y%m%d-%H%M%S-"), dir=root))
    print("Diagnostics", out, flush=True)
    targets = ",".join(subprocess.check_output(
        ["pgrep", "-x", "WindowServer|replayd|LiquidBar"], text=True).split())
    cores = int(subprocess.check_output(["sysctl", "-n", "hw.logicalcpu"]))
    env = dict(os.environ, LIQUIDBAR_CONFIG_DIR=str(out), LIQUIDBAR_DISABLE_AX_QUERIES="1",
               LIQUIDBAR_DISABLE_SCREEN_RECORDING_PROMPT="1", LIQUIDBAR_DISABLE_INPUT_MONITORING_PROMPT="1")
    samples = {"A": [], "B": [], "ambient": []}
    with (out / "samples.jsonl").open("w") as log:
        for phase in ["ambient", "A", "B", "B", "A", "ambient"]:
            before = observe()
            start = time.monotonic()
            summary = ""
            if phase == "ambient":
                time.sleep(9)
            else:
                run = subprocess.run([a if phase == "A" else b, str(out), "--capture-bar"],
                                     env=env, text=True, capture_output=True, timeout=45)
                summary = next((s for s in run.stdout.splitlines() if s.startswith("Real captures ")), "")
                if run.returncode or not summary:
                    log.write(json.dumps(dict(phase=phase, error="capture failed", code=run.returncode)) + "\n")
                    sys.exit("Capture failed. Check permission and the installed bar.")
            elapsed = time.monotonic() - start
            after = observe()
            cpu = {name: round((after[pid][1] - seconds) * 100 / elapsed / cores, 3)
                   for pid, (name, seconds) in before.items() if pid in after and after[pid][0] == name}
            row = dict(phase=phase, seconds=round(elapsed, 3), mac_cpu_pct=cpu, capture=summary)
            samples[phase].append(row)
            print(row, flush=True)
            log.write(json.dumps(row) + "\n")
            log.flush()
    report = {}
    for label, runs in samples.items():
        common = set.intersection(*(set(r["mac_cpu_pct"]) for r in runs))
        totals = {name: round(statistics.mean(r["mac_cpu_pct"][name] for r in runs), 4)
                  for name in sorted(common)}
        report[label] = dict(mean_mac_cpu_pct=totals)
        if label != "ambient":
            fields = [r["capture"].split() for r in runs]
            report[label].update(captures=sum(int(f[2]) for f in fields),
                                 hits=sum(int(f[-3]) for f in fields),
                                 trials=sum(int(f[-1]) for f in fields),
                                 first_ms=[float(f[5]) for f in fields],
                                 median_ms_by_run=[float(f[8]) for f in fields])
    (out / "summary.json").write_text(json.dumps(report, indent=2))
    print(report)
