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
make bench-native-lowtalk
```

The tests compare the sample and ABI fixture against the simulator, probe glibc layouts, and compare native and C results for three kernels and production `ByteSearch`, including guard-page edges. The benchmark runs all kernel and `ByteSearch` workloads against generated C compiled at `-O2`. It measures warmed, alternating process CPU-time medians on one CPU, excluding setup, and fails if any native median is more than 5% slower. Set `NATIVE_LOWTALK_BENCH_ARGS='--cpu 0 --runs 21'` to choose the CPU and sample count. To report medians without the gate:

```sh
python3 tests/vm/native_lowtalk_test.py build/samaltak.image vm/build/samaltak --bench
python3 tests/vm/native_lowtalk_byte_search_test.py build/samaltak.image vm/build/samaltak --bench
```

Both comparisons measured native compiler `4730086` on AMD EPYC 7B13 against GCC 12.2.0. The native backend forwards single-use locals within basic blocks and promotes profitable locals to caller-saved registers.

Both module runs used 11 alternating pairs on CPU 0 with C `-O2`. The gate fails a workload if its native median exceeds 1.05 times its C median. All three kernels and `ByteSearch` short middle passed both runs; the other four searches missed both.

| Workload | Native CPU time vs C, run 1 | Run 2 |
| --- | ---: | ---: |
| mix | +0.0% | -0.0% |
| partition | +2.0% | +2.3% |
| tree | +3.7% | +4.0% |
| `ByteSearch` scalar hit | +33.5% | +33.4% |
| vector tail hit | +39.8% | +39.8% |
| long miss | +35.6% | +37.7% |
| false candidates | +21.9% | +34.3% |
| short middle | +2.0% | +1.8% |

### Whole-VM comparison

With the native headless executable built above, choose an allowed CPU in place of `0`:

```sh
make -C vm BUILD=build/headless-c NO_PLATFORM=1 NO_PGO=1
python3 vm/tests/bench/native-headless.py build/samaltak.image \
  vm/build/headless-c/samaltak build/samaltak-native \
  --bootstrap vm/build/samaltak --cpu 0 --pairs 5
```

The bootstrap loads the checked-in AWFY workloads into a temporary image shared by both VMs. Omit `--bootstrap` for an image that already has them. The runner checks Storage, Richards and cold method execution, reports each JIT mode separately and distinguishes timed work from whole-process CPU time.
Add `--check` to fail if any selected mode's native phase CPU-time median exceeds GCC's by more than 5%; paired deltas and whole-process time are informational.

The full headless comparison (not mixed) used five alternating pairs per mode on CPU 1, with the same image and settings and C built at `-O2 -flto=auto` without PGO; the cold phase measures first sends to 512 new methods, including JIT compilation when enabled.

| Mode (median CPU ms, C / native) | Warm Storage | Warm Richards | Cold methods | Whole process |
| --- | ---: | ---: | ---: | ---: |
| Interpreter | 80.18 / 222.46 | 93.27 / 260.43 | 0.41 / 1.13 | 348.64 / 877.88 |
| Baseline JIT | 21.35 / 20.73 | 18.51 / 18.36 | 3.30 / 8.63 | 137.45 / 184.12 |
| Eager optimizing JIT | 16.21 / 16.82 | 21.21 / 24.09 | 14.63 / 33.24 | 236.93 / 398.24 |

Warm Storage and Richards passed with baseline JIT, as did warm Storage with eager optimizing JIT. Six of nine timed phases missed the 5% gate, so whole-VM parity was not reached.
