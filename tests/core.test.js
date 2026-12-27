// Checks for the shared core, run against the made-up test room (tools/make-sample.js).
// Run with: tests/run.sh

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const core = require('../ios/Roomprint/Resources/roomprint-core.js');

const dir = path.join(__dirname, 'room');
const raw = JSON.parse(fs.readFileSync(path.join(dir, 'raw.json'), 'utf8'));
const room = core.fromRoomPlan(raw);
let passed = 0;
function test(name, fn) {
  try { fn(); passed++; console.log('  ok   ' + name); }
  catch (e) { console.log('  FAIL ' + name + '\n       ' + e.message); process.exitCode = 1; }
}
const near = (a, b, tol, what) => assert.ok(Math.abs(a - b) <= (tol || 0.002), (what || 'value') + ': ' + a + ' is not ' + b);
const obj = id => core.find(room, id);

test('the turned, shifted scan is straightened back to a 5.20 x 3.80 room', () => {
  const s = core.summary(room);
  near(s.width, 5.2); near(s.depth, 3.8); near(s.floorArea, 19.76, 0.01); near(s.ceilingHeight, 2.6);
  room.walls.forEach(w => near(Math.abs(Math.sin(2 * w.yaw * Math.PI / 180)), 0, 0.001, w.id + ' squareness'));
});
test('the floor is at height 0 and things stand on it', () => {
  near(obj('sofa-1').center[1] - obj('sofa-1').size[1] / 2, 0);
  near(obj('tv-1').center[1] - obj('tv-1').size[1] / 2, 0.5);
});
test('positions survive the change of frame', () => {
  near(obj('sofa-1').center[0], 2.3); near(obj('sofa-1').center[2], 3.3);
  near(obj('armchair-1').yaw, 150, 0.11); near(obj('table-1').yaw, 90, 0.11);
});
test('in the made-up room, seats face what they stand at', () => {
  // The front of a thing is +z turned by its yaw. In front of a chair is its table; the sofa looks at the television.
  const ahead = (o, far) => { const a = o.yaw * Math.PI / 180; return [o.center[0] + Math.sin(a) * far, o.center[2] + Math.cos(a) * far]; };
  ['chair-1', 'chair-2', 'chair-3', 'chair-4'].forEach(id => assert.ok(core.math.inPoly(ahead(obj(id), 0.5), core.footprint(obj('table-1'))), id + ' turns its back on the table'));
  assert.ok(ahead(obj('sofa-1'), 1)[1] < obj('sofa-1').center[2] - 0.9, 'the sofa faces the wall');
});
test('walls are numbered clockwise from the top; doors and windows know their wall', () => {
  assert.deepStrictEqual(room.walls.map(w => w.id), ['wall-1', 'wall-2', 'wall-3', 'wall-4']);
  assert.strictEqual(obj('door-1').wall, 'wall-4');
  assert.strictEqual(obj('window-3').wall, 'wall-3');
  assert.strictEqual(obj('tv-1').on, 'storage-1');
});
test('counts and names', () => {
  const s = core.summary(room);
  assert.strictEqual(s.objects, 11); assert.strictEqual(s.doors, 1); assert.strictEqual(s.windows, 3);
  assert.strictEqual(obj('table-2').label, 'coffee table'); assert.strictEqual(obj('storage-2').label, 'shelves');
});
test('a room with no floor surface still gets an outline from its walls', () => {
  const r = core.fromRoomPlan(Object.assign({}, raw, { surfaces: raw.surfaces.filter(s => s.category !== 'floor') }));
  near(core.summary(r).floorArea, 19.76, 0.01);
  assert.strictEqual(r.floor.outlineSource, 'outer hull of the wall ends');
});
test('floor corners given in the scan frame are recognised too', () => {
  const surfaces = raw.surfaces.map(s => {
    if (s.category !== 'floor') return s;
    return Object.assign({}, s, { corners: s.corners.map(c => core.math.xf(s.transform, c)) });
  });
  const r = core.fromRoomPlan(Object.assign({}, raw, { surfaces }));
  near(core.summary(r).floorArea, 19.76, 0.01);
  assert.strictEqual(r.floor.outlineSource, 'floor corners (scan frame)');
});

test('camera maths: a point projected into a photo comes back from its depth', () => {
  const ph = room.photos[3], p = [3.0, 0.9, 0.3];
  const q = core.project(ph, p);
  assert.ok(q && q.depth > 0);
  const back = core.unproject(ph, q.u, q.v, q.depth);
  back.forEach((v, i) => near(v, p[i], 1e-4));
});
test('camera maths: the stored depth maps land on the real surfaces', () => {
  // Every depth pixel, pushed back into the room, must sit on the floor, ceiling, a wall
  // or inside a furniture box. This is what the viewer does to build its coloured cloud.
  let worst = 0, n = 0;
  room.photos.forEach(ph => {
    const d = new Float32Array(fs.readFileSync(path.join(dir, ph.depth.file)).buffer.slice(0));
    const [dw, dh] = ph.depth.size, sx = ph.imageSize[0] / dw, sy = ph.imageSize[1] / dh;
    for (let v = 3; v < dh; v += 17) for (let u = 3; u < dw; u += 19) {
      const p = core.unproject(ph, (u + 0.5) * sx, (v + 0.5) * sy, d[v * dw + u]);
      let err = Math.min(Math.abs(p[1]), Math.abs(p[1] - 2.6), Math.abs(p[0]), Math.abs(p[0] - 5.2), Math.abs(p[2]), Math.abs(p[2] - 3.8));
      room.objects.forEach(o => {
        const fp = core.footprint(o);
        if (core.math.inPoly([p[0], p[2]], fp.map(c => [c[0] + (c[0] - o.center[0]) * 0.02, c[1] + (c[1] - o.center[2]) * 0.02])) &&
            p[1] <= o.center[1] + o.size[1] / 2 + 0.005 && p[1] >= o.center[1] - o.size[1] / 2 - 0.005) err = 0;
      });
      worst = Math.max(worst, err); n++;
    }
  });
  assert.ok(n > 1000, 'checked ' + n + ' points');
  assert.ok(worst < 0.01, 'worst miss ' + worst.toFixed(4) + ' m');
});
test('photos say which way they look and what they show', () => {
  const p4 = room.photos[3];
  assert.strictEqual(p4.looking, 'toward the top of the plan');
  assert.ok(p4.sees.includes('tv-1'));
  assert.ok(!p4.sees.includes('sofa-1'), 'the sofa is behind this camera');
  assert.strictEqual(core.pickPhotos(room, 8).length, 8);
});

test('a damaged file: what no room can have is left out, and the rest is still a room', () => {
  const bad = JSON.parse(JSON.stringify(raw)), long = bad.surfaces.find(s => s.category === 'wall');
  bad.surfaces.push(Object.assign({}, long, { id: 'x1', dimensions: [1e9, 2.6, 0] }), Object.assign({}, long, { id: 'x2', dimensions: [null, 2.6, 0] }), Object.assign({}, long, { id: 'x3', transform: long.transform.slice(0, 7) }), null);
  bad.objects.push(Object.assign({}, bad.objects[0], { id: 'x4', dimensions: [0, 0, 0] }), Object.assign({}, bad.objects[0], { id: 'x5', transform: bad.objects[0].transform.map((v, i) => i === 12 ? 1e12 : v) }), { id: 'x6' });
  const r = core.fromRoomPlan(bad);
  assert.strictEqual(r.walls.length, room.walls.length); assert.strictEqual(r.objects.length, room.objects.length);
  near(core.summary(r).floorArea, core.summary(room).floorArea, 0.05);
});
test('edits: move, rotate, resize, add, remove, set', () => {
  const r = core.applyEdits(room, { edits: [
    { op: 'move', id: 'sofa-1', to: [2.6, 3.3] },
    { op: 'rotate', id: 'armchair-1', by: 30 },
    { op: 'resize', id: 'table-2', size: [1.2, 0.4, 0.7] },
    { op: 'add', kind: 'Floor Lamp', size: [0.3, 1.6, 0.3], at: [4.9, 0.3], color: '#222222' },
    { op: 'remove', id: 'chair-4' },
    { op: 'set', id: 'wall-1', color: '#dfe7dc' },
    { op: 'set', id: 'floor', material: 'oak' }
  ] });
  assert.ok(r.log.every(l => l.ok), JSON.stringify(r.log.filter(l => !l.ok)));
  near(core.find(r.room, 'sofa-1').center[0], 2.6);
  near(Math.abs(core.find(r.room, 'armchair-1').yaw), 180, 0.11);
  near(core.find(r.room, 'table-2').center[1], 0.2);
  assert.ok(core.find(r.room, 'floor-lamp-1').added);
  assert.strictEqual(core.find(r.room, 'chair-4'), null);
  assert.strictEqual(core.find(r.room, 'wall-1').color, '#dfe7dc');
  assert.strictEqual(r.room.floor.material, 'oak');
  assert.strictEqual(obj('sofa-1').center[0], 2.3, 'the room passed in is not changed');
});
test('the plan: a floor that a design changed says so, a scanned one does not', () => {
  const floorOf = r => core.drawing(r).items.find(i => i.role === 'floor'), told = set => { const f = floorOf(core.applyEdits(room, [Object.assign({ op: 'set', id: 'floor' }, set)]).room); return [f.own, f.fill]; };
  assert.deepStrictEqual([floorOf(room).own, floorOf(room).fill], [undefined, undefined]);
  assert.deepStrictEqual(told({ color: '#8a5a33' }), [true, '#8a5a33']);
  assert.deepStrictEqual(told({ material: 'oak' }), [true, undefined]);
});
test('edits: mistakes are reported, not thrown, and the rest still happens', () => {
  const r = core.applyEdits(room, [
    { op: 'move', id: 'couch-9', to: [1, 1] }, { op: 'move', id: 'wall-1', to: [1, 1] },
    { op: 'teleport', id: 'sofa-1' }, { op: 'add', kind: 'desk', size: [1, 1], at: [1, 1] },
    { op: 'move', id: 'sofa-1', by: [0.1, 0] }
  ]);
  assert.deepStrictEqual(r.log.map(l => l.ok), [false, false, false, false, true]);
  near(core.find(r.room, 'sofa-1').center[0], 2.4);
});
test('warnings: overlap, blocked door, outside the floor, covered window', () => {
  const types = e => core.applyEdits(room, [e]).warnings.map(w => w.type + ':' + (w.other || ''));
  assert.ok(types({ op: 'move', id: 'table-2', to: [2.3, 3.2] }).includes('overlap:sofa-1'));
  assert.ok(types({ op: 'move', id: 'armchair-1', to: [0.5, 3.0] }).includes('blocks-door:door-1'));
  assert.ok(types({ op: 'move', id: 'sofa-1', to: [5.0, 3.3] }).includes('outside:'));
  assert.ok(types({ op: 'move', id: 'storage-2', to: [1.0, 0.2] }).includes('covers-window:window-1'));
  assert.deepStrictEqual(types({ op: 'move', id: 'table-2', to: [2.3, 2.3] }), []);
  assert.deepStrictEqual(types({ op: 'set', id: 'tv-1', notes: 'wall mounted' }), [], 'a thing standing on another is not an overlap');
});
test('an edit list is found inside a chat reply', () => {
  const reply = 'Sure! Here is the plan:\n```json\n{"roomprintEdits":"0.1","name":"Open centre","edits":[{"op":"remove","id":"table-2"}]}\n```\nLet me know.';
  assert.strictEqual(core.parseEdits(reply).name, 'Open centre');
  assert.strictEqual(core.parseEdits('[{"op":"remove","id":"x"}]').edits.length, 1);
  assert.strictEqual(core.parseEdits('I would move the sofa.'), null);
});
test('the brief names every wall, opening and object, and carries the edit guide', () => {
  const b = core.brief(room);
  room.walls.concat(room.openings, room.objects).forEach(e => assert.ok(b.includes('| ' + e.id + ' |'), e.id + ' missing'));
  assert.ok(b.includes('"roomprintEdits": "0.1"'));
  const example = core.parseEdits(b.slice(b.indexOf('## Proposing changes')));
  const r = core.applyEdits(room, example);
  assert.deepStrictEqual(r.log.filter(l => !l.ok).map(l => l.message), [], 'the example in the guide must itself be valid');
});
test('the plan draws every object and stays inside its canvas', () => {
  const pl = core.plan(room, { photos: true }), s = core.svg(pl);
  room.objects.forEach(o => assert.ok(s.includes('>' + o.id + '<')));
  pl.prims.forEach(p => (p.pts || [[p.x, p.y]]).forEach(q => assert.ok(q[0] >= 0 && q[0] <= pl.width && q[1] >= 0 && q[1] <= pl.height, 'off canvas: ' + JSON.stringify(p).slice(0, 80))));
});
test('the plan for a model: every name can be read, off every other name and off the walls', () => {
  // The room as it is, and one with a full kitchen: things under, over and into one another, some of them tiny.
  const full = JSON.parse(JSON.stringify(room)), put = (id, kind, x, z, w, d, h, y) => full.objects.push({ id, kind, label: kind, size: [w, h, d], center: [x, (y || 0) + h / 2, z], yaw: 0 });
  for (let i = 0; i < 9; i++) put('cabinet-' + (i + 1), 'storage', 0.3, 0.25 + i * 0.38, 0.6, 0.36, 0.9);
  put('worktop-1', 'table', 0.32, 1.9, 0.64, 3.4, 0.04, 0.9); put('oven-1', 'oven', 0.3, 1.4, 0.6, 0.6, 0.8); put('stove-1', 'stove', 0.3, 1.4, 0.6, 0.6, 0.02, 0.92); put('sink-1', 'sink', 0.3, 2.4, 0.5, 0.5, 0.1, 0.85);
  put('shelf-1', 'shelf', 5.1, 3.0, 0.12, 0.6, 0.3, 1.5); put('lamp-1', 'lamp', 2.6, 2.2, 0.1, 0.1, 0.3, 1.0);
  [[room, 'the room'], [full, 'the full one']].forEach(([r, what]) => {
    const pl = core.plan(r, { photos: true }), names = pl.prims.filter(p => p.box), walls = r.walls.map(w => core.wallBand(r, w).map(q => [pl.origin[0] + q[0] * pl.scale, pl.origin[1] + q[1] * pl.scale]));
    r.objects.concat(r.openings, r.walls).forEach(e => assert.strictEqual(names.filter(n => n.of === e.id).length, 1, what + ': ' + e.id + ' has a name'));
    const corners = b => [[b[0], b[1]], [b[2], b[1]], [b[2], b[3]], [b[0], b[3]]], hidden = [];
    names.forEach((a, i) => {
      assert.ok(a.box[0] >= 0 && a.box[1] >= 0 && a.box[2] <= pl.width && a.box[3] <= pl.height, what + ': ' + a.s + ' is in the picture');
      names.slice(i + 1).forEach(b => { if (a.box[0] < b.box[2] && b.box[0] < a.box[2] && a.box[1] < b.box[3] && b.box[1] < a.box[3]) hidden.push(a.s + ' and ' + b.s); });
      walls.forEach((w, k) => { if (core.math.polysOverlap(corners(a.box), w, 0.5)) hidden.push(a.s + ' on ' + r.walls[k].id); });
    });
    assert.deepStrictEqual(hidden, [], what);
    // A name on furniture is on its own; one that has no room there has a line that ends on it.
    assert.ok(names.filter(n => r.objects.some(o => o.id === n.of)).length === r.objects.length);
  });
});
test('buildPackage (what the phone calls) returns room, brief, plan and svg', () => {
  const p = JSON.parse(core.buildPackage(JSON.stringify(raw)));
  assert.ok(p.room.objects.length && p.brief.length > 1000 && p.svg.startsWith('<svg') && p.plan.prims.length && p.sharePhotos.length === 8);
});
test('applyReply (what the phone calls with a model\'s answer) returns the changed room or a reason', () => {
  const r = JSON.parse(core.applyReply(JSON.stringify(room), 'ok:\n```json\n{"name":"No armchair","edits":[{"op":"remove","id":"armchair-1"}]}\n```'));
  assert.ok(r.ok && r.name === 'No armchair' && r.room.objects.length === 10 && r.plan.prims.length && r.brief.includes('No armchair'));
  assert.strictEqual(JSON.parse(core.applyReply(room, 'no json here')).ok, false);
});
test('an answer about a design comes on top of it: nothing of the design is lost, and only the new changes are told', () => {
  const first = [{ op: 'remove', id: 'armchair-1' }, { op: 'add', kind: 'desk', size: [1.2, 0.75, 0.6], at: [1, 1] }, { op: 'set', id: 'wall-1', color: '#c8553d' }];
  const answer = JSON.stringify({ name: 'With a chair', edits: [{ op: 'move', id: 'desk-1', to: [1.4, 1.1] }, { op: 'add', kind: 'chair', size: [0.5, 0.9, 0.5], at: [1.4, 1.8] }] });
  const r = JSON.parse(core.applyReply(room, answer, null, JSON.stringify(first)));
  assert.ok(r.ok); assert.strictEqual(r.edits.length, 5); assert.strictEqual(r.log.length, 2); assert.ok(r.log.every(l => l.ok), JSON.stringify(r.log));
  assert.ok(!core.find(r.room, 'armchair-1')); assert.strictEqual(core.find(r.room, 'wall-1').color, '#c8553d'); near(core.find(r.room, 'desk-1').center[0], 1.4);
  assert.ok(r.warnings.every(w => ['desk-1'].includes(w.id) || /^chair-/.test(w.id)));
  // Read again as one design, it is the same room.
  assert.deepStrictEqual(JSON.parse(JSON.stringify(core.applyEdits(room, r.edits).room)), r.room);
  // Without the design there is no desk to move: that is what went wrong before.
  assert.strictEqual(JSON.parse(core.applyReply(room, answer)).log[0].ok, false);
});
test('the description of a design has the sizes by tape too', () => {
  const tape = JSON.stringify({ 'door-1': { width: { m: 0.813, at: '2026-12-26T10:00:00Z' } } }), r = JSON.parse(core.applyReply(room, '{"name":"X","edits":[{"op":"remove","id":"armchair-1"}]}', tape));
  assert.ok(/Measured by hand with a tape[^\n]*door-1 width 0\.81 m/.test(r.brief), r.brief.split('\n').filter(l => /tape/.test(l)).join(' | '));
});
test('an empty scan does not crash', () => {
  const r = core.fromRoomPlan({ name: 'Nothing', surfaces: [], objects: [] });
  assert.ok(core.brief(r).includes('None recorded.'));
  assert.ok(core.svg(core.plan(r)).startsWith('<svg'));
});
test('sizes: every room, opening, thing and wall is listed once, in metres and feet', () => {
  const m = core.measures(room), rows = [].concat(...m.groups.map(g => g.rows)), ids = rows.map(r => r.id);
  room.walls.concat(room.openings, room.objects).forEach(e => assert.strictEqual(ids.filter(i => i === e.id).length, 1, e.id));
  const sofa = rows.find(r => r.id === 'sofa-1');
  assert.strictEqual(sofa.metres, '2.10 × 0.95 × 0.85 m'); assert.strictEqual(sofa.feet, '6\'11" × 3\'1" × 2\'9"');
  const s = rows.find(r => r.id === 'space-1'); near(s.dims[0].m, 5.2, 0.011); near(s.dims[1].m, 3.8, 0.011); near(s.area, 19.76, 0.02);
  assert.strictEqual(core.feet(0.3048 * 6 - 0.001), '6\'0"', 'never 5 ft 12'); assert.strictEqual(core.feet(0.1), '4"');
});
test('sizes: a wall with a door in it makes two rooms, a gap in the wall leaves one', () => {
  const box = wall => ({ floor: { outline: [[0, 0], [7, 0], [7, 4], [0, 4]] }, openings: [], objects: [{ id: 'bed-1', kind: 'bed', size: [1.6, 0.5, 2], center: [5.5, 0.25, 2], yaw: 0 }],
    sections: [{ label: 'kitchen', center: [2, 2] }, { label: 'bedroom', center: [5.5, 2] }], photos: [], name: 't',
    walls: [[3.5, 0, 7, 0], [3.5, 4, 7, 0], [0, 2, 4, 90], [7, 2, 4, 90], wall].map((w, i) => ({ id: 'wall-' + (i + 1), center: [w[0], 1.25, w[1]], width: w[2], height: 2.5, yaw: w[3] })) });
  const two = core.measures(box([4, 2, 4, 90])).groups;
  assert.deepStrictEqual(two[0].rows.slice(0, 2).map(r => [r.name, r.metres]), [['Kitchen', '4.00 × 4.00 m'], ['Bedroom', '4.00 × 3.00 m']]);
  assert.strictEqual(two[1].title, 'Furniture: bedroom');
  assert.strictEqual(core.measures(box([4, 1.2, 2.4, 90])).groups[0].rows[0].name, 'Kitchen and bedroom');
});
test('sizes: tape checks give the error, and a changed thing is not compared', () => {
  const tape = { 'sofa-1': { width: { m: 2.08 } }, 'wall-1': { length: { m: 5.21 } }, 'table-1': { depth: { m: null } } };
  const a = core.measures(room, tape).accuracy;
  assert.strictEqual(a.checked, 2); near(a.worst, 0.02, 0.0001); near(a.typical, 0.015, 0.0011);
  const resized = core.applyEdits(room, [{ op: 'resize', id: 'sofa-1', size: [3, 0.85, 0.95] }]).room;
  assert.strictEqual(core.measures(resized, tape).accuracy.checked, 1);
  const p = JSON.parse(core.measuresPackage(JSON.stringify(room), JSON.stringify(tape)));
  const sofa = [].concat(...p.groups.map(g => g.rows)).find(r => r.id === 'sofa-1'), w = sofa.dims[0];
  // The tape's figure is the one shown; what the scanner said is kept beside it.
  assert.deepStrictEqual([w.m, w.by, w.sure, w.scan, w.off], [2.08, 'tape', 'tape', 2.1, 0.02]);
  assert.strictEqual(sofa.metres, '2.08 × 0.95 × 0.85 m'); assert.strictEqual(sofa.dims[1].sure, 'scan');
  assert.ok(p.text.includes('Sofa: 2.08 × 0.95 × 0.85 m') && p.text.includes('width by tape (the app said 2.10)'), p.text);
  assert.ok(/2 sizes checked with a tape/.test(p.accuracy.message) && /measure by hand/.test(p.accuracy.message));
  assert.ok(core.measures(core.fromRoomPlan({ surfaces: [], objects: [] })).groups);
});
test('sizes: feet and inches, to the half inch for sizes that are known well', () => {
  assert.strictEqual(core.feet(1.82), '6\'0"'); assert.strictEqual(core.feet(1.82, true), '5\'11½"');
  assert.strictEqual(core.feet(0.0127, true), '½"'); assert.strictEqual(core.feet(0.3048, true), '1\'0"'); assert.strictEqual(core.feet(0.1, true), '4"');
  assert.strictEqual(core.shown(2.415, 'm'), '2.42 m'); assert.strictEqual(core.shown(2.415, 'ft', true), '7\'11"');
  assert.strictEqual(core.shownPm(0.01, 'm'), '±1 cm'); assert.strictEqual(core.shownPm(0.01, 'ft'), '±½"'); assert.strictEqual(core.shownPm(0.05, 'ft'), '±2"');
});
test('the day of a scan is the day where it was made, not the day in universal time', () => {
  const zone = process.env.TZ;
  try {
    process.env.TZ = 'America/New_York';
    assert.strictEqual(core.dayOf('2026-12-26T02:26:31Z'), '2026-12-25', 'an evening in New York');
    assert.strictEqual(core.dayOf('2026-12-25T21:26:31-05:00'), '2026-12-25');
    process.env.TZ = 'Asia/Kolkata';
    assert.strictEqual(core.dayOf('2026-12-25T21:26:31-05:00'), '2026-12-25', 'opened in another country it is still the same day');
    assert.strictEqual(core.dayOf('2026-12-25T20:00:00Z'), '2026-12-26');
  } finally { if (zone === undefined) delete process.env.TZ; else process.env.TZ = zone; }
  assert.ok(core.brief(room).includes(core.dayOf(room.capturedAt)));
});
test('changes and warnings are told twice: with ids for a model, in plain words and the chosen units for a person', () => {
  const r = core.applyEdits(room, [
    { op: 'add', kind: 'chair', label: 'reading chair', size: [0.8, 0.9, 0.8], at: [-1, 1.2] },
    { op: 'move', id: 'sofa-1', by: [0.3, -0.4] }, { op: 'move', id: 'sofa-1', by: [0, 0] }, { op: 'rotate', id: 'sofa-1', by: -350 },
    { op: 'move', id: 'chair-2', by: [0, 0], elevation: 0.4 }, { op: 'remove', id: 'armchair-1' }, { op: 'move', id: 'nope', to: [1, 1] },
    { op: 'move', id: 'wall-1', to: [1, 1] }, { op: 'set', id: 'wall-1', color: '#ffffff', material: 'paint' }, { op: 'resize', id: 'table-2', size: [1, 0.4, 0.5] }, { op: 'add', kind: 'x' }]);
  assert.deepStrictEqual(r.log.map(l => l.say), ['Added the reading chair', 'Moved the sofa 0.50 m', 'Left the sofa where it was', 'Turned the sofa by 10°',
    'Put dining chair 2 0.40 m off the floor', 'Removed the armchair', 'Nothing in the room is called “nope”', 'Wall 1 is part of the building, and only furniture can be moved',
    'Changed the colour and material of wall 1', 'Made the coffee table 1.00 m wide, 0.50 m deep and 0.40 m high', 'One change could not be read: add needs size [width, height, depth] in metres']);
  assert.strictEqual(r.log[1].sayFt, 'Moved the sofa 1\'7½"');
  assert.ok(/^moved sofa-1 to \(/.test(r.log[1].message), 'the model still gets the ids');
  const w = r.warnings.find(q => q.type === 'outside' && q.id === 'chair-5');
  assert.deepStrictEqual([w.message, w.say, w.sayFt], ['chair-5 reaches outside the floor outline', 'The reading chair reaches outside the room', 'The reading chair reaches outside the room']);
  const door = core.applyEdits(room, [{ op: 'move', id: 'armchair-1', to: [room.openings.find(o => o.id === 'door-1').center[0], room.openings.find(o => o.id === 'door-1').center[2]] }]).warnings.find(q => q.type === 'blocks-door');
  assert.ok(/^The armchair stands in the way of the door \(less than 0\.70 m clear\)$/.test(door.say) && /less than 2'3½" clear/.test(door.sayFt), door.say + ' ' + door.sayFt);
});
test('the plan for a person: everything can be tapped, and names sit where they can be read', () => {
  const d = core.drawing(room), ids = d.items.filter(i => i.t === 'poly' && i.id).map(i => i.id);
  assert.deepStrictEqual(d.bounds, [0, 0, 5.2, 3.8]);
  assert.deepStrictEqual(d.whole, [61.9, 84.7]);      // 322 points across for 5.2 m, or for 3.8 m when it stands on its side
  room.objects.concat(room.walls, room.openings).forEach(o => assert.ok(ids.includes(o.id), o.id + ' is missing'));
  const sofa = d.items.find(i => i.role === 'thing' && i.id === 'sofa-1');
  assert.deepStrictEqual(sofa.pts, core.footprint(obj('sofa-1')).map(p => p.map(v => Math.round(v * 1000) / 1000)));
  assert.strictEqual(sofa.closed, true); assert.strictEqual(d.items.find(i => i.role === 'door').closed, false);
  const name = d.items.find(i => i.role === 'name' && i.id === 'sofa-1');
  assert.strictEqual(name.s, 'Sofa'); near(name.w, 2.1, 0.01); near(name.h, 0.95, 0.01);      // its back stands against the face of the wall
  const place = d.items.find(i => i.role === 'room');
  assert.deepStrictEqual([place.s, place.sub, place.subFt, place.area, place.areaFt], ['Living room and dining room', '5.20 × 3.80 m', '17\'1" × 12\'6"', '19.8 m²', '213 sq ft']);
  [place, place.turned].forEach(at => assert.ok(!room.objects.some(o => core.math.inPoly([at.x, at.z], core.footprint(o))), 'the room\'s name is on top of a thing'));
  // A long name is lettered on two lines of about the same length.
  assert.deepStrictEqual(place.lines, ['Living room', 'and dining room']);
  assert.deepStrictEqual(core.drawing(Object.assign({}, room, { sections: [] })).items.find(i => i.role === 'room').lines.length, 1);
  // Every thing has a name, for reading aloud too, and it lies on a part of the thing that
  // nothing higher stands on: beside the television on its cabinet, between the chairs on the table.
  const names = d.items.filter(i => i.role === 'name'), top = o => o.center[1] + o.size[1] / 2;
  assert.strictEqual(names.length, room.objects.length);
  let shared = 0;
  names.filter(n => !n.hide && obj(n.id).yaw % 90 === 0).forEach(n => {
    const o = obj(n.id), half = [n.w / 2 - 0.021, n.h / 2 - 0.021];
    assert.ok(half[0] > 0 && half[1] > 0 && core.math.inPoly([n.x, n.z], core.footprint(o)), n.id + ' has its name beside it');
    room.objects.filter(q => q !== o && top(q) > top(o)).forEach(q => {
      const xs = core.footprint(q).map(c => c[0]), zs = core.footprint(q).map(c => c[1]);
      if (Math.max(...xs) > n.x - n.w / 2 - 0.5 && Math.min(...xs) < n.x + n.w / 2 + 0.5) shared++;
      assert.ok(Math.max(...xs) <= n.x - half[0] || Math.min(...xs) >= n.x + half[0] || Math.max(...zs) <= n.z - half[1] || Math.min(...zs) >= n.z + half[1], n.id + ' has its name under ' + q.id);
    });
  });
  assert.ok(shared > 3, 'the sample no longer has things standing on things');
  assert.deepStrictEqual(names.filter(n => n.hide).map(n => n.id), []);
  assert.strictEqual(d.items.filter(i => i.t === 'spot').length, room.photos.length);
  // Things are drawn lowest first, so a lamp on a table is on top of it.
  const order = d.items.filter(i => i.role === 'thing').map(i => { const o = obj(i.id); return o.center[1] + o.size[1] / 2; });
  assert.deepStrictEqual(order, order.slice().sort((a, b) => a - b));
});
test('walls are drawn behind the face that was measured, and meet in whole corners', () => {
  const d = core.drawing(room), walls = d.items.filter(i => i.role === 'wall'), T = core.WALL;
  assert.strictEqual(d.thick, T);
  // The room is 5.2 by 3.8 m from face to face, and all the way round it stands a band as thick as a wall.
  const at = (x, z) => walls.filter(w => core.math.inPoly([x, z], w.pts)).length;
  for (let x = 0.05; x < 5.2; x += 0.1) { [0.01, 3.79].forEach(z => assert.strictEqual(at(x, z), 0, 'wall on the floor at ' + x)); [-0.01, -T + 0.01, 3.81, 3.79 + T].forEach(z => assert.strictEqual(at(x, z), 1, 'no wall at ' + x + ', ' + z)); }
  for (let z = 0.05; z < 3.8; z += 0.1) { [0.01, 5.19].forEach(x => assert.strictEqual(at(x, z), 0, 'wall on the floor at ' + z)); [-0.01, -T + 0.01, 5.21, 5.19 + T].forEach(x => assert.strictEqual(at(x, z), 1, 'no wall at ' + x + ', ' + z)); }
  [[-T + 0.01, -T + 0.02], [5.19 + T, -T + 0.02], [-T + 0.01, 3.78 + T], [5.19 + T, 3.78 + T]].forEach(c => assert.strictEqual(at(c[0], c[1]), 1, 'an open corner'));
  // What a ruler may be laid on is the face, never the back: its thickness is only a usual figure.
  walls.forEach(w => w.face.forEach(p => assert.ok([0, 5.2].includes(p[0]) && [0, 3.8].includes(p[1]), w.id)));
  d.items.filter(i => i.role === 'gap').forEach(g => {
    const o = room.openings.find(q => q.id === g.id);
    near(Math.hypot(g.face[1][0] - g.face[0][0], g.face[1][1] - g.face[0][1]), o.width, 0.002);
    g.face.forEach(p => assert.ok([0, 5.2].some(x => Math.abs(p[0] - x) < 1e-6) || [0, 3.8].some(z => Math.abs(p[1] - z) < 1e-6), g.id + ' is off the face of its wall'));
  });
  // A wall inside a home has floor on both sides: its thickness goes behind the side the scanner saw.
  const inner = JSON.parse(JSON.stringify(room));
  inner.walls.push({ id: 'wall-9', center: [2.5, 1.3, 1], width: 1.4, height: 2.6, yaw: 0 }, { id: 'wall-10', center: [4, 1.3, 2.5], width: 1.4, height: 2.6, yaw: 180 });
  near(core.wallOut(inner, inner.walls[4])[1], -1, 1e-9); near(core.wallOut(inner, inner.walls[5])[1], 1, 1e-9);
});
test('the plan for a person: a name is lettered on the part of a thing that no wall runs through', () => {
  // A fireplace the scanner drew 20 cm into the top wall, as it does in real homes.
  const r = JSON.parse(JSON.stringify(room));
  r.objects.push({ id: 'fireplace-1', kind: 'fireplace', size: [1.6, 1.2, 0.7], center: [1.4, 0.6, 0.15], yaw: 0, confidence: 'low' });
  const n = core.drawing(r).items.find(i => i.role === 'name' && i.id === 'fireplace-1');
  assert.ok(n.z - n.h / 2 >= -0.001 && n.z + n.h / 2 <= 0.51, 'the name crosses the wall: ' + JSON.stringify(n));
  near(n.x, 1.4, 0.001); near(n.w, 1.6, 0.01); near(n.h, 0.5, 0.01);
});
test('the plan for a person: zoomed in, a room\'s name moves to where it hides less', () => {
  // The sample has free floor for the name, so it stays where it is at every zoom.
  const free = core.drawing(room).items.find(i => i.role === 'room');
  assert.strictEqual(free.closer, undefined); assert.strictEqual(free.turned.closer, undefined);
  // A room full of plants has none: the name has to lie across some of them.
  const edits = [];
  for (let x = 0.45; x < 5; x += 0.8) for (let z = 0.4; z < 3.6; z += 0.7) edits.push({ op: 'add', kind: 'plant', size: [0.3, 0.9, 0.3], at: [+x.toFixed(2), +z.toFixed(2)] });
  const full = core.applyEdits(room, { edits }).room, title = core.drawing(full).items.find(i => i.role === 'room');
  const prints = full.objects.map(o => core.footprint(o));
  // The lettering is 122 points long and 54 high. The whole plan is shown 322 points wide, or on
  // its side, larger, with the lettering then lying along the room's short way.
  [[title, 122 / (322 / 5.2), 54 / (322 / 5.2)], [title.turned, 54 / (322 / 3.8), 122 / (322 / 3.8)]].forEach(([name, w0, h0]) => {
    // How much of the lettering lies on things, counted point by point.
    const hides = (zoom, x, z) => {
      const w = w0 / zoom, h = h0 / zoom; let on = 0, all = 0;
      for (let a = x - w / 2 + 0.01; a < x + w / 2; a += 0.02) for (let b = z - h / 2 + 0.01; b < z + h / 2; b += 0.02) { all++; if (prints.some(fp => core.math.inPoly([a, b], fp))) on++; }
      return on / all;
    };
    assert.ok(hides(1, name.x, name.z) > 0.02, 'the name was meant to have no free place');
    let last = [name.x, name.z], zoom = 1;
    (name.closer || []).forEach(c => {
      assert.ok(c.length === 3 && c[0] > zoom && [1.6, 2.5, 4].includes(c[0]), 'zooms out of order: ' + JSON.stringify(name.closer));
      assert.ok(hides(c[0], c[1], c[2]) < hides(c[0], last[0], last[1]) - 0.01, 'the new place at zoom ' + c[0] + ' hides no less');
      assert.ok(c[1] > 0 && c[1] < 5.2 && c[2] > 0 && c[2] < 3.8, 'the name left the room');
      last = [c[1], c[2]]; zoom = c[0];
    });
    assert.strictEqual(hides(4, last[0], last[1]), 0, 'zoomed in all the way it still hides something');
  });
  assert.ok(title.closer && title.closer.length > 0, 'no better place was offered for a closer look');
});
test('the plan for a person: dimension lines carry the best figure, in metres and in feet', () => {
  const d = core.drawing(room, { tape: { 'sofa-1': { width: { m: 2.08 } } } }), dims = d.items.filter(i => i.t === 'dim');
  const w = dims.find(i => i.of === 'sofa-1' && i.key === 'width'), dp = dims.find(i => i.of === 'sofa-1' && i.key === 'depth'), o = obj('sofa-1');
  assert.deepStrictEqual([w.s, w.ft, w.sure], ['2.08 m', '6\'10"', 'tape']);
  assert.deepStrictEqual([dp.s, dp.ft, dp.sure], ['0.95 m', '3\'1"', 'scan']);
  // The line lies on a side of the sofa, and `out` points away from its middle.
  near(Math.hypot(w.b[0] - w.a[0], w.b[1] - w.a[1]), 2.1, 0.001, 'the line\'s length');
  const mid = [(w.a[0] + w.b[0]) / 2 - o.center[0], (w.a[1] + w.b[1]) / 2 - o.center[2]];
  near(mid[0] * w.out[0] + mid[1] * w.out[1], 0.475, 0.001, 'how far out the line is');
  assert.deepStrictEqual(dims.filter(i => i.of === null).map(i => i.s), ['5.20 m', '3.80 m']);
  room.walls.forEach(x => assert.strictEqual(dims.filter(i => i.of === x.id).length, 1));
  // With the LiDAR check beside the scan, a length the depth points agree with says so.
  const more = {}; ['alignment', 'lidar'].forEach(k => { more[k] = JSON.parse(fs.readFileSync(path.join(dir, k + '.json'), 'utf8')); });
  const checked = core.fromRoomPlan(Object.assign({}, raw, more));
  assert.ok(core.drawing(checked).items.some(i => i.t === 'dim' && i.of === 'wall-2' && i.sure === 'agrees'));
  // The plan's own two sizes are the room's, so the plan never shows two figures for one length.
  const whole = core.drawing(checked).items.filter(i => i.t === 'dim' && i.of === null), across = core.drawing(checked).items.filter(i => i.t === 'dim' && i.of === 'space-1');
  assert.deepStrictEqual(whole.map(i => [i.key, i.s, i.ft, i.sure]), [['width', '5.20 m', '17\'1"', 'scan'], ['depth', '3.80 m', '12\'5½"', 'agrees']]);
  assert.deepStrictEqual(across.map(i => [i.s, i.sure]).sort(), whole.map(i => [i.s, i.sure]).sort());
  const pack = JSON.parse(core.buildPackage(Object.assign({}, raw, more)));
  assert.deepStrictEqual(pack.drawing, JSON.parse(JSON.stringify(core.drawing(checked))));
  assert.strictEqual(pack.accuracy.lidar + pack.accuracy.agrees, 9);
});
test('sizes: each one is worded for metres and for feet', () => {
  const more = {}; ['alignment', 'lidar'].forEach(k => { more[k] = JSON.parse(fs.readFileSync(path.join(dir, k + '.json'), 'utf8')); });
  const checked = core.fromRoomPlan(Object.assign({}, raw, more));
  const p = JSON.parse(core.measuresPackage(JSON.stringify(checked), JSON.stringify({ 'sofa-1': { width: { m: 2.08 } } })));
  const rows = [].concat(...p.groups.map(g => g.rows)), w = rows.find(r => r.id === 'sofa-1').dims[0], c = rows.find(r => r.id === 'ceiling').dims[0];
  assert.deepStrictEqual([w.shown, w.shownFt, w.note, w.noteFt], ['2.08 m', '6\'10"', 'by tape, the app said 2.10 m', 'by tape, the app said 6\'10½"']);
  assert.deepStrictEqual([c.shown, c.shownFt, c.pmShown, c.pmShownFt], ['2.60 m', '8\'6½"', '±1 cm', '±½"']);
  assert.ok(/^±1 cm, measured from the LiDAR points \(2\.\d\d to 2\.\d\d m\)$/.test(c.note), c.note);
  assert.ok(/^±½", measured from the LiDAR points \(8'\d+½?" to 8'\d+½?"\)$/.test(c.noteFt), c.noteFt);
  assert.ok(p.accuracy.message.includes('the app was 2 cm off') && p.accuracy.messageFt.includes('the app was 1" off'), p.accuracy.messageFt);
  const plain = core.measures(room).accuracy;
  assert.ok(plain.message.includes('a few centimetres') && plain.messageFt.includes('an inch or two'));
});
test('sizes: a plus-or-minus is rounded up, so it never promises more than was found', () => {
  const more = {}; ['alignment', 'lidar'].forEach(k => { more[k] = JSON.parse(fs.readFileSync(path.join(dir, k + '.json'), 'utf8')); });
  const pm = spread => {
    const lidar = JSON.parse(JSON.stringify(more.lidar)); lidar.tops['table-1'].spread = spread;
    return core.fromRoomPlan(Object.assign({}, raw, { alignment: more.alignment, lidar })).objects.find(o => o.id === 'table-1').measured.height.pm;
  };
  assert.deepStrictEqual([0, 0.004, 0.01, 0.0101, 0.011, 0.02, 0.022].map(pm), [0.01, 0.01, 0.01, 0.02, 0.02, 0.02, 0.03]);
  // A length the depth points agree with carries at least the gap between the two figures.
  const lidar = JSON.parse(JSON.stringify(more.lidar));
  Object.keys(lidar.walls).forEach(id => Object.keys(lidar.walls[id]).forEach(side => { lidar.walls[id][side].off = 0.011; lidar.walls[id][side].spread = 0.004; }));
  const rows = [].concat(...core.measures(core.fromRoomPlan(Object.assign({}, raw, { alignment: more.alignment, lidar }))).groups.map(g => g.rows));
  const backed = [].concat(...rows.map(r => r.dims.filter(d => d.sure === 'agrees')));
  assert.ok(backed.length > 0, 'no length was checked');
  backed.forEach(d => { near(d.m - d.lidar, 0.022, 0.0005); assert.strictEqual(d.pm, 0.03); assert.ok(Math.abs(d.m - d.lidar) <= d.pm); });
});
test('a size typed from a tape: centimetres, or feet, inches and fractions, and back again', () => {
  const cm = t => core.tapeParse(t, 'm'), ft = t => core.tapeParse(t, 'ft');
  assert.deepStrictEqual(['208', '207.5', '207,5', ' 208 cm ', '2.08 m', '2075 mm', '208.'].map(cm), [2.08, 2.075, 2.075, 2.08, 2.08, 2.075, 2.08]);
  assert.deepStrictEqual(['', 'abc', '-5', '0', '12 5', '2,08,1', '6\' 2'].map(cm), [null, null, null, null, null, null, null]);
  // Inches alone, with a decimal or a fraction.
  assert.deepStrictEqual(['81.5', '81⅞', '81 7/8', '81-7/8', '72"', '72 in', '⅞', '7/8', '5 3/4 in'].map(ft), [2.0701, 2.0796, 2.0796, 2.0796, 1.8288, 1.8288, 0.0222, 0.0222, 0.146]);
  // Feet and inches, however the marks are written.
  assert.deepStrictEqual(['6\' 9⅞', '6\'9 7/8"', '6′ 9⅞″', '6 ft 9.5 in', '6 feet', '6ft', '12\'', '6\' 9 11/16'].map(ft), [2.0796, 2.0796, 2.0796, 2.0701, 1.8288, 1.8288, 3.6576, 2.0749]);
  // A number pad in another script types its own digits: the same size.
  assert.deepStrictEqual([cm('٢٠٨'), cm('۲۰۷٫۵'), cm('२०८'), cm('２０８'), ft('٦\' ٩⅞')], [2.08, 2.075, 2.08, 2.08, 2.0796]);
  // Slips are refused, not guessed at.
  assert.deepStrictEqual(['', '0', '6 9', '6\'13', '9.5 1/2', '8/8', '6\'\'', '6.5\' 2', 'six'].map(ft), [null, null, null, null, null, null, null, null, null]);
  // As it would be typed, and the same size when read back.
  assert.deepStrictEqual([2.08, 2.075, 0.75, 0.004].map(m => core.tapeText(m, 'm')), ['208', '207.5', '75', '0.4']);
  assert.deepStrictEqual([2.08, 2.075, 0.75, 3.6576, 0.3048, 0.0222, 1.8177].map(m => core.tapeText(m, 'ft')), ['6\' 9⅞', '6\' 9 11/16', '2\' 5½', '12\'', '1\'', '⅞', '5\' 11 9/16']);
  assert.deepStrictEqual([core.tapeText(0, 'm'), core.tapeText(-1, 'ft'), core.tapeText(NaN, 'm')], ['', '', '']);
  for (let mm = 3; mm < 6000; mm += 7) {
    const m = mm / 1000;
    near(cm(core.tapeText(m, 'm')), m, 0.00051, 'centimetres there and back at ' + m);
    near(ft(core.tapeText(m, 'ft')), m, 0.0254 / 32 + 0.0001, 'inches there and back at ' + m);
    // A size typed to the sixteenth and kept to the millimetre is shown as it was typed.
    const typed = core.tapeText(m, 'ft'), kept = Math.round(ft(typed) * 1000) / 1000;
    assert.strictEqual(core.tapeText(kept, 'ft'), typed, 'kept to the millimetre, ' + typed + ' came back changed');
  }
  // Far from the app's own figure: asked about, not refused.
  assert.deepStrictEqual([[2.08, 2.1], [0.0208, 2.1], [208, 2.1], [1.06, 2.1], [1.04, 2.1], [4.3, 2.1], [2.08, 0]].map(p => core.tapeDoubt(p[0], p[1])), [false, true, true, false, true, true, false]);
});
test('the files beside a scan: one function gives the text of each, for the phone and the Mac alike', () => {
  const part = k => JSON.parse(fs.readFileSync(path.join(dir, k + '.json'), 'utf8'));
  const tape = { 'sofa-1': { width: { m: 2.08, at: '2026-12-25T10:00:00Z' } } };
  const whole = Object.assign({}, raw, { alignment: part('alignment'), lidar: part('lidar'), tape: tape });
  const built = JSON.parse(core.buildPackage(whole));
  // As the Mac calls it (objects) and as the phone calls it (the text of each file, the tape file whole).
  const mac = JSON.parse(core.files(raw, { alignment: part('alignment'), lidar: part('lidar'), tape: tape }));
  const phone = JSON.parse(core.files(JSON.stringify(raw), { alignment: JSON.stringify(part('alignment')), lidar: JSON.stringify(part('lidar')), tape: JSON.stringify({ version: 1, tape: tape }) }));
  assert.deepStrictEqual(Object.keys(mac), ['room.json', 'ROOM.md', 'floorplan.svg', 'drawing.json', 'summary.json', 'share.json', 'plan']);
  Object.keys(mac).forEach(name => { if (name === 'plan') assert.deepStrictEqual(phone.plan, mac.plan); else assert.strictEqual(phone[name], mac[name], name); });
  assert.strictEqual(mac['room.json'], JSON.stringify(built.room, null, 1));
  assert.strictEqual(mac['ROOM.md'], built.brief);
  assert.strictEqual(mac['floorplan.svg'], built.svg);
  assert.deepStrictEqual(JSON.parse(mac['summary.json']).sizes, built.accuracy);
  assert.ok(mac['ROOM.md'].includes('Measured by hand with a tape'), 'the tape size is in the description');
  // Nothing beside the scan: the scanner's own figures, and nothing left over from the caller's object.
  const bare = JSON.parse(core.files(whole, {}));
  assert.ok(!JSON.parse(bare['room.json']).lidar && !bare['ROOM.md'].includes('Measured by hand with a tape'));
  assert.ok(whole.lidar && whole.tape, 'the caller\'s object is left as it was');
});

// What PhotoEdges.swift writes, for the made-up room: a door and a window.
const door = room.openings.find(o => o.kind === 'door'), pane = room.openings.find(o => o.kind === 'window'), stands = o => core.math.r1((o.center[1] - o.height / 2) * 1000) / 1000;
const photoEdges = more => Object.assign({ version: 1, photos: 12, openings: {
  [door.id]: { width: { m: door.width - 0.0312, error: 0.0142, photos: 6 }, along: 0.02, height: { m: door.height - 0.08, error: 0.0205, photos: 5 }, foot: 0 },
  [pane.id]: { height: { m: 1.1004, error: 0.004, photos: 4 }, foot: 0.95 }, 'door-99': { width: { m: 1, error: 0.01, photos: 9 }, along: 0 } }, boxes: {} }, more);
const rowsOf = (r, tape) => [].concat(...core.measures(r, tape).groups.map(g => g.rows));
test('sizes measured in the photos take the scanner\'s place, keep its figure beside them and say where they come from', () => {
  const r = core.fromRoomPlan(Object.assign({}, raw, { edges: photoEdges() })), d = core.find(r, door.id), w = core.find(r, pane.id), a = d.yaw * Math.PI / 180;
  near(d.width, door.width - 0.031, 0.0006); near(d.height, door.height - 0.08, 0.0006); near(stands(d), stands(door), 0.0011, 'the door still stands on the floor');
  near(d.center[0], door.center[0] + Math.cos(a) * 0.02, 0.0011); near(d.center[2], door.center[2] - Math.sin(a) * 0.02, 0.0011);
  assert.deepStrictEqual(d.measured, { width: { by: 'photos', pm: 0.02, scan: door.width, photos: 6 }, height: { by: 'photos', pm: 0.03, scan: door.height, photos: 5 } });
  near(w.center[1] - w.height / 2, 0.95, 0.0011, 'the sill'); near(w.width, pane.width); assert.strictEqual(w.measured.height.pm, 0.01);
  const dims = rowsOf(r).find(x => x.id === door.id).dims;
  assert.deepStrictEqual(dims.map(x => [x.key, x.by, x.sure, x.pm, x.note]), [['width', 'photos', 'lidar', 0.02, '±2 cm, measured in the photos'], ['height', 'photos', 'lidar', 0.03, '±3 cm, measured in the photos']]);
  const said = core.measures(r).accuracy; assert.strictEqual(said.photos, 3); assert.strictEqual(said.lidar, 3); assert.ok(said.message.startsWith('3 sizes are measured in the photos and carry a ±.'), said.message);
  const md = core.brief(r); assert.ok(md.includes('width measured ±2 cm in the photos; height measured ±3 cm in the photos') && md.includes('Sizes marked "measured ± in the photos"') && !md.includes('phone\'s depth points: heights'), 'ROOM.md says it');
  assert.ok(!core.brief(room).includes('in the photos'), 'and says nothing of the kind when nothing was measured in them');
});
test('a tape still wins over the photos, and an edges.json this version does not know is left alone', () => {
  const r = core.fromRoomPlan(Object.assign({}, raw, { edges: photoEdges() })), at = '2026-12-26T12:00:00Z', d = rowsOf(r, { [door.id]: { width: { m: door.width - 0.04, at } } }).find(x => x.id === door.id).dims[0];
  assert.strictEqual(d.by, 'tape'); near(d.m, door.width - 0.04); near(d.photos, door.width - 0.031, 0.0006); near(d.off, 0.009, 0.0011);
  [{ version: 2 }, null].forEach(e => assert.deepStrictEqual(core.fromRoomPlan(Object.assign({}, raw, { edges: e && photoEdges(e) })), room));
});
test('a size the LiDAR and the photos both know stays the LiDAR\'s when they agree, and is marked to be checked when they do not', () => {
  const part = k => JSON.parse(fs.readFileSync(path.join(dir, k + '.json'), 'utf8')), own = Object.assign({}, raw, { alignment: part('alignment'), lidar: part('lidar') });
  const t = core.fromRoomPlan(own).objects.find(o => (o.measured || {}).height), high = m => core.fromRoomPlan(Object.assign({}, own, { edges: { version: 1, openings: {}, boxes: { [t.id]: { height: { m, error: 0.01, photos: 5 }, foot: 0 } } } }));
  assert.deepStrictEqual(core.find(high(t.size[1] + 0.008), t.id), t);
  const r = high(t.size[1] + 0.09), o = core.find(r, t.id), d = rowsOf(r).find(x => x.id === t.id).dims.find(x => x.key === 'height');
  assert.strictEqual(o.size[1], t.measured.height.scan); assert.strictEqual(d.sure, 'differs'); assert.ok(d.note.includes('measure this one by hand')); assert.ok(!core.brief(r).includes('height measured ±undefined'));
});
// Two rooms side by side and a cupboard-sized third, 9 m in all, as the scanner writes them: one height for every wall.
function flat(heights, objects) {
  const m = core.math, at = (c, yaw) => m.mul(m.translation(c[0], c[1], c[2]), m.rotY(yaw * Math.PI / 180));
  // Each wall's front faces the room it belongs to: [middle x, middle z, length, yaw, height].
  const walls = [[2.5, 0, 5, 0, heights[0]], [2.5, 4, 5, 180, heights[0]], [0, 2, 4, 90, heights[0]], [5, 2, 4, -90, heights[0]],
    [6.5, 0, 3, 0, heights[1]], [6.5, 4, 3, 180, heights[1]], [8, 2, 4, -90, heights[1]], [8.5, 0, 1, 0, heights[2]], [8.5, 4, 1, 180, heights[2]], [9, 2, 4, -90, heights[2]], [2.5, 2.6, 1.5, 0, heights[3] || heights[0]]];
  const turned = [1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1];
  return { rawFormat: 'roomprint-raw', rawVersion: '0.1', id: 'flat', name: 'Flat', photos: [], objects: objects || [],
    sections: [{ label: 'livingRoom', center: [2, 0, 1.5] }, { label: 'bathroom', center: [6.5, 0, 2] }],
    surfaces: walls.map((w, i) => ({ category: 'wall', id: 'W' + i, confidence: 'high', dimensions: [w[2], w[4], 0], transform: at([w[0], w[4] / 2, w[1]], w[3]) }))
      .concat([{ category: 'floor', id: 'F', confidence: 'high', dimensions: [9, 4, 0], transform: m.mul(m.translation(4.5, 0, 2), turned), corners: [[-4.5, -2, 0], [4.5, -2, 0], [4.5, 2, 0], [-4.5, 2, 0]] }]) };
}
// What the depth points saw of the ceilings: the living room's at 2.70 m, the bathroom's at 2.40 m, the third one's not at all.
const cellsOver = (x0, x1, h) => { const a = []; for (let x = x0 + 0.25; x < x1; x += 0.5) for (let z = 0.25; z < 4; z += 0.5) a.push([x, z, h + (a.length % 3 - 1) * 0.004, 5]); return a; };
const seenCeilings = { version: 1, photos: 40, points: 1e6, tops: {}, walls: {},
  ceiling: { m: 2.7, low: 2.696, high: 2.704, places: 80, photos: 20, spread: 0.004, scan: 2.72, cells: cellsOver(0, 5, 2.7), others: cellsOver(5, 8, 2.4) } };
const wallAt = (r, x, z) => r.walls.filter(w => Math.hypot(w.center[0] - x, w.center[2] - z) < 0.05)[0];

test('every wall gets the ceiling of the room it faces, and a \u00b1 only where that ceiling was seen', () => {
  const r = core.fromRoomPlan(Object.assign(flat([2.72, 2.72, 2.72]), { lidar: seenCeilings }));
  [[2.5, 0], [2.5, 4], [0, 2], [5, 2]].forEach(p => { const w = wallAt(r, p[0], p[1]); near(w.height, 2.7, 0.001, w.id); near(w.heightPm, 0.01, 1e-9, w.id + ' \u00b1'); near(w.scanHeight, 2.72, 1e-9, w.id); });
  [[6.5, 0], [6.5, 4], [8, 2]].forEach(p => { const w = wallAt(r, p[0], p[1]); near(w.height, 2.4, 0.001, w.id); near(w.heightPm, 0.01, 1e-9, w.id + ' \u00b1'); near(w.center[1], 1.2, 0.001, 'it stands on the floor'); });
  // The third room's ceiling was never seen: the best guess, and no \u00b1.
  const third = wallAt(r, 8.5, 0); near(third.height, 2.7, 0.001); assert.strictEqual(third.heightPm, undefined);
  const m = core.measures(r, {}), row = id => { for (const g of m.groups) for (const q of g.rows) if (q.id === id) return q; };
  assert.strictEqual(row(third.id).dims[1].sure, 'scan'); assert.strictEqual(row(wallAt(r, 6.5, 0).id).dims[1].sure, 'lidar');
  assert(/In the bathroom it is 2\.4 m ± 1 cm\. No photo saw enough of the ceiling of the small space|In the bathroom it is 2\.40 m ± 1 cm\. No photo saw enough of the ceiling of the/.test(row('ceiling').detail), row('ceiling').detail);
  const said = core.brief(r, { edits: false }).split('\n').filter(l => /Ceiling height/.test(l))[0];
  assert(/In the bathroom it is 2\.40 m\./.test(said) && !/2\.70 and 2\.70/.test(said) && /an estimate/.test(said), said);
});
test('a wall the scanner itself tells apart, a low one or one under a slope, keeps its own height', () => {
  const r = core.fromRoomPlan(Object.assign(flat([2.72, 2.72, 2.72, 1.05]), { lidar: seenCeilings })), low = wallAt(r, 2.5, 2.6);
  near(low.height, 1.05, 0.001); assert.strictEqual(low.heightPm, undefined); assert.strictEqual(low.scanHeight, undefined);
});
test('a table whose box begins a little off the floor is as high as its top was measured', () => {
  const m = core.math, box = (y0) => ({ category: 'table', id: 'T', confidence: 'high', attributes: {}, dimensions: [1.4, 0.76, 0.8], transform: m.translation(2, y0 + 0.38, 1.2) });
  const lidar = Object.assign({}, seenCeilings, { tops: { 'table-1': { m: 0.74, spread: 0.004, photos: 6, cover: 0.9, scan: 0.8 } } });
  [-0.04, 0, 0.04].forEach(y0 => {
    const t = core.find(core.fromRoomPlan(Object.assign(flat([2.72, 2.72, 2.72], [box(y0)]), { lidar })), 'table-1');
    near(t.size[1], 0.74, 0.0011, 'box from ' + y0); near(t.center[1], 0.37, 0.0011, 'it stands on the floor');
  });
  // One that hangs is measured from where it begins.
  const hung = core.find(core.fromRoomPlan(Object.assign(flat([2.72, 2.72, 2.72], [box(0.6)]), { lidar: Object.assign({}, lidar, { tops: { 'table-1': { m: 1.3, spread: 0.004, photos: 6, cover: 0.9, scan: 1.36 } } }) })), 'table-1');
  near(hung.size[1], 0.7, 0.0011);
});
test('two storeys in one scan: the plan is the one with the most walls, and says so', () => {
  const both = flat([2.5, 2.5, 2.5]), up = flat([2.5, 2.5, 2.5]), m = core.math, lift = m.translation(0, 2.8, 0);
  const photo = y => ({ file: 'photos/' + y + '.jpg', transform: m.translation(2, y, 1.2), intrinsics: [1333, 1333, 960, 720], imageSize: [1920, 1440], rotation: 90, time: y });
  // Upstairs only four walls and a sofa.
  both.surfaces = both.surfaces.concat(up.surfaces.slice(0, 4).map(s => Object.assign({}, s, { id: s.id + 'up', story: 1, transform: m.mul(lift, s.transform) })));
  both.objects = [{ category: 'sofa', id: 'S', confidence: 'high', story: 1, attributes: {}, dimensions: [2, 0.8, 0.9], transform: m.translation(2, 3.2, 1.2) }];
  both.photos = [photo(1.5), photo(4.3)];
  const r = core.fromRoomPlan(both);
  assert.strictEqual(r.walls.length, 11); assert.strictEqual(r.objects.length, 0); assert.strictEqual(r.otherStoreys, 1);
  r.walls.forEach(w => near(w.center[1], 1.25, 0.001, w.id + ' stands on the floor'));
  assert.deepStrictEqual(r.photos.map(p => !!p.unplaced), [false, true], 'the photo from upstairs is not used');
  assert(/more than one storey/.test(core.brief(r)));
  assert.strictEqual(core.fromRoomPlan(flat([2.5, 2.5, 2.5])).otherStoreys, undefined);
});
test('a curved wall says that it is drawn straight, and gets no \u00b1', () => {
  const bent = flat([2.5, 2.5, 2.5]); bent.surfaces[1].curve = { radius: 4, center: [0, 0], startDegrees: 10, endDegrees: 80 };
  const r = core.fromRoomPlan(bent), w = r.walls.filter(q => q.curved)[0], rows = [].concat.apply([], core.measures(r, {}).groups.map(g => g.rows));
  assert(w, 'it is known to be curved'); assert(/curved, drawn straight/.test(rows.filter(q => q.id === w.id)[0].detail)); assert(/curved; drawn straight/.test(core.brief(r)));
});
test('a number that is none leaves out what it belongs to, and nothing else', () => {
  const holed = flat([2.5, 2.5, 2.5]); holed.surfaces[0].dimensions[0] = null; holed.surfaces[5].transform[12] = null;
  assert.strictEqual(core.fromRoomPlan(holed).walls.length, 9);
});
test('what the photos are asked to measure: the scanner\'s own figures, and where each photo was taken from', () => {
  const text = k => fs.readFileSync(path.join(dir, k + '.json'), 'utf8'), al = JSON.parse(text('alignment')), job = JSON.parse(core.edgesJob(Object.assign({}, raw, { lidar: JSON.parse(text('lidar')), edges: photoEdges() }), al));
  assert.strictEqual(job.version, 1); assert.strictEqual(job.photos.length, raw.photos.length);
  assert.deepStrictEqual(job.openings.map(o => [o.id, o.kind, o.width, o.height]), room.openings.map(o => [o.id, o.kind, o.width, o.height]));
  assert.deepStrictEqual(job.boxes.map(o => [o.id, o.size]), room.objects.map(o => [o.id, o.size]), 'not what the LiDAR made of them');
  job.photos.forEach((p, i) => { assert.strictEqual(p.m.length, 16); assert.strictEqual(p.k.length, 4); assert.strictEqual(p.depth.file, raw.photos[i].depth.file); const g = al.groups[p.group]; assert.ok(p.group === -1 ? true : g && g.matrix && i + 1 >= g.first && i + 1 <= g.last); });
  assert.strictEqual(core.edgesJob(JSON.stringify(raw), JSON.stringify(al)), core.edgesJob(raw, al), 'as text or as objects');
  assert.strictEqual(core.edgesJob(Object.assign({}, raw, { photos: raw.photos.map(p => Object.assign({}, p, { depth: undefined })) }), al), '', 'nothing to do without depth maps');
});

console.log(process.exitCode ? '\nSome checks FAILED' : '\nAll ' + passed + ' checks passed');
