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

The headless executable shares repeated statement-position inline expansions through private calls. The specialization keeps the original parameter types and constants. Calls are selected after normal inline argument evaluation; block arguments, substituted globals, addressable locals, interpreter dispatch and caller-lifetime storage stay inline. C and open native module builds still expand inline methods at their use sites.

With the bootstrap inputs built, `make native-headless-vm` builds the executable and `make test-native-headless` also runs the smoke. The smoke checks the primitive table, GC and a traced core FFI call under the interpreter, baseline JIT and optimizing JIT. Use `--diagnose` to report lowering errors without linking.

## Correctness and performance

```sh
make test-native-lowtalk
make bench-native-lowtalk CC=gcc
```

The tests compare the sample and ABI fixture against the simulator, probe glibc layouts, and compare native and C results for three kernels and production `ByteSearch`, including guard-page edges. The benchmark runs all kernel and `ByteSearch` workloads against generated C compiled at `-O2`. It measures warmed, alternating process CPU-time medians on one CPU, excluding setup. Both module comparisons run even if one fails. Each fails if any native CPU-time median is more than 5% above GCC's or its module object code is more than 20% larger; the benchmark harness is not counted. Set `NATIVE_LOWTALK_BENCH_ARGS='--cpu 0 --runs 21'` to choose the CPU and sample count. Use `--bench` to report timings and size without the limits, or `--size-only` to check size without timings:

```sh
CC=gcc python3 tests/vm/native_lowtalk_test.py build/samaltak.image vm/build/samaltak --size-only
CC=gcc python3 tests/vm/native_lowtalk_byte_search_test.py build/samaltak.image vm/build/samaltak --size-only
```

Both comparisons measured native compiler `4b69dd9` on AMD EPYC 7B13 against GCC 12.2.0.

Both module runs used 11 alternating pairs on CPU 0 with C `-O2`. The gate fails a workload if its native median exceeds 1.05 times its C median. Six of eight workloads passed both runs. Scalar hit and vector tail hit missed both.

| Workload | Native CPU time vs C, run 1 | Run 2 |
| --- | ---: | ---: |
| mix | +0.0% | -0.0% |
| partition | +2.1% | +2.2% |
| tree | +2.6% | +1.8% |
| `ByteSearch` scalar hit | +38.2% | +38.1% |
| vector tail hit | +17.2% | +18.1% |
| long miss | -15.0% | -18.5% |
| false candidates | +3.2% | +3.9% |
| short middle | -28.6% | -28.1% |

### Whole-VM comparison

With the native headless executable built above, choose an allowed CPU in place of `0`:

```sh
make -C vm BUILD=build/headless-c CC=gcc NO_PLATFORM=1 NO_PGO=1
python3 vm/tests/bench/native-headless.py build/samaltak.image \
  vm/build/headless-c/samaltak build/samaltak-native \
  --bootstrap vm/build/samaltak --cpu 0 --pairs 5 --check
```

The bootstrap loads the checked-in AWFY workloads into a temporary image shared by both VMs. Omit `--bootstrap` for an image that already has them. The runner checks Storage, Richards and cold method execution, reports each JIT mode separately and distinguishes timed work from whole-process CPU time.
`--check` enforces the +20% executable code-size limit and the +5% phase CPU-time median limit in every selected mode. Paired deltas and whole-process time are informational. Both checks run even if either exceeds its limit.

The full headless comparison (not mixed) used five alternating pairs per mode on CPU 1, with the same image and settings and C built at `-O2 -flto=auto` without PGO; the cold phase measures first sends to 512 new methods, including JIT compilation when enabled.

| Mode (median CPU ms, C / native) | Warm Storage | Warm Richards | Cold methods | Whole process |
| --- | ---: | ---: | ---: | ---: |
| Interpreter | 79.26 / 141.97 | 93.94 / 148.86 | 0.38 / 0.60 | 347.95 / 554.30 |
| Baseline JIT | 21.41 / 21.60 | 18.30 / 18.21 | 3.28 / 5.51 | 137.33 / 171.29 |
| Eager optimizing JIT | 16.09 / 17.01 | 17.89 / 18.89 | 14.51 / 25.00 | 229.36 / 343.68 |

Warm Storage and Richards passed under the baseline JIT. The other seven phases missed the speed gate in this run. An 11-pair repeat on CPU 0 also passed eager Richards (1.2% faster than GCC); eager Storage remained 5.7% slower.

### Code-size metric

Use equivalent x86-64 Linux builds. The headless reference above uses the VM's GCC defaults (`-O2 -g -flto=auto`, no PGO); the module references use `-O2 -fPIC` on the same generated modules linked into the benchmark. The gate sums on-disk section bytes with both ELF `SHF_ALLOC` and `SHF_EXECINSTR`, excluding `NOBITS`. This includes cold code and executable sections outside `.text`, but not debug info or read-only data without execute flags. At most 120% of GCC's code size passes, including exactly +20%. The exact `.text` section and file bytes after `strip --strip-all` into temporary outputs are informational; neither input is modified.

```sh
python3 vm/tests/bench/native-headless.py --size-only vm/build/headless-c/samaltak build/samaltak-native
python3 tests/vm/native_code_size_test.py
```

Size for native compiler `4b69dd9` against GCC 12.2.0 (bytes, GCC / native):

| Comparison | Executable sections | Change | Size gate | `.text` | Stripped file |
| --- | ---: | ---: | --- | ---: | ---: |
| Kernels object | 2,932 / 3,330 | +13.57% | Pass | 2,932 / 3,330 | 3,880 / 3,824 |
| ByteSearch object | 880 / 1,071 | +21.70% | Fail | 880 / 1,071 | 1,664 / 1,568 |
| Headless VM | 1,300,904 / 1,449,545 | +11.43% | Pass | 1,299,776 / 1,448,377 | 1,411,296 / 1,505,288 |
