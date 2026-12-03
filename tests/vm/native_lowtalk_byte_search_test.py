#!/usr/bin/env python3
"""Run the native and generated-C ByteSearch against the same guarded inputs."""

import argparse
from contextlib import contextmanager
import ctypes as ct
import faulthandler
import mmap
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
I64 = ct.c_int64
PAGE = mmap.PAGESIZE
SEARCH_TYPES = (ct.c_void_p, I64, ct.c_void_p, I64, I64)
LIBC = ct.CDLL(None, use_errno=True)
LIBC.mprotect.argtypes = (ct.c_void_p, ct.c_size_t, ct.c_int)
LIBC.mprotect.restype = ct.c_int


def st_string(path):
    return "'" + str(path).replace("'", "''") + "'"


def build_objects(args, directory):
    assembly, obj = directory / "byte_search.s", directory / "byte_search.o"
    c_dir, reference = directory / "c", directory / "c.o"
    subprocess.run(
        [args.vm, args.image, "--headless", "--load", Path(__file__).with_name(
            "native_lowtalk_byte_search_driver.st").resolve(), "--eval", f"""
            [| translator |
             translator := VMTranslator modules: {{ByteSearch. Sse2ByteBlocks. NativeByteSearchTestDriver}}
                 header: 'samaltak'.
             translator setArch: #x86_64; setOS: #linux.
             File writeText: (translator nativeAssemblyForModules: {{ByteSearch}})
                 to: {st_string(assembly)}.
             translator writeTo: {st_string(c_dir)}.
             Smalltalk quit: 0]
                on: Error do: [:e |
                    Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                    Smalltalk quit: 1]"""],
        cwd=ROOT, check=True,
    )
    subprocess.run(["as", "--64", "--fatal-warnings", "-o", obj, assembly], check=True)
    subprocess.run(
        [*args.cc, "-std=gnu11", "-O2", "-DSAMALTAK_NO_PLATFORM", "-fPIC",
         "-c", c_dir / "byte_search.c", "-o", reference], check=True,
    )
    return reference, obj


def link_backends(args, directory, objects):
    wrapper = directory / "repeat.c"
    wrapper.write_text("""
#include <stdint.h>

extern int64_t index_of_bytes(uint8_t *, int64_t, uint8_t *, int64_t, int64_t);

int64_t repeat_search(uint8_t *needle, int64_t m, uint8_t *haystack,
                      int64_t n, int64_t start, int64_t count)
{
    int64_t checksum = 0;
    for (int64_t i = 0; i < count; i++)
        checksum += index_of_bytes(needle, m, haystack, n, start);
    return checksum;
}
""")
    implementations = []
    for name, obj in zip(("C", "native"), objects):
        so = directory / f"{name}.so"
        subprocess.run(
            [*args.cc, "-std=gnu11", "-O2", "-fPIC", "-shared",
             "-Wl,-z,defs", "-o", so, wrapper, obj], check=True,
        )
        library = ct.CDLL(str(so), mode=os.RTLD_LOCAL)
        library.index_of_bytes.argtypes = SEARCH_TYPES
        library.index_of_bytes.restype = I64
        library.repeat_search.argtypes = (*SEARCH_TYPES, I64)
        library.repeat_search.restype = I64
        implementations.append((name, library))
    return implementations


@contextmanager
def guarded_page():
    with mmap.mmap(-1, PAGE * 3, prot=mmap.PROT_READ | mmap.PROT_WRITE) as memory:
        base = ct.addressof(ct.c_char.from_buffer(memory))
        for address in (base, base + 2 * PAGE):
            if LIBC.mprotect(address, PAGE, 0) != 0:
                error = ct.get_errno()
                raise OSError(error, os.strerror(error))
        yield base + PAGE


def cases():
    rng = random.Random(20261203)
    # Sweep matching positions across full blocks and their partially repeated tails.
    for n in range(8, 66):
        for m in (1, 2, 3, 18, 19, 33, n + 1):
            needle = b"\xe7" + b"\xd3" * (m - 1)
            blank = bytes(n)
            last = n - m
            yield blank, needle, 0
            for pos in range(max(last + 1, 0)):
                haystack = blank[:pos] + needle + blank[pos + m:]
                yield haystack, needle, pos
                yield haystack, needle, pos + 1
    # Repeated matches, false positives at both ends, arbitrary bytes and larger skips.
    for _ in range(1200):
        m, n = rng.randint(1, 60), rng.randrange(280)
        alphabet = rng.choice((2, 7, 256))
        haystack = bytes(rng.randrange(alphabet) for _ in range(n))
        offset = rng.randint(0, n)
        needle = (haystack[offset:offset + m] if offset + m <= n and rng.randrange(2)
                  else bytes(rng.randrange(alphabet) for _ in range(m)))
        yield haystack, needle, rng.randint(0, n + 1)
    for m in (3, 18, 19, 37):
        needle = b"\xf5" + b"x" * (m - 2) + b"\xf5"
        decoy = b"\xf5" + b"y" * (m - 2) + b"\xf5"
        haystack = decoy * 5 + needle * 3
        for start in range(len(haystack) + 2):
            yield haystack, needle, start


def differential(implementations):
    with guarded_page() as needle_page, guarded_page() as haystack_page:
        for count, (haystack, needle, start) in enumerate(cases(), 1):
            n, m = len(haystack), len(needle)
            expected = haystack.find(needle, start)
            for end in (False, True):
                b = needle_page + (PAGE - m if end else 0)
                a = haystack_page + (PAGE - n if end else 0)
                ct.memmove(b, needle, m)
                ct.memmove(a, haystack, n)
                for name, library in implementations:
                    result = library.index_of_bytes(b, m, a, n, start)
                    if result != expected:
                        raise ValueError(f"{name} case {count} ({n=}, {m=}, {start=}): "
                                         f"got {result}, expected {expected}")
    print(f"ByteSearch: {count} cases matched reference in C and native, at both guard-page edges")


def benchmark(implementations, runs):
    needle = b"\xf5" + b"x" * 17 + b"\xf5"
    decoy = b"\xf5" + b"y" * 17 + b"\xf5"
    short_needle = b"\xf5" + b"x" * 16 + b"\xf5"
    short_decoy = b"\xf5" + b"x" * 15 + b"y\xf5"
    workloads = (
        ("scalar hit", b"0123456789", b"567", 2, 2_000_000),
        ("vector tail hit", bytes(94) + needle, needle, 3, 800_000),
        ("long miss", bytes(128 * 1024), needle, 0, 8000),
        ("false candidates", decoy * 127 + needle, needle, 0, 3000),
        ("short middle", short_decoy * 127 + short_needle, short_needle, 0, 3000),
    )
    over_budget = []
    print(f"{'workload':<18} {'C -O2 (ms)':>10} {'native (ms)':>12} {'delta':>9}")
    for label, haystack, needle, start, count in workloads:
        a = ct.create_string_buffer(haystack)
        b = ct.create_string_buffer(needle)
        args = (b, len(needle), a, len(haystack), start, count)
        expected = haystack.find(needle, start) * count
        timings = [[], []]
        for run in range(-1, runs):
            for i in ((0, 1) if run % 2 == 0 else (1, 0)):
                name, library = implementations[i]
                t = process_time_ns()
                result = library.repeat_search(*args)
                elapsed = process_time_ns() - t
                if result != expected:
                    raise ValueError(f"{name} {label}: checksum {result}, expected {expected}")
                if run >= 0:
                    timings[i].append(elapsed)
        c_ns, native_ns = map(median, timings)
        ratio = native_ns / c_ns
        print(f"{label:<18} {c_ns / 1e6:10.3f} {native_ns / 1e6:12.3f} {ratio - 1:+9.1%}")
        if ratio > 1.05:
            over_budget.append(label)
    return over_budget


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("vm", type=Path)
    parser.add_argument("--bench", action="store_true", help="report paired process CPU medians")
    gate = parser.add_mutually_exclusive_group()
    gate.add_argument("--check", action="store_true",
                      help="fail on >5%% native CPU-time slowdown or >20%% object code growth vs GCC")
    gate.add_argument("--size-only", action="store_true",
                      help="enforce the +20%% object code-size limit without timings")
    parser.add_argument("--runs", type=int, default=11)
    parser.add_argument("--cpu", type=int, help="benchmark CPU (default: first allowed)")
    parser.add_argument("--build-dir", type=Path, help="keep generated files in its byte-search subdirectory")
    args = parser.parse_args()
    args.image, args.vm = args.image.resolve(), args.vm.resolve()
    args.cc = shlex.split(os.environ.get("CC") or "cc")
    if args.runs < 3 or args.runs % 2 == 0:
        parser.error("--runs must be odd and at least 3")
    faulthandler.enable()
    try:
        with tempfile.TemporaryDirectory(prefix="native-byte-search-") as tmp:
            directory = args.build_dir.resolve() / "byte-search" if args.build_dir else Path(tmp)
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
            implementations = link_backends(args, directory, objects)
            differential(implementations)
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
                    parser.exit(1, f"native ByteSearch: >5% slower: {', '.join(over_budget)}\n")
            return size_status
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"native ByteSearch: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
