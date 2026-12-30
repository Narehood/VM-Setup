#!/usr/bin/env python3
"""Exit-checked, interleaved Linux menu benchmark; no host-wide process counters."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import statistics
import subprocess
import tempfile
import time


CASES = {
    "main-1": ("install.sh", b"0\n"),
    "main-5": ("install.sh", b"\n\n\n\n0\n"),
    "apps-1": ("Installers/installer.sh", b"0\n"),
    "config-1": ("Installers/serverConfig.sh", b"0\n"),
}


def run(root, case, trace=None):
    script, keys = CASES[case]
    cmd = ["bash", str(root / script)]
    if trace is not None:
        cmd = ["strace", "-f", "-qq", "-e", "trace=process", "-o", str(trace)] + cmd
    start = time.perf_counter_ns()
    # A separate session lets a timeout stop every descendant, so none of them
    # can overlap the next sample.
    process = subprocess.Popen(
        cmd, cwd=root, env={**os.environ, "TERM": "xterm-256color"},
        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        start_new_session=True,
    )
    try:
        _, stderr = process.communicate(keys, timeout=30)
        return {"exit": process.returncode, "ms": (time.perf_counter_ns() - start) / 1e6,
                "stderr": stderr.decode(errors="replace")}
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        return {"exit": "timeout", "ms": None, "stderr": "30 second timeout"}


def trace_counts(root, case):
    if not shutil.which("strace"):
        return {"unavailable": "strace missing"}
    with tempfile.TemporaryDirectory(prefix="menu-trace-") as temporary:
        trace = Path(temporary) / "processes"
        result = run(root, case, trace)
        # A failed run is a correctness failure, never a faster timing or a
        # representative process count. Keep its status in the published JSON.
        if result["exit"] != 0:
            return {"failed": result}
        lines = trace.read_text().splitlines()
        children = sum(
            bool(re.search(r"\b(?:clone3?|fork|vfork)(?:\(| resumed>)", line)
                 and re.search(r"= [1-9][0-9]*(?:\s|$)", line))
            for line in lines
        )
        execs = sum(bool(re.search(r"\bexecve(?:\(| resumed>)", line)
                         and re.search(r"= 0(?:\s|$)", line)) for line in lines)
        return {"child_processes": children, "execve_successes": execs}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--case", choices=list(CASES), required=True)
    parser.add_argument("--rounds", type=int, default=15)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    roots = {"baseline": args.baseline.resolve(), "candidate": args.candidate.resolve()}
    for root in roots.values():
        if not (root / CASES[args.case][0]).is_file():
            parser.error(f"missing menu in {root}")
        # Keep setup/network/update behavior out of this rendering measurement.
        # Require the caller to explicitly configure its disposable checkouts.
        settings_path = root / "settings.local.conf"
        if not settings_path.is_file():
            parser.error(f"{root}: create settings.local.conf with update preferences disabled")
        settings = settings_path.read_text()
        for preference in ("AUTO_UPDATE_CHECK", "AUTO_APPLY_UPDATES"):
            # load_settings uses the last valid assignment, so check that one.
            values = re.findall(rf'^\s*{preference}\s*=\s*"?(true|false)"?\s*$', settings, re.M)
            if values[-1:] != ["false"]:
                parser.error(f"{root}: set {preference}=\"false\" before measuring")
        if (root / ".update-state").exists():
            parser.error(f"{root}: consume/remove pending update state before measuring")

    with open("/tmp/bench.lock", "w") as lock:
        print("Waiting for /tmp/bench.lock", flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
        warmups = {label: run(root, args.case) for label, root in roots.items()}
        samples = {label: [] for label in roots}
        for number in range(args.rounds):
            order = list(roots) if number % 2 == 0 else list(reversed(roots))
            for label in order:
                samples[label].append(run(roots[label], args.case))
        summary = {}
        for label, runs in samples.items():
            valid = [r["ms"] for r in runs if r["exit"] == 0]
            summary[label] = {
                "successful_runs": len(valid), "failed_runs": len(runs) - len(valid),
                "median_ms": statistics.median(valid) if valid else None,
                "min_ms": min(valid) if valid else None,
                "trace": trace_counts(roots[label], args.case),
            }
        report = {
            "case": args.case, "rounds": args.rounds, "kernel": platform.release(),
            "os_release": Path("/etc/os-release").read_text(),
            "bash": subprocess.check_output(["bash", "--version"], text=True).splitlines()[0],
            "roots": {k: str(v) for k, v in roots.items()}, "warmups": warmups,
            "samples": samples, "summary": summary,
        }
        args.output.write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps(summary, indent=2))
        # Always publish the status and all samples; any candidate failure makes
        # the command fail even if other candidate runs succeeded.
        if (warmups["candidate"]["exit"] != 0 or summary["candidate"]["failed_runs"]
                or "failed" in summary["candidate"]["trace"]):
            raise SystemExit(1)


if __name__ == "__main__":
    main()
