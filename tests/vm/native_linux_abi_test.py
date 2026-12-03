#!/usr/bin/env python3
"""Check the native Linux ABI against glibc headers (tests only)."""

import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def assertions(facts):
    for line in facts.splitlines():
        kind, name, *args, expected = line.split("\t")
        ctype = f"(r parse: '{name}')"
        if kind == "macro":
            expression = f"(abi macro: '{name}' ifAbsent: [nil])"
        elif kind == "offset":
            expression = f"(abi offsetOf: '{args[0]}' in: {ctype})"
        elif kind == "storage":
            expression = f"(abi sizeOf: (abi storageTypeOf: '{args[0]}' in: {ctype} logicalType: (r parse: 'int32_t')))"
        else:
            selector = "sizeOf:" if kind == "size" else "alignmentOf:"
            expression = f"(abi {selector} {ctype})"
        yield f"{expression} = {expected} ifFalse: [Error signal: '{kind} of {name} {' '.join(args)}']."


def verify(image, vm, facts):
    checks = "\n".join(assertions(facts))
    subprocess.run(
        [vm, image, "--headless", "--load", HERE / "native_linux_abi.st", "--eval", f"""
            [| abi r |
             CTypeRegistry reset.
             r := CTypeRegistry default.
             abi := LTNativeLinuxABI.
             {checks}
             (abi macro: 'MAP_JIT' ifAbsent: [nil]) notNil ifTrue: [Error signal: 'accepted MAP_JIT'].
             #('FILE' 'struct lt_abi_unknown' 'LTABIUnknownMember') do: [:name |
                 ([abi sizeOf: (r parse: name). false] on: TranslationError do: [:e | true])
                    ifFalse: [Error signal: 'accepted ' , name]].
             ([abi offsetOf: 'bogus' in: (r parse: 'struct timeval'). false]
                 on: TranslationError do: [:e | true]) ifFalse: [Error signal: 'accepted unknown field'].
             Smalltalk quit: 0]
                on: Error do: [:e |
                    Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                    Smalltalk quit: 1]"""],
        check=True,
    )


def main(image, vm):
    compiler = [*shlex.split(os.environ.get("CC") or "cc"), "-std=gnu11", "-pthread",
                "-Wall", "-Wextra", "-Werror"]
    source = HERE / "native_linux_abi_probe.c"
    with tempfile.TemporaryDirectory(prefix="native-linux-abi-") as tmp:
        probe = Path(tmp) / "probe"
        obj = Path(tmp) / "native.o"
        subprocess.run([*compiler, source, "-o", probe], check=True)
        verify(image, vm, subprocess.check_output([probe], text=True))
        subprocess.run(
            [sys.executable, ROOT / "tools/native-lowtalk.py", "--image", image, "--vm", vm,
             "--load", HERE / "native_linux_abi.st", "-o", obj, "LTABINativeProbe"],
            check=True,
        )
        subprocess.run([*compiler, "-DLT_ABI_NATIVE", source, obj, "-o", probe], check=True)
        subprocess.run([probe], stdout=subprocess.DEVNULL, check=True)
    print("native Linux ABI matches the glibc probe")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(f"usage: {sys.argv[0]} IMAGE VM")
    main(*sys.argv[1:])
