#!/bin/sh
# Builds the portable core for this machine (Linux or macOS) and runs its tests.
# Usage: Scripts/test-core.sh [--sanitize]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
"$root/Scripts/fetch-deps.sh"
build="$root/build/host"
flags=""
if [ "${1:-}" = "--sanitize" ]; then
	build="$root/build/host-sanitize"
	flags="-fsanitize=address,undefined -fno-omit-frame-pointer"
fi
mkdir -p "$build"
jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)

ps="$build/pocketsphinx"
cmake -S "$root/ThirdParty/pocketsphinx" -B "$ps" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
	-DCMAKE_C_FLAGS="$flags" >"$build.pocketsphinx.log" 2>&1 || { cat "$build.pocketsphinx.log"; exit 1; }
cmake --build "$ps" --target pocketsphinx -j "$jobs" >>"$build.pocketsphinx.log" 2>&1 || { tail -30 "$build.pocketsphinx.log"; exit 1; }

cmake -S "$root/Core" -B "$build/core" -DCMAKE_BUILD_TYPE=Release -DYAVP_BUILD_TESTS=ON \
	-DPOCKETSPHINX_SOURCE_DIR="$root/ThirdParty/pocketsphinx" -DPOCKETSPHINX_BUILD_DIR="$ps" \
	-DCMAKE_CXX_FLAGS="$flags" -DCMAKE_EXE_LINKER_FLAGS="$flags" >/dev/null
cmake --build "$build/core" -j "$jobs"
ctest --test-dir "$build/core" --output-on-failure -V 2>&1 | grep -E "^[0-9]+: (ok|FAIL|    )|tests passed|tests failed|Test #|\*\*\*" || true
ctest --test-dir "$build/core" --output-on-failure >/dev/null
