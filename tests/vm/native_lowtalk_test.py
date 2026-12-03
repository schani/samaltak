#!/usr/bin/env python3
"""Differential correctness and in-process performance tests for native Lowtalk."""

import argparse
import ctypes as ct
import faulthandler
import os
from pathlib import Path
import random
import shlex
from statistics import median
import subprocess
import sys
import tempfile
from time import process_time_ns


ROOT = Path(__file__).resolve().parents[2]
MODULE = "NativeLowtalkKernels"
MASK = (1 << 64) - 1
U64 = ct.c_uint64


def build_objects(args, directory):
    native = directory / "native.o"
    c_dir = directory / "c"
    reference = directory / "c.o"
    subprocess.run(
        [ROOT / "tools/native-lowtalk.py", "--vm", args.vm, "--image", args.image,
         "-o", native, MODULE], check=True,
    )
    c_path = "'" + str(c_dir).replace("'", "''") + "'"
    subprocess.run(
        [args.vm, args.image, "--headless", "--eval", f"""
            [(VMTranslator modules: {{{MODULE}}} header: 'lowtalk')
                setArch: #x86_64; setOS: #linux; writeTo: {c_path}.
             Smalltalk quit: 0]
                on: Error do: [:e |
                    Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                    Smalltalk quit: 1]"""],
        cwd=ROOT, check=True,
    )
    subprocess.run(
        [*args.cc, "-std=gnu11", "-O2", "-fPIC",
         "-include", "string.h", "-c", c_dir / "native_lowtalk_kernels.c", "-o", reference],
        check=True,
    )
    return reference, native


def link_backends(args, directory, objects):
    c_so, native_so = directory / "c.so", directory / "native.so"
    reference, native = objects
    subprocess.run([*args.cc, "-shared", "-o", c_so, reference], check=True)
    subprocess.run(["ld", "-shared", "-z", "text", "-o", native_so, native], check=True)
    return ct.CDLL(str(c_so)), ct.CDLL(str(native_so))


def bind(library, name, *types):
    fn = getattr(library, name)
    fn.argtypes = types
    fn.restype = U64
    return fn


def mix_reference(count, seed):
    for i in range(1, count + 1):
        seed = ((seed ^ (seed >> 27)) * 0x3C79AC492BA7B653 + i) & MASK
    return seed


def partition_reference(words):
    hi, lo = 0, 0
    result = []
    for i, word in enumerate(words):
        if word >> 63:
            hi = ((hi ^ (word >> 11)) + i) & MASK
            result.append((hi - word) & MASK)
        else:
            lo = ((lo ^ (word << 3)) + i) & MASK
            result.append((lo + word) & MASK)
    return hi ^ lo, result


def tree_reference(depth, seed):
    if depth <= 0:
        return seed
    left = tree_reference(depth - 1, (seed * 3 + 1) & MASK)
    right = tree_reference(depth - 1, (seed >> 2) ^ 0x9E3779B97F4A7C15)
    return ((left * 17) & MASK) ^ right


def kernels(library):
    return (
        bind(library, "lt_mix", ct.c_int64, U64),
        bind(library, "lt_partition", ct.POINTER(U64), ct.c_int64),
        bind(library, "lt_tree", ct.c_int32, U64),
    )


def expect(actual, expected, context):
    if actual != expected:
        raise ValueError(f"{context}: got {actual!r}, expected {expected!r}")


def correctness(implementations):
    rng = random.Random(202603)
    seeds = [0, 1, MASK, 1 << 63, *(rng.getrandbits(64) for _ in range(16))]
    inputs = [[0], [MASK], [MASK >> 1, 1 << 63]]
    inputs.extend([rng.getrandbits(64) for _ in range(size)] for size in (0, 7, 32, 197))
    for backend, (mix, partition, tree) in zip(("C", "native"), implementations):
        for seed in seeds:
            for count in (-1, 0, 1, 16, 1023):
                expect(mix(count, seed), mix_reference(count, seed), f"{backend} mix({count}, {seed})")
            for depth in (-1, 0, 1, 3, 9):
                expect(tree(depth, seed), tree_reference(depth, seed), f"{backend} tree({depth}, {seed})")
        for count in (-1, 0):
            expect(partition(None, count), 0, f"{backend} partition(NULL, {count})")
        for words in inputs:
            sentinel = 0xA5A5A5A5A5A5A5A5
            array = (U64 * (len(words) + 2))(sentinel, *words, sentinel)
            data = ct.cast(ct.byref(array, ct.sizeof(U64)), ct.POINTER(U64))
            result, mutated = partition_reference(words)
            expect(partition(data, len(words)), result, f"{backend} partition({len(words)}) result")
            expect(list(array), [sentinel, *mutated, sentinel], f"{backend} partition({len(words)}) memory")
    print("native Lowtalk: C and native matched reference results and memory")


def benchmark(implementations, runs):
    n = 4_000_000
    data = random.Random(73).randbytes(n * ct.sizeof(U64))
    workload = (U64 * n)()
    ptr = ct.cast(workload, ct.POINTER(U64))

    def partition_args():
        ct.memmove(workload, data, len(data))
        return ptr, n

    cases = (
        ("mix", lambda: (8_000_000, 42)),
        ("partition", partition_args),
        ("tree", lambda: (21, 73)),
    )
    over_budget = []
    print(f"{'kernel':<12} {'C -O2 (ms)':>10} {'native (ms)':>12} {'delta':>9}")
    for index, (name, prepare) in enumerate(cases):
        c, native = (funcs[index] for funcs in implementations)
        # Warm both versions and confirm identical full-workload outputs before sampling.
        result = c(*prepare())
        memory = bytes(workload) if name == "partition" else None
        expect(native(*prepare()), result, f"{name} benchmark result")
        if memory is not None and bytes(workload) != memory:
            raise ValueError(f"{name} benchmark memory differs")
        for fn in (native, c):
            expect(fn(*prepare()), result, f"{name} warmup result")
        timings = [[], []]
        functions = (c, native)
        for run in range(runs):
            for implementation in (0, 1) if run % 2 == 0 else (1, 0):
                arguments = prepare()
                fn = functions[implementation]
                start = process_time_ns()
                actual = fn(*arguments)
                elapsed = process_time_ns() - start
                expect(actual, result, f"{name} sample result")
                timings[implementation].append(elapsed)
        c_ns, native_ns = map(median, timings)
        ratio = native_ns / c_ns
        print(f"{name:<12} {c_ns / 1e6:10.3f} {native_ns / 1e6:12.3f} {ratio - 1:+9.1%}")
        if ratio > 1.05:
            over_budget.append(name)
    return over_budget


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("vm", type=Path)
    parser.add_argument("--bench", action="store_true", help="report paired performance medians")
    gate = parser.add_mutually_exclusive_group()
    gate.add_argument("--check", action="store_true",
                      help="fail on >5%% native CPU-time slowdown or >20%% object code growth vs GCC")
    gate.add_argument("--size-only", action="store_true",
                      help="enforce the +20%% object code-size limit without timings")
    parser.add_argument("--runs", type=int, default=11, help="pairs of timed samples per kernel")
    parser.add_argument("--cpu", type=int, help="benchmark CPU (default: first allowed)")
    parser.add_argument("--build-dir", type=Path, help="keep generated files in this directory")
    args = parser.parse_args()
    args.image, args.vm = args.image.resolve(), args.vm.resolve()
    args.cc = shlex.split(os.environ.get("CC") or "cc")
    if args.runs < 3 or args.runs % 2 == 0:
        parser.error("--runs must be odd and at least 3")
    faulthandler.enable()
    try:
        with tempfile.TemporaryDirectory(prefix="native-lowtalk-") as tmp:
            directory = args.build_dir.resolve() if args.build_dir else Path(tmp)
            directory.mkdir(exist_ok=True, parents=True)
            objects = build_objects(args, directory)
            size_status = 0
            if args.bench or args.check or args.size_only:
                size_status = subprocess.run(
                    [sys.executable, ROOT / "tools/native_code_size.py", "--object", *objects,
                     *(["--report-only"] if not (args.check or args.size_only) else [])],
                ).returncode
                if args.size_only or size_status not in (0, 1):
                    return size_status if size_status >= 0 else 2
            implementations = [kernels(lib) for lib in link_backends(args, directory, objects)]
            correctness(implementations)
            if args.bench or args.check:
                allowed = os.sched_getaffinity(0)
                cpu = min(allowed) if args.cpu is None else args.cpu
                if cpu not in allowed:
                    parser.error(f"CPU {cpu} is not allowed")
                version = subprocess.check_output([*args.cc, "--version"], text=True).splitlines()[0]
                os.sched_setaffinity(0, {cpu})
                print(f"{version}; CPU {cpu}; {args.runs} pairs; median process CPU time")
                over_budget = benchmark(implementations, args.runs)
                if args.check and over_budget:
                    parser.exit(1, f"native Lowtalk: >5% slower: {', '.join(over_budget)}\n")
            return size_status
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"native Lowtalk: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
