#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Build from a clean source checkout with Python 3.12 and the macOS developer tools.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo "This build targets Apple silicon Macs." >&2
    exit 1
fi
cache="${1:-$PWD/.build/models}"
out="${2:-$PWD/dist}"
python="${PYTHON:-$PWD/.venv/bin/python}"
if ! "$python" -c 'import numpy, sherpa_onnx' 2>/dev/null; then
    echo 'Create .venv with requirements-build.txt or set PYTHON to the prepared interpreter.' >&2
    exit 1
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"
name="To me, my skydive.app"
app="$out/$name"
if [[ -e "$app" ]]; then
    echo "A build already exists. Choose a new output directory." >&2
    exit 1
fi
tmp="$(mktemp -d "$out/.voice-build-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
bundle="$tmp/$name"
C="$bundle/Contents"
R="$C/Resources"
L="$C/Frameworks"
D="$("$python" -c 'from pathlib import Path; import sherpa_onnx; print(Path(sherpa_onnx.__file__).parent)')"
mkdir -p "$C/MacOS" "$R/Models" "$R/Licenses" "$R/zh-Hans.lproj" "$L"
cp Info.plist "$C"
plutil -lint "$C/Info.plist" Entitlements.plist Resources/zh-Hans.lproj/InfoPlist.strings
cp Resources/zh-Hans.lproj/InfoPlist.strings "$R/zh-Hans.lproj/"
cp LICENSE NOTICE Resources/Licenses/*.txt "$R/Licenses/"
cp "$D"/../sherpa_onnx-2.0.4.dist-info/licenses/LICENSE "$R/Licenses/sherpa-onnx-LICENSE.txt"
"$python" Scripts/models.py "$cache" "$R/Models"
cp "$cache/ThirdPartyNotices.txt" "$R/Licenses/ONNXruntime-notices.txt"
"$python" Scripts/sounds.py "$R/Sounds"
swift Scripts/Icon.swift Resources/SkydiveVoice.svg "$tmp/Voice.iconset"
iconutil --convert icns "$tmp/Voice.iconset" --output "$R/SkydiveVoice.icns"
for lib in libonnxruntime.dylib libsherpa-onnx-c-api.dylib; do
    cp "$D/lib/$lib" "$L/$lib"
    chmod 755 "$L/$lib"
    codesign --force --sign - --timestamp=none "$L/$lib"
done
target=arm64-apple-macos14.2
clang -target "$target" -O2 -Wall -Wextra -Werror -I "$D/include" -c Sources/Detector.c -o "$tmp/Detector.o"
clang -target "$target" -O3 -Wall -Wextra -Werror -c Sources/Acoustics.c -o "$tmp/Acoustics.o"
swiftc -target "$target" -O -swift-version 5 -warnings-as-errors -import-objc-header Sources/Detector.h \
    Sources/*.swift "$tmp/Detector.o" "$tmp/Acoustics.o" -L "$L" -lsherpa-onnx-c-api \
    -framework Accelerate -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -o "$C/MacOS/MySkydive"
codesign --force --sign - --timestamp=none --entitlements Entitlements.plist "$bundle"
codesign --verify --deep --strict "$bundle"
"$C/MacOS/MySkydive" --check
mv "$bundle" "$app"
echo "Built $app"
