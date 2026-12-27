#!/bin/sh
# Builds and runs tests/scanner.test.swift against the scanner's own rules: does a photo take in the
# ceiling, when is the phone steady enough to take one, and which door to ask for.
#   tests/scanner.test.sh                 the checks
#   tests/scanner.test.sh SCAN-FOLDER     the checks, then that real scan gone through
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/roomprint-scanner.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
swiftc -O -parse-as-library ios/Roomprint/Scan/CeilingSight.swift ios/Roomprint/Scan/Steady.swift ios/Roomprint/Scan/DoorSight.swift tests/scanner.test.swift -o "$OUT/scanner-test"
"$OUT/scanner-test" "$@"
