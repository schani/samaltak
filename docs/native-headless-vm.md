# Native headless VM

On x86-64 Linux with Python 3, GNU binutils and glibc development files:

```sh
make fresh-image
tools/build-native-vm.py --vm vm/build/samaltak --image build/samaltak.image -o build/samaltak-native
tests/vm/native_headless_smoke.sh build/samaltak-native build/samaltak.image
```

The existing VM and development image run the Lowtalk translator. It types
the VM using the full hosted module set, then emits GNU assembly for the
Linux headless modules and their primitive table. The driver uses `as` and
`ld` with glibc startup objects and system libraries to link a PIE, without
generating C or invoking a C compiler. The display platform is excluded.

With the bootstrap inputs already built, `make native-headless-vm` builds the
executable and `make test-native-headless` also runs the smoke. The smoke
checks the primitive table, allocation under GC pressure and native FFI
entry under the interpreter, baseline JIT and optimizing JIT. Pass
`--diagnose` to the driver to list assembly lowering errors without linking.
