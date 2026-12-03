#!/bin/sh
# usage: tests/vm/lowtalk_native_abi_test.sh IMAGE VM
set -eu
if [ "$#" != 2 ]; then
    echo "usage: $0 IMAGE VM" >&2
    exit 2
fi
if [ "$(uname -sm)" != "Linux x86_64" ]; then
    echo "lowtalk_native_abi: requires x86-64 Linux"
    exit 0
fi

image=$(realpath "$1")
vm=$(realpath "$2")
cd "$(dirname "$0")/../.."
probe=$PWD/tests/vm/lowtalk_native_abi_probe.S
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
st_tmp=$(printf '%s' "$tmp" | sed "s/'/''/g")

compile() {
    python3 tools/native-lowtalk.py --image "$image" --vm "$vm" "$@"
}

simulate() {
    "$vm" "$image" --headless --eval "
        [| sim status |
         sim := VMSimulation modules: {$1}.
         status := sim runMain: $1 arguments: $2.
         File writeText: sim stdoutContents to: '$st_tmp/expected'.
         File writeText: sim stderrContents to: '$st_tmp/expected.err'.
         Smalltalk quit: status]
            on: Error do: [:e |
                Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
                Smalltalk quit: 1]"
}

check_output() {
    program=$1
    shift
    (cd "$tmp"; timeout 30 "./$program" "$@") >"$tmp/actual" 2>"$tmp/actual.err" || {
        echo "lowtalk_native_abi: $program failed" >&2
        cat "$tmp/actual" "$tmp/actual.err"
        return 1
    }
    diff -u "$tmp/expected" "$tmp/actual"
    diff -u "$tmp/expected.err" "$tmp/actual.err"
}

simulate LowtalkSample "#('./sample' 'extra')"
compile -o "$tmp/sample.o" LowtalkSample
cc -o "$tmp/sample" "$tmp/sample.o"
check_output sample extra

simulate LowtalkNativeABISample "#('./abi')"
compile -o "$tmp/abi.o" LowtalkNativeABISample
cc -o "$tmp/abi" "$tmp/abi.o" "$probe"
check_output abi

if compile -o "$tmp/external.o" LowtalkNativeABIExternalAccess >"$tmp/layout.log" 2>&1; then
    echo "lowtalk_native_abi: accepted an unknown external struct layout" >&2
    exit 1
fi
if ! grep -Fq 'unknown layout of extern struct' "$tmp/layout.log"; then
    echo "lowtalk_native_abi: wrong error for an external struct layout" >&2
    cat "$tmp/layout.log" >&2
    exit 1
fi

echo "lowtalk_native_abi: sample and ABI output match simulation; external layout rejected"
