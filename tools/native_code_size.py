#!/usr/bin/env python3
"""Compare native and GCC x86-64 ELF code size."""
import argparse
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

MAX_GROWTH_PERCENT = 20

# GNU readelf -W prints one row per section, with an optional name and flags.
SECTION = re.compile(
    r"\s*\[\s*(\d+)\] (?:(.*?)\s+)?(\S+)\s+[\da-f]{16}\s+([\da-f]+)\s+([\da-f]+)"
    r"\s+[\da-f]+\s+(?:([A-Za-z]+)\s+)?\d+\s+\d+\s+\d+"
)


def code_sections(path, relocatable):
    def require(condition, message):
        if not condition:
            raise ValueError(f"{path}: {message}")

    require(path.is_file(), "not a regular file")
    file_size = path.stat().st_size
    result = subprocess.run(["readelf", "-WhlS", "--", path.resolve()], capture_output=True,
                            encoding="ascii", errors="replace", env={**os.environ, "LC_ALL": "C"})
    # readelf can diagnose malformed input but still exit zero.
    require(result.returncode == 0 and not result.stderr,
            f"readelf failed ({result.returncode}): {result.stderr.strip()}")
    header, _, sections = result.stdout.partition("\nSection Headers:\n")
    header = dict((key.strip(), value.strip()) for key, _, value in
                  (line.partition(":") for line in header.splitlines()))
    require(header.get("Class") == "ELF64" and "little endian" in header.get("Data", "")
            and header.get("Machine") == "Advanced Micro Devices X86-64"
            and header.get("OS/ABI") in ("UNIX - System V", "UNIX - GNU", "UNIX - Linux")
            and header.get("Version") == "0x1" and header.get("Size of this header") == "64 (bytes)"
            and header.get("Size of section headers") == "64 (bytes)",
            "expected Linux x86-64 ELF64 with a section table")
    kind = header.get("Type", "")
    if relocatable:
        require(kind.startswith("REL ") and header.get("Number of program headers") == "0",
                "expected a relocatable object")
    else:
        require((kind.startswith("EXEC ") or kind == "DYN (Position-Independent Executable file)")
                and header.get("Size of program headers") == "56 (bytes)" and os.access(path, os.X_OK),
                "expected an executable")
        entry = int(header.get("Entry point address", "0"), 16)
        program = result.stdout.partition("\nProgram Headers:\n")[2].partition("\n\n")[0]
        mapped_entry = False
        for line in program.splitlines():
            fields = line.split()
            if not fields or fields[0] != "LOAD":
                continue
            offset, address, _, size, memsize = (int(value, 16) for value in fields[1:6])
            require(offset + size <= file_size and size <= memsize, "invalid load segment")
            mapped_entry |= "E" in "".join(fields[6:-1]) and address <= entry < address + size
        require(entry and mapped_entry, "expected a file-backed executable entry point")

    count = re.fullmatch(r"(\d+)(?: \((\d+)\))?", header.get("Number of section headers", ""))
    rows, separator, _ = sections.partition("\nKey to Flags:")
    rows = rows.splitlines()
    require(separator and count and len(rows) - 1 == int(count[2] or count[1]),
            "invalid section table")
    executable = text = 0
    spans = []
    for i, line in enumerate(rows[1:]):
        row = SECTION.fullmatch(line)
        require(row and int(row[1]) == i and "<corrupt>" not in line, "invalid section header")
        _, name, section_kind, offset, size, flags = row.groups()
        if section_kind in ("NULL", "NOBITS"):
            continue
        offset, size = int(offset, 16), int(size, 16)
        require(offset + size <= file_size, "section contents outside file")
        if size:
            spans.append((offset, offset + size))
        if flags and "A" in flags and "X" in flags:
            executable += size
        if name == ".text":
            text += size
    spans.sort()
    require(all(left[1] <= right[0] for left, right in zip(spans, spans[1:])),
            "overlapping section contents")
    require(executable > 0, "no on-disk executable code")
    return executable, text


def stripped_bytes(path, output):
    # -o leaves the input untouched, even if it is already stripped.
    result = subprocess.run(["strip", "--strip-all", "-o", output, "--", path.resolve()],
                            capture_output=True, text=True)
    if result.returncode or result.stderr:
        raise ValueError(f"{path}: strip failed ({result.returncode}): {result.stderr.strip()}")
    return output.stat().st_size


def main():
    parser = argparse.ArgumentParser(
        description=f"Check that native x86-64 ELF code is at most {MAX_GROWTH_PERCENT}% larger than GCC's."
    )
    parser.add_argument("reference", type=Path, help="equivalent GCC -O2 build")
    parser.add_argument("native", type=Path)
    parser.add_argument("--object", action="store_true", help="compare relocatable objects, not executables")
    parser.add_argument("--report-only", action="store_true", help="report size without enforcing the limit")
    args = parser.parse_args()
    try:
        paths = (args.reference, args.native)
        sizes = [code_sections(path, args.object) for path in paths]
        if args.reference.samefile(args.native):
            raise ValueError("pass two distinct ELF files")
        with TemporaryDirectory(prefix="native-size-") as work:
            stripped = [stripped_bytes(path, Path(work) / str(i)) for i, path in enumerate(paths)]
    except (OSError, ValueError) as error:
        parser.exit(2, f"native code size: {error}\n")

    (reference, ref_text), (native, nat_text) = sizes
    over_budget = 100 * native > (100 + MAX_GROWTH_PERCENT) * reference
    verdict = "FAIL" if over_budget else "PASS"
    kind = "object" if args.object else "executable"
    print(f"# {kind} code size: GCC {reference} B, native {native} B "
          f"({native / reference - 1:+.2%}; {verdict}, limit +{MAX_GROWTH_PERCENT}%)")
    print(f"# .text: GCC {ref_text} B, native {nat_text} B; "
          f"stripped file: GCC {stripped[0]} B, native {stripped[1]} B (informational)")
    return int(over_budget and not args.report_only)


if __name__ == "__main__":
    raise SystemExit(main())
