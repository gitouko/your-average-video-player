#!/bin/sh
# Builds the portable core for this machine (Linux or macOS) and runs its tests.
# Usage: Scripts/test-core.sh [--sanitize | --tsan]
#   --sanitize  AddressSanitizer + UndefinedBehaviorSanitizer, all tests
#   --tsan      ThreadSanitizer, the suites that exercise cross-thread code
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
build="$root/build/host"
flags=""
only=""
case "${1:-}" in
--sanitize)
	build="$root/build/host-sanitize"
	flags="-fsanitize=address,undefined -fno-omit-frame-pointer" ;;
--tsan)
	build="$root/build/host-tsan"
	flags="-fsanitize=thread -g -O1"
	only="^(ring|source|player|recognition)$" ;;
esac
mkdir -p "$build"
jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)

cmake -S "$root/Core" -B "$build/core" -DCMAKE_BUILD_TYPE=Release -DYAVP_BUILD_TESTS=ON \
	-DCMAKE_CXX_FLAGS="$flags" -DCMAKE_EXE_LINKER_FLAGS="$flags" >/dev/null
cmake --build "$build/core" -j "$jobs"
# Run once; show each check's result, then exit with ctest's status.
if ctest --test-dir "$build/core" ${only:+-R "$only"} --output-on-failure -V >"$build.ctest.log" 2>&1; then status=0; else status=$?; fi
grep -E "^[0-9]+: (ok|FAIL|    )|ThreadSanitizer|tests passed|tests failed|Test #|\*\*\*" "$build.ctest.log" || true
[ "$status" -eq 0 ] || echo "Full log: $build.ctest.log"
exit "$status"
