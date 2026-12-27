// Checks for the shapes both the phone and the Mac draw the room from in three dimensions.
// Run with: tests/run.sh

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const root = path.resolve(__dirname, '..');
const core = require('../ios/Roomprint/Resources/roomprint-core.js');
const shapes = require('../ios/Roomprint/Resources/roomprint-shapes.js');

const room = core.fromRoomPlan(JSON.parse(fs.readFileSync(path.join(__dirname, 'room', 'raw.json'), 'utf8')));
let passed = 0;
function test(name, fn) {
  try { fn(); passed++; console.log('  ok   ' + name); }
  catch (e) { console.log('  FAIL ' + name + '\n       ' + e.message); process.exitCode = 1; }
}
const near = (a, b, tol, what) => assert.ok(Math.abs(a - b) <= (tol || 0.002), (what || 'value') + ': ' + a + ' is not ' + b);

// Every piece that can be added, on the phone or in the viewer, by the names it is listed under there.
const { CATALOGUE } = require('../ios/Roomprint/Resources/roomprint-arrange.js');
const pieces = CATALOGUE.flatMap(([, list]) => list.map(([label, kind, size, color]) => ({ id: 'x', label, kind, size, color, center: [0, size[1] / 2, 0], yaw: 0 })));
// What the scanner itself can find, which is not all in that list.
const FOUND = ['sofa', 'armchair', 'chair', 'stool', 'table', 'storage', 'shelf', 'bed', 'fridge', 'oven', 'stove', 'dishwasher', 'washer', 'sink', 'toilet', 'bathtub', 'fireplace', 'tv', 'stairs', 'object'];

// The points a part reaches to, put where the part goes: stretched, moved, turned, in place.
function reach(p) {
  const out = [], e = p.e || [0, 0, 0];
  if (p.t === 'box' || p.t === 'soft') { for (const i of [-1, 1]) for (const j of [-1, 1]) for (const k of [-1, 1]) out.push([i * p.s[0] / 2, j * p.s[1] / 2, k * p.s[2] / 2]); }
  else if (p.t === 'tube') { for (let i = 0; i < 24; i++) { const a = i / 12 * Math.PI; out.push([Math.cos(a) * p.r0, -p.h / 2, Math.sin(a) * p.r0], [Math.cos(a) * p.r1, p.h / 2, Math.sin(a) * p.r1]); } }
  else if (p.t === 'ball') { for (let i = 0; i <= 12; i++) for (let j = 0; j < 24; j++) { const u = i / 12 * Math.PI, a = j / 12 * Math.PI; out.push([Math.sin(u) * Math.cos(a) * p.r, Math.cos(u) * p.r, Math.sin(u) * Math.sin(a) * p.r]); } }
  else throw new Error('no such part: ' + p.t);
  const about = [([x, y, z], a) => [x, y * Math.cos(a) - z * Math.sin(a), y * Math.sin(a) + z * Math.cos(a)], ([x, y, z], a) => [x * Math.cos(a) + z * Math.sin(a), y, -x * Math.sin(a) + z * Math.cos(a)], ([x, y, z], a) => [x * Math.cos(a) - y * Math.sin(a), x * Math.sin(a) + y * Math.cos(a), z]];
  return out.map(v => {
    let q = v.map((c, i) => c * (p.k ? p.k[i] : 1) + (p.o ? p.o[i] : 0));
    (p.yxz ? [2, 0, 1] : [2, 1, 0]).forEach(i => { q = about[i](q, e[i]); });
    return q.map((c, i) => c + p.p[i]);
  });
}
function box(parts) {
  const lo = [9, 9, 9], hi = [-9, -9, -9];
  parts.forEach(p => reach(p).forEach(q => q.forEach((c, i) => { lo[i] = Math.min(lo[i], c); hi[i] = Math.max(hi[i], c); })));
  return { lo, hi };
}
const numbers = v => (typeof v === 'number' ? [v] : v && typeof v === 'object' ? Object.values(v).flatMap(numbers) : []);

test('every piece fills its measured box, and nothing of it floats beside or above it', () => {
  pieces.forEach(o => {
    const { lo, hi } = box(shapes.parts(o, o.color)), [w, h, d] = o.size, shape = shapes.shapeName(o);
    // A bed's headboard is higher than the mattress that was measured; a curtain rod is longer than its curtain.
    const top = shape === 'bed' ? Math.max(h, 0.95) : h, side = shape === 'curtain' ? 0.052 : 0.006;
    assert.ok(lo[0] >= -w / 2 - side && hi[0] <= w / 2 + side, o.label + ' is ' + (hi[0] - lo[0]).toFixed(3) + ' wide, not ' + w);
    assert.ok(lo[1] >= -0.001 && hi[1] <= top + 0.022, o.label + ' reaches from ' + lo[1].toFixed(3) + ' to ' + hi[1].toFixed(3) + ', not from 0 to ' + top);
    assert.ok(lo[2] >= -d / 2 - 0.006 && hi[2] <= d / 2 + 0.02, o.label + ' is ' + (hi[2] - lo[2]).toFixed(3) + ' deep, not ' + d);
    [w, h, d].forEach((s, i) => assert.ok(hi[i] - lo[i] >= s * 0.85, o.label + ' fills only ' + Math.round((hi[i] - lo[i]) / s * 100) + ' % of its box'));
  });
});
test('any size can be drawn, from a few centimetres to the length of a wall', () => {
  const kinds = [...new Set(pieces.map(o => o.label).concat(FOUND))];
  kinds.forEach(label => [[0.05, 0.05, 0.05], [0.3, 2.4, 0.1], [4.5, 0.02, 0.4], [4.5, 2.6, 3], [0.1, 0.9, 3]].forEach(size => {
    const parts = shapes.parts({ id: 'x', kind: label, label, size, center: [0, size[1] / 2, 0], yaw: 0 }, '#a07850');
    assert.ok(parts.length, label + ' has no parts');
    parts.forEach(p => {
      numbers(p).forEach(n => assert.ok(Number.isFinite(n), label + ' at ' + size + ' has a part that is not a number'));
      assert.match(p.m.c, /^#[0-9a-f]{6}$/i, label + ' has the colour ' + p.m.c);
    });
  }));
});
test('a piece looks the same each time it is drawn, down to the leaves of a plant', () => {
  pieces.forEach(o => assert.deepStrictEqual(shapes.parts(o, o.color), shapes.parts(o, o.color)));
});
test('a design\'s colour goes before the photo\'s, the photo\'s before the usual one', () => {
  const sofa = { id: 'sofa-1', kind: 'sofa', label: 'sofa', size: [2, 0.8, 0.9] }, tv = { id: 'tv-1', kind: 'tv', label: 'TV', size: [1.2, 0.7, 0.08] };
  assert.strictEqual(shapes.colourOf(Object.assign({ color: '#112233' }, sofa), { 'sofa-1': '#445566' }), '#112233');
  assert.strictEqual(shapes.colourOf(sofa, { 'sofa-1': '#445566' }), '#445566');
  assert.strictEqual(shapes.colourOf(sofa), '#97a5a8');
  assert.ok(shapes.ownColour(tv) && !shapes.ownColour(sofa), 'only things like a TV or a sink colour themselves');
});
test('the sample room: its floor, four whole walls and all eleven things, where they were measured', () => {
  const s = shapes.scene(room);
  near(s.top, 2.6); assert.strictEqual(s.floor.outline.length, 4); assert.strictEqual(s.walls.length, 4);
  assert.deepStrictEqual(s.things.map(t => t.id), room.objects.map(o => o.id));
  const tv = s.things.find(t => t.id === 'tv-1'), sofa = s.things.find(t => t.id === 'sofa-1');
  near(tv.at[1], 0.5, 0.002, 'the TV on its cabinet'); near(sofa.at[0], 2.3); near(sofa.at[1], 0); near(sofa.at[2], 3.3);
  s.walls.forEach(w => { assert.deepStrictEqual(w.grow, [core.WALL, core.WALL], w.id + ' closes its corners'); near(w.y1 - w.y0, 2.6); });
});
test('walls grow outward, so the floor between them keeps its measured size', () => {
  shapes.scene(room).walls.forEach(w => {
    const inside = [w.at[0] - w.out[0] * 0.2, w.at[1] - w.out[1] * 0.2], outside = [w.at[0] + w.out[0] * 0.2, w.at[1] + w.out[1] * 0.2];
    assert.ok(core.math.inPoly(inside, room.floor.outline) && !core.math.inPoly(outside, room.floor.outline), w.id + ' has its thickness on the wrong side');
  });
});
test('doors, windows and openings are holes of their own size, in their own wall', () => {
  const holes = Object.fromEntries(shapes.scene(room).walls.flatMap(w => w.holes.map(h => [h.id, Object.assign({ wall: w }, h)])));
  assert.deepStrictEqual(Object.keys(holes).sort(), room.openings.map(o => o.id).sort());
  room.openings.forEach(o => {
    const h = holes[o.id];
    assert.strictEqual(h.wall.id, o.wall); near(h.x1 - h.x0, o.width, 0.012, o.id + ' width'); near(h.y1 - h.y0, o.height, 0.012, o.id + ' height');
    assert.ok(h.x0 > h.wall.x0 && h.x1 < h.wall.x1 && h.y1 < h.wall.y1, o.id + ' stays in its wall');
  });
  assert.deepStrictEqual([holes['window-1'].fill, holes['door-1'].fill, holes['opening-1'].fill], ['glass', 'leaf', null]);
});
test('the inner corner of an L-shaped room is not built out over the floor', () => {
  // 4 x 4 m with a 2 x 2 m corner taken out of it.
  const outline = [[0, 0], [4, 0], [4, 2], [2, 2], [2, 4], [0, 4]];
  const walls = outline.map((a, i) => { const b = outline[(i + 1) % 6], long = Math.hypot(b[0] - a[0], b[1] - a[1]); return { id: 'wall-' + (i + 1), width: long, height: 2.5, center: [(a[0] + b[0]) / 2, 1.25, (a[1] + b[1]) / 2], yaw: Math.atan2(-(b[1] - a[1]), b[0] - a[0]) * 180 / Math.PI }; });
  const l = { floor: { outline }, walls, openings: [], objects: [] };
  walls.forEach(w => {
    const plan = shapes.wallPlan(l, w);
    core.wallEnds(w).forEach((end, k) => {
      const inner = Math.hypot(end[0] - 2, end[1] - 2) < 0.01;
      assert.strictEqual(plan.grow[k], inner ? 0 : core.WALL, w.id + (inner ? ' runs out over the floor' : ' leaves its corner open'));
    });
  });
});
test('the phone gets the same room as text, with the colours it was given', () => {
  const seen = { floor: '#aa8866', 'wall-1': '#ddeeff', 'sofa-1': '#336699' }, s = JSON.parse(shapes.sceneText(JSON.stringify(room), JSON.stringify(seen)));
  assert.strictEqual(s.floor.c, '#aa8866'); assert.strictEqual(s.walls[0].c, '#ddeeff');
  assert.ok(s.things.find(t => t.id === 'sofa-1').parts.some(p => p.m.c === '#336699'));
  assert.deepStrictEqual(JSON.parse(shapes.sceneText(JSON.stringify(room))), JSON.parse(JSON.stringify(shapes.scene(room))));
});
test('what a design coloured or added keeps no photo and no colour of the scan', () => {
  const seen = { floor: '#aa8866', 'wall-1': '#ddeeff', 'table-1': '#336699', 'sofa-1': '#446688' };
  const design = core.applyEdits(room, [{ op: 'set', id: 'wall-1', color: '#cc0000' }, { op: 'set', id: 'floor', material: 'cork' }, { op: 'remove', id: 'table-1' }, { op: 'add', kind: 'table', size: [1, 0.7, 1], at: [2.3, 2.2] }, { op: 'move', id: 'sofa-1', by: [0, -0.1] }]).room;
  const s = shapes.scene(design, seen), of = id => s.things.find(t => t.id === id), colours = t => t.parts.map(p => p.m.c);
  assert.deepStrictEqual([s.floor.own, s.walls.find(w => w.id === 'wall-1').own, s.walls.find(w => w.id === 'wall-2').own], [true, true, undefined]);
  assert.strictEqual(of('table-1').own, true); assert.ok(!colours(of('table-1')).includes('#336699'), 'the new table looks like the one that was taken away');
  assert.strictEqual(of('sofa-1').own, undefined); assert.ok(colours(of('sofa-1')).includes('#446688'), 'a moved sofa keeps its colour');
});
test('a copy looks as the photos show the thing it was copied from, until it is given a colour of its own', () => {
  const seen = { 'sofa-1': '#446688' }, add = more => shapes.scene(core.applyEdits(room, [Object.assign({ op: 'add', kind: 'sofa', size: [2.1, 0.85, 0.95], at: [2.3, 1] }, more)]).room, seen).things.find(t => t.id === 'sofa-2');
  const colours = t => t.parts.map(p => p.m.c), twin = add({ like: 'sofa-1' });
  assert.strictEqual(twin.like, 'sofa-1'); assert.strictEqual(twin.own, undefined); assert.ok(colours(twin).includes('#446688'));
  const red = add({ like: 'sofa-1', color: '#cc0000' }); assert.strictEqual(red.like, undefined); assert.strictEqual(red.own, true); assert.ok(colours(red).includes('#cc0000'));
  const lost = add({ like: 'sofa-9' }); assert.strictEqual(lost.like, undefined); assert.strictEqual(lost.own, true); assert.ok(!colours(lost).includes('#446688'));
});

console.log(process.exitCode ? '\nSome checks FAILED' : passed + ' checks passed');
