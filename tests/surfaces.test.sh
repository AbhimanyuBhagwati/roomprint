#!/bin/sh
# Builds and runs tests/surfaces.test.swift: the pictures of a room's real surfaces, made from the
# photos of the made-up test room, against what the script that drew those photos says is there.
#   tests/surfaces.test.sh
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/roomprint-surfaces.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
swiftc -O -wmo -parse-as-library ios/Roomprint/Scan/Whole.swift ios/Roomprint/Scan/Surfaces.swift ios/Roomprint/Model/RoomShape.swift tests/surfaces.test.swift -o "$OUT/surfaces-test"
"$OUT/surfaces-test" "$OUT"
