#!/bin/sh
set -eu

image=$(realpath "$1")
vm=$(realpath "$2")
shift 2
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

"$vm" "$image" --headless "$@" --load tests/vm/lowtalk_native_bulk.st --eval "
    [LTNativeBulkFixture emitTo: '$tmp'. Smalltalk quit: 0]
        on: Error do: [:e | Smalltalk vm stderrWrite: e messageText, (String with: Character lf). Smalltalk quit: 1]"

body() { sed -n "/^bulk_$1:/,/^[[:space:]]*\.size bulk_$1,/p" "$tmp/native.s"; }
body guard | grep -q 'rep stosq'
body guard | grep -q 'movq %r10, %rdi'
body unsigned | grep -q 'rep stosb'
body short | grep -q 'movabsq'
if body guard | grep -q 'call'; then
    echo 'unexpected call in fill' >&2
    exit 1
fi
for probe in pointer stride wrapped alias effects mixed_test mixed_step signed_limit out_of_bounds; do
    body "$probe" | grep -q "j[a-z][a-z]* .Llt.fn.bulk_$probe"
    if body "$probe" | grep -q 'rep stos'; then
        echo "unexpected bulk fill in $probe" >&2
        exit 1
    fi
done
for probe in empty out_of_range_empty; do
    if body "$probe" | grep -q 'bulk_words@'; then
        echo 'zero-trip loop accessed array' >&2
        exit 1
    fi
done

cat > "$tmp/probe.c" <<'C'
#include "bulk.h"
#include <assert.h>
#include <sys/mman.h>

asm(".pushsection .bss\n.balign 4096\n.skip 4048\n"
    ".globl bulk_words\nbulk_words: .zero 48\n"
    ".globl guard_page\nguard_page: .zero 4096\n.popsection");
extern char guard_page[];

int main(void) {
    assert(mprotect(guard_page, 4096, PROT_NONE) == 0);
    bulk_words[0] = 0xfeed;
    bulk_words[23] = 0xface;
    assert(bulk_guard(2, 3, 5, 7, 11, 13) == 78);
    assert(bulk_words[0] == 0xfeed && bulk_words[23] == 0xface);
    for (int i = 1; i <= 22; ++i)
        assert(bulk_words[i] == 0x1234);
    assert(bulk_short() == UINT64_C(0xfedcba9876543210));

    assert(bulk_unsigned() == 24);
    for (int i = 0; i <= 23; ++i)
        assert(bulk_words[i] == UINT16_MAX);
    assert(bulk_mixed_step() == -1);
    for (int i = 0; i <= 23; ++i)
        assert(bulk_words[i] == 47);

    assert(bulk_alias() == 23);
    assert(bulk_words[0] == 47 && bulk_words[23] == 47);
    for (int i = 1; i <= 22; ++i)
        assert(bulk_words[i] == 7);

    assert(mprotect(guard_page - 4096, 4096, PROT_NONE) == 0);
    assert(bulk_empty() == 0);
    assert(bulk_out_of_range_empty() == 100);
    assert(bulk_mixed_test() == -1);
}
C

for lane in native ref; do
    source="$tmp/native.s"
    [ "$lane" = native ] || source="$tmp/ref.c"
    "${CC:-cc}" -O2 -include string.h -fPIC -shared -o "$tmp/$lane.so" "$source"
    "${CC:-cc}" -O2 -include string.h -o "$tmp/probe" "$tmp/probe.c" "$tmp/$lane.so"
    "$tmp/probe"
done
echo 'lowtalk_native_bulk: bounded fills match C'
