// The LiDAR check against a made-up room whose true sizes are known.
//
// The "scanner" in this test is wrong on purpose, the way the real one was found to be:
// it says the ceiling is 6 cm higher than it is, draws its furniture boxes 5 to 6 cm too
// tall, takes the chairs at the table into the table's box, and draws one wall 4 cm outside
// its true surface. The depth maps are ray-traced from the true room, with noise and with
// smeared edges, and the camera positions drift a little as a phone's do. roomprint-lidar.js has to find the true sizes again from those depth maps alone.
// Run with: node tests/lidar.test.js

const assert = require('assert');
const core = require('../ios/Roomprint/Resources/roomprint-core.js');
const lidar = require('../ios/Roomprint/Resources/roomprint-lidar.js');
const { mul, rotY, translation } = core.math;
const RAD = Math.PI / 180;

let passed = 0;
function ok(name, fn) { fn(); passed++; console.log('  ok   ' + name); }
const near = (a, b, tol, what) => assert(Math.abs(a - b) <= tol, what + ': ' + a + ' is not within ' + tol + ' of ' + b);

// ---------- the true room ----------
const W = 5.0, D = 4.0, H = 2.5;
// [x0, x1, y0, y1, z0, z1]
// The table is a thin top with round corners on one foot, 1.60 by 0.90 m, with a chair at each long side.
// Its rim is 3 cm thick. A small table stands at the window, 4 degrees askew, 0.9 by 0.6 m.
const TABLE = [1.2, 2.8, 0, 0.74, 1.4, 2.3], ROUND = 0.3, THICK = 0.03, SMALL = { x: 0.95, z: 3.2, hx: 0.45, hz: 0.3, y: 0.60, turn: 4 }, FOOT = [1.8, 2.2, 0, 0.70, 1.7, 2.0],
  CHAIRS = [[1.75, 2.2, 0.42, 0.46, 1.12, 1.55], [1.75, 2.2, 0.46, 0.92, 1.08, 1.12], [1.5, 1.95, 0.42, 0.46, 2.15, 2.6], [1.5, 1.95, 0.46, 0.92, 2.6, 2.64]];
const LAPTOP = [1.5, 1.82, 0.74, 0.76, 1.6, 1.84], CABINET = [3.2, 4.4, 0, 0.90, 0, 0.5],
  WARDROBE = [0, 0.6, 0, 2.0, 0.4, 1.6], DESK = [3.6, 4.6, 0, 0.72, 3.2, 3.9], CRATE = [3.6, 4.1, 0.72, 0.84, 3.2, 3.9];
const solids = [FOOT, LAPTOP, CABINET, WARDROBE, DESK, CRATE].concat(CHAIRS);
const onTable = (x, z) => {
  const dx = Math.max(0, Math.abs(x - (TABLE[0] + TABLE[1]) / 2) - (TABLE[1] - TABLE[0]) / 2 + ROUND), dz = Math.max(0, Math.abs(z - (TABLE[4] + TABLE[5]) / 2) - (TABLE[5] - TABLE[4]) / 2 + ROUND);
  return Math.hypot(dx, dz) <= ROUND;
};

function trace(o, d) {
  let best = Infinity;
  const hit = t => { if (t > 1e-4 && t < best) best = t; };
  const inside = (t, a, lo, hi, b, lo2, hi2) => { const p = o[a] + d[a] * t, q = o[b] + d[b] * t; return p >= lo && p <= hi && q >= lo2 && q <= hi2; };
  if (d[1] < 0) { const t = -o[1] / d[1]; if (inside(t, 0, 0, W, 2, 0, D)) hit(t); }
  if (d[1] > 0) { const t = (H - o[1]) / d[1]; if (inside(t, 0, 0, W, 2, 0, D)) hit(t); }
  if (d[0] < 0) { const t = -o[0] / d[0]; if (inside(t, 1, 0, H, 2, 0, D)) hit(t); }
  if (d[0] > 0) { const t = (W - o[0]) / d[0]; if (inside(t, 1, 0, H, 2, 0, D)) hit(t); }
  if (d[2] < 0) { const t = -o[2] / d[2]; if (inside(t, 0, 0, W, 1, 0, H)) hit(t); }
  if (d[2] > 0) { const t = (D - o[2]) / d[2]; if (inside(t, 0, 0, W, 1, 0, H)) hit(t); }
  if (d[1]) for (const y of [TABLE[3], TABLE[3] - THICK]) { const t = (y - o[1]) / d[1]; if (onTable(o[0] + d[0] * t, o[2] + d[2] * t)) hit(t); }
  if (d[1]) { const t = (SMALL.y - o[1]) / d[1], x = o[0] + d[0] * t - SMALL.x, z = o[2] + d[2] * t - SMALL.z, c = Math.cos(SMALL.turn * RAD), s = Math.sin(SMALL.turn * RAD); if (Math.abs(c * x - s * z) <= SMALL.hx && Math.abs(s * x + c * z) <= SMALL.hz) hit(t); }
  for (const b of solids) {
    let t0 = -Infinity, t1 = Infinity, miss = false;
    for (let i = 0; i < 3 && !miss; i++) {
      if (Math.abs(d[i]) < 1e-12) { if (o[i] < b[i * 2] || o[i] > b[i * 2 + 1]) miss = true; continue; }
      let a = (b[i * 2] - o[i]) / d[i], z = (b[i * 2 + 1] - o[i]) / d[i];
      if (a > z) { const s = a; a = z; z = s; }
      t0 = Math.max(t0, a); t1 = Math.min(t1, z);
    }
    if (!miss && t0 <= t1) hit(t0);
  }
  return best;
}

// A small repeatable source of noise.
let seed = 20261225;
function rand() { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }
function gauss() { return Math.sqrt(-2 * Math.log(rand() + 1e-12)) * Math.cos(2 * Math.PI * rand()); }

// ---------- what the phone would have written ----------
const G = mul(translation(1.3, -1.1, 0.7), rotY(23 * RAD));                   // ARKit's frame: turned, started 1.1 m up
const rotX90 = [1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1];
const place = (c, yaw) => mul(G, mul(translation(c[0], c[1], c[2]), rotY(yaw * RAD)));
const SCAN_H = 2.56, SCAN_W = 5.04;                                             // the scanner's ceiling and its misplaced right wall
let uid = 0; const id = () => 'T-' + (++uid);
const surfaces = [
  { category: 'wall', dimensions: [SCAN_W, SCAN_H, 0], transform: place([SCAN_W / 2, SCAN_H / 2, 0], 0), confidence: 'high', id: id() },
  { category: 'wall', dimensions: [D, SCAN_H, 0], transform: place([SCAN_W, SCAN_H / 2, D / 2], 90), confidence: 'high', id: id() },
  { category: 'wall', dimensions: [SCAN_W, SCAN_H, 0], transform: place([SCAN_W / 2, SCAN_H / 2, D], 0), confidence: 'high', id: id() },
  { category: 'wall', dimensions: [D, SCAN_H, 0], transform: place([0, SCAN_H / 2, D / 2], 90), confidence: 'high', id: id() },
  { category: 'floor', dimensions: [SCAN_W, D, 0], confidence: 'high', id: id(), transform: mul(G, mul(translation(SCAN_W / 2, 0, D / 2), rotX90)),
    corners: [[-SCAN_W / 2, -D / 2, 0], [SCAN_W / 2, -D / 2, 0], [SCAN_W / 2, D / 2, 0], [-SCAN_W / 2, D / 2, 0]] }
];
// The scanner's boxes: too tall, the table's too wide and deep as well, and the cabinet's too deep.
const SCAN_TABLE = [1.14, 2.9, 0, 0.79, 1.24, 2.36], SCAN_CABINET = [3.2, 4.4, 0, 0.96, 0, 0.58];
const box = (category, b, tall, attributes) => ({ category, dimensions: [b[1] - b[0], tall, b[5] - b[4]], transform: place([(b[0] + b[1]) / 2, tall / 2, (b[4] + b[5]) / 2], 0), confidence: 'high', id: id(), attributes: attributes || {} });
const objects = [
  box('table', SCAN_TABLE, 0.79, { TableType: 'dining', TableShapeType: 'rectangular' }),
  box('storage', SCAN_CABINET, 0.96, { StorageType: 'cabinet' }),
  box('storage', WARDROBE, 2.0, { StorageType: 'cabinet' }),
  box('table', DESK, 0.85, { TableType: 'desk', TableShapeType: 'rectangular' }),
  box('table', [SMALL.x - 0.5, SMALL.x + 0.5, 0, 0.64, SMALL.z - 0.36, SMALL.z + 0.36], 0.64, { TableType: 'coffee', TableShapeType: 'rectangular' })
];

const IW = 1920, IH = 1440, K = [1333, 1333, 966, 720], DW = 256, DH = 192, files = {};
const photos = [];
// A phone's depth map does not jump at an edge, it slides across it. In the real scans 5 % of
// the drop is done at the first pixel, 26 % at the next, then 87 and 94 %; so it is here.
const SLIDE = [0.04, 0.12, 0.68, 0.12, 0.04];
function smear(depth) {
  const mid = depth.slice();
  for (let v = 0; v < DH; v++) for (let u = 2; u < DW - 2; u++) { let s = 0; for (let i = -2; i < 3; i++) s += SLIDE[i + 2] * depth[v * DW + u + i]; mid[v * DW + u] = s; }
  for (let v = 2; v < DH - 2; v++) for (let u = 0; u < DW; u++) { let s = 0; for (let i = -2; i < 3; i++) s += SLIDE[i + 2] * mid[(v + i) * DW + u]; depth[v * DW + u] = s; }
}
let world = trace;          // the last test has another home
function shoot(pos, heading, pitch, time) {
  const h = heading * RAD, p = pitch * RAD;
  const f = [Math.cos(h) * Math.cos(p), Math.sin(p), -Math.sin(h) * Math.cos(p)];
  let r = [-f[2], 0, f[0]]; const rl = Math.hypot(r[0], r[2]); r = r.map(v => v / rl);
  const u = [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]];
  const cam = [-u[0], -u[1], -u[2], 0, r[0], r[1], r[2], 0, -f[0], -f[1], -f[2], 0, pos[0], pos[1], pos[2], 1];
  const depth = new Float32Array(DW * DH);
  for (let v = 0; v < DH; v++) for (let uu = 0; uu < DW; uu++) {
    const x = ((uu + 0.5) / DW * IW - K[2]) / K[0], y = -((v + 0.5) / DH * IH - K[3]) / K[1];
    const dir = [cam[0] * x + cam[4] * y - cam[8], cam[1] * x + cam[5] * y - cam[9], cam[2] * x + cam[6] * y - cam[10]];
    const t = world(pos, dir);
    depth[v * DW + uu] = isFinite(t) ? t : 0;
  }
  smear(depth);
  for (let i = 0; i < depth.length; i++) if (depth[i]) depth[i] = depth[i] * (1 + 0.002 * gauss()) + 0.003 * gauss();
  const name = 'depth/' + String(photos.length + 1).padStart(3, '0') + '.f32';
  files[name] = Buffer.from(depth.buffer);
  // What the phone believes about where it was: the truth plus a slow drift of a centimetre or so.
  const drift = [0.008 * Math.sin(time / 9), 0.012 * Math.sin(time / 7 + 1), 0.008 * Math.cos(time / 11)];
  const believed = cam.slice(); believed[12] += drift[0]; believed[13] += drift[1]; believed[14] += drift[2];
  photos.push({ file: 'photos/' + photos.length + '.jpg', transform: mul(G, believed), intrinsics: K, imageSize: [IW, IH], rotation: 90, time, turning: 5, depth: { file: name, size: [DW, DH] } });
}
// A walk round the room: at each stop the phone turns a full circle, level, looking down
// and looking up.
let clock = 0;
[[1.0, 3.2], [2.5, 3.0], [4.0, 2.6], [3.8, 1.4], [2.4, 0.8], [1.3, 0.9], [1.6, 2.7], [3.0, 2.2]].forEach(spot => {
  for (let k = 0; k < 6; k++) { shoot([spot[0], 1.45, spot[1]], k * 60 + 10, [-38, 0, 30][k % 3], clock); clock += 1.1; }
  for (let k = 0; k < 6; k++) { shoot([spot[0], 1.45, spot[1]], k * 60 + 40, [0, 30, -38][k % 3], clock); clock += 1.1; }
});
const raw = { rawFormat: 'roomprint-raw', rawVersion: '0.1', id: 'lidar-test', name: 'Test room', surfaces, objects, sections: [], photos };
const read = f => files[f] || null;

// ---------- the checks ----------
console.log('LiDAR check (' + photos.length + ' made-up photos)');
const before = core.fromRoomPlan(raw);
const idOf = b => before.objects.filter(o => Math.abs(o.size[0] - (b[1] - b[0])) < 0.01 && Math.abs(o.size[2] - (b[5] - b[4])) < 0.01)[0].id;
const smallId = idOf([0, 1, 0, 0, 0, 0.72]), tableId = idOf(SCAN_TABLE), cabinetId = idOf(SCAN_CABINET), wardrobeId = idOf(WARDROBE), deskId = idOf(DESK);

let said = [];
const result = JSON.parse(lidar.process(raw, read, (p, what) => said.push([p, what])));
const L = result.lidar;

ok('the photos are lined up with the plan before anything is measured', () => {
  assert.strictEqual(result.alignment.groups.length, 1);
  assert(result.alignment.groups[0].matrix, 'the one group was fitted');
  assert(result.alignment.groups[0].errorAfter < 0.02, 'typical wall error ' + result.alignment.groups[0].errorAfter);
});
ok('progress runs from the start to the end, with words', () => {
  assert(said.length > photos.length, 'one step for each photo, twice');
  assert(said.every((s, i) => i === 0 || s[0] >= said[i - 1][0] - 1e-9), 'never goes backwards');
  near(said[said.length - 1][0], 1, 1e-9, 'ends at one');
  assert(/photos/.test(said[0][1]) && /depth/.test(said[said.length - 1][1]));
});
ok('the ceiling is measured at its true height, not the scanner\'s', () => {
  assert(L.ceiling, 'a ceiling was found');
  near(L.ceiling.m, H, 0.012, 'ceiling');
  assert.strictEqual(L.ceiling.scan, SCAN_H);
  assert(L.ceiling.high - L.ceiling.low < 0.03, 'a level ceiling is reported as level: ' + L.ceiling.low + ' to ' + L.ceiling.high);
  assert(L.ceiling.places >= 20, 'seen in many places: ' + L.ceiling.places);
});
ok('table and cabinet tops are measured at their true heights', () => {
  near(L.tops[tableId].m, 0.74, 0.01, 'table top'); near(L.tops[tableId].scan, 0.79, 1e-6, 'scanner box');
  near(L.tops[cabinetId].m, 0.90, 0.01, 'cabinet top');
  assert(L.tops[tableId].photos >= 3 && L.tops[tableId].spread < 0.01);
});
ok('a table is as wide and deep as its top, not as the box that took in its chairs', () => {
  const t = L.tops[tableId], room = core.fromRoomPlan(Object.assign({}, raw, result)), table = core.find(room, tableId);
  near(t.width.m, 1.60, 0.02, 'width'); near(t.depth.m, 0.90, 0.02, 'depth');
  assert(Math.abs(t.width.m - 1.60) <= t.width.error && Math.abs(t.depth.m - 0.90) <= t.depth.error, 'inside the error it gives: ' + JSON.stringify(t));
  near(t.width.scan, 1.76, 1e-6, 'scanner width'); near(t.depth.scan, 1.12, 1e-6, 'scanner depth');
  near(table.size[0], t.width.m, 1e-9, 'the room uses it'); near(table.size[2], t.depth.m, 1e-9, 'the room uses it');
  near(table.center[0], 2.0, 0.02, 'middle, across'); near(table.center[2], 1.85, 0.02, 'middle, down');
  assert(!t.width.wall && !t.depth.wall, 'no wall behind it');
});
ok('a table that stands askew is measured along its own sides', () => {
  const t = L.tops[smallId];
  near(t.m, 0.60, 0.01, 'height'); near(t.width.m, 0.90, 0.02, 'width'); near(t.depth.m, 0.60, 0.02, 'depth');
});
ok('a solid front gives no edge to go by, so a cabinet keeps the scanner\'s width and depth', () => {
  const t = L.tops[cabinetId], cabinet = core.find(core.fromRoomPlan(Object.assign({}, raw, result)), cabinetId);
  assert(t && !t.width && !t.depth, JSON.stringify(t)); assert.strictEqual(cabinet.size[0], 1.2); assert.strictEqual(cabinet.size[2], 0.58);
});
ok('whatever part of the walk is used, a size given is inside its own ±', () => {
  // 30 scans of 14 photos each, picked at random: each gives what sizes it can.
  let given = 0, out = [], worst = 0;
  for (let n = 0; n < 30; n++) {
    const some = photos.filter(() => rand() < 14 / photos.length); if (some.length < 6) continue;
    const r = JSON.parse(lidar.process(Object.assign({}, raw, { photos: some }), read)).lidar.tops;
    [[tableId, 'width', 1.60], [tableId, 'depth', 0.90], [smallId, 'width', 0.90], [smallId, 'depth', 0.60]].forEach(q => {
      const s = (r[q[0]] || {})[q[1]]; if (!s) return;
      const pm = Math.max(1, Math.ceil(s.error * 100 - 1e-6)) / 100, gap = Math.abs(s.m - q[2]); given++; worst = Math.max(worst, gap);
      if (gap > pm + 1e-9) out.push(q[1] + ' ' + s.m + ' ±' + pm + ' for ' + q[2]);
    });
  }
  assert(given >= 25, 'enough sizes to judge by: ' + given);
  assert(out.length <= 0.05 * given, out.length + ' of ' + given + ' outside: ' + out.join(', '));
  console.log('       ' + given + ' sizes given, ' + out.length + ' outside their ±, worst ' + Math.round(worst * 1000) + ' mm off');
});
ok('a laptop on the table does not move its top; a crate covering half a desk makes it unsure', () => {
  assert(!L.tops[deskId], 'the desk has two level surfaces, so no answer is given: ' + JSON.stringify(L.tops[deskId]));
  assert.strictEqual(core.find(core.fromRoomPlan(Object.assign({}, raw, result)), deskId).size[1], 0.85, 'and the scanner\'s box stays');
});
ok('a wardrobe taller than the camera gets no top: its top was never seen', () => {
  assert(!L.tops[wardrobeId]);
});
ok('the wall the scanner misplaced is found 4 cm inside its line', () => {
  const room = core.fromRoomPlan(Object.assign({}, raw, { alignment: result.alignment }));
  // The two walls across the 5 m direction are the short ones; their surfaces, added up, are 4 cm nearer than the scanner drew.
  const short = room.walls.filter(w => Math.abs(w.width - D) < 0.01), long = room.walls.filter(w => Math.abs(w.width - SCAN_W) < 0.01);
  const off = list => list.reduce((t, w) => { const f = L.walls[w.id]; assert(f, w.id + ' was seen'); return t + (f.front || f.back).off; }, 0);
  near(off(short), 0.04, 0.012, 'short walls together'); near(off(long), 0, 0.012, 'long walls together');
});

const fixed = core.fromRoomPlan(Object.assign({}, raw, result));
ok('the room carries the measured heights and remembers the scanner\'s', () => {
  const table = core.find(fixed, tableId), wardrobe = core.find(fixed, wardrobeId);
  near(table.size[1], 0.74, 0.01, 'table height'); near(table.center[1], 0.37, 0.006, 'table centre');
  assert.strictEqual(table.measured.height.by, 'lidar'); near(table.measured.height.scan, 0.79, 1e-6, 'scanner');
  assert(!wardrobe.measured && wardrobe.size[1] === 2.0, 'unmeasured things are left alone');
  near(core.summary(fixed).ceilingHeight, H, 0.012, 'summary ceiling');
  fixed.walls.forEach(w => { near(w.height, H, 0.012, 'wall height'); near(w.center[1] - w.height / 2, 0, 0.002, 'walls still stand on the floor'); assert.strictEqual(w.scanHeight, SCAN_H); });
  assert(/measured from the depth points/.test(core.brief(fixed)) && /height measured ±1 cm/.test(core.brief(fixed)), 'the brief says which heights were measured');
});

const sizes = core.measures(fixed, {});
const rowOf = (m, rid) => { for (const g of m.groups) for (const r of g.rows) if (r.id === rid) return r; };
ok('every size says how it is known', () => {
  const table = rowOf(sizes, tableId), by = k => table.dims.filter(d => d.key === k)[0];
  assert.strictEqual(by('height').sure, 'lidar'); assert.strictEqual(by('height').pm, 0.01); near(by('height').scan, 0.79, 1e-6, 'scan');
  assert.strictEqual(by('width').sure, 'lidar'); near(by('width').scan, 1.76, 1e-6, 'the scanner\'s width is kept');
  const wardrobe = rowOf(sizes, wardrobeId).dims[0]; assert.strictEqual(wardrobe.sure, 'scan'); assert(wardrobe.pm === undefined);
  assert(/±1 cm by LiDAR/.test(table.known), table.known);
  const ceiling = rowOf(sizes, 'ceiling').dims[0];
  assert.strictEqual(ceiling.sure, 'lidar'); near(ceiling.m, H, 0.012, 'ceiling row'); assert(ceiling.pm <= 0.02, 'a level ceiling has a small ±: ' + ceiling.pm);
});
ok('a room size the LiDAR disagrees with is flagged, one it agrees with gets a ±', () => {
  const room = sizes.groups[0].rows[0], length = room.dims[0], width = room.dims[1];
  near(length.m, SCAN_W, 0.011, 'the scanner\'s length is still shown'); assert.strictEqual(length.sure, 'differs');
  near(length.lidar, W, 0.015, 'LiDAR length'); assert(/measure this one by hand/.test(length.note));
  near(width.m, D, 0.011, 'width'); assert.strictEqual(width.sure, 'agrees'); assert(width.pm <= 0.02, 'width ± ' + width.pm);
  const wall = sizes.groups.filter(g => g.title === 'Walls')[0].rows.filter(r => Math.abs(r.dims[0].m - SCAN_W) < 0.011)[0];
  assert.strictEqual(wall.dims[0].sure, 'differs'); near(wall.dims[0].lidar, W, 0.015, 'wall length by LiDAR');
  assert(wall.dims[1].shared && wall.dims[1].sure === 'lidar', 'a wall\'s height is the ceiling\'s, and is not counted again');
});
ok('the summary counts what is backed and how far out the scanner was', () => {
  const a = sizes.accuracy;
  // the ceiling, the cabinet's height, and the height, width and depth of the two tables
  assert.strictEqual(a.lidar, 8); assert(a.agrees >= 1 && a.differs >= 1);
  near(a.scannerWorst, 0.22, 0.02, 'worst: the depth of the table with its chairs'); assert(/backed by the LiDAR points/.test(a.message) && /measure by hand/.test(a.message));
});
ok('a tape beats both, and shows how far the app was out', () => {
  const m = core.measures(fixed, { [tableId]: { height: { m: 0.745, at: '2026-12-25T10:00:00Z' }, width: { m: 1.61, at: '2026-12-25T10:00:00Z' } }, [deskId]: { width: { m: 1.03, at: '2026-12-25T10:00:00Z' } } });
  const table = rowOf(m, tableId), h = table.dims.filter(d => d.key === 'height')[0], w = table.dims.filter(d => d.key === 'width')[0], desk = rowOf(m, deskId).dims.filter(d => d.key === 'width')[0];
  assert.strictEqual(h.sure, 'tape'); assert.strictEqual(h.m, 0.745); near(h.lidar, 0.74, 0.01, 'LiDAR kept'); near(h.scan, 0.79, 1e-6, 'scanner kept');
  assert(Math.abs(h.off) <= 0.011, 'the app was within a centimetre: ' + h.off);
  assert.strictEqual(w.sure, 'tape'); near(w.lidar, 1.6, 0.02, 'LiDAR width kept'); near(w.scan, 1.76, 1e-6, 'scanner width kept'); assert(w.pm === undefined);
  assert.strictEqual(desk.sure, 'tape'); near(desk.off, -0.03, 0.001, 'a size only the scanner had was 3 cm short'); near(desk.scan, 1.0, 1e-6, 'scan');
  assert.strictEqual(m.accuracy.checked, 3); assert(/3 sizes checked with a tape/.test(m.accuracy.message));
  assert(/Measured by hand with a tape/.test(core.brief(fixed, { tape: { [tableId]: { height: { m: 0.745 } } } })));
});
ok('every second depth pixel is read, and reading every one gives the same answers', () => {
  assert.strictEqual(L.stride, 2);
  const full = lidar.check(core.fromRoomPlan(Object.assign({}, raw, { alignment: result.alignment })), read, null, { stride: 1, alignment: result.alignment });
  near(full.ceiling.m, L.ceiling.m, 0.004, 'ceiling'); near(full.tops[tableId].m, L.tops[tableId].m, 0.004, 'table'); near(full.tops[cabinetId].m, L.tops[cabinetId].m, 0.004, 'cabinet');
  assert(full.points > L.points * 3.5);
});
ok('photos of one bare wall, taken after a pause, are not pushed along it', () => {
  // Three photos of the right wall from 1.2 m: nothing in them says how far along it the phone stood.
  const walk = photos.length;
  [1.7, 1.95, 2.2].forEach((z, i) => shoot([3.8, 1.45, z], 0, 0, clock + 25 + i * 1.1));
  const late = photos.splice(walk), off = (room, list) => Math.max(...room.photos.slice(-3).map((p, i) => {
    const truth = core.math.mul(core.math.invRigid(G), list[i].transform);
    return Math.hypot(p.cameraToRoom[12] - truth[12], p.cameraToRoom[14] - truth[14]);
  }));
  const all = Object.assign({}, raw, { photos: photos.concat(late) }), both = lidar.align(core.fromRoomPlan(all), read);
  assert.strictEqual(both.groups.length, 2); assert.strictEqual(both.groups[1].as, 1, 'the late ones go with the walk: ' + JSON.stringify(both.groups[1]));
  const there = off(core.fromRoomPlan(Object.assign({}, all, { alignment: both })), late);
  assert(there < 0.05, 'they stay where they were taken: ' + there.toFixed(3) + ' m off');
  // Alone they stay where the phone thought it was.
  const few = Object.assign({}, raw, { photos: late }), alone = lidar.align(core.fromRoomPlan(few), read);
  assert(alone.groups[0].kept, JSON.stringify(alone.groups[0]));
  assert(off(core.fromRoomPlan(Object.assign({}, few, { alignment: alone })), late) < 0.05, 'alone too');
});
ok('a scan with no depth maps is left exactly as the scanner made it', () => {
  const bare = Object.assign({}, raw, { photos: [] }), r = JSON.parse(lidar.process(bare, read));
  assert.strictEqual(r.lidar.ceiling, null); assert.deepStrictEqual(r.lidar.tops, {}); assert.deepStrictEqual(r.lidar.walls, {});
  const room = core.fromRoomPlan(Object.assign({}, bare, r));
  assert(!room.ceiling && room.walls.every(w => w.height === SCAN_H) && room.objects.every(o => !o.measured));
  assert(/Straight from the scan, not yet checked/.test(core.measures(room, {}).accuracy.message));
});
ok('resizing a thing in a design drops its measured height', () => {
  const r = core.applyEdits(fixed, [{ op: 'resize', id: tableId, size: [1.4, 0.7, 0.8] }]);
  assert(!core.find(r.room, tableId).measured);
  assert.strictEqual(rowOf(core.measures(r.room, {}), tableId).dims[2].sure, 'design');
});
ok('the check as files: the same answers, as the text that is written beside the scan', () => {
  const texts = JSON.parse(lidar.processFiles(raw, read));
  assert.deepStrictEqual(Object.keys(texts), ['alignment.json', 'lidar.json']);
  assert.strictEqual(texts['alignment.json'], JSON.stringify(result.alignment, null, 1));
  assert.strictEqual(texts['lidar.json'], JSON.stringify(result.lidar));
});
ok('a home with a lowered bathroom: from the depth maps to the walls, each room has its own ceiling', () => {
  // A room of 5 by 4 m, 2.70 m high, and through a doorway a bathroom of 2.9 by 4 m, 2.40 m high. The scanner gives every wall the same 2.76 m.
  const A = [0, 5, 0, 2.7, 0, 4], B = [5.11, 8.01, 0, 2.4, 0, 4], DOOR = [1.5, 2.4, 2.05];
  // How far it is to the inside of a box, and through which side.
  const out = (o, d, b) => { let best = Infinity, side = -1; for (let i = 0; i < 3; i++) if (Math.abs(d[i]) > 1e-12) { const t = ((d[i] > 0 ? b[i * 2 + 1] : b[i * 2]) - o[i]) / d[i]; if (t < best) { best = t; side = i; } } return [best, side]; };
  world = (o, d) => {
    const inA = o[0] < 5.05, first = out(o, d, inA ? A : B), at = o.map((v, i) => v + d[i] * first[0]);
    if (first[1] !== 0 || (inA ? d[0] < 0 : d[0] > 0) || at[2] < DOOR[0] || at[2] > DOOR[1] || at[1] > DOOR[2]) return first[0];
    const past = first[0] + 0.12 / Math.abs(d[0]), beyond = o.map((v, i) => v + d[i] * past);          // through the doorway into the other one
    if (beyond[2] < DOOR[0] || beyond[2] > DOOR[1] || beyond[1] > DOOR[2]) return first[0] + 0.05;
    return past + out(beyond, d, inA ? B : A)[0];
  };
  const start = photos.length, SAID = 2.76; let t = 0;
  [[1.2, 1.0], [3.6, 1.2], [3.4, 3.0], [1.4, 2.8], [6.0, 1.9], [7.0, 1.2], [6.8, 3.0]].forEach(spot => { for (let k = 0; k < 12; k++) { shoot([spot[0], 1.45, spot[1]], k * 30 + 10, [-38, 0, 30, 12][k % 4], t); t += 1.1; } });
  const own = photos.splice(start); world = trace;
  const wall = (x, z, long, yaw) => ({ category: 'wall', dimensions: [long, SAID, 0], transform: place([x, SAID / 2, z], yaw), confidence: 'high', id: id() });
  const home = { rawFormat: 'roomprint-raw', rawVersion: '0.1', id: 'two-heights', name: 'Two heights', photos: own, objects: [], sections: [],
    surfaces: [wall(2.5, 0, 5, 0), wall(2.5, 4, 5, 180), wall(0, 2, 4, 90), wall(5, 2, 4, -90), wall(5.11, 2, 4, 90), wall(6.56, 0, 2.9, 0), wall(6.56, 4, 2.9, 180), wall(8.01, 2, 4, -90),
      { category: 'floor', dimensions: [8.01, 4, 0], confidence: 'high', id: id(), transform: mul(G, mul(translation(4.005, 0, 2), rotX90)), corners: [[-4.005, -2, 0], [4.005, -2, 0], [4.005, 2, 0], [-4.005, 2, 0]] }] };
  const got = JSON.parse(lidar.process(home, read)), room = core.fromRoomPlan(Object.assign({}, home, got));
  near(got.lidar.ceiling.m, 2.7, 0.012, 'the larger room\'s'); assert((got.lidar.ceiling.others || []).length >= 8, 'the lower one was seen in ' + (got.lidar.ceiling.others || []).length + ' places');
  assert.strictEqual(room.walls.length, 8);
  // Which way the plan is turned is for the core to say, so the walls are told by their length and by what is beside them.
  const high = room.walls.filter(w => Math.abs(w.height - 2.7) < 0.015), low = room.walls.filter(w => Math.abs(w.height - 2.4) < 0.015);
  assert.deepStrictEqual([high.length, low.length], [4, 4], room.walls.map(w => w.id + ' ' + w.width + ' m long is ' + w.height + ' m high').join(', '));
  assert.deepStrictEqual(low.map(w => Math.round(w.width * 10) / 10).sort(), [2.9, 2.9, 4, 4]);
  room.walls.forEach(w => { assert(w.heightPm <= 0.02, w.id + ' carries its \u00b1'); near(w.scanHeight, SAID, 1e-6, 'and what the scanner said'); });
});
console.log(passed + ' checks passed');
