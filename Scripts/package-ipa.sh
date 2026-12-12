#!/bin/sh
# Wraps an unsigned .app into an .ipa that AltStore (or another signing tool) can sign and install.
# Usage: Scripts/package-ipa.sh <path/to/App.app> <output.ipa>
set -eu
app="$1"
out="$2"
[ -d "$app" ] || { echo "app bundle not found: $app" >&2; exit 1; }
work=$(mktemp -d)
mkdir -p "$work/Payload"
cp -R "$app" "$work/Payload/"
mkdir -p "$(dirname "$out")"
out_abs="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
rm -f "$out_abs"
(cd "$work" && zip -qry "$out_abs" Payload)
rm -rf "$work"
size=$(du -h "$out_abs" | cut -f1)
echo "Packaged $out_abs ($size)"
