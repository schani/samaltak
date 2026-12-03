#!/bin/sh
set -eu

image=$(realpath "$1")
vm=$(realpath "$2")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"

cat >"$tmp/probe.c" <<'EOF'
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
extern int64_t native_storage_probe(void);
extern int64_t native_storage_add(int64_t);
extern bool native_storage_is_new(void);
extern char *native_storage_bytes(void);
extern bool native_storage_is_bytes(char *);
extern int8_t native_storage_small(int8_t);
extern FILE *native_storage_stderr(void);
#ifdef INTERPOSE
int64_t peer_value = 111;
#define OFFSET 100
#else
#define OFFSET 0
#endif
int main(void) {
    char *bytes = native_storage_bytes();
    return !(native_storage_is_new() && native_storage_probe() == 391 + OFFSET &&
             native_storage_add(7) == 10 && native_storage_probe() == 501 + OFFSET &&
             !native_storage_is_new() && native_storage_is_bytes(bytes) &&
             !native_storage_is_bytes(bytes + 1) && native_storage_small(-12) == -7 &&
             native_storage_small(0) == -12 && native_storage_stderr() == stderr);
}
EOF

tools/native-lowtalk.py --vm "$vm" --image "$image" -S -o "$tmp/native.s" LowtalkNativeStorageSample LowtalkNativeStoragePeer
grep -Eq 'addq [[:alnum:]_]*counter\(%rip\), %rax' "$tmp/native.s"
grep -Eq 'cmpq \$2, [[:alnum:]_]*counter\(%rip\)' "$tmp/native.s"
grep -Fq 'leaq bytes(%rip)' "$tmp/native.s"
grep -Fq 'movsbq small(%rip)' "$tmp/native.s"
grep -Eq 'movb %al, small\(%rip\)' "$tmp/native.s"
grep -Fq 'peer_value@GOTPCREL(%rip)' "$tmp/native.s"
${CC:-cc} -shared -Wl,-z,text -o "$tmp/native.so" "$tmp/native.s"
${CC:-cc} -DINTERPOSE -Wl,-E -o "$tmp/native" "$tmp/probe.c" "$tmp/native.so"
"$tmp/native"

"$vm" "$image" --headless --eval "
    [| t modules |
     modules := {LowtalkNativeStorageSample. LowtalkNativeStoragePeer}.
     t := VMTranslator modules: modules header: 'storage'.
     t setArch: #x86_64; writeTo: '$tmp'.
     File writeText: (t nativeAssemblyForModules: {LowtalkNativeStorageSample}) to: '$tmp/mixed.s'.
     File writeText: (t nativeModuleForModules: modules) forExecutable assembly to: '$tmp/pie.s'.
     Smalltalk quit: 0]
         on: Error do: [:e | Smalltalk vm stderrWrite: e messageText, (String with: Character lf). Smalltalk quit: 1]"
grep -Fq 'peer_value@GOTPCREL(%rip)' "$tmp/mixed.s"
${CC:-cc} -shared -fPIC -Wl,-z,text -o "$tmp/mixed.so" "$tmp/mixed.s" "$tmp/lowtalk_native_storage_peer.c"
${CC:-cc} -DINTERPOSE -Wl,-E -o "$tmp/mixed" "$tmp/probe.c" "$tmp/mixed.so"
"$tmp/mixed"

grep -Fq 'peer_value(%rip)' "$tmp/pie.s"
grep -Fq '.globl peer_value' "$tmp/pie.s"
grep -Fq 'stderr@GOTPCREL(%rip)' "$tmp/pie.s"
${CC:-cc} -fPIE -pie -Wl,-z,text -o "$tmp/pie" "$tmp/probe.c" "$tmp/pie.s"
"$tmp/pie"
