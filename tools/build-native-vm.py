#!/usr/bin/env python3
"""Build the x86-64 Linux headless VM from Lowtalk using GNU as and ld."""

import argparse
from pathlib import Path
import platform
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def st_string(value):
    return "'" + str(value).replace("'", "''") + "'"


def translate(args, assembly):
    if args.diagnose:
        action = "translator nativeHeadlessDiagnose"
    else:
        action = f"File writeText: translator nativeHeadlessAssembly to: {st_string(assembly)}"
    expression = f"""
        [| translator |
         translator := VMTranslator nativeLinuxX86Translator.
         {action}.
         Smalltalk quit: 0]
            on: Error do: [:e |
                Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                Smalltalk quit: 1]
    """
    command = [args.vm.resolve(), args.image.resolve(), "--headless"]
    for package in ("VM-Lowtalk", "VM-Core", "VM-Jit", "VM-Platform", "VM-Translator"):
        command.extend(("--load", ROOT / "src" / package))
    for source in args.load:
        command.extend(("--load", source.resolve()))
    result = subprocess.run([*command, "--eval", expression], cwd=ROOT)
    if result.returncode:
        raise ValueError(f"bootstrap VM exited with status {result.returncode}")


def system_file(directories, name):
    for directory in directories:
        path = directory / name
        if path.is_file():
            return path
    raise ValueError(f"cannot locate glibc linker input {name}")


def link(assembly, executable):
    obj = assembly.with_suffix(".o")
    subprocess.run(["as", "--64", "--fatal-warnings", "-o", obj, assembly], check=True)
    linker = ["ld", "-m", "elf_x86_64"]
    sysroot = Path(subprocess.check_output([*linker, "--print-sysroot"], text=True).strip() or "/")
    script = subprocess.check_output([*linker, "--verbose"], text=True)
    dirs = [
        (sysroot / path[2:]) if path.startswith("=/") else Path(path)
        for path in re.findall(r'SEARCH_DIR\("([^"]+)"\)', script)
    ]
    loader = system_file(dirs, "ld-linux-x86-64.so.2")
    startup = [system_file(dirs, name) for name in ("Scrt1.o", "crti.o")]
    subprocess.run([
        *linker, "-pie", "--dynamic-linker", loader,
        "-z", "text", "-z", "noexecstack", "--fatal-warnings",
        "-o", executable, *startup, obj, "-lm", "-lpthread", "-ldl", "-lc", system_file(dirs, "crtn.o"),
    ], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vm", type=Path, default=ROOT / "vm/build/samaltak", help="existing bootstrap VM")
    parser.add_argument("--image", type=Path, default=ROOT / "build/samaltak.image",
                        help="existing development image with the Smalltalk compiler")
    parser.add_argument("--load", type=Path, action="append", default=[], metavar="SOURCE",
                        help="load a source file or package over the development image")
    parser.add_argument("--diagnose", action="store_true", help="report native lowering failures without linking")
    parser.add_argument("-o", type=Path, default=ROOT / "build/samaltak-native", metavar="OUTPUT")
    args = parser.parse_args()
    if (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        parser.error("requires an x86-64 Linux host")
    try:
        if args.diagnose:
            translate(args, None)
            return
        output = args.o.resolve()
        if output in (args.vm.resolve(), args.image.resolve()):
            raise ValueError("output must not overwrite the bootstrap VM or image")
        with tempfile.TemporaryDirectory(prefix=".native-vm-", dir=output.parent) as directory:
            assembly = Path(directory) / "samaltak.s"
            executable = Path(directory) / "samaltak"
            translate(args, assembly)
            link(assembly, executable)
            executable.replace(output)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"build-native-vm: {error}\n")


if __name__ == "__main__":
    main()
