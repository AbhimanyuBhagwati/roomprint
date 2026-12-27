#!/bin/sh
# Builds and runs tests/edges.test.swift: made-up rooms are drawn as photos with depth maps, measured by the
# phone's own code (PhotoEdges.swift), and held against the sizes they were drawn with. It takes a minute or two,
# and four threads at most.
#   tests/edges.test.sh
#   tests/edges.test.sh make|check|lines FOLDER FIRST LAST     by hand, see the top of tests/edges.test.swift
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/roomprint-edges.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
swiftc -O -wmo -parse-as-library ios/Roomprint/Scan/Whole.swift ios/Roomprint/Scan/PhotoEdges.swift tests/edges/World.swift tests/edges/Rooms.swift tests/edges.test.swift -o "$OUT/edges-test"
if [ $# -gt 0 ]; then "$OUT/edges-test" "$@"; else "$OUT/edges-test" "$OUT"; fi
