#!/usr/bin/env node
// Builds two made-up rooms in exactly the shape the phone app writes, so the app, the viewer
// and the tests can run without a phone:
//
//   samples/living-room   for people to look at. Its photos look like photos (sample-photos.js).
//                         The phone app carries the same one.
//   tests/room            the same room in flat paint, whose colour is known at every spot, so
//                         that a test can tell what a photo of it should have shown.
//
// Drawing the photos takes about half a minute. With --quick the living room keeps the ones it
// has, and only what the shared logic makes of them is written anew.
//
// The room is described here in tidy coordinates, then turned and shifted into a frame
// like the one ARKit uses (origin where the phone started, turned at an odd angle), so
// the sample exercises the same straightening the real scans need. The photos and depth
// maps are drawn from the same description, with a rug on the floor that is in no table:
// the scanner's boxes cannot see a rug, the camera can.

const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { execFileSync } = require('child_process');
const core = require('../ios/Roomprint/Resources/roomprint-core.js');
const shapes = require('../ios/Roomprint/Resources/roomprint-shapes.js');
const { render } = require('./sample-photos.js');
const { mul, xf, rotY, translation } = core.math;

const RAD = Math.PI / 180;
const W = 5.2, D = 3.8, H = 2.6;

// The phone's frame: turned 23 degrees, started 1.1 m above the floor, off-centre.
const G = mul(translation(1.3, -1.1, 0.7), rotY(23 * RAD));
const rotX90 = [1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1];
const place = (c, yaw) => mul(G, mul(translation(c[0], c[1], c[2]), rotY(yaw * RAD)));
let uid = 0;
const id = () => 'SAMPLE-' + String(++uid).padStart(4, '0');

const surfaces = [];
const wall = (c, w, yaw) => { const s = { category: 'wall', dimensions: [w, H, 0], transform: place(c, yaw), confidence: 'high', id: id(), edges: ['top', 'right', 'bottom', 'left'] }; surfaces.push(s); return s; };
const top = wall([W / 2, H / 2, 0], W, 0);
const right = wall([W, H / 2, D / 2], D, 90);
const bottom = wall([W / 2, H / 2, D], W, 0);
const left = wall([0, H / 2, D / 2], D, 90);
const hole = (category, host, c, w, h, yaw, extra) => surfaces.push(Object.assign({ category, dimensions: [w, h, 0], transform: place(c, yaw), confidence: 'high', id: id(), parent: host.id }, extra));
hole('door', left, [0, 1.02, 3.0], 0.85, 2.04, 90, { isOpen: false });
hole('window', top, [1.0, 1.5, 0], 1.2, 1.2, 0);
hole('window', top, [4.5, 1.5, 0], 0.9, 1.2, 0);
hole('window', bottom, [2.3, 1.6, D], 1.6, 1.0, 0);
hole('opening', right, [W, 1.05, 3.0], 0.9, 2.1, 90);
surfaces.push({
  category: 'floor', dimensions: [W, D, 0], confidence: 'high', id: id(),
  transform: mul(G, mul(translation(W / 2, 0, D / 2), rotX90)),
  corners: [[-W / 2, -D / 2, 0], [W / 2, -D / 2, 0], [W / 2, D / 2, 0], [-W / 2, D / 2, 0]]
});

const objects = [];
const thing = (category, size, c, yaw, attributes, parent, confidence) => {
  const o = { category, dimensions: size, transform: place([c[0], c[1] + size[1] / 2, c[2]], yaw), confidence: confidence || 'high', id: id(), attributes: attributes || {} };
  if (parent) o.parent = parent.id;
  objects.push(o); return o;
};
thing('sofa', [2.1, 0.85, 0.95], [2.3, 0, 3.3], 180, { SofaType: 'rectangular' });          // its back to the wall, facing the television
thing('table', [1.1, 0.42, 0.6], [2.3, 0, 2.2], 0, { TableType: 'coffee', TableShapeType: 'rectangular' });
const unit = thing('storage', [1.6, 0.5, 0.42], [3.0, 0, 0.25], 0, { StorageType: 'cabinet' });
thing('television', [1.25, 0.72, 0.08], [3.0, 0.5, 0.2], 0, {}, unit);
thing('table', [1.4, 0.75, 0.8], [4.2, 0, 1.6], 90, { TableType: 'dining', TableShapeType: 'rectangular' });
[[3.55, 1.3], [3.55, 1.9], [4.85, 1.3], [4.85, 1.9]].forEach(p => thing('chair', [0.45, 0.9, 0.48], [p[0], 0, p[1]], p[0] < 4.2 ? 90 : -90, { ChairType: 'dining', ChairLegType: 'four', ChairArmType: 'missing', ChairBackType: 'existing' }));
thing('storage', [0.8, 1.9, 0.35], [0.2, 0, 1.2], 90, { StorageType: 'shelf' });
thing('sofa', [0.8, 0.8, 0.8], [0.95, 0, 2.15], 150, { SofaType: 'singleSeat' }, null, 'medium');

// ---------- a tiny ray tracer for the photos and depth maps of the test room ----------

const hex = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16));
const colours = { sofa: '#7f9cc0', table: '#b98d5a', storage: '#8fb287', television: '#1d2026', chair: '#d9c08c' };
const boxes = objects.map(o => {
  const tidy = mul(core.math.invRigid(G), o.transform);
  return { c: [tidy[12], tidy[13], tidy[14]], yaw: Math.atan2(-tidy[2], tidy[0]), h: o.dimensions.map(v => v / 2), rgb: hex(colours[o.category]) };
});
const rug = { x0: 1.1, x1: 3.5, z0: 1.5, z1: 3.0 };
const holes = [
  { wall: 'top', a: 0.4, b: 1.6, y0: 0.9, y1: 2.1, rgb: [176, 214, 240] }, { wall: 'top', a: 4.05, b: 4.95, y0: 0.9, y1: 2.1, rgb: [176, 214, 240] },
  { wall: 'bottom', a: 1.5, b: 3.1, y0: 1.1, y1: 2.1, rgb: [176, 214, 240] },
  { wall: 'left', a: 2.575, b: 3.425, y0: 0, y1: 2.04, rgb: [122, 84, 52] }, { wall: 'right', a: 2.55, b: 3.45, y0: 0, y1: 2.1, rgb: [70, 66, 62] }
];
function shade(rgb, k) { return rgb.map(v => Math.max(0, Math.min(255, v * k))); }
function trace(o, d) {
  let best = Infinity, col = [0, 0, 0];
  const hit = (t, c) => { if (t > 1e-4 && t < best) { best = t; col = c; } };
  if (d[1] < 0) {                                   // floor, with planks and the rug
    const t = -o[1] / d[1], x = o[0] + d[0] * t, z = o[2] + d[2] * t;
    if (x >= 0 && x <= W && z >= 0 && z <= D) {
      let c;
      if (x > rug.x0 && x < rug.x1 && z > rug.z0 && z < rug.z1) {
        const edge = Math.min(x - rug.x0, rug.x1 - x, z - rug.z0, rug.z1 - z);
        const diamond = (Math.abs(((x * 4) % 1) - 0.5) + Math.abs(((z * 4) % 1) - 0.5)) < 0.35;
        c = edge < 0.12 ? [232, 220, 196] : diamond ? [150, 46, 52] : [178, 62, 60];
      } else {
        const plank = Math.floor(z / 0.14), seam = (z / 0.14) % 1 < 0.06 || ((x + plank * 0.37) / 1.2) % 1 < 0.012;
        c = shade([176, 138, 94], seam ? 0.72 : 0.94 + 0.06 * ((plank * 7) % 3) / 2);
      }
      hit(t, c);
    }
  }
  if (d[1] > 0) { const t = (H - o[1]) / d[1], x = o[0] + d[0] * t, z = o[2] + d[2] * t; if (x >= 0 && x <= W && z >= 0 && z <= D) hit(t, [246, 245, 241]); }
  const wallHit = (name, t, along, y, k) => {
    if (!(t > 1e-4) || y < 0 || y > H) return;
    let c = shade([233, 228, 216], k);
    holes.forEach(h => { if (h.wall === name && along > h.a && along < h.b && y > h.y0 && y < h.y1) c = h.rgb; });
    hit(t, c);
  };
  if (d[2] < 0) { const t = -o[2] / d[2], x = o[0] + d[0] * t; if (x >= 0 && x <= W) wallHit('top', t, x, o[1] + d[1] * t, 1.0); }
  if (d[2] > 0) { const t = (D - o[2]) / d[2], x = o[0] + d[0] * t; if (x >= 0 && x <= W) wallHit('bottom', t, x, o[1] + d[1] * t, 0.9); }
  if (d[0] < 0) { const t = -o[0] / d[0], z = o[2] + d[2] * t; if (z >= 0 && z <= D) wallHit('left', t, z, o[1] + d[1] * t, 0.95); }
  if (d[0] > 0) { const t = (W - o[0]) / d[0], z = o[2] + d[2] * t; if (z >= 0 && z <= D) wallHit('right', t, z, o[1] + d[1] * t, 0.86); }
  boxes.forEach(b => {                              // boxes: slab test in the box's own frame
    const c = Math.cos(b.yaw), s = Math.sin(b.yaw);
    const rel = [o[0] - b.c[0], o[1] - b.c[1], o[2] - b.c[2]];
    const lo = [c * rel[0] - s * rel[2], rel[1], s * rel[0] + c * rel[2]];
    const ld = [c * d[0] - s * d[2], d[1], s * d[0] + c * d[2]];
    let t0 = -Infinity, t1 = Infinity, axis = 0;
    for (let i = 0; i < 3; i++) {
      if (Math.abs(ld[i]) < 1e-9) { if (Math.abs(lo[i]) > b.h[i]) return; continue; }
      let a = (-b.h[i] - lo[i]) / ld[i], z = (b.h[i] - lo[i]) / ld[i];
      if (a > z) [a, z] = [z, a];
      if (a > t0) { t0 = a; axis = i; }
      t1 = Math.min(t1, z);
    }
    if (t0 <= t1) hit(t0, shade(b.rgb, axis === 1 ? 1.08 : axis === 0 ? 0.82 : 0.95));
  });
  return { t: best, rgb: col };
}

function png(width, height, rgb) {
  const raw = Buffer.alloc((width * 3 + 1) * height);
  for (let y = 0; y < height; y++) rgb.copy(raw, y * (width * 3 + 1) + 1, y * width * 3, (y + 1) * width * 3);
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const body = Buffer.concat([Buffer.from(type), data]);
    const crc = Buffer.alloc(4); crc.writeUInt32BE(zlib.crc32(body) >>> 0);
    return Buffer.concat([len, body, crc]);
  };
  const head = Buffer.alloc(13); head.writeUInt32BE(width, 0); head.writeUInt32BE(height, 4); head[8] = 8; head[9] = 2;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

// ---------- where the photos were taken from ----------

// Twelve all round from near the middle of the room, then a few from its edges, looking down across it.
const poses = Array.from({ length: 12 }, (_, n) => { const h = n * 30 * RAD; return [[2.7 - Math.cos(h) * 0.7, 1.9 + Math.sin(h) * 0.5], h, -14 * RAD]; })
  .concat([[[0.75, 0.75], [2.6, 2.3], -28], [[2.2, 0.75], [2.3, 2.6], -31], [[3.75, 0.65], [2.0, 2.5], -28], [[3.9, 3.2], [2.1, 2.2], -28], [[0.6, 3.25], [2.5, 2.1], -28], [[3.1, 2.95], [4.3, 1.4], -24],
    // Along the front of the sofa: nowhere else is the rug to be seen between that and the coffee table.
    [[3.95, 2.66], [1.4, 2.66], -33]]
    .map(([at, to, tilt]) => [at, Math.atan2(at[1] - to[1], to[0] - at[0]), tilt * RAD]));
const shots = poses.map(([[x, z], h, p], n) => {
  const at = [x, 1.45, z], f = [Math.cos(h) * Math.cos(p), Math.sin(p), -Math.sin(h) * Math.cos(p)];
  let r = [-f[2], 0, f[0]]; const rl = Math.hypot(r[0], r[2]); r = r.map(v => v / rl);
  const u = [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]];
  // Phone upright: the sensor's x axis points down the phone, its y axis to the right.
  return { name: String(n + 1).padStart(2, '0'), time: n * 1.5, at, f, r, u, cam: [-u[0], -u[1], -u[2], 0, r[0], r[1], r[2], 0, -f[0], -f[1], -f[2], 0, at[0], at[1], at[2], 1] };
});
const DW = 256, DH = 192;

function plainPhotos() {
  const IW = 640, IH = 480, K = [460, 460, 320, 240], kd = K.map(v => v * DW / IW);
  return { size: [IW, IH], K, ending: '.png', photos: shots.slice(0, 12).map(s => {
    const ray = (px, py, k) => {
      const dc = [(px - k[2]) / k[0], -(py - k[3]) / k[1], -1], c = s.cam;
      return [c[0] * dc[0] + c[4] * dc[1] + c[8] * dc[2], c[1] * dc[0] + c[5] * dc[1] + c[9] * dc[2], c[2] * dc[0] + c[6] * dc[1] + c[10] * dc[2]];
    };
    // The saved picture is the sensor image turned 90 degrees clockwise.
    const upright = Buffer.alloc(IH * IW * 3), depth = new Float32Array(DW * DH);
    for (let v = 0; v < IH; v++) for (let uu = 0; uu < IW; uu++) {
      const c = trace(s.at, ray(uu + 0.5, v + 0.5, K)).rgb, i = (uu * IH + IH - 1 - v) * 3;
      upright[i] = c[0]; upright[i + 1] = c[1]; upright[i + 2] = c[2];
    }
    for (let v = 0; v < DH; v++) for (let uu = 0; uu < DW; uu++) depth[v * DW + uu] = trace(s.at, ray(uu + 0.5, v + 0.5, kd)).t;
    return { picture: png(IH, IW, upright), depth };
  }) };
}

// The same room as somebody might live in it.
const TINTS = { sofa: '#7f9195', armchair: '#c1854a', storage: '#7c5a3f', tv: '#16181b', chair: '#d6cab6' };
async function realPhotos() {
  const IW = 1280, IH = 960, K = [920, 920, 640, 480], back = core.math.invRigid(G), known = core.fromRoomPlan({ surfaces, objects, photos: [] }).objects;
  const things = objects.map(o => {
    const mine = known.find(q => q.scanId === o.id), t = mul(back, o.transform), shelf = /shel/.test(core.wordsOf(mine)), low = o.dimensions[1] < 0.6;
    return { kind: mine.kind, wood: mine.kind === 'storage' && !shelf, at: [t[12], t[13] - o.dimensions[1] / 2, t[14]], yaw: Math.atan2(-t[2], t[0]), parts: shapes.parts(mine, shelf ? '#efebe3' : TINTS[mine.kind] || (low ? '#86613f' : '#a97f56')) };
  });
  const room = {
    W, D, H, things, rug,
    holes: holes.map(h => Object.assign({ kind: h.y0 > 0 ? 'window' : h.wall === 'left' ? 'door' : 'opening' }, h)),
    prints: [{ wall: 'right', a: 1.5, y: 1.62, w: 0.8, h: 1.0, look: 'hills' }, { wall: 'left', a: 2.1, y: 1.62, w: 0.5, h: 0.66, look: 'shapes' }],
    curtains: [{ wall: 'bottom', a: 1.05, b: 3.55, w: 0.42 }]
  };
  const made = await render(room, shots.map(s => ({ at: s.at, right: s.r, up: s.u, ahead: s.f, f: K[0], width: IH, height: IW, depth: [DW, DH] })), (n, all) => process.stdout.write('\rphoto ' + n + ' of ' + all + (n === all ? '\n' : '')));
  const work = fs.mkdtempSync(path.join(require('os').tmpdir(), 'roomprint-sample-'));
  try {
    return { size: [IW, IH], K, ending: '.jpg', photos: made.map((p, i) => {
      const from = path.join(work, i + '.png'), to = path.join(work, i + '.jpg');
      fs.writeFileSync(from, png(p.width, p.height, p.rgb));
      execFileSync('/usr/bin/sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '80', from, '--out', to], { stdio: 'ignore' });
      return { picture: fs.readFileSync(to), depth: p.depth };
    }) };
  } finally { fs.rmSync(work, { recursive: true, force: true }); }
}

// ---------- the folders ----------

const lidar = require('../ios/Roomprint/Resources/roomprint-lidar.js');
/// A scan's folder as the phone app writes it, with everything the shared logic makes of it.
function write(out, id, name, set) {
  fs.rmSync(out, { recursive: true, force: true });
  ['photos', 'depth'].forEach(d => fs.mkdirSync(path.join(out, d), { recursive: true }));
  const photos = set.photos.map((p, i) => {
    const s = shots[i], file = 'photos/' + s.name + set.ending, map = 'depth/' + s.name + '.f32';
    fs.writeFileSync(path.join(out, file), p.picture);
    fs.writeFileSync(path.join(out, map), Buffer.from(p.depth.buffer, p.depth.byteOffset, p.depth.byteLength));
    return { file, transform: mul(G, s.cam), intrinsics: set.K, imageSize: set.size, rotation: 90, time: s.time, turning: 0, depth: { file: map, size: [DW, DH] } };
  });
  const raw = {
    rawFormat: 'roomprint-raw', rawVersion: '0.1', id, name, capturedAt: '2026-12-23T12:00:00Z',
    device: null, system: null, app: 'tools/make-sample.js',
    method: 'a made-up sample (no phone involved) in the same shape as an Apple RoomPlan scan',
    surfaces, objects, sections: [{ label: 'livingRoom', center: xf(G, [2.3, 0, 2.6]) }, { label: 'diningRoom', center: xf(G, [4.2, 0, 1.6]) }],
    photos, sensors: { depthMaps: photos.length, mesh: null, note: 'ray-traced, not measured' }
  };
  raw.fingerprint = fingerprint(out, raw);
  fs.writeFileSync(path.join(out, 'raw.json'), JSON.stringify(raw));
  workOut(out, raw);
  console.log('wrote ' + path.relative(path.resolve(__dirname, '..'), out) + ': ' + surfaces.length + ' surfaces, ' + objects.length + ' objects, ' + photos.length + ' photos');
  return raw;
}
// Another room, or only other pictures of it, has another fingerprint: by that the app knows that the sample on somebody's phone is an old one.
function fingerprint(out, raw) {
  const sum = require('crypto').createHash('sha1').update(JSON.stringify([raw.surfaces, raw.objects, raw.sections, raw.photos]));
  raw.photos.forEach(p => [p.file, p.depth.file].forEach(f => sum.update(fs.readFileSync(path.join(out, f)))));
  return sum.digest('hex').slice(0, 16);
}
function workOut(out, raw) {
  // The same check a real scan gets: photos lined up with the plan, sizes measured again from the depth maps.
  const checked = JSON.parse(lidar.process(raw, f => fs.readFileSync(path.join(out, f))));
  fs.writeFileSync(path.join(out, 'alignment.json'), JSON.stringify(checked.alignment, null, 1));
  fs.writeFileSync(path.join(out, 'lidar.json'), JSON.stringify(checked.lidar));
  const built = JSON.parse(core.buildPackage(Object.assign({}, raw, checked)));
  fs.writeFileSync(path.join(out, 'room.json'), JSON.stringify(built.room, null, 1));
  fs.writeFileSync(path.join(out, 'ROOM.md'), built.brief);
  fs.writeFileSync(path.join(out, 'floorplan.svg'), built.svg);
}

(async () => {
  const root = path.resolve(__dirname, '..');
  write(path.join(root, 'tests', 'room'), 'test-room', 'Test room', plainPhotos());
  const out = path.join(root, 'samples', 'living-room');
  if (process.argv.includes('--quick')) return workOut(out, JSON.parse(fs.readFileSync(path.join(out, 'raw.json'), 'utf8')));
  const raw = write(out, 'sample-living-room', 'Sample living room', await realPhotos());
  // The phone app carries the same room, pictures and depth maps included, so a device that
  // cannot scan can still try everything, the LiDAR check too. The files go in under other
  // endings, because Xcode changes pictures whose ending it knows.
  const bundle = path.join(root, 'ios/Roomprint/Resources/Sample');
  fs.rmSync(bundle, { recursive: true, force: true }); fs.mkdirSync(bundle, { recursive: true });
  fs.writeFileSync(path.join(bundle, 'sample-raw.json'), JSON.stringify(raw));
  raw.photos.forEach(p => {
    const n = path.basename(p.file, path.extname(p.file));
    fs.copyFileSync(path.join(out, p.file), path.join(bundle, 'sample-' + n + '.photo'));
    fs.copyFileSync(path.join(out, p.depth.file), path.join(bundle, 'sample-' + n + '.depth'));
  });
})().catch(e => { console.error(e); process.exit(1); });
