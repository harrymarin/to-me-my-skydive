#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
python="${PYTHON:-$PWD/.venv/bin/python}"
app="${1:-$PWD/dist/To me, my skydive.app}"
D="$("$python" -c 'from pathlib import Path; import sherpa_onnx; print(Path(sherpa_onnx.__file__).parent)')"
models="$app/Contents/Resources/Models"
lib="$app/Contents/Frameworks"
temp="$(mktemp -d "${TMPDIR:-/tmp}/voice-tests-XXXXXX")"
trap 'rm -rf "$temp"' EXIT
codesign --verify --strict --deep "$app"
"$app/Contents/MacOS/MySkydive" --check
clang -target arm64-apple-macos14.2 -O2 -Wall -Werror -I "$D/include" -c Sources/Detector.c -o "$temp/Detector.o"
clang -target arm64-apple-macos14.2 -O3 -Wall -Wextra -Werror -c Sources/Acoustics.c -o "$temp/Acoustics.o"
compileTest() {
    local target="$1"
    shift
    swiftc -target arm64-apple-macos14.2 -swift-version 5 -O -warnings-as-errors -import-objc-header Sources/Detector.h \
        Sources/{Policy,Phrases,CallPatterns}.swift "$@" "Tests/$target.swift" "$temp/Detector.o" "$temp/Acoustics.o" -L "$lib" -lsherpa-onnx-c-api -framework Accelerate \
        -Xlinker -rpath -Xlinker "$lib" -o "$temp/$target"
}
swiftc -target arm64-apple-macos14.2 -swift-version 5 -O Sources/Edge.swift Tests/EffectsTests.swift -o "$temp/Effects"
"$temp/Effects" "$app/Contents/Resources/Sounds"
compileTest PolicyTests Sources/Controller.swift
"$temp/PolicyTests"
compileTest PersonalTests Sources/Microphone.swift
"$temp/PersonalTests"
compileTest Resample Sources/Microphone.swift
for word in Wake Exit Short; do
    case "$word" in
        Wake) phrase="Skydive, on me!" ;;
        Exit) phrase="Skydive, stand down." ;;
        Short) phrase="Skydiving, bye-bye!" ;;
    esac
    /usr/bin/say -v Samantha -r 164 -o "$temp/$word.aiff" "$phrase"
    /usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$temp/$word.aiff" "$temp/$word.wav"
done
"$temp/Resample" "$models" "$temp/Wake.wav" "$temp/Exit.wav" "$temp/Short.wav"
if [[ -n "${2:-}" ]]; then
    compileTest AudioBench -D EVALUATE
    "$temp/AudioBench" "$models" "$2" "${3:-0}"
fi

# Optional mock UI snapshots. This harness uses only synthetic state, never an active session.
if [[ -n "${PREVIEW_DIR:-}" ]]; then
    compileTest Preview -D PREVIEW Sources/{Panel,Account,AX,Edge,Feedback}.swift
    for lang in en zh-Hans; do
        "$temp/Preview" "$PREVIEW_DIR/$lang" "$app/Contents/Resources/SkydiveVoice.icns" \
            -AppleLanguages "($lang)"
    done
fi
