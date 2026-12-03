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
int lt_reuse_ctz32(uint64_t);
int lt_reuse_ctz64(uint64_t);

int main(void) {
    // Zero returns from the guard without executing CTZ.
    assert(lt_reuse_ctz32(0) == 32);
    assert(lt_reuse_ctz32(UINT64_C(1) << 63) == 32);
    assert(lt_reuse_ctz64(0) == 64);
    for (unsigned i = 0; i < 64; ++i) {
        uint64_t word = UINT64_C(1) << i;
        assert(lt_reuse_ctz64(word) == (int)i);
        if (i < 32)
            assert(lt_reuse_ctz32((UINT64_C(1) << 63) | word) == (int)i);
    }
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

reject_cycle=$PWD/tests/vm/lowtalk_native_reject_cycle
python3 tools/native-lowtalk.py --image "$image" --vm "$vm" --load "$reject_cycle.st" \
    -S -o "$tmp/reject.s" RejectCycleHoldout
# Exercise the rewritten loop, not its fallback.
grep -q '\.label\.__lt_invariant_' "$tmp/reject.s"
${CC:-cc} -O2 -o "$tmp/reject" "$tmp/reject.s" "$reject_cycle.c"
"$tmp/reject"

st_tmp=$(printf '%s' "$tmp" | sed "s/'/''/g")
"$vm" "$image" --headless --load "$reject_cycle.st" --eval "
    [RejectCollisionFixture writeProbesTo: '$st_tmp'. Smalltalk quit: 0]
        on: Error do: [:e | Smalltalk vm stderrWrite: e messageText. Smalltalk quit: 1]"
grep -q '__lt_invariant_1@GOTPCREL' "$tmp/shadow.s"
grep -q '\.label\.__lt_invariant_' "$tmp/shadow.s"
if grep -q '\.label\.__lt_invariant_' "$tmp/raw.s"; then
    echo "reject-cycle rewrite accepted opaque raw code" >&2
    exit 1
fi
for probe in shadow raw; do
    ${CC:-cc} -O2 -o "$tmp/$probe" "$tmp/$probe.s" "${reject_cycle}_boundary.c"
done
"$tmp/shadow"
"$tmp/raw" raw
