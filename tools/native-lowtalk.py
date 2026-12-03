#!/usr/bin/env python3
"""Translate Lowtalk classes from a Samaltak image to x86-64 ELF assembly or object code."""

import argparse
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def st_string(value):
    return "'" + str(value).replace("'", "''") + "'"


def evaluate(vm, image, expression, loads=()):
    command = [vm, image, "--headless"]
    for source in loads:
        command.extend(("--load", source.resolve()))
    subprocess.run([*command, "--eval", expression], check=True, cwd=ROOT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vm", type=Path, default=ROOT / "vm/build/samaltak")
    parser.add_argument("--image", type=Path, default=ROOT / "build/samaltak.image")
    parser.add_argument("--load", type=Path, action="append", default=[], metavar="SOURCE")
    parser.add_argument("--assembler", default="as", help="GNU x86-64 assembler (default: as)")
    parser.add_argument("-S", action="store_true", help="emit assembly instead of an object")
    parser.add_argument("-o", type=Path, required=True, metavar="OUTPUT")
    parser.add_argument("modules", nargs="+", metavar="MODULE", help="Lowtalk module class names")
    args = parser.parse_args()
    if not all(name.isascii() and name.isalnum() and name[0].isupper() for name in args.modules):
        parser.error("expected Smalltalk module class names")
    output = args.o.resolve()
    classes = ". ".join(args.modules)
    try:
        with tempfile.TemporaryDirectory(prefix=".lowtalk-", dir=output.parent) as directory:
            assembly = Path(directory) / "module.s"
            evaluate(args.vm.resolve(), args.image.resolve(), f"""
                [File writeText: (VMTranslator modules: {{{classes}}} header: 'lowtalk') nativeAssembly
                    to: {st_string(assembly)}.
                 Smalltalk quit: 0]
                    on: Error do: [:e |
                        Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                        Smalltalk quit: 1]""", args.load)
            if args.S:
                assembly.replace(output)
            else:
                obj = assembly.with_suffix(".o")
                subprocess.run([args.assembler, "--64", "--fatal-warnings", "-o", obj, assembly], check=True)
                obj.replace(output)
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"native-lowtalk: {Path(error.cmd[0]).name} exited with status {error.returncode}\n")
    except OSError as error:
        parser.exit(1, f"native-lowtalk: {error}\n")


if __name__ == "__main__":
    main()
