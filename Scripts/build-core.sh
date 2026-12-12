#!/bin/sh
# Xcode "Build core" phase: builds PocketSphinx and the C++ core for the current SDK and
# architectures, and copies the English speech models into the app bundle.
# Requires CMake (GitHub's macOS runners have it; locally: `brew install cmake`).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
: "${TARGET_TEMP_DIR:?run this from an Xcode build phase}"

"$root/Scripts/fetch-deps.sh"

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

ps="$out/pocketsphinx-$sdk"
# shellcheck disable=SC2086
cmake_env cmake -S "$root/ThirdParty/pocketsphinx" -B "$ps" $common -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF >"$out.pocketsphinx.log" 2>&1 \
	|| { cat "$out.pocketsphinx.log"; exit 1; }
cmake_env cmake --build "$ps" --target pocketsphinx -j "$jobs" >>"$out.pocketsphinx.log" 2>&1 \
	|| { tail -40 "$out.pocketsphinx.log"; exit 1; }

core="$out/core-$sdk"
# shellcheck disable=SC2086
cmake_env cmake -S "$root/Core" -B "$core" $common \
	-DPOCKETSPHINX_SOURCE_DIR="$root/ThirdParty/pocketsphinx" -DPOCKETSPHINX_BUILD_DIR="$ps" >/dev/null
cmake_env cmake --build "$core" -j "$jobs"

mkdir -p "$out/lib"
cp "$ps/libpocketsphinx.a" "$core/libyavpcore.a" "$out/lib/"

# English acoustic model, language model and dictionary (about 37 MB).
models="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/SpeechModels"
mkdir -p "$models"
rsync -a --delete --exclude 'en-us-phone.lm.bin' "$root/ThirdParty/pocketsphinx/model/en-us/" "$models/"
