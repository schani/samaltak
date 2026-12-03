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

caller_save=$PWD/tests/vm/lowtalk_native_caller_save
compile --load "$caller_save.st" -S -o "$tmp/caller-save.s" LowtalkNativeCallerSaveProbe
# Require caller-save reloads and a volatile home for the short result.
awk '
    /^cv_short:/ { short = 1 }
    /^[[:space:]]*\.size cv_short,/ { short = 0 }
    $1 == "call" { call = $2; next }
    short && call == "cv_smash" && /movq %rax, %r(di|si|8|9)$/ { promoted = 1 }
    $1 == "addq" && $3 == "%rsp" { next }
    call && /movq -[0-9]+\(%rbp\), %r(di|si|8|9)$/ { restored[call] = 1; next }
    { call = "" }
    END { exit !(restored["cv_smash"] && restored["cv_four"] && restored["*%r11"] &&
                 restored["cv_mixed"] && restored["__sched_cpucount"] && promoted) }
' "$tmp/caller-save.s" || { echo "expected caller-register code missing" >&2; exit 1; }
cc -O2 -o "$tmp/caller-save" "$tmp/caller-save.s" "$caller_save.c" "$caller_save.S"
"$tmp/caller-save"

if compile -o "$tmp/external.o" LowtalkNativeABIExternalAccess >"$tmp/layout.log" 2>&1; then
    echo "lowtalk_native_abi: accepted an unknown external struct layout" >&2
    exit 1
fi
if ! grep -Fq 'unknown layout of extern struct' "$tmp/layout.log"; then
    echo "lowtalk_native_abi: wrong error for an external struct layout" >&2
    cat "$tmp/layout.log" >&2
    exit 1
fi

externs=$PWD/tests/vm/lowtalk_native_externs.st
compile --load "$externs" -o "$tmp/externs.o" LowtalkNativeExternProbe
cat >"$tmp/externs.c" <<'EOF'
int CPU_COUNT(int value) { return value * 2; }
int samaltak_cycles(void) { return 14; }
extern int native_extern_probe(void);
int main(void) { return native_extern_probe() != 42; }
EOF
cc -o "$tmp/externs" "$tmp/externs.c" "$tmp/externs.o"
"$tmp/externs"

cat >"$tmp/forged.st" <<'EOF'
!LinuxJit methodsFor: 'functions'!
cpuCount: set
	<c: 'int CPU_COUNT(cpu_set_t *set)'>
	self primitiveFailed
! !
EOF
if compile --load "$externs" --load "$tmp/forged.st" \
    -o "$tmp/forged.o" LowtalkNativeForgedIntrinsic >"$tmp/forged.log" 2>&1; then
    echo "lowtalk_native_abi: accepted a forged intrinsic prototype" >&2
    exit 1
fi
grep -F 'invalid native intrinsic prototype for CPU_COUNT' "$tmp/forged.log"

echo "lowtalk_native_abi: simulation parity, extern provenance, and ABI rejection passed"
