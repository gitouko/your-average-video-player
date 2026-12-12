#!/bin/sh
# Fetches PocketSphinx (engine source and English models) at the approved, pinned revision.
# Signalsmith Stretch and Linear are vendored in ThirdParty/ (patched; see ThirdParty/README.md).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
dest="$root/ThirdParty/pocketsphinx"
tag=v5.1.1
commit=511126b492dcb267cf30d49d631946d7b61a9530

if [ ! -d "$dest/.git" ]; then
	git -c advice.detachedHead=false clone -q --depth 1 --branch "$tag" https://github.com/cmusphinx/pocketsphinx.git "$dest"
fi
actual=$(git -C "$dest" rev-parse HEAD)
if [ "$actual" != "$commit" ]; then
	echo "PocketSphinx: expected $commit, found $actual" >&2
	exit 1
fi
echo "PocketSphinx $tag ready"
