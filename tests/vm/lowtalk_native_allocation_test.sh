#!/bin/sh
# usage: tests/vm/lowtalk_native_allocation_test.sh IMAGE VM
set -eu
if [ "$(uname -sm)" != "Linux x86_64" ]; then
    exit 0
fi
if [ "$#" != 2 ]; then
    echo "usage: $0 IMAGE VM" >&2
    exit 2
fi

image=$(realpath "$1")
vm=$(realpath "$2")
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

python3 tools/native-lowtalk.py --image "$image" --vm "$vm" -o "$tmp/reuse.o" LowtalkNativeReuseSample
cat > "$tmp/probe.c" <<'C'
#include <assert.h>
#include <stdint.h>

int64_t lt_reuse_scalar(int64_t);
double lt_reuse_float(double);
int lt_reuse_sse(int64_t);
int64_t lt_reuse_masks(uint8_t *, int64_t);
void lt_reuse_store(int64_t, int64_t *);

int main(void) {
    for (int64_t n = -300; n <= 300; ++n) {
        assert(lt_reuse_scalar(n) == 2 * n - 14);
        assert(lt_reuse_float(n + 0.25) == 14);
        assert(lt_reuse_sse(n) == n + ((n & 255) == 4 ? 65535 : 0));
        unsigned mask = ((uint32_t)n * 31337) & 65535;
        uint8_t v[16];
        for (unsigned i = 0; i < 16; ++i)
            v[i] = (mask & (1u << i)) ? (uint8_t)n : (uint8_t)(n + 1);
        int low = mask & 255;
        if (low >= 128) low -= 256;
        assert(lt_reuse_masks(v, n) == (int64_t)mask * 256 + low);
        int64_t a[5] = {0};
        lt_reuse_store(n, a);
        for (int i = 0; i < 4; ++i)
            assert(a[i] == (i == (((n + 7) * 2) & 3) ? n * 3 : 0));
        assert(a[4] == n);
    }
}
C
${CC:-cc} -o "$tmp/probe" "$tmp/probe.c" "$tmp/reuse.o"
"$tmp/probe"
echo "lowtalk_native_allocation: scalar, float, SSE2 and memory operands match reference"
