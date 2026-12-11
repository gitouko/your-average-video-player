#!/bin/sh
# Fetches the probe dependencies at the exact revisions evaluated, then builds PocketSphinx.
# Probe-only: the application has no dependencies until the owner approves them.
set -eu
cd "$(dirname "$0")"
mkdir -p third_party

fetch() { # name url tag commit
	if [ ! -d "third_party/$1" ]; then
		git -c advice.detachedHead=false clone -q --depth 1 --branch "$3" "$2" "third_party/$1"
	fi
	actual=$(git -C "third_party/$1" rev-parse HEAD)
	[ "$actual" = "$4" ] || { echo "$1: expected $4, found $actual" >&2; exit 1; }
}

fetch pocketsphinx https://github.com/cmusphinx/pocketsphinx.git v5.1.1 511126b492dcb267cf30d49d631946d7b61a9530
fetch signalsmith-stretch https://github.com/Signalsmith-Audio/signalsmith-stretch.git 1.4.0 a670068d9aeb64913331d5cc29337b19a457a7df
fetch signalsmith-linear https://github.com/Signalsmith-Audio/linear.git 0.6.4 de55e6a50ffcf6f8f43f649692d94691c7025151

log=third_party/pocketsphinx-build.log
cmake -S third_party/pocketsphinx -B third_party/pocketsphinx/build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF >"$log" 2>&1
cmake --build third_party/pocketsphinx/build --target pocketsphinx -j 2 >>"$log" 2>&1 || { tail -20 "$log" >&2; exit 1; }
echo "dependencies ready in third_party/"
