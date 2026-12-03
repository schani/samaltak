#!/bin/sh
# Boot an already-built native headless VM and exercise GC, primitives and FFI.
set -eu
vm=${1:?usage: native_headless_smoke.sh VM IMAGE [none|baseline|opt]...}
image=${2:?usage: native_headless_smoke.sh VM IMAGE [none|baseline|opt]...}
shift 2
[ "$#" -gt 0 ] || set -- none baseline opt
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
program="
| names ring total before |
before := Smalltalk vm statistics scavenges.
names := Smalltalk vm primitiveNames.
(names first = 'intAdd' and: [(names includes: 'ffiVsyncPoll') not])
    ifFalse: [Error signal: 'wrong headless primitive table'].
ring := Array new: 32.
total := 0.
1 to: 20000 do: [:i |
    | slot |
    slot := (i bitAnd: 31) + 1.
    ring at: slot put: (Array new: 64 withAll: i).
    total := total + ((ring at: slot) at: 64)].
(3.25 fractionPart = 0.25) ifFalse: [Error signal: 'wrong native float result'].
Smalltalk vm statistics scavenges > before ifFalse: [Error signal: 'no garbage collection'].
"
for mode in "$@"; do
    case "$mode" in
        none) set --; check='' ;;
        baseline) set -- --jit-threshold 0; check=jitMethodsCompiled ;;
        opt) set -- --jit-threshold 0 --jit-flags eager; check=optMethodsCompiled ;;
        *) echo "unknown JIT mode $mode" >&2; exit 2 ;;
    esac
    check=${check:+"Smalltalk vm statistics $check > 0 ifFalse: [Error signal: 'no JIT compilation']."}
    if ! SAMALTAK_FFI_NATIVE_TRACE=1 timeout 45 "$vm" --jit "$mode" "$@" --eden 1 \
        "$image" --headless --eval "$program $check total" >"$work/out" 2>"$work/err" ||
        [ "$(cat "$work/out")" != 200010000 ] ||
        ! grep -qx 'ffi-native-entry 1076' "$work/err"; then
        cat "$work/out" "$work/err" >&2
        echo "native headless smoke ($mode) failed" >&2
        exit 1
    fi
    echo "native headless smoke ($mode): passed"
done
