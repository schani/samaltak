#!/usr/bin/env python3
"""Exercise the native code-size gate using GNU binutils fixtures."""
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SIZER = ROOT / "tools/native_code_size.py"
HEADLESS = ROOT / "vm/tests/bench/native-headless.py"
spec = importlib.util.spec_from_file_location("native_headless", HEADLESS)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)
spec = importlib.util.spec_from_file_location("native_code_size", SIZER)
sizer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sizer)


class NativeCodeSizeTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)

    def assemble(self, name, extra=0, notes=200):
        path = self.work / f"{name}.o"
        subprocess.run(["as", "--64", "-o", path], check=True, text=True, input=f"""
            .text
            .globl _start
            _start: .space 40
            .section .text.unlikely,"ax",@progbits
            .space 60
            .section .cold_code,"ax",@progbits
            .if {extra}
            .space {extra}
            .endif
            .section .no_file_code,"ax",@nobits
            .space 200
            .section .not_allocated,"x",@progbits
            .space {notes}
            .section .rodata,"a",@progbits
            .space {notes}
            .section .debug_fake,"",@progbits
            .space {notes}
        """)
        return path

    def link(self, obj, *flags):
        path = obj.with_suffix(".elf")
        subprocess.run(["ld", *flags, "-o", path, obj], check=True, capture_output=True)
        return path

    def invoke(self, *args, script=SIZER, **kwargs):
        return subprocess.run([sys.executable, script, *args], capture_output=True, text=True, **kwargs)

    def test_sections_boundary_and_unmodified_inputs(self):
        reference = self.assemble("C")
        undersized = self.assemble("under-limit", extra=19)
        boundary = self.assemble("native 'quoted' ; gate", extra=20, notes=400)
        oversized = self.assemble("over", extra=21)
        original = tuple(path.read_bytes() for path in (reference, boundary))
        for obj, extra, status, verdict in ((undersized, 19, 0, "PASS"), (boundary, 20, 0, "PASS"),
                                            (oversized, 21, 1, "FAIL")):
            with self.subTest(extra=extra):
                result = self.invoke("--object", reference, obj)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertIn(f"GCC 100 B, native {100 + extra} B (+{extra}.00%; {verdict}, limit +20%)",
                              result.stdout)
                self.assertIn("# .text: GCC 40 B, native 40 B; stripped file:", result.stdout)
        self.assertEqual(tuple(path.read_bytes() for path in (reference, boundary)), original)
        self.assertEqual(self.invoke("--report-only", "--object", reference, oversized).returncode, 0)

    def test_bad_inputs_fail_closed(self):
        reference = self.assemble("C")
        good = reference.read_bytes()
        bad = self.work / "bad"
        for label, offset, replacement in (
            ("magic", 0, b"MZ"), ("class", 4, b"\x01"), ("big endian", 5, b"\x02"),
            ("machine", 18, struct.pack("<H", 183)), ("version", 20, bytes(4)),
            ("table bounds", 40, struct.pack("<Q", len(good))),
            ("section contents", struct.unpack_from("<Q", good, 40)[0] + 64 + 32,
             struct.pack("<Q", len(good))),
            ("section name", struct.unpack_from("<Q", good, 40)[0] + 64, b"\xff" * 4),
        ):
            with self.subTest(label):
                bad.write_bytes(good[:offset] + replacement + good[offset + len(replacement):])
                result = self.invoke("--object", reference, bad)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        for data in (b"", b"not an ELF", good[:100], good[:-1]):
            bad.write_bytes(data)
            self.assertEqual(self.invoke("--object", reference, bad).returncode, 2)
        subprocess.run(["as", "--64", "-o", bad], input=b".data\n.byte 1\n", check=True)
        for left, right in ((reference, bad), (bad, reference), (reference, reference),
                            (reference, self.work / "missing"), (reference, self.work)):
            self.assertEqual(self.invoke("--object", left, right).returncode, 2)
        self.assertEqual(self.invoke("--object", reference, self.assemble("missing-binutils"),
                                     env={**os.environ, "PATH": ""}).returncode, 2)

    def test_signalled_tool_fails_closed(self):
        reference, candidate = self.assemble("C"), self.assemble("native")
        actual_run = subprocess.run
        argv = [str(SIZER), "--object", str(reference), str(candidate)]
        for tool in ("readelf", "strip"):
            with self.subTest(tool):
                def killed(command, **kwargs):
                    if command[0] == tool:
                        return subprocess.CompletedProcess(command, -9, "", "")
                    return actual_run(command, **kwargs)

                with (patch.object(sys, "argv", argv), patch.object(subprocess, "run", side_effect=killed),
                      redirect_stderr(io.StringIO()) as err, self.assertRaises(SystemExit) as error):
                    sizer.main()
                self.assertEqual(error.exception.code, 2)
                self.assertIn(f"{tool} failed (-9)", err.getvalue())

    def test_executable_types_and_standalone_mode(self):
        obj = self.assemble("obj")
        executable = self.link(obj)
        pie = self.link(self.assemble("pie", extra=0), "-pie")
        shared = self.link(self.assemble("shared"), "-shared", "-e", "_start")
        result = self.invoke("--size-only", pie, executable, script=HEADLESS)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("# executable code size:", result.stdout)
        self.assertTrue(all(line.startswith("# ") for line in result.stdout.splitlines()))
        for extra, status in ((19, 0), (20, 0), (21, 1)):
            with self.subTest(extra=extra):
                candidate = self.link(self.assemble(f"extra{extra}", extra=extra))
                result = self.invoke("--size-only", executable, candidate, script=HEADLESS)
                self.assertEqual(result.returncode, status, result.stderr)
        bad_entry = self.work / "bad-entry"
        contents = bytearray(pie.read_bytes())
        struct.pack_into("<Q", contents, 24, 1)
        bad_entry.write_bytes(contents)
        bad_entry.chmod(0o755)
        for bad in (obj, shared, bad_entry):
            self.assertEqual(self.invoke("--size-only", executable, bad, script=HEADLESS).returncode, 2)
        self.assertEqual(self.invoke("--object", obj, executable).returncode, 2)
        pie.chmod(0o644)
        self.assertEqual(self.invoke(executable, pie).returncode, 2)

    def test_check_runs_both_gates_and_keeps_timing_csv(self):
        reference = self.link(self.assemble("C"))
        boundary = self.link(self.assemble("boundary", extra=20))
        oversized = self.link(self.assemble("oversized", extra=21))
        cpu = min(os.sched_getaffinity(0))
        run_subprocess = subprocess.run

        def emit_helper(*args, **kwargs):
            result = run_subprocess(*args, **kwargs, capture_output=True, text=True)
            print(result.stdout, end="")
            print(result.stderr, end="", file=sys.stderr)
            return result

        for candidate, native_time, check in (
            (boundary, 104, True), (boundary, 105, True), (boundary, 106, True),
            (oversized, 104, True), (oversized, 106, True), (oversized, 106, False),
        ):
            with self.subTest(candidate=candidate.name, native_time=native_time, check=check):
                slow = native_time > 105

                def fake_run(vm, *_):
                    time = native_time if vm == candidate else 100
                    return {phase: (time, 1, 8, 0, 0) for phase in runner.PHASES}, time

                out, err = io.StringIO(), io.StringIO()
                argv = [str(HEADLESS), "image", str(reference), str(candidate),
                        "--mode", "none", "--pairs", "1", "--cpu", str(cpu)]
                if check:
                    argv += ["--check"]
                status = 0
                with (patch.object(sys, "argv", argv), patch.object(runner.os, "sched_setaffinity"),
                      patch.object(runner, "run", side_effect=fake_run) as run,
                      patch.object(subprocess, "run", side_effect=emit_helper),
                      redirect_stdout(out), redirect_stderr(err)):
                    try:
                        status = runner.main() or 0
                    except SystemExit as error:
                        status = error.code
                self.assertEqual(status, int(check and (candidate == oversized or slow)))
                self.assertEqual(run.call_count, 2)
                lines = out.getvalue().splitlines()
                csv = [line for line in lines if not line.startswith("#")]
                self.assertEqual(csv[0], "pair,mode,vm,phase,cpu_us,scavenges,allocated_bytes,"
                                         "baseline_methods,opt_methods")
                self.assertEqual(len(csv), 9)
                self.assertEqual(any("# executable code size:" in line for line in lines), check)
                self.assertEqual("phase CPU-time medians >5% slower" in err.getvalue(), check and slow)


if __name__ == "__main__":
    unittest.main()
