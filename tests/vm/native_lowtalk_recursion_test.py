#!/usr/bin/env python3
"""Compare bounded recursive expansion and its fallbacks with generated C."""

import ctypes as ct
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

from native_lowtalk_test import ROOT


def st_string(path):
    return "'" + str(path).replace("'", "''") + "'"


def test(directory, image, vm):
    assembly, obj = (directory / name for name in ("recursion.s", "recursion.o"))
    c_dir = directory / "c"
    c_so, native_so = (directory / name for name in ("c.so", "native.so"))
    subprocess.run([vm, image, "--headless", "--eval", f"""
        [| translator |
         translator := VMTranslator modules: {{NativeLowtalkRecursionSample}} header: 'recursion'.
         translator setArch: #x86_64; setOS: #linux.
         File writeText: translator nativeAssembly to: {st_string(assembly)}.
         translator setArch: #x86_64; writeTo: {st_string(c_dir)}.
         Smalltalk quit: 0]
            on: Error do: [:e |
                Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                Smalltalk quit: 1]"""], cwd=ROOT, check=True)
    subprocess.run(["as", "--64", "--fatal-warnings", "-o", obj, assembly], check=True)
    subprocess.run(["ld", "-shared", "-z", "text", "-o", native_so, obj], check=True)
    subprocess.run([*shlex.split(os.environ.get("CC") or "cc"), "-std=gnu11", "-O2", "-fPIC",
                    "-include", "string.h", "-shared", "-o", c_so,
                    c_dir / "native_lowtalk_recursion_sample.c"], check=True)
    libraries = ct.CDLL(str(c_so)), ct.CDLL(str(native_so))
    text = assembly.read_text()

    def expanded(name):
        body = text.split(f"\n{name}:\n", 1)[1].split(f".size {name},", 1)[0]
        return re.search(r"^\.L.*\.recur:$", body, re.M) is not None

    assert expanded("fibonacci"), "pure recursion was not expanded"
    for name in ("recursive_effects", "recursive_edge", "lt_public_fibonacci"):
        assert not expanded(name), f"expanded unsupported recursion: {name}"

    def bind(library, name, result):
        fn = getattr(library, name)
        fn.argtypes = [ct.c_int32]
        fn.restype = result
        return fn

    for library in libraries:
        fib = bind(library, "lt_fibonacci", ct.c_int32)
        public_fib = bind(library, "lt_public_fibonacci", ct.c_int32)
        count = bind(library, "lt_recursive_effects", ct.c_uint64)
        edge = bind(library, "lt_recursive_edge", ct.c_int32)
        a, b = 0, 1
        for n in range(23):
            assert fib(n) == public_fib(n) == a, f"Fibonacci({n})"
            a, b = b, a + b
        for n in range(-2, 23):
            expected = 0
            for i in range(n, 0, -1):
                expected = expected * 3 + i
            assert count(n) == expected, f"effects({n})"
        for n in range(-2**31, -2**31 + 20, 2):
            assert edge(n) == -2**31, f"signed boundary({n})"
    print("native recursive expansion: Fibonacci, effects, overflow and linkage matched C")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(Path(tmp), *(Path(p).resolve() for p in sys.argv[1:]))
