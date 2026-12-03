#!/usr/bin/env python3
"""Boot the C and mixed VMs on the same image and compare real headless work."""
import argparse
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import sys


def run(vm, image, source):
    result = subprocess.run(
        [vm, "--jit", "opt", "--jit-threshold", "0", "--jit-opt", "100",
         "--jit-flags", "-bg", image, "--headless", "--eval", source],
        env=dict(os.environ, SAMALTAK_MIXED_PROBE="native-vm!"),
        capture_output=True, text=True, timeout=120,
    )
    match = re.fullmatch(r"mixed-ok ([1-9][0-9]*) ([1-9][0-9]*) (\d+) (\d+)\n", result.stdout)
    if result.returncode != 0 or not match:
        sys.exit(f"{vm}: smoke failed (exit {result.returncode})\n{result.stdout}{result.stderr}")
    return tuple(map(int, match.groups()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("mixed", type=Path)
    parser.add_argument("pairs", type=int, nargs="?", default=5)
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("pairs must be at least 1")
    if args.reference.samefile(args.mixed):
        parser.error("reference and mixed must be different binaries")
    source = Path(__file__).with_suffix(".st").read_text()
    lanes = {"C": args.reference.resolve(), "mixed": args.mixed.resolve()}
    samples = {lane: [] for lane in lanes}
    print("pair,vm,jit_cpu_us,getenv_cpu_us,opt_methods,inline_cache_misses", flush=True)
    for pair in range(args.pairs):
        order = list(lanes) if pair % 2 == 0 else reversed(lanes)
        for lane in order:
            stats = run(lanes[lane], args.image.resolve(), source)
            samples[lane].append(stats)
            print(f"{pair + 1},{lane},", ",".join(map(str, stats)), sep="", flush=True)
    for column, name in enumerate(("JIT feedback and execution", "core getenv")):
        baseline, mixed = (median(row[column] for row in samples[lane]) for lane in lanes)
        print(f"{name}: C {baseline / 1000:.2f} ms, mixed {mixed / 1000:.2f} ms "
              f"({(mixed / baseline - 1) * 100:+.1f}%, median CPU time of {args.pairs} runs)")


if __name__ == "__main__":
    main()
