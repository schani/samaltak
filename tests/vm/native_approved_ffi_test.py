#!/usr/bin/env python3
"""Exercise generated approved FFI lookup and witnesses without a C compiler."""

import ctypes
import os
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]


def generate(image, vm, output):
    path = str(output).replace("'", "''")
    subprocess.run([vm, image, "--headless", "--load", ROOT / "src/VM-Translator", "--eval", f"""
        [| translator emitter core platform rows s dispatch |
         translator := VMTranslator modules: {{FFIPrimitives. SDLPlatform}} header: 'probe'.
         emitter := LTNativeModule new instVarNamed: 'strings' put: Dictionary new; yourself.
         core := translator moduleFor: FFIPrimitives.
         platform := translator moduleFor: SDLPlatform.
         rows := TApprovedFFI fromFunctions: {{
             core functionAt: #nativeFloatPrintString:into:capacity:.
             core functionAt: #nativeTestWritablePair:length:marker:status:second:length:.
             platform functionAt: #ffiFilePosition:
         }}.
         s := WriteStream on: String new.
         {{core. platform}} with: #(ffiApprovedCore:signature:into: ffiApprovedPlatform:signature:into:)
             do: [:module :selector |
                dispatch := module functionAt: selector.
                s nextPutAll: (LTNativeApprovedFFI assemblyFor: (TCFunction new
                    setFunction: dispatch locals: #() body: nil; yourself)
                    rows: (rows select: [:row | row owner = module name]) on: emitter).
                s nextPutAll: '.globl '; nextPutAll: dispatch cName; lf].
         emitter emitStringsOn: s.
         File writeText: s contents to: '{path}'.
         Smalltalk quit: 0] on: Error do: [:e |
            Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
            Smalltalk quit: 1]
    """], check=True, cwd=ROOT)
    # Test targets only: make the mixed FP/integer arguments independently observable.
    with output.open("a") as stream:
        stream.write("""
            .text
        native_float_print_string:
            cvttsd2sil %xmm0, %eax
            movb %al, (%rdi)
            addl %esi, %eax
            ret
        ffi_file_position:
            movq %rdi, %rax
            ret
            .section .note.GNU-stack,"",@progbits
        """)


def probe(library):
    os.environ.pop("SAMALTAK_FFI_NATIVE_TRACE", None)
    os.environ["SAMALTAK_FFI_TEST_EXPORTS"] = "1"
    core = library.ffi_approved_core
    platform = library.ffi_approved_platform
    for dispatch in (core, platform):
        dispatch.argtypes = [ctypes.c_char_p, ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint64)]
        dispatch.restype = ctypes.c_int32
    name = b"core_float_print_string"
    target = ctypes.c_uint64()
    invoke = ctypes.CFUNCTYPE(ctypes.c_int32, ctypes.c_double,
                              ctypes.POINTER(ctypes.c_uint8), ctypes.c_uint64)
    payload = ctypes.c_uint8()
    for bogus_name, signature in ((name + b"x", 0x691), (name, 0x681),
                                  (b"ffi_test_writable_pair", 0x96193)):
        target.value = 42
        assert core(bogus_name, signature, ctypes.byref(target)) == 0
        assert target.value == 42
    for signature in (0x3C, 0x33):
        assert platform(b"platform_files_position", signature, ctypes.byref(target)) == 1529
        signed = ctypes.CFUNCTYPE(ctypes.c_int64, ctypes.c_int64)
        assert signed(target.value)(-12345678901234) == -12345678901234
    with tempfile.TemporaryFile() as log:
        stderr = os.dup(2)
        try:
            os.dup2(log.fileno(), 2)
            addresses = []
            for trace in ("0", "11", "1"):
                os.environ["SAMALTAK_FFI_NATIVE_TRACE"] = trace
                assert core(name, 0x691, ctypes.byref(target)) == 1085
                addresses.append(target.value)
                assert invoke(target.value)(17.0, ctypes.byref(payload), 34) == 51
                assert payload.value == 17
            assert addresses[0] == addresses[1] != addresses[2]
        finally:
            os.dup2(stderr, 2)
            os.close(stderr)
        log.seek(0)
        assert log.read() == b"\nffi-native-entry 1085\n"


def main(image, vm):
    with tempfile.TemporaryDirectory(prefix="native-approved-ffi-") as tmp:
        assembly = Path(tmp) / "ffi.s"
        obj = assembly.with_suffix(".o")
        library = assembly.with_suffix(".so")
        generate(image, vm, assembly)
        subprocess.run(["as", "--64", "--fatal-warnings", "-o", obj, assembly], check=True)
        subprocess.run(["ld", "-shared", "--fatal-warnings", "-z", "defs", "-o", library, obj, "-lc"], check=True)
        probe(ctypes.CDLL(str(library)))
    print("native approved FFI: matches, rejects, and forwards")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(f"usage: {sys.argv[0]} IMAGE VM")
    main(*map(lambda path: Path(path).resolve(), sys.argv[1:]))
