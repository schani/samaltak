#!/bin/sh
# usage: tests/vm/lowtalk_native_float_test.sh IMAGE VM
set -eu
if [ "$(uname -sm)" != "Linux x86_64" ]; then
    exit 0
fi

image=$(realpath "$1")
vm=$(realpath "$2")
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

python3 tools/native-lowtalk.py --image "$image" --vm "$vm" -o "$tmp/float.o" LowtalkNativeFloatSample
${CC:-cc} -std=c11 -Wall -Wextra -Werror -O2 -o "$tmp/float" tests/vm/lowtalk_native_float_probe.c "$tmp/float.o"
"$tmp/float"
echo "lowtalk_native_float: arithmetic, IEEE comparisons, casts, and mixed SysV calls"
