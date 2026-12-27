#!/bin/sh
# Runs every check that needs no phone and no browser: rebuilds the test room (tests/room), then
# tests the shared logic, the shapes drawn in 3D, the pictures of the room's real surfaces, the
# measuring in the photos, the scanner's own steps and the copying from a phone, for which a script stands in.
set -e
cd "$(dirname "$0")/.."
node tools/make-sample.js --quick
node tests/core.test.js & a=$!
node tests/lidar.test.js & b=$!
tests/scanner.test.sh & c=$!
node tests/phone.test.js & d=$!
node tests/shapes.test.js & e=$!
node tests/arrange.test.js & f=$!
tests/surfaces.test.sh & g=$!
tests/edges.test.sh & h=$!
node tests/align.test.js
wait $a
wait $b
wait $c
wait $d
wait $e
wait $f
wait $g
wait $h
