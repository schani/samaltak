#!/bin/sh
# Usage: native-mixed.sh BOOTSTRAP_VM IMAGE OUTPUT.s
set -eu
vm=$(realpath "$1")
image=$(realpath "$2")
mkdir -p "$(dirname "$3")"
output=$(realpath "$3")
cd "$(dirname "$0")/.."

assembly=$(mktemp "$output.XXXXXX")
trap 'rm -f "$assembly"' EXIT
"$vm" "$image" --headless --eval "
    [| translator |
     translator := VMTranslator modules: VMTranslator vmModules header: 'samaltak'.
     translator setArch: #x86_64.
     Smalltalk vm stdoutWrite: (translator nativeAssemblyForModules: {JitFeedback. NativeCountedText}).
     Smalltalk quit: 0]
        on: Error do: [:e | Smalltalk vm stderrWrite: e messageText, (String with: Character lf). Smalltalk quit: 1]
" >"$assembly"
test -s "$assembly"
mv "$assembly" "$output"
