# Native Lowtalk

Lowtalk's native backend emits GNU assembly for x86-64 Linux. The existing C backend remains the default.

## Pipeline

Both backends use `VMTranslator` to assign symbols, infer signatures and lower Lowtalk to typed trees. The native backend turns those trees into assembly, including ELF function and data symbols. GNU `as` assembles an ELF relocatable object. No generated C or C compiler is used in this translation step.

## Compile a module

With Python 3, GNU binutils and the usual VM build tools, build the bootstrap VM and development image from the repository root. Then translate the [sample](../src/Tests-VM/LowtalkSample.st):

```sh
make fresh-image
tools/native-lowtalk.py -o build/lowtalk-sample.o LowtalkSample
cc -o build/lowtalk-sample build/lowtalk-sample.o
./build/lowtalk-sample extra
```

The sample exports `main`; its output includes `sum=55` and `argc=2`. Here `cc` links the object with the system startup files and libc; it does not compile the module. Pass `-S -o build/lowtalk-sample.s` instead to keep the assembly. The CLI accepts `--vm` and `--image` to use a different bootstrap VM and image, and `--load` to file in additional source before translation.

`make native-lowtalk` uses an existing image and writes `build/native-lowtalk.o` from [NativeLowtalkKernels](../src/Tests-VM/NativeLowtalkKernels.st) by default. Override `NATIVE_LOWTALK_MODULES` and `NATIVE_LOWTALK_OBJECT` to choose the classes and output.

## Target and ABI

The target is Linux x86-64 ELF using the System V LP64 ABI. ABI tests cover integer, pointer and scalar floating-point calls, stack arguments, callee-saved registers and variadic calls. Parameters and return values at call boundaries are scalar; other calling conventions are not supported. The backend does not compile C preambles or infer external struct layouts from headers; it uses explicit target layouts and rejects ones it does not know.

Native type parsing rejects `volatile` before it can be erased. Typedefs are registered eagerly, so even an unused typedef in the image can trigger this error.

## VM builds

### Mixed VM

```sh
make fresh-image
make -C vm mixed-smoke
```

`make -C vm mixed-vm` builds `vm/build/mixed/samaltak-mixed` without the smoke. It uses whole-VM signatures, assembles `JitFeedback` and `NativeCountedText`, and links them instead of their generated C objects. The rest of the VM stays C.

The smoke compares exports and boots both VMs on one image to check JIT tier-up, feedback roots across a full GC, and core FFI. It reports paired thread CPU-time medians, not a speed gate.

### Full headless VM

```sh
make fresh-image
tools/build-native-vm.py --vm vm/build/samaltak --image build/samaltak.image -o build/samaltak-native
build/samaltak-native build/samaltak.image --headless --eval '6 * 7'
tests/vm/native_headless_smoke.sh build/samaltak-native build/samaltak.image
```

On x86-64 Linux, the driver uses the bootstrap VM and development image to emit assembly for the headless modules and primitive table. GNU `as` and `ld` link a PIE with glibc development startup objects and system libraries. The driver neither generates C nor invokes a C compiler. The display platform is excluded.

With the bootstrap inputs built, `make native-headless-vm` builds the executable and `make test-native-headless` also runs the smoke. The smoke checks the primitive table, GC and a traced core FFI call under the interpreter, baseline JIT and optimizing JIT. Use `--diagnose` to report lowering errors without linking.

## Correctness and performance

```sh
make test-native-lowtalk
make bench-native-lowtalk CC=gcc
```

The tests compare the sample and ABI fixture against the simulator, probe glibc layouts, and compare native and C results for three kernels and production `ByteSearch`, including guard-page edges. The benchmark runs all kernel and `ByteSearch` workloads against generated C compiled at `-O2`. It measures warmed, alternating process CPU-time medians on one CPU, excluding setup. Both module comparisons run even if one fails. Each fails if any native median is more than 5% slower or if its module object code grows by more than 5%; the benchmark harness is not counted. Set `NATIVE_LOWTALK_BENCH_ARGS='--cpu 0 --runs 21'` to choose the CPU and sample count. Use `--bench` to report timings and size without the limits, or `--size-only` to check size without timings:

```sh
CC=gcc python3 tests/vm/native_lowtalk_test.py build/samaltak.image vm/build/samaltak --size-only
CC=gcc python3 tests/vm/native_lowtalk_byte_search_test.py build/samaltak.image vm/build/samaltak --size-only
```

Both comparisons measured native compiler `1ff516e` on AMD EPYC 7B13 against GCC 12.2.0.

Both module runs used 11 alternating pairs on CPU 0 with C `-O2`. The gate fails a workload if its native median exceeds 1.05 times its C median. Six of eight workloads passed both runs. Scalar hit and vector tail hit missed both.

| Workload | Native CPU time vs C, run 1 | Run 2 |
| --- | ---: | ---: |
| mix | +0.1% | -0.0% |
| partition | +2.3% | +2.2% |
| tree | +2.0% | +1.5% |
| `ByteSearch` scalar hit | +38.0% | +38.2% |
| vector tail hit | +19.2% | +18.2% |
| long miss | -12.8% | -14.3% |
| false candidates | +3.2% | +4.6% |
| short middle | -26.9% | -28.8% |

### Whole-VM comparison

With the native headless executable built above, choose an allowed CPU in place of `0`:

```sh
make -C vm BUILD=build/headless-c CC=gcc NO_PLATFORM=1 NO_PGO=1
python3 vm/tests/bench/native-headless.py build/samaltak.image \
  vm/build/headless-c/samaltak build/samaltak-native \
  --bootstrap vm/build/samaltak --cpu 0 --pairs 5 --check
```

The bootstrap loads the checked-in AWFY workloads into a temporary image shared by both VMs. Omit `--bootstrap` for an image that already has them. The runner checks Storage, Richards and cold method execution, reports each JIT mode separately and distinguishes timed work from whole-process CPU time.
`--check` enforces both the 5% executable code-size limit and the 5% phase CPU-time median limit in every selected mode. Paired deltas and whole-process time are informational. Both checks run even if either exceeds its limit.

The full headless comparison (not mixed) used five alternating pairs per mode on CPU 1, with the same image and settings and C built at `-O2 -flto=auto` without PGO; the cold phase measures first sends to 512 new methods, including JIT compilation when enabled.

| Mode (median CPU ms, C / native) | Warm Storage | Warm Richards | Cold methods | Whole process |
| --- | ---: | ---: | ---: | ---: |
| Interpreter | 78.67 / 155.25 | 92.98 / 157.75 | 0.43 / 0.71 | 348.66 / 600.12 |
| Baseline JIT | 21.69 / 21.78 | 18.41 / 18.49 | 3.24 / 5.36 | 137.26 / 163.22 |
| Eager optimizing JIT | 15.90 / 16.65 | 18.41 / 19.11 | 15.11 / 26.21 | 233.40 / 343.71 |

Warm Storage and Richards passed in both JIT modes. All three interpreter phases and cold methods under both JITs missed the 5% gate; whole-VM parity was not reached.

### Code-size metric

Use equivalent x86-64 Linux builds. The headless reference above uses the VM's GCC defaults (`-O2 -g -flto=auto`, no PGO); the module references use `-O2 -fPIC` on the same generated modules linked into the benchmark. The gate sums on-disk section bytes with both ELF `SHF_ALLOC` and `SHF_EXECINSTR`, excluding `NOBITS`. This includes cold code and executable sections outside `.text`, but not debug info or read-only data without execute flags. Exactly +5% passes. The exact `.text` section and file bytes after `strip --strip-all` into temporary outputs are informational; neither input is modified.

```sh
python3 vm/tests/bench/native-headless.py --size-only vm/build/headless-c/samaltak build/samaltak-native
python3 tests/vm/native_code_size_test.py
```

Size for native compiler `1ff516e` against GCC 12.2.0 (bytes, GCC / native):

| Comparison | Executable sections | Change | `.text` | Stripped file |
| --- | ---: | ---: | ---: | ---: |
| Kernels object | 2,932 / 3,330 | +13.57% | 2,932 / 3,330 | 3,880 / 3,824 |
| ByteSearch object | 880 / 1,092 | +24.09% | 880 / 1,092 | 1,664 / 1,584 |
| Headless VM | 1,300,904 / 3,638,699 | +179.71% | 1,299,776 / 3,637,531 | 1,411,296 / 3,696,648 |

None met the code-size limit.
