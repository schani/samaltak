#!/bin/sh
set -eu

image=$(realpath "$1")
vm=$(realpath "$2")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"

cat >"$tmp/probe.c" <<'EOF'
#include <stdint.h>
extern int64_t native_storage_probe(void);
int main(void) {
    return !(native_storage_probe() == 391 && native_storage_probe() == 501);
}
EOF

tools/native-lowtalk.py --vm "$vm" --image "$image" -o "$tmp/native.o" LowtalkNativeStorageSample LowtalkNativeStoragePeer
${CC:-cc} -o "$tmp/native" "$tmp/probe.c" "$tmp/native.o"
"$tmp/native"

"$vm" "$image" --headless --eval "
    [| t |
     t := VMTranslator modules: {LowtalkNativeStorageSample. LowtalkNativeStoragePeer} header: 'storage'.
     t setArch: #x86_64; writeTo: '$tmp'.
     File writeText: (t nativeAssemblyForModules: {LowtalkNativeStorageSample}) to: '$tmp/mixed.s'.
     Smalltalk quit: 0]
         on: Error do: [:e | Smalltalk vm stderrWrite: e messageText, (String with: Character lf). Smalltalk quit: 1]"
${CC:-cc} -o "$tmp/mixed" "$tmp/probe.c" "$tmp/mixed.s" "$tmp/lowtalk_native_storage_peer.c"
"$tmp/mixed"
