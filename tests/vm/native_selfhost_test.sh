#!/bin/sh
set -eu

bootstrap=$(realpath -e -- "${1:?bootstrap VM required}")
native=$(realpath -e -- "${2:?native headless VM required}")
image=$(realpath -e -- "${3:?development image required}")
builder=$(realpath -e -- "$(dirname -- "$0")/../../tools/build-native-vm.py")

fail() {
    echo "native self-compilation: $*" >&2
    exit 1
}

[ "$(uname -sm)" = 'Linux x86_64' ] || fail "requires x86-64 Linux"
for vm in "$bootstrap" "$native"; do
    [ -f "$vm" ] && [ -x "$vm" ] || fail "not an executable file: $vm"
    readelf -h "$vm" >/dev/null || fail "not an ELF VM: $vm"
done
if [ "$bootstrap" -ef "$native" ] || cmp -s "$bootstrap" "$native"; then
    fail "bootstrap and native VMs must differ"
fi
[ -f "$image" ] && [ -r "$image" ] || fail "not a readable image: $image"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
unset DISPLAY WAYLAND_DISPLAY XAUTHORITY SAMALTAK_NATIVE_GRANTS
export LC_ALL=C SDL_VIDEO_DRIVER=selfhost_no_video SDL_VIDEODRIVER=selfhost_no_video
ulimit -c 0

program='[Smalltalk vm stdoutWrite: VMTranslator nativeLinuxX86Translator nativeHeadlessAssembly.
          Smalltalk quit: 0]
    on: Error do: [:e |
        Smalltalk vm stderrWrite: e messageText, (String with: Character lf).
        Smalltalk quit: 1]'

emit() {
    echo "native self-compilation: compiling with $1 VM"
    timeout 720 "$2" "$image" --headless --eval "$program" >"$3" || {
        status=$?
        echo "native self-compilation: $1 VM exited with status $status" >&2
        exit "$status"
    }
    [ -s "$3" ] || fail "$1 VM emitted no assembly"
}

(
    cd "$work"
    emit bootstrap "$bootstrap" bootstrap.s
    emit native "$native" samaltak.s
    cmp bootstrap.s samaltak.s || fail "assembly differs"

    # Use the production basename for the ELF STT_FILE symbol.
    python3 -B - "$builder" <<'PYTHON'
from pathlib import Path
from runpy import run_path
import subprocess
import sys

try:
    run_path(sys.argv[1])["link"](Path("samaltak.s"), Path("samaltak"))
except subprocess.CalledProcessError as error:
    print(f"native self-compilation: {error}", file=sys.stderr)
    sys.exit(error.returncode if error.returncode > 0 else 128 - error.returncode)
except (OSError, ValueError) as error:
    sys.exit(f"native self-compilation: {error}")
PYTHON
    cmp "$native" samaltak || fail "relinked ELF differs from native VM"
    echo "native self-compilation: assembly and ELF match"
)
