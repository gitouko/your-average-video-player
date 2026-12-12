#!/bin/sh
# Xcode "Build core" phase: builds the C++ core for the current SDK and architectures.
# Requires CMake (GitHub's macOS runners have it; locally: `brew install cmake`).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
: "${TARGET_TEMP_DIR:?run this from an Xcode build phase}"

out="$TARGET_TEMP_DIR/CoreBuild"
sdk="$PLATFORM_NAME" # iphoneos or iphonesimulator
archs=$(echo "$ARCHS" | tr ' ' ';')
deployment="$IPHONEOS_DEPLOYMENT_TARGET"
jobs=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)

# Xcode exports hundreds of build variables (SDKROOT, CC, ...) that would leak into the
# nested CMake builds; run them with a minimal environment instead.
cmake_env() {
	env -i PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" HOME="$HOME" DEVELOPER_DIR="${DEVELOPER_DIR:-}" "$@"
}
common="-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$sdk -DCMAKE_OSX_ARCHITECTURES=$archs \
-DCMAKE_OSX_DEPLOYMENT_TARGET=$deployment -DCMAKE_BUILD_TYPE=Release -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY"

core="$out/core-$sdk"
# shellcheck disable=SC2086
cmake_env cmake -S "$root/Core" -B "$core" $common >/dev/null
cmake_env cmake --build "$core" -j "$jobs"

mkdir -p "$out/lib"
cp "$core/libyavpcore.a" "$out/lib/"
