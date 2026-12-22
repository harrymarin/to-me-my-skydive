#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Create an isolated build environment. No background service or login item is installed.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo "Use an Apple silicon Mac and a native arm64 terminal." >&2
    exit 1
fi
for tool in swiftc clang iconutil; do
    xcrun --find "$tool" >/dev/null
done
if [[ -e "dist/To me, my skydive.app" ]]; then
    echo "dist already contains the app. Move it before rebuilding." >&2
    exit 1
fi
if [[ ! -x .venv/bin/python ]]; then
    if command -v python3.12 >/dev/null; then
        python3.12 -m venv .venv
    elif command -v uv >/dev/null; then
        uv venv --python 3.12 .venv
    else
        echo "Install Python 3.12 or uv first." >&2
        exit 1
    fi
fi
export PYTHON="$PWD/.venv/bin/python"
if ! "$PYTHON" -c 'import platform,sys; sys.exit(sys.version_info[:2] != (3,12) or platform.machine() != "arm64")'; then
    echo "The existing .venv needs CPython 3.12 for arm64." >&2
    exit 1
fi
if "$PYTHON" -m pip --version >/dev/null 2>&1; then
    "$PYTHON" -m pip --disable-pip-version-check install --only-binary=:all: --require-hashes -r requirements-build.txt
else
    uv pip install --python "$PYTHON" --only-binary=:all: --require-hashes -r requirements-build.txt
fi
exec ./Scripts/build.sh
