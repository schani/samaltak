#!/usr/bin/env python3
"""Compare two Linux headless VMs on the same checked workloads and image."""
import argparse
from contextlib import nullcontext
import os
from pathlib import Path
import re
from resource import RUSAGE_CHILDREN, getrusage
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

MODES = {
    "none": [],
    "baseline": ["--jit-threshold", "0"],
    "opt": ["--jit-threshold", "0", "--jit-flags", "eager,-bg"],
}
PHASES = ("storage", "richards", "cold")
ROOT = Path(__file__).resolve().parent


def child_cpu_seconds():
    usage = getrusage(RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def run(vm, image, mode, source):
    start = child_cpu_seconds()
    result = subprocess.run(
        [vm, "--jit", mode, *MODES[mode], "--eden", "4", "--max-heap", "256",
         image, "--headless", "--eval", source],
        capture_output=True, text=True, timeout=60,
    )
    process_us = round((child_cpu_seconds() - start) * 1_000_000)
    rows = {}
    for line in result.stdout.splitlines():
        match = re.fullmatch(r"(storage|richards|cold),([1-9]\d*),(\d+),(\d+),(\d+),(\d+)", line)
        if not match or match[1] in rows:
            break
        rows[match[1]] = tuple(map(int, match.groups()[1:]))
    else:
        if result.returncode == 0 and tuple(rows) == PHASES:
            baseline, opt = rows["cold"][-2:]
            if rows["storage"][1] > 0 and (
                (mode == "none" and baseline == opt == 0)
                or (mode == "baseline" and baseline >= 512 and opt == 0)
                or (mode == "opt" and baseline >= 512 and opt >= 512)
            ):
                return rows, process_us
    raise SystemExit(f"{vm} ({mode}), exit {result.returncode}: wrong result or coverage\n"
                     f"{result.stdout}{result.stderr}")


def prepare(vm, image, output):
    loads = [arg for name in ("Samaltak", "Core", "Storage", "Richards")
             for arg in ("--load", ROOT / "awfy" / f"{name}.st")]
    path = str(output).replace("'", "''")
    subprocess.run(
        [vm.resolve(), "--jit", "none", image, "--headless", *loads, "--eval",
         f"(Smalltalk snapshot: '{path}') ifTrue: [Smalltalk processCommandLine]. Smalltalk quit: 0"],
        check=True, stdout=subprocess.DEVNULL, timeout=60,
    )


def compare(args, image):
    source = (ROOT / "native-headless.st").read_text()
    lanes = {"C": args.reference.resolve(), "native": args.native.resolve()}
    print(f"# cpu={args.cpu} image={image} C={lanes['C']} native={lanes['native']}")
    print("pair,mode,vm,phase,cpu_us,scavenges,allocated_bytes,baseline_methods,opt_methods", flush=True)
    over_budget = []
    for mode in dict.fromkeys(args.mode or MODES):
        times = {lane: {phase: [] for phase in (*PHASES, "process")} for lane in lanes}
        for pair in range(args.pairs):
            order = list(lanes) if pair % 2 == 0 else reversed(lanes)
            for lane in order:
                rows, process = run(lanes[lane], image, mode, source)
                rows["process"] = (process, "", "", "", "")
                for phase, row in rows.items():
                    times[lane][phase].append(row[0])
                    print(pair + 1, mode, lane, phase, *row, sep=",", flush=True)
        for phase in (*PHASES, "process"):
            c, native = (median(times[lane][phase]) for lane in lanes)
            delta = median(n / c - 1 for c, n in zip(times["C"][phase], times["native"][phase]))
            print(f"# {mode} {phase}: C {c / 1000:.2f} ms, native {native / 1000:.2f} ms "
                  f"({delta * 100:+.1f}% median paired delta, {args.pairs} pairs)", flush=True)
            if phase in PHASES and native / c > 1.05:
                over_budget.append(f"{mode} {phase}: native {native} us, GCC {c} us")
    return over_budget


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path, nargs="?",
                        help="image with AWFY Storage and Richards (omitted for --size-only)")
    parser.add_argument("reference", type=Path, help="GCC headless VM")
    parser.add_argument("native", type=Path, help="fully native headless VM")
    parser.add_argument("--cpu", type=int, help="one allowed Linux CPU (required for timings)")
    parser.add_argument("--bootstrap", type=Path, help="normal VM to preload AWFY into a temporary image once")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--mode", choices=MODES, action="append", help="repeat to select modes (default: all)")
    gate = parser.add_mutually_exclusive_group()
    gate.add_argument("--check", action="store_true",
                      help="fail on >5%% phase CPU-time slowdown or >20%% executable code growth vs GCC")
    gate.add_argument("--size-only", action="store_true",
                      help="enforce the +20%% executable code-size limit without timings")
    args = parser.parse_args()
    if not args.size_only and (args.image is None or args.cpu is None):
        parser.error("timings require IMAGE and --cpu")

    size_status = 0
    if args.check or args.size_only:
        size_status = subprocess.run(
            [sys.executable, ROOT.parents[2] / "tools/native_code_size.py", "--", args.reference, args.native],
        ).returncode
        if args.size_only or size_status not in (0, 1):
            parser.exit(size_status if size_status >= 0 else 2)
    if not 1 <= args.pairs <= 50:
        parser.error("--pairs must be between 1 and 50")
    if args.cpu not in os.sched_getaffinity(0):
        parser.error("--cpu must be in the current CPU affinity mask")
    for vm in (args.reference, args.native):
        if not vm.is_file() or not os.access(vm, os.X_OK):
            parser.error(f"not an executable: {vm}")
    if args.reference.samefile(args.native):
        parser.error("pass two distinct binaries")
    os.sched_setaffinity(0, {args.cpu})

    image = args.image.resolve()
    with (TemporaryDirectory(prefix="headless-awfy-") if args.bootstrap else nullcontext()) as work:
        if work is not None:
            output = Path(work) / "awfy.image"
            prepare(args.bootstrap, image, output)
            image = output
        over_budget = compare(args, image)
    if args.check and over_budget:
        parser.exit(1, "native headless --check: phase CPU-time medians >5% slower than GCC:\n"
                    + "\n".join(over_budget) + "\n")
    return size_status


if __name__ == "__main__":
    raise SystemExit(main())
