"""Build and compare two optimized, noninteractive LiquidBar console programs."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
HARNESS = ROOT / "scripts/PerformanceReplay.swift"
ARTIFACTS = ROOT / "build/artifacts/perf"


def run(args, **options):
    return subprocess.check_output(args, text=True, **options)


def build(source, binary, reference):
    sources = sorted(str(p.relative_to(source)) for p in (source / "Sources/LiquidBar").rglob("*.swift")
                     if p.name != "LiquidBarApp.swift")
    includes = ["-DREFERENCE_BUILD"] if reference else ["-I", "Sources/CWindowList"]
    subprocess.run(["nice", "-n", "15", "swiftc", "-O", "-swift-version", "6", "-parse-as-library",
                    "-whole-module-optimization", "-num-threads", "1", "-module-name", "LiquidBar",
                    "-framework", "ApplicationServices", "-framework", "IOKit", "-framework", "QuartzCore",
                    "-framework", "ScreenCaptureKit", *includes, *sources, str(binary.parent / "PerformanceReplay.swift"),
                    "-o", str(binary)], cwd=source, check=True)


def compile_pair(ref, out):
    # Freeze inputs before either compiler starts. No checkout, stash or reset.
    shutil.copyfile(HARNESS, out / HARNESS.name)
    with tempfile.TemporaryDirectory(dir=out) as directory:
        a, b = Path(directory) / "original", Path(directory) / "candidate"
        a.mkdir()
        archive = subprocess.check_output(["git", "archive", ref, "Sources/LiquidBar"], cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", str(a)], input=archive, check=True)
        for folder in ("Sources/LiquidBar", "Sources/CWindowList"):
            shutil.copytree(ROOT / folder, b / folder)
        inputs = {HARNESS.name: hashlib.sha256((out / HARNESS.name).read_bytes()).hexdigest()}
        for name, source in (("A", a), ("B", b)):
            inputs[name] = {str(f.relative_to(source)): hashlib.sha256(f.read_bytes()).hexdigest()
                            for f in sorted(source.rglob("*")) if f.suffix in (".swift", ".h", ".modulemap")}
        (out / "inputs.json").write_text(json.dumps(inputs, indent=2)+"\n")
        for name, source in (("A", a), ("B", b)):
            print("Compiling", name, flush=True)
            build(source, out / name, name == "A")


def processes():
    names = {"WindowServer", "replayd", "LiquidBar"}
    pids = run(["pgrep", "-x", "|".join(sorted(names))]).split()
    start = time.monotonic()
    output = run(["ps", "-p", ",".join(pids), "-o", "pid=,time=,rss=,comm="])
    midpoint = (start + time.monotonic()) / 2
    result = {}
    for line in output.splitlines():
        pid, duration, rss, exe = line.split(None, 3)
        if Path(exe).name not in names:
            continue
        seconds = sum(float(x)*60**i for i, x in enumerate(reversed(duration.split(":"))))
        result[pid] = (Path(exe).name, seconds, int(rss))
    return midpoint, result


def measure(binary, env, mode):
    sample_host = mode != "replay"
    t0, before = processes() if sample_host else (0, {})
    start = time.monotonic()
    if mode == "ambient":
        time.sleep(4)
        output = ""
    else:
        flags = ["--" + mode] if sample_host else []
        output = run(["nice", "-n", "10", str(binary), *flags], env=env, timeout=120)
    elapsed = time.monotonic() - start
    t1, after = processes() if sample_host else (0, {})
    host = {}
    for pid, (name, cpu, rss) in before.items():
        if pid in after and name == after[pid][0]:
            counters = host.setdefault(name, {"one_core_pct": 0.0, "rss_kib": 0.0})
            counters["one_core_pct"] += 100*(after[pid][1]-cpu)/(t1-t0)
            counters["rss_kib"] += (rss+after[pid][2])/2
    values = {}
    result = {"wall_s": elapsed, "times": values, "host": host, "host_interval_s": t1-t0}
    if mode == "ambient":
        return result
    for line in output.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "time":
            _, key, own, wall, child, count = fields
            values[key] = {"cpu_us": float(own), "wall_us": float(wall), "child_us": float(child),
                           "total_cpu_us": float(own)+float(child), "count": int(count)}
        if fields[0] in ("matches", "inventory"):
            result[fields[0]] = list(map(int, fields[1:]))
        if fields[0] == "peak_bytes":
            result["peak_mib"] = int(fields[1]) / 2**20
        if fields[0] == "span":
            result["batch_span_s"] = float(fields[1])
    if not values or "peak_mib" not in result or (mode == "live" and not result.get("matches")):
        raise RuntimeError("Incomplete replay")
    if mode == "paced" and "batch_span_s" not in result:
        raise RuntimeError("Missing paced workload")
    return result


def medians(runs):
    return {key: {field: statistics.median(row["times"][key][field] for row in runs)
                  for field in ("cpu_us", "wall_us", "child_us", "total_cpu_us")} for key in runs[0]["times"]}


def paired(runs, key, field):
    ratios = [b["times"][key][field] / a["times"][key][field] for a, b in zip(runs["A"], runs["B"])]
    return {"b_faster": sum(r < 1 for r in ratios), "median_ratio": statistics.median(ratios)}


def host_medians(rows):
    common = set.intersection(*(set(r["host"]) for r in rows))
    return {p: statistics.median(r["host"][p]["one_core_pct"] for r in rows) for p in sorted(common)}


def compare(binaries, out, pairs, live, paced):
    env = dict(os.environ, SWIFT_DETERMINISTIC_HASHING="1", LIQUIDBAR_DISABLE_AX_QUERIES="1",
               LIQUIDBAR_DISABLE_AX_PROMPT="1", LIQUIDBAR_DISABLE_SCREEN_RECORDING_PROMPT="1",
               LIQUIDBAR_DISABLE_INPUT_MONITORING_PROMPT="1")
    env.pop("LIQUIDBAR_TEST_WINDOWS_PATH", None)
    ref = {}
    for name, binary in binaries.items():
        directory = out / ("checks-" + name)
        directory.mkdir()
        output = run([str(binary), "--compare"], env=dict(env, LIQUIDBAR_CONFIG_DIR=str(directory)), timeout=120)
        ref[name] = [line for line in output.splitlines() if line.startswith("ref ")]
    if not ref["A"] or ref["A"] != ref["B"]:
        for name, lines in ref.items():
            (out / (name+"-fixtures.txt")).write_text("\n".join(lines))
        raise RuntimeError("Synthetic comparison failed")
    print("Matched fixture records", len(ref["A"]), flush=True)
    summary = {"records": len(ref["A"]), "pairs": pairs,
               "binaries": {key: hashlib.sha256(path.read_bytes()).hexdigest() for key, path in binaries.items()}}
    if live:
        # Supply the identical sample through stdin. Neither rows nor their
        # content digests are ever persisted.
        sample = subprocess.check_output(["/bin/ps", "-A", "-o", "pid=,ppid=,%cpu=,rss=,tdev=,ucomm="],
                                         env={"LC_ALL": "C"})
        checks = [run([str(binary), "--process-check"], input=sample.decode("utf-8", "replace"),
                      env=dict(env, LIQUIDBAR_CONFIG_DIR=str(out / ("checks-" + name))), timeout=30).strip()
                  for name, binary in binaries.items()]
        if not checks[0].startswith("process-check ") or checks[0] != checks[1]:
            raise RuntimeError("The same process inventory produced different rows or rankings")
        summary["process_rows_matched"] = int(checks[0].split()[1])
        print("Matched live process rows and rankings", summary["process_rows_matched"], flush=True)
    modes = ["replay"] + (["live"] if live else []) + (["paced"] if paced else [])
    with (out / "samples.jsonl").open("w") as log:
        for mode in modes:
            runs = {"A": [], "B": []}
            ambient = []
            for i in range(pairs):
                order = "AB" if i % 2 == 0 else "BA"
                if mode == "paced":
                    order = ("-" + order) if i % 2 == 0 else (order + "-")
                for name in order:
                    if name == "-":
                        row = measure(None, env, "ambient")
                        ambient.append(row)
                        log.write(json.dumps(dict(row, mode="ambient", pair=i, version=name))+"\n")
                        continue
                    profile = out / f"{mode}-{i}-{name}"
                    profile.mkdir()
                    row = measure(binaries[name], dict(env, LIQUIDBAR_CONFIG_DIR=str(profile)), mode)
                    runs[name].append(row)
                    log.write(json.dumps(dict(row, mode=mode, pair=i, version=name))+"\n")
                    log.flush()
                a, b = (runs[name][-1]["times"] for name in "AB")
                if a.keys() != b.keys() or (mode == "replay" and any(a[k]["count"] != b[k]["count"] for k in a)):
                    raise RuntimeError("Different workloads or outputs")
                print(mode, i+1, "/", pairs, flush=True)
            tables = {name: medians(rows) for name, rows in runs.items()}
            summary[mode] = tables
            tables["paired"] = {key: {field: paired(runs, key, field) for field in ("wall_us", "total_cpu_us")}
                                for key in tables["A"]}
            for key in tables["A"]:
                a, b = (tables[name][key] for name in "AB")
                print(f"{key:20} CPU {a['total_cpu_us']:9.1f} -> {b['total_cpu_us']:9.1f} us"
                      f"  wall {a['wall_us']:9.1f} -> {b['wall_us']:9.1f} us")
            for name, rows in runs.items():
                table = tables[name]
                table["peak_mib"] = statistics.median(row["peak_mib"] for row in rows)
                if mode == "live":
                    table["stable_matches"] = sum(r["matches"][0] for r in rows)
                    table["changed_desktop"] = sum(r["matches"][1] for r in rows)
                    table["surfaces_matched"] = sum(r["inventory"][2] for r in rows)
                if mode in ("live", "paced"):
                    table["host_one_core_pct"] = host_medians(rows)
                if mode == "paced":
                    table["batch_span_s"] = statistics.median(r["batch_span_s"] for r in rows)
            if ambient:
                tables["ambient_one_core_pct"] = host_medians(ambient)
    (out / "summary.json").write_text(json.dumps(summary, indent=2)+"\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--base", help="original commit before the window-list and ranking changes")
    parser.add_argument("--pairs", type=int, default=6, help="even number of paired samples")
    parser.add_argument("--live", action="store_true", help="also read window and process statistics without activation")
    parser.add_argument("--paced", action="store_true", help="include matched four-second inventory bursts and ambient intervals")
    source.add_argument("--binaries", nargs=2, type=Path, metavar=("A", "B"), help="reuse two frozen replay builds")
    args = parser.parse_args()
    if args.pairs < 2 or args.pairs % 2:
        parser.error("use an even number of pairs, at least two")
    if args.paced and not args.live:
        parser.error("--paced requires --live")
    ARTIFACTS.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix=datetime.datetime.now().strftime("replay-%Y%m%d-%H%M%S-"), dir=ARTIFACTS))
    print("Artifacts", out, flush=True)
    if args.binaries:
        binaries = {"A": args.binaries[0].resolve(), "B": args.binaries[1].resolve()}
    else:
        ref = run(["git", "rev-parse", "--verify", "--end-of-options", args.base+"^{commit}"], cwd=ROOT).strip()
        (out / "baseline.txt").write_text(ref+"\n")
        compile_pair(ref, out)
        binaries = {"A": out / "A", "B": out / "B"}
    compare(binaries, out, args.pairs, args.live, args.paced)


if __name__ == "__main__":
    main()
