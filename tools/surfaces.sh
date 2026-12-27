#!/bin/sh
# The real surfaces of a room on the Mac: its floor with the rug on it, its walls, doors and
# cabinet fronts, put together from the photos of the scan by the phone's own code.
#   tools/surfaces.sh make SCAN-FOLDER [INTO]          makes the pictures (surfaces/ and surfaces.json)
#   tools/surfaces.sh picture SCAN-FOLDER OUT.png      the room in 3D, drawn as the phone draws it
#   tools/surfaces.sh model SCAN-FOLDER OUT.usdz       the room as a model, with its photos on it
# More words for each are at the top of tools/surfaces.swift. The program is built from the app's
# files the first time, which takes a while, and again when one of them has changed.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="$ROOT/.scratch/surfaces"
set -- "$ROOT/ios/Roomprint/Resources" "$@"
for file in ios/Roomprint/Scan/Whole.swift ios/Roomprint/Scan/Surfaces.swift ios/Roomprint/Model/RoomShape.swift tools/surfaces.swift; do
  if [ ! -x "$TOOL" ] || [ "$ROOT/$file" -nt "$TOOL" ]; then
    mkdir -p "$ROOT/.scratch"
    echo "building the tool ..." >&2
    # Under a name of its own first, so that two at once do not get in each other's way.
    swiftc -O -wmo -parse-as-library "$ROOT/ios/Roomprint/Scan/Whole.swift" "$ROOT/ios/Roomprint/Scan/Surfaces.swift" "$ROOT/ios/Roomprint/Model/RoomShape.swift" "$ROOT/tools/surfaces.swift" -o "$TOOL.$$"
    mv -f "$TOOL.$$" "$TOOL"
    break
  fi
done
exec "$TOOL" "$@"
