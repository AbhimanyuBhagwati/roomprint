// Checks for moving things about in a room (roomprint-arrange.js), as the phone and the Mac do it.
// Run with: tests/run.sh

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const root = path.resolve(__dirname, '..');
const core = require('../ios/Roomprint/Resources/roomprint-core.js');
const arrange = require('../ios/Roomprint/Resources/roomprint-arrange.js');

const room = core.fromRoomPlan(JSON.parse(fs.readFileSync(path.join(__dirname, 'room', 'raw.json'), 'utf8')));
const text = JSON.stringify(room);
let passed = 0;
function test(name, fn) {
  try { fn(); passed++; console.log('  ok   ' + name); }
  catch (e) { console.log('  FAIL ' + name + '\n       ' + e.message); process.exitCode = 1; }
}
const near = (a, b, tol, what) => assert.ok(Math.abs(a - b) <= (tol || 0.002), (what || 'value') + ': ' + a + ' is not ' + b);
const thing = (s, id) => JSON.parse(s.state()).things.find(t => t.id === id);
const box = t => arrange.boxOf(core.rectCorners(t.at[0], t.at[1], t.size[0], t.size[2], t.yaw));
const bb = core.bounds(room);

// A plain room of 5 by 4 metres with a door at the bottom left and a window at the top.
function plainRoom(objects) {
  const wall = (id, x, z, width, yaw) => ({ id, kind: 'wall', center: [x, 1.25, z], width, height: 2.5, yaw });
  return { format: 'roomprint', version: '0.1', name: 'Plain', floor: { outline: [[0, 0], [5, 0], [5, 4], [0, 4]] }, ceiling: null,
    walls: [wall('wall-1', 2.5, 0, 5, 0), wall('wall-2', 5, 2, 4, -90), wall('wall-3', 2.5, 4, 5, 180), wall('wall-4', 0, 2, 4, 90)],
    openings: [{ id: 'door-1', kind: 'door', wall: 'wall-3', center: [0.8, 1, 4], width: 0.8, height: 2, yaw: 180 }, { id: 'window-1', kind: 'window', wall: 'wall-1', center: [2.5, 1.5, 0], width: 1.4, height: 1.2, yaw: 0 }],
    objects: objects || [], photos: [], sections: [] };
}
const piece = (id, kind, size, x, z, yaw, more) => Object.assign({ id, kind, label: kind, size, center: [x, size[1] / 2, z], yaw: yaw || 0 }, more);

test('a dragged thing settles flush against a wall and says how far it is from the rest', () => {
  const s = arrange.begin(plainRoom([piece('sofa-1', 'sofa', [2, 0.8, 0.9], 2.5, 2)]));
  const d = JSON.parse(s.drag('sofa-1', 2.0, 0.5, 0.1, false));
  near(d.z, 0.45, 1e-6, 'back flush to the top wall'); assert.deepStrictEqual(d.caught, [false, true]);
  const gaps = Object.fromEntries(d.gaps.map(g => [g.side, g.m]));
  near(gaps.left, 1.0); near(gaps.right, 2.0); near(gaps.bottom, 3.1); assert.ok(!('top' in gaps), 'a flush side has no gap to letter');
  assert.strictEqual(d.gaps.find(g => g.side === 'left').ft, core.feet(1, true));
  assert.deepStrictEqual(thing(s, 'sofa-1').at, [2.5, 2], 'nothing is kept until it is let go');
});
test('held free, it stays exactly where the finger is', () => {
  const s = arrange.begin(plainRoom([piece('sofa-1', 'sofa', [2, 0.8, 0.9], 2.5, 2)]));
  const d = JSON.parse(s.drag('sofa-1', 2.03, 0.5, 0.1, true));
  assert.deepStrictEqual([d.x, d.z], [2.03, 0.5]); assert.deepStrictEqual(d.caught, [false, false]);
});
test('the gap to letter is to whatever is nearest, not through it to the wall', () => {
  const s = arrange.begin(plainRoom([piece('sofa-1', 'sofa', [2, 0.8, 0.9], 2.5, 0.45), piece('table-1', 'table', [1, 0.4, 0.6], 2.5, 1.6), piece('rug-1', 'rug', [3, 0.01, 2], 2.5, 1.5)]));
  const g = Object.fromEntries(JSON.parse(s.gaps('sofa-1')).map(q => [q.side, q]));
  near(g.bottom.m, 0.4, 0.002, 'sofa to coffee table'); assert.strictEqual(g.bottom.wall, false); assert.strictEqual(g.bottom.to_, 'table-1');
  near(g.left.m, 1.5); assert.strictEqual(g.left.wall, true);
});
test('chairs go along with their table, and a television with what it stands on', () => {
  const s = arrange.begin(plainRoom([piece('table-1', 'table', [1.6, 0.75, 0.9], 2.5, 2), piece('chair-1', 'chair', [0.45, 0.9, 0.5], 2.5, 1.4, 0, { on: 'table-1' }), piece('lamp-1', 'table lamp', [0.3, 0.5, 0.3], 2.9, 2.2, 0, { center: [2.9, 1.0, 2.2] }), piece('chair-2', 'chair', [0.45, 0.9, 0.5], 0.4, 0.4)]));
  assert.ok(s.put('table-1', 3.0, 2.4)); near(thing(s, 'chair-1').at[0], 3.0); near(thing(s, 'chair-1').at[1], 1.8); near(thing(s, 'lamp-1').at[0], 3.4);
  assert.deepStrictEqual(thing(s, 'chair-2').at, [0.4, 0.4], 'a chair that is not at the table stays');
  assert.ok(s.turn('table-1', 90)); near(thing(s, 'chair-1').at[0], 3.0 - 0.6, 0.002, 'the chair goes round with it'); near(thing(s, 'chair-1').at[1], 2.4); assert.strictEqual(thing(s, 'chair-1').yaw, 90);
  // A tv on a cabinet, in the sample room.
  const r = arrange.begin(text), tv = thing(r, 'tv-1'), under = thing(r, 'storage-1');
  r.put('storage-1', under.at[0] + 0.5, under.at[1]); near(thing(r, 'tv-1').at[0], tv.at[0] + 0.5);
});
test('a quarter turn keeps the thing inside the room', () => {
  const s = arrange.begin(plainRoom([piece('sofa-1', 'sofa', [2, 0.8, 0.9], 2.5, 0.45)]));
  s.turn('sofa-1', 90); const t = thing(s, 'sofa-1'); assert.strictEqual(t.yaw, 90); near(box(t).z0, 0, 0.002, 'its end is flush to the wall, not through it');
});
test('turning by hand settles square to the walls and at 45 degrees, and nowhere else', () => {
  const r = plainRoom();
  assert.deepStrictEqual(arrange.snapTurn(r, 87, 4), { yaw: 90, caught: true }); assert.deepStrictEqual(arrange.snapTurn(r, 47, 4), { yaw: 45, caught: true });
  assert.strictEqual(arrange.snapTurn(r, 63, 4).caught, false); assert.strictEqual(arrange.snapTurn(r, 182, 4).yaw, 180);
});
test('a new bookcase stands with its back to a free stretch of wall, clear of the door', () => {
  const s = arrange.begin(plainRoom()), id = s.add({ kind: 'bookcase', size: [0.9, 1.9, 0.32], color: '#b98d62' }, 0.8, 3.5), t = thing(s, id), b = box(t);
  assert.strictEqual(id, 'bookcase-1'); assert.strictEqual(JSON.parse(s.state()).warnings.length, 0, 'nothing in its way');
  assert.ok([b.x0, b.z0, 5 - b.x1, 4 - b.z1].some(v => Math.abs(v) < 0.003), 'flush to a wall');
  // Its back is to the wall: what is in front of it (+z turned by its yaw) is room.
  const a = t.yaw * Math.PI / 180, front = [t.at[0] + Math.sin(a) * 0.6, t.at[1] + Math.cos(a) * 0.6]; assert.ok(core.math.inPoly(front, plainRoom().floor.outline));
});
test('curtains go to the window, a hand wider on each side, and a second pair does not go to the same one', () => {
  const s = arrange.begin(plainRoom()), t = thing(s, s.add({ kind: 'curtain', size: [1.8, 2.2, 0.1] }, 2, 2));
  near(t.at[0], 2.5); near(t.at[1], 0.05); near(t.size[0], 1.8); near(t.size[1], 2.22);
  const u = thing(s, s.add({ kind: 'curtain', size: [1.8, 2.2, 0.1] }, 2, 2)); assert.ok(Math.hypot(u.at[0] - 2.5, u.at[1]) > 0.4);
});
test('something that stands free goes to a free patch of floor near the middle of the screen', () => {
  const s = arrange.begin(text), id = s.add({ kind: 'plant', size: [0.4, 1, 0.4] }, 2.6, 1.9), t = thing(s, id);
  assert.ok(!JSON.parse(s.state()).warnings.some(w => w.id === id && w.type === 'overlap')); assert.ok(Math.hypot(t.at[0] - 2.6, t.at[1] - 1.9) < 1.5);
});
test('every piece in the list can be added to a real room without falling outside it', () => {
  arrange.CATALOGUE.flatMap(g => g[1]).forEach(([name, kind, size, color, elevation]) => {
    const s = arrange.begin(text), e = { kind, size, label: name }; if (color) e.color = color; if (elevation) e.elevation = elevation;
    const t = thing(s, s.add(e, (bb.minX + bb.maxX) / 2, (bb.minZ + bb.maxZ) / 2)), b = box(t);
    assert.ok(t, name); assert.ok(b.x0 > bb.minX - 0.05 && b.x1 < bb.maxX + 0.05 && b.z0 > bb.minZ - 0.05 && b.z1 < bb.maxZ + 0.05, name + ' reaches outside'); assert.ok(t.look.length, name + ' has no symbol');
  });
});
test('a second one stands beside the first', () => {
  const s = arrange.begin(plainRoom([piece('chair-1', 'chair', [0.45, 0.9, 0.5], 2.5, 2)])), t = thing(s, s.again('chair-1'));
  near(t.at[0], 3.0); near(t.at[1], 2); assert.strictEqual(t.name, 'Chair 2'); assert.strictEqual(thing(s, 'chair-1').name, 'Chair 1');
  // It remembers which one it is a copy of, and so does a copy of the copy, also in a saved design.
  s.again('chair-2'); const list = JSON.parse(s.edits()); assert.deepStrictEqual(list.map(e => [e.op, e.like]), [['add', 'chair-1'], ['add', 'chair-1']]);
  assert.deepStrictEqual(core.applyEdits(JSON.parse(s.roomText()), [{ op: 'add', kind: 'chair', size: [0.45, 0.9, 0.5], at: [1, 1], like: 'chair-1' }]).room.objects.filter(o => o.like).map(o => o.like), ['chair-1', 'chair-1', 'chair-1']);
});
test('undo and redo go through every step, and a new step clears what was undone', () => {
  const s = arrange.begin(text), first = s.state(), sofa = thing(s, 'sofa-1');
  s.put('sofa-1', sofa.at[0] + 0.3, sofa.at[1]); s.turn('sofa-1', 90); s.remove('armchair-1'); s.add({ kind: 'plant', size: [0.4, 1, 0.4] }, 2, 2);
  const last = s.state(); [1, 2, 3, 4].forEach(() => assert.ok(s.undo())); assert.ok(!s.undo());
  const back = JSON.parse(s.state()), was = JSON.parse(first); assert.deepStrictEqual(back.things, was.things); assert.strictEqual(back.redo, 4); assert.strictEqual(back.changes, 0);
  [1, 2, 3, 4].forEach(() => assert.ok(s.redo())); assert.ok(!s.redo()); assert.deepStrictEqual(JSON.parse(s.state()), JSON.parse(last));
  s.undo(); s.put('sofa-1', 2, 2); assert.strictEqual(JSON.parse(s.state()).redo, 0);
});
test('what was done comes out as the shortest list, and gives the same room again', () => {
  const s = arrange.begin(text), sofa = thing(s, 'sofa-1');
  for (let i = 0; i < 5; i++) s.put('sofa-1', sofa.at[0] + 0.1 * i, sofa.at[1] - 0.05 * i);
  s.turn('armchair-1', 90); s.resize('table-1', 1.2, 0.5, 0.7); s.remove('chair-1'); s.colour('sofa-1', '#335577');
  const id = s.add({ kind: 'dining chair', size: [0.45, 0.9, 0.5], label: 'dining chair' }, 1, 1); s.put(id, 1.5, 1.2, 30);
  const gone = s.add({ kind: 'plant', size: [0.4, 1, 0.4] }, 2, 2); s.remove(gone);
  const list = JSON.parse(s.edits());
  assert.strictEqual(list.filter(e => e.op === 'move' && e.id === 'sofa-1').length, 1); assert.strictEqual(list.filter(e => e.op === 'add').length, 1); assert.strictEqual(list.filter(e => e.op === 'remove').length, 1);
  const made = core.applyEdits(room, list); assert.ok(made.log.every(l => l.ok), JSON.stringify(made.log.filter(l => !l.ok)));
  const mine = JSON.parse(s.roomText()).objects, key = o => JSON.stringify([o.kind, o.size, o.center.map(v => Math.round(v * 1000) / 1000), o.yaw, o.color || null]);
  assert.deepStrictEqual(made.room.objects.map(key).sort(), mine.map(key).sort());
});
test('a saved design can be gone on with, and nothing of it is lost', () => {
  const edits = [{ op: 'remove', id: 'armchair-1' }, { op: 'add', kind: 'rug', size: [2.4, 0.01, 1.7], at: [2, 2], yaw: 0, color: '#c9bda6' }, { op: 'set', id: 'wall-1', color: '#c8553d' }, { op: 'set', id: 'floor', material: 'wood' }, { op: 'move', id: 'sofa-1', by: [0.2, 0] }];
  const before = core.applyEdits(room, edits).room, s = arrange.begin(text, JSON.stringify(edits)); s.put('table-1', 2.2, 2.1);
  const after = core.applyEdits(room, JSON.parse(s.edits())).room;
  assert.strictEqual(core.find(after, 'wall-1').color, '#c8553d'); assert.strictEqual(after.floor.material, 'wood'); assert.ok(!core.find(after, 'armchair-1')); assert.ok(core.find(after, 'rug-1'));
  near(core.find(after, 'sofa-1').center[0], core.find(before, 'sofa-1').center[0]); near(core.find(after, 'table-1').center[0], 2.2);
});
test('what was kept while the app was closed is gone on with, as one step', () => {
  const design = JSON.stringify([{ op: 'set', id: 'floor', material: 'wood' }, { op: 'remove', id: 'armchair-1' }]);
  const a = arrange.begin(text, design); a.put('sofa-1', 1.6, 1.4); a.add(JSON.stringify({ kind: 'desk', size: [1.2, 0.75, 0.6] }), 2, 2);
  const b = arrange.begin(text, design); assert.strictEqual(JSON.parse(b.state()).undo, 0);
  assert.ok(b.resume(a.edits())); assert.strictEqual(b.edits(), a.edits()); assert.strictEqual(b.roomText(), a.roomText());
  const s = JSON.parse(b.state()); assert.strictEqual(s.undo, 1); assert.deepStrictEqual(s.things.filter(t => t.moved).map(t => t.id).sort(), ['desk-1', 'sofa-1']);
  b.undo(); assert.strictEqual(b.edits(), arrange.begin(text, design).edits());
  assert.ok(!b.resume('[]')); assert.strictEqual(JSON.parse(b.state()).undo, 0);
});
test('the room that came in is never changed', () => { const s = arrange.begin(room); s.put('sofa-1', 1, 1); s.remove('table-1'); assert.strictEqual(JSON.stringify(room), text); });
test('warnings are only about what was touched', () => {
  const s = arrange.begin(text); assert.deepStrictEqual(JSON.parse(s.state()).warnings, []);
  const door = room.openings.find(o => o.kind === 'door'); s.put('armchair-1', door.center[0] + 0.3, door.center[2]);
  const w = JSON.parse(s.state()).warnings; assert.ok(w.length && w.every(q => q.id === 'armchair-1')); assert.ok(w.some(q => q.type === 'blocks-door')); assert.ok(w.every(q => q.say && q.sayFt));
});
test('every thing on the plan has a symbol that stays inside its box', () => {
  const kinds = arrange.CATALOGUE.flatMap(g => g[1]).map(([, kind, size, , e]) => ({ kind, label: kind, size, center: [0, (e || 0) + size[1] / 2, 0] }))
    .concat(['fridge', 'oven', 'stove', 'dishwasher', 'washer', 'sink', 'toilet', 'bathtub', 'fireplace', 'stairs', 'storage', 'object', 'L-shaped sofa'].flatMap(k => [[0.6, 0.9, 0.6], [2.4, 0.8, 0.4], [0.05, 0.05, 0.05], [0.4, 2.2, 3]].map(size => ({ kind: k, label: k, size, center: [0, size[1] / 2, 0] }))));
  kinds.forEach(o => core.symbol(o).forEach(q => {
    assert.ok(q.p.every(Number.isFinite), o.kind); assert.ok(['box', 'oval', 'line', 'area'].includes(q.s)); if (q.f) assert.ok(['base', 'light', 'deep', 'dark'].includes(q.f));
    const slack = 0.012 + (o.kind === 'curtain' ? 0.02 : 0); q.p.forEach((v, i) => assert.ok(Math.abs(v) <= o.size[i % 2 ? 2 : 0] / 2 + slack, o.kind + ' ' + JSON.stringify(o.size) + ' reaches to ' + v + ' in ' + JSON.stringify(q)));
    if (q.s === 'box' || q.s === 'oval') assert.ok(q.p[2] >= q.p[0] && q.p[3] >= q.p[1], o.kind + ' ' + JSON.stringify(o.size) + ' has a stroke inside out: ' + JSON.stringify(q));
  }));
  const d = core.drawing(room); d.items.filter(i => i.role === 'thing').forEach(i => { assert.ok(i.look.length && i.at, i.id); });
});
console.log(passed + ' checks passed');
