#!/usr/bin/env python3
"""Check specialization, inline argument semantics and outline linkage."""

import ctypes as ct
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from native_lowtalk_test import ROOT
from native_lowtalk_recursion_test import st_string


def test(directory, image, vm):
    closed, opened = (directory / name for name in ("closed.s", "open.s"))
    subprocess.run([vm, image, "--headless", "--eval", f"""
        [| translator modules |
         modules := {{LowtalkNativeOutlineSample. LowtalkNativeOutlineRelay}}.
         translator := VMTranslator modules: modules header: 'outline'.
         translator setArch: #x86_64; setOS: #linux.
         File writeText: (translator nativeModuleForModules: modules outlining: true) assembly
             to: {st_string(closed)}.
         File writeText: translator nativeAssembly to: {st_string(opened)}.
         Smalltalk quit: 0]
            on: Error do: [:e |
                Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                Smalltalk quit: 1]"""], cwd=ROOT, check=True)
    text = closed.read_text()
    call_targets = set(re.findall(r"\bcall (lt_outline_\d+)\b", text))
    assert len(call_targets) >= 4, call_targets
    assert not re.search(r"\bcall lt_outline_\d+", opened.read_text())
    assert not re.search(r"^\s*\.globl state$", text, re.M)
    for function in ("lt_outline_global", "lt_outline_block", "lt_outline_aliased",
                     "lt_outline_dead", "lt_outline_atomic", "lt_outline_empty"):
        body = text.split(f"\n{function}:\n", 1)[1].split(f".size {function},", 1)[0]
        assert "call lt_outline_" not in body, (function, body)

    libraries = []
    sizes = []
    for assembly in (closed, opened):
        obj, so = (assembly.with_suffix(ext) for ext in (".o", ".so"))
        subprocess.run(["as", "--64", "--fatal-warnings", "-o", obj, assembly], check=True)
        subprocess.run(["ld", "-shared", "-z", "text", "-o", so, obj], check=True)
        if assembly == closed:
            defined = subprocess.check_output(["nm", "--defined-only", so], text=True)
            assert call_targets <= set(re.findall(r"\b(lt_outline_\d+)$", defined, re.M))
        symbols = subprocess.check_output(["nm", "-D", so], text=True)
        assert re.findall(r"\b(lt_outline_\d+)$", symbols, re.M) == ["lt_outline_1"]
        sections = subprocess.check_output(["size", "-A", so], text=True)
        sizes.append(int(re.search(r"^\.text\s+(\d+)", sections, re.M)[1]))
        libraries.append(ct.CDLL(str(so)))
    assert sizes[0] < sizes[1], sizes

    cases = {
        "effects": 2, "types": 2, "global": 2, "block": 1, "pointer": 1,
        "lifetime": 1, "aliased": 1, "dead": 2, "machine_dead": 2, "empty": 0, "provenance": 1, "atomic": 2,
    }
    for name, argc in cases.items():
        functions = [getattr(lib, "lt_outline_" + name) for lib in libraries]
        for fn in functions:
            fn.argtypes = [ct.c_uint64] * argc
            if name == "atomic":
                fn.argtypes = [ct.c_int, ct.c_uint64]
            fn.restype = ct.c_uint64
        for a in range(40):
            for b in (0, 1, 17, 0xDEADBEEF, 2**64 - 1):
                args = (a, b)[:argc]
                result = functions[0](*args)
                assert result == functions[1](*args), (name, args)
                if name == "empty":
                    assert result == 2
                if name == "aliased":
                    assert result == 4 * (a & 7)
    print(f"native outlining: argument effects, specialization and linkage passed (.text {sizes[1]} -> {sizes[0]})")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(Path(tmp), *(Path(p).resolve() for p in sys.argv[1:]))
