// The test room's photos are put out of place on purpose, the way a real scan was (one
// part turned 9 degrees and shifted, a second part after an interruption elsewhere), and
// roomprint-lidar.js has to bring them back. Run with: node tests/align.test.js
const fs = require('fs'), path = require('path'), assert = require('assert');
const dir = path.resolve(__dirname, 'room'), core = require('../ios/Roomprint/Resources/roomprint-core.js'), alignScan = require('../ios/Roomprint/Resources/roomprint-lidar.js').align;
const raw = JSON.parse(fs.readFileSync(path.join(dir, 'raw.json'))), read = f => fs.readFileSync(path.join(dir, f)), m = core.math;
const truth = core.fromRoomPlan(raw), bent = JSON.parse(JSON.stringify(raw)), n = raw.photos.length, half = n / 2;
const push = (deg, x, z) => m.mul(m.translation(x, 0.04, z), m.rotY(deg * Math.PI / 180));
bent.photos.forEach((p, i) => { p.transform = m.mul(i < half ? push(-9, 0.6, -0.3) : push(5, -0.4, 0.5), p.transform); p.time = i * 2 + (i < half ? 0 : 500); });
bent.alignment = alignScan(core.fromRoomPlan(bent), read);
const fixed = core.fromRoomPlan(bent), off = r => Math.max(...r.photos.map((p, i) => Math.hypot(p.cameraToRoom[12] - truth.photos[i].cameraToRoom[12], p.cameraToRoom[13] - truth.photos[i].cameraToRoom[13], p.cameraToRoom[14] - truth.photos[i].cameraToRoom[14])));
delete bent.alignment; const before = off(core.fromRoomPlan(bent)), after = off(fixed);
assert.strictEqual(fixed.photos.filter(p => p.unplaced).length, 0, 'every photo is placed');
assert(before > 0.5, 'the test really moved the photos'); assert(after < 0.03, 'worst camera error ' + after);
console.log('  ok   an interrupted, turned scan is lined up again: worst camera error ' + before.toFixed(2) + ' m before, ' + (after * 100).toFixed(1) + ' cm after');
