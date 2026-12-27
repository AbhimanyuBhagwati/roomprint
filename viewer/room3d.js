// The room in three dimensions, as the iPhone app draws it (RoomShape.swift): the same shapes from
// roomprint-shapes.js, the same photos on the floor, the walls, the windows and the cabinet fronts
// (surfaces.json, see FORMAT.md), the same light. This file turns the two into what three.js draws.

import * as THREE from 'three';

const shapes = globalThis.Roomprint.shapes;
const RAD = Math.PI / 180, SLAB = 0.08;          // how thick the floor is drawn
const V = (x, y, z) => new THREE.Vector3(x, y, z);

// ---------- the pictures of the real surfaces ----------

async function load(url) {
  const r = await fetch(url);
  if (!r.ok) throw new Error(url + ' is missing');
  return createImageBitmap(await r.blob());
}
// A picture as a surface wears it: its first row at the top, sharp from close by and calm from afar.
function texture(image) {
  const t = new THREE.Texture(image);
  t.flipY = false; t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; t.needsUpdate = true;
  return t;
}
const itsOwn = t => { t.userData.mine = true; return t; };          // made for one part, and thrown away with it
let sets = 0;

// Reads what surfaces.json lists. `base` is where the scan's files are. Null when no photo showed
// anything. A picture that cannot be read is left out, and its surface stays plain.
export async function realSurfaces(base, made) {
  if (!made || made.format !== 'roomprint-surfaces' || made.photos === 0) return null;
  const walls = made.walls || [], files = [...new Set([made.floor, made.fronts].concat(walls).map(s => s && s.file).filter(Boolean))], images = new Map();
  await Promise.all(files.map(async f => { try { images.set(f, await load(base + f)); } catch (e) { /* that one stays plain */ } }));
  const key = s => s.id + (s.side === 'back' ? '.back' : ''), seen = {}, faces = new Map(), tops = new Map(), [wide, high] = (made.fronts || {}).pixels || [1, 1];
  if (made.floor && made.floor.color) seen.floor = made.floor.color;
  walls.forEach(w => { if (w.color && w.side !== 'back') seen[w.id] = w.color; });
  (made.things || []).forEach(t => {
    if (t.color) seen[t.id] = t.color;
    if (t.top) tops.set(t.id, t.top);
    // half a dot in from the edge, so that nothing of the picture beside it shows
    faces.set(t.id, Object.fromEntries(Object.entries(t.faces || {}).map(([side, f]) => [side, [(f.at[0] + 0.5) / wide, (f.at[1] + 0.5) / high, (f.at[0] + f.size[0] - 0.5) / wide, (f.at[1] + f.size[1] - 0.5) / high]])));
  });
  const worn = image => (image ? texture(image) : null);
  const real = {
    number: ++sets, seen, tops, faces, usual: made.usual || {},
    floor: made.floor ? { image: images.get(made.floor.file) || null, at: made.floor.at || [0, 0], size: made.floor.size } : null,
    walls: new Map(walls.map(w => [key(w), { picture: worn(images.get(w.file)), size: w.size }])),
    openings: new Map((made.openings || []).map(o => [key(o), o])),
    fronts: made.fronts ? worn(images.get(made.fronts.file)) : null,
    drop() { real.walls.forEach(w => { if (w.picture) w.picture.dispose(); }); if (real.fronts) real.fronts.dispose(); }
  };
  return real;
}

// ---------- light ----------

// A soft white sky all round, warm grey from below, and a sun that throws gentle shadows.
export function light(renderer, scene) {
  const c = document.createElement('canvas'), x = c.getContext('2d'); c.width = 64; c.height = 32;
  const g = x.createLinearGradient(0, 0, 0, 32);
  [[0, 255, 255, 255], [0.45, 237, 237, 237], [0.6, 204, 199, 189], [1, 158, 153, 143]].forEach(([at, r, gr, b]) => g.addColorStop(at, 'rgb(' + r + ',' + gr + ',' + b + ')'));
  x.fillStyle = g; x.fillRect(0, 0, 64, 32);
  const sky = new THREE.CanvasTexture(c); sky.mapping = THREE.EquirectangularReflectionMapping; sky.colorSpace = THREE.SRGBColorSpace;
  const maker = new THREE.PMREMGenerator(renderer);
  scene.environment = maker.fromEquirectangular(sky).texture; scene.environmentIntensity = 0.66;
  sky.dispose(); maker.dispose();
  const sun = new THREE.DirectionalLight(0xffffff, 0.56 * Math.PI);
  sun.castShadow = true; sun.shadow.mapSize.set(2048, 2048); sun.shadow.intensity = 0.8; sun.shadow.bias = -0.0004; sun.shadow.normalBias = 0.015; sun.shadow.radius = 5;
  scene.add(sun, sun.target);
  return sun;
}
// Puts the sun over a room that reaches `reach` metres round `middle`.
export function shine(sun, middle, reach) {
  sun.target.position.copy(middle); sun.position.set(-0.55, 1.15, 0.8).multiplyScalar(reach).add(middle);
  const c = sun.shadow.camera, r = reach * 0.75;
  c.left = c.bottom = -r; c.right = c.top = r; c.near = reach * 0.05; c.far = reach * 4; c.updateProjectionMatrix();
}

// ---------- triangles ----------

const HERE = { k: V(1, 1, 1), o: V(0, 0, 0), turn: new THREE.Quaternion(), p: V(0, 0, 0) };
// How a part is stretched, moved, turned and put in place.
function placeOf(part) {
  const three = (v, other) => (v ? V(v[0], v[1], v[2]) : other);
  return { k: three(part.k, HERE.k), o: three(part.o, HERE.o), p: three(part.p, HERE.p),
    turn: part.e ? new THREE.Quaternion().setFromEuler(new THREE.Euler(part.e[0], part.e[1], part.e[2], part.yxz ? 'YXZ' : 'XYZ')) : HERE.turn };
}

// Everything of one thing in one body, with a list of triangles for each material. `light` tells
// how much light gets to a place, 0 to 1: less toward the floor and in a corner.
class Body {
  constructor(light) { this.at = []; this.out = []; this.on = []; this.lit = light ? [] : null; this.light = light; this.faces = []; this.a = V(); this.b = V(); }
  vertex(x, y, z, nx, ny, nz, place, u, v) {
    const a = this.a.set(x, y, z).multiply(place.k).add(place.o).applyQuaternion(place.turn).add(place.p), b = this.b.set(nx, ny, nz).divide(place.k).applyQuaternion(place.turn).normalize();
    this.at.push(a.x, a.y, a.z); this.out.push(b.x, b.y, b.z); this.on.push(u || 0, v || 0);
    if (this.lit) { const l = this.light(a); this.lit.push(l, l, l); }
    return this.at.length / 3 - 1;
  }
  triangle(a, b, c, stuff) { while (this.faces.length <= stuff) this.faces.push([]); this.faces[stuff].push(a, b, c); }
  // A flat piece with four corners. Whichever way round they are given, it faces along the normal `n`.
  quad(c, n, stuff, spots, place) {
    const i = c.map((p, k) => this.vertex(p[0], p[1], p[2], n[0], n[1], n[2], place || HERE, spots && spots[k][0], spots && spots[k][1]));
    const [ax, ay, az] = [0, 1, 2].map(k => c[1][k] - c[0][k]), [bx, by, bz] = [0, 1, 2].map(k => c[2][k] - c[0][k]);
    const same = (ay * bz - az * by) * n[0] + (az * bx - ax * bz) * n[1] + (ax * by - ay * bx) * n[2] >= 0;
    if (same) { this.triangle(i[0], i[1], i[2], stuff); this.triangle(i[0], i[2], i[3], stuff); } else { this.triangle(i[0], i[2], i[1], stuff); this.triangle(i[0], i[3], i[2], stuff); }
  }
  // A box with rounded edges: each side is a grid whose outer rows are bent round the edge. `prints`
  // lays another material, or a part of a picture, over a side: 0 right, 1 left, 2 top, 3 bottom, 4 front, 5 back.
  soft(s, radius, stuff, place, prints, fine) {
    const h = s.map(v => v / 2), r = Math.max(0.0002, Math.min(radius, Math.min(...s) / 2.01)), inner = h.map(v => Math.max(0, v - r)), n = fine ? 6 : 3;
    const steps = q => (fine ? [-q, -q + r * 0.35, -q + r, 0, q - r, q - r * 0.35, q] : [-q, -q + r, q - r, q]);
    for (let a = 0; a < 3; a++) {
      const u = (a + 1) % 3, v = (a + 2) % 3, su = steps(h[u]), sv = steps(h[v]);
      for (const side of [1, -1]) {
        const print = prints && prints[a * 2 + (side > 0 ? 0 : 1)], kind = print ? print.stuff : stuff, rows = [];
        for (let j = 0; j <= n; j++) {
          rows.push([]);
          for (let i = 0; i <= n; i++) {
            const p = [0, 0, 0]; p[a] = side * h[a]; p[u] = su[i]; p[v] = sv[j];
            const c = p.map((q, k) => Math.max(-inner[k], Math.min(inner[k], q))), d = p.map((q, k) => q - c[k]); let l = Math.hypot(d[0], d[1], d[2]);
            if (l < 1e-6) { d[0] = d[1] = d[2] = 0; d[a] = side; l = 1; }
            const e = d.map(q => q / l), at = c.map((q, k) => q + e[k] * r); let x = 0, y = 0;
            if (print && print.rect) {               // to the right and down, as someone who looks at this side has it
              const q = at.map((w, k) => w / s[k] + 0.5), f = print.rect;
              const across = a === 0 ? (side > 0 ? 1 - q[2] : q[2]) : a === 1 ? q[0] : side > 0 ? q[0] : 1 - q[0], down = a === 1 ? (side > 0 ? q[2] : 1 - q[2]) : 1 - q[1];
              x = f[0] + (f[2] - f[0]) * across; y = f[1] + (f[3] - f[1]) * down;
            }
            rows[j].push(this.vertex(at[0], at[1], at[2], e[0], e[1], e[2], place, x, y));
          }
        }
        for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
          const q = [rows[j][i], rows[j][i + 1], rows[j + 1][i + 1], rows[j + 1][i]];
          if (side > 0) { this.triangle(q[0], q[1], q[2], kind); this.triangle(q[0], q[2], q[3], kind); } else { this.triangle(q[0], q[2], q[1], kind); this.triangle(q[0], q[3], q[2], kind); }
        }
      }
    }
  }
  // A cylinder, or a cone when its two ends are not as wide as each other.
  tube(r0, r1, h, n, open, stuff, place) {
    const slope = (r0 - r1) / Math.max(h, 1e-5), ring = [], low = [], high = [];
    for (let i = 0; i <= n; i++) { const a = i / n * 2 * Math.PI; ring.push([Math.sin(a), Math.cos(a)]); }
    ring.forEach(d => { low.push(this.vertex(d[0] * r0, -h / 2, d[1] * r0, d[0], slope, d[1], place)); high.push(this.vertex(d[0] * r1, h / 2, d[1] * r1, d[0], slope, d[1], place)); });
    for (let i = 0; i < n; i++) { this.triangle(low[i], low[i + 1], high[i + 1], stuff); if (r1 > 0) this.triangle(low[i], high[i + 1], high[i], stuff); }
    if (!open) [[r0, -1], [r1, 1]].forEach(([r, up]) => {
      if (!(r > 0)) return;
      const middle = this.vertex(0, up * h / 2, 0, 0, up, 0, place), rim = ring.map(d => this.vertex(d[0] * r, up * h / 2, d[1] * r, 0, up, 0, place));
      for (let i = 0; i < n; i++) if (up > 0) this.triangle(middle, rim[i], rim[i + 1], stuff); else this.triangle(middle, rim[i + 1], rim[i], stuff);
    });
  }
  ball(r, n, m, stuff, place) {
    const rows = [];
    for (let j = 0; j <= m; j++) {
      const f = j / m * Math.PI; rows.push([]);
      for (let i = 0; i <= n; i++) { const a = i / n * 2 * Math.PI, d = [Math.sin(f) * Math.sin(a), Math.cos(f), Math.sin(f) * Math.cos(a)]; rows[j].push(this.vertex(d[0] * r, d[1] * r, d[2] * r, d[0], d[1], d[2], place)); }
    }
    for (let j = 0; j < m; j++) for (let i = 0; i < n; i++) { this.triangle(rows[j + 1][i], rows[j + 1][i + 1], rows[j][i + 1], stuff); this.triangle(rows[j + 1][i], rows[j][i + 1], rows[j][i], stuff); }
  }
  // A part of a thing, as roomprint-shapes.js describes it. The edges of a box are a little rounded, as those of real things are, so that they catch the light.
  part(q, stuff) {
    const place = placeOf(q);
    if (q.t === 'box') this.soft(q.s, Math.min(0.007, Math.min(...q.s) * 0.2), stuff, place);
    else if (q.t === 'soft') this.soft(q.s.map(v => Math.max(v, 0.004)), q.r || 0.02, stuff, place, null, true);
    else if (q.t === 'tube') this.tube(q.r0 || 0, q.r1 || 0, q.h || 0, Math.max(3, q.n || 24), !!q.open, stuff, place);
    else if (q.t === 'ball') this.ball(q.r || 0, Math.max(3, q.n || 16), Math.max(2, q.up || 10), stuff, place);
  }
  mesh(materials) {
    const g = new THREE.BufferGeometry(), index = [], used = [];
    g.setAttribute('position', new THREE.Float32BufferAttribute(this.at, 3)); g.setAttribute('normal', new THREE.Float32BufferAttribute(this.out, 3)); g.setAttribute('uv', new THREE.Float32BufferAttribute(this.on, 2));
    if (this.lit) g.setAttribute('color', new THREE.Float32BufferAttribute(this.lit, 3));
    this.faces.forEach((f, k) => { if (!f.length) return; g.addGroup(index.length, f.length, used.length); used.push(materials[k]); for (const i of f) index.push(i); });
    g.setIndex(this.at.length / 3 > 65535 ? new THREE.Uint32BufferAttribute(index, 1) : new THREE.Uint16BufferAttribute(index, 1));
    materials.forEach(m => { if (!used.includes(m)) m.dispose(); });
    used.forEach(m => { m.vertexColors = !!this.lit; });
    return new THREE.Mesh(g, used.length === 1 ? used[0] : used);
  }
}

// ---------- materials ----------

function material(m) {
  if (m.plain) return new THREE.MeshBasicMaterial({ color: m.c });
  const mat = new THREE.MeshStandardMaterial({ color: m.c, roughness: m.r == null ? 0.8 : m.r, metalness: m.m || 0 });
  if (m.e) { mat.emissive.set(m.e); mat.emissiveIntensity = m.ei == null ? 1 : m.ei; mat.userData.lamp = true; }      // a lamp's shade glows by itself, and is left as it is when the lamp is picked
  if (m.two) mat.side = THREE.DoubleSide;
  return mat;
}
// A photo of a surface, lit by the same light as everything else.
const photo = (map, r) => new THREE.MeshStandardMaterial({ map, roughness: r == null ? 0.95 : r, metalness: 0 });

// ---------- the floor and the ceiling ----------

function drawn(w, h, draw) { const c = document.createElement('canvas'); c.width = Math.max(1, w); c.height = Math.max(1, h); draw(c.getContext('2d'), c.width, c.height); return c; }

// The floor from above, white, and darker toward the foot of the walls; or the ceiling (`up`), darker toward their top.
function corners(shape, corner, size, up) {
  const k = Math.min(40, 512 / Math.max(size[0], size[1]));
  return drawn(Math.ceil(size[0] * k), Math.ceil(size[1] * k), (x, w, h) => {
    x.fillStyle = '#fff'; x.fillRect(0, 0, w, h);
    const path = new Path2D(), away = 4000;
    shape.walls.filter(q => (up ? q.y1 > shape.top - 0.12 : q.y0 < 0.01)).forEach(q => {
      const a = q.yaw * RAD, ax = Math.cos(a), az = -Math.sin(a), at = (t, px, pz) => [((px + ax * t) - corner[0]) * k - away, ((pz + az * t) - corner[1]) * k];
      // Where one walks through, it is as light as in the room.
      let from = q.x0;
      q.holes.filter(o => !o.fill && (up ? o.y1 > shape.top - 0.12 : o.y0 < 0.01)).sort((m, n) => m.x0 - n.x0).concat(null).forEach(o => {
        const to = o ? o.x0 : q.x1;
        if (to - from > 0.02) { path.moveTo(...at(from, q.at[0], q.at[1])); path.lineTo(...at(to, q.at[0], q.at[1])); }
        if (o) from = o.x1;
      });
    });
    // The lines are drawn far outside the picture; only their blurred shadows fall on it.
    x.shadowOffsetX = away; x.strokeStyle = '#000';
    (up ? [[1.1, 0.4, 0.3], [0.12, 0.05, 0.2]] : [[0.75, 0.3, 0.42], [0.14, 0.07, 0.4]]).forEach(([blur, line, dark]) => { x.shadowBlur = blur * k; x.shadowColor = 'rgba(0,0,0,' + dark + ')'; x.lineWidth = line * k; x.stroke(path); });
  });
}

// Boards or tiles, a metre and a half of them, for a floor that a design asked for in words.
function pattern(kind) {
  return drawn(768, 768, x => {
    let r = 7; const rnd = () => (r = r * 16807 % 2147483647) / 2147483647, n = 768;
    if (kind === 'wood') for (let j = 0; j < 12; j++) {
      let px = -rnd() * 400;
      while (px < n) {
        const long = 300 + rnd() * 380, y = j * 64; x.fillStyle = 'hsl(30,6%,' + (78 + rnd() * 20) + '%)'; x.fillRect(px, y, long, 64);
        for (let g = 0; g < 9; g++) { x.fillStyle = 'rgba(60,40,20,' + (0.03 + rnd() * 0.06) + ')'; x.fillRect(px, y + rnd() * 62, long, 1 + rnd() * 2); }
        x.fillStyle = 'rgba(30,18,8,0.5)'; x.fillRect(px, y, 2, 64); px += long;
      }
      x.fillRect(0, j * 64, n, 2);
    } else { x.fillStyle = '#b9b5ae'; x.fillRect(0, 0, n, n); for (let j = 0; j < 3; j++) for (let i = 0; i < 3; i++) { x.fillStyle = 'hsl(35,5%,' + (90 + rnd() * 7) + '%)'; x.fillRect(i * 256 + 3, j * 256 + 3, 250, 250); } }
  });
}
const patterns = {};

// `words` is what a design says the floor is made of.
function floorOf(shape, real, words) {
  const own = shape.floor.own, sheet = own || !real ? null : real.floor, b = shape.bounds, corner = sheet ? sheet.at : [b[0], b[1]], size = sheet ? sheet.size : [Math.max(0.5, b[2] - b[0]), Math.max(0.5, b[3] - b[1])];
  const image = sheet && sheet.image, w = String(words || '').toLowerCase(), kind = !own ? null : /wood|oak|walnut|board|plank|laminate|parquet|bamboo/.test(w) ? 'wood' : /tile|stone|marble|slate/.test(w) ? 'tile' : null;
  const k = Math.min(200, 2048 / Math.max(size[0], size[1])), wide = image ? image.width : Math.ceil(size[0] * (kind ? k : 40)), high = image ? image.height : Math.ceil(size[1] * (kind ? k : 40));
  // Along the walls less light gets to the floor: that is laid over its picture once, so that the two are one.
  const picture = drawn(wide, high, (x, W, H) => {
    if (image) x.drawImage(image, 0, 0, W, H);
    else { x.fillStyle = shape.floor.c; x.fillRect(0, 0, W, H); }
    x.globalCompositeOperation = 'multiply';
    if (kind) { const tile = x.createPattern(patterns[kind] || (patterns[kind] = pattern(kind)), 'repeat'); tile.setTransform(new DOMMatrix().scale(1.5 * k / 768)); x.fillStyle = tile; x.fillRect(0, 0, W, H); }
    x.drawImage(corners(shape, corner, size, false), 0, 0, W, H);
  });
  const body = new Body(), ring = shape.floor.outline.map(p => new THREE.Vector2(p[0], p[1]));
  if (ring.length > 1 && ring[0].distanceTo(ring[ring.length - 1]) < 1e-4) ring.pop();
  if (THREE.ShapeUtils.area(ring) < 0) ring.reverse();
  const on = p => [(p.x - corner[0]) / size[0], (p.y - corner[1]) / size[1]];
  const top = ring.map(p => body.vertex(p.x, 0, p.y, 0, 1, 0, HERE, ...on(p))), low = ring.map(p => body.vertex(p.x, -SLAB, p.y, 0, -1, 0, HERE));
  THREE.ShapeUtils.triangulateShape(ring, []).forEach(t => { body.triangle(top[t[0]], top[t[2]], top[t[1]], 1); body.triangle(low[t[0]], low[t[1]], low[t[2]], 0); });
  ring.forEach((p, i) => { const q = ring[(i + 1) % ring.length], l = p.distanceTo(q); if (l > 1e-5) body.quad([[p.x, 0, p.y], [q.x, 0, q.y], [q.x, -SLAB, q.y], [p.x, -SLAB, p.y]], [(q.y - p.y) / l, 0, -(q.x - p.x) / l], 0); });
  const mesh = body.mesh([material({ c: shape.floor.c, r: 0.75 }), photo(itsOwn(texture(picture)), kind ? 0.6 : image ? 0.85 : 0.75)]);
  mesh.name = 'floor'; mesh.receiveShadow = true; mesh.renderOrder = -3; mesh.userData.floor = true;
  return mesh;
}

// The ceiling, for somebody who stands under it. From above there is nothing there.
function ceilingOf(shape) {
  const b = shape.bounds, size = [Math.max(0.5, b[2] - b[0]), Math.max(0.5, b[3] - b[1])], ring = shape.floor.outline.map(p => new THREE.Vector2(p[0], p[1])), body = new Body();
  if (THREE.ShapeUtils.area(ring) < 0) ring.reverse();
  const at = ring.map(p => body.vertex(p.x, shape.top, p.y, 0, -1, 0, HERE, (p.x - b[0]) / size[0], (p.y - b[1]) / size[1]));
  THREE.ShapeUtils.triangulateShape(ring, []).forEach(t => body.triangle(at[t[0]], at[t[1]], at[t[2]], 0));
  const mesh = body.mesh([new THREE.MeshBasicMaterial({ color: '#f1efeb', map: itsOwn(texture(corners(shape, [b[0], b[1]], size, true))), transparent: true, opacity: 0 })]);
  mesh.name = 'ceiling'; mesh.visible = false; mesh.renderOrder = -1;
  return mesh;
}

// ---------- walls, with their doors and windows ----------

// The room's side of a wall stands on the measured surface; its thickness goes outward.
function wallOf(w, thick, real) {
  const group = new THREE.Group(); group.position.set(w.at[0], 0, w.at[1]); group.rotation.y = w.yaw * RAD;
  const x0 = w.x0 - w.grow[0], x1 = w.x1 + w.grow[1], back = w.sign * thick, foot = w.y0 < 0.01 ? -SLAB : w.y0;          // down past the floor's edge, so no light shows between the two
  // A picture of another size is of another wall: the plan has been worked out anew, and its pictures are still to come.
  const sheet = side => { const s = !w.own && real && real.walls.get(w.id + side); return s && s.picture && Math.abs(s.size[0] - (w.x1 - w.x0)) < 0.05 && Math.abs(s.size[1] - (w.y1 - w.y0)) < 0.05 ? s.picture : null; };
  const inner = sheet(''), outer = sheet('.back'), kinds = [material({ c: w.c, r: 0.95 })];
  const innerStuff = inner ? kinds.push(photo(inner)) - 1 : 0, outerStuff = outer ? kinds.push(photo(outer)) - 1 : 0;
  // Where on the picture of the room's side, or of the other one, a place on the wall is.
  const spot = (x, y, outside) => { const along = (x - w.x0) / Math.max(0.01, w.x1 - w.x0); return [(w.sign > 0) === outside ? along : 1 - along, (w.y1 - y) / Math.max(0.01, w.y1 - w.y0)]; };
  const known = h => (real && !w.own ? real.openings.get(h.id) : null);
  // A window behind a curtain is not a hole that can be seen: the wall's picture has the curtain.
  const covered = h => h.fill === 'glass' && !!inner && !!(known(h) || {}).covered, holes = w.holes.filter(h => !covered(h));
  const atFloor = w.y0 < 0.01, corner = [w.grow[0] > 0.01, w.grow[1] > 0.01];
  const body = new Body(p => {
    if (!((p.z - 0.001) * w.sign < 0 || Math.abs(p.z) < 0.001)) return 1;
    let l = 1;
    if (atFloor) l -= 0.30 * Math.exp(-Math.max(0, p.y) / 0.16);
    if (corner[0]) l -= 0.24 * Math.exp(-Math.max(0, p.x - w.x0) / 0.2);
    if (corner[1]) l -= 0.24 * Math.exp(-Math.max(0, w.x1 - p.x) / 0.2);
    return Math.max(0.5, l);
  });
  const face = (a, b, c, d) => [[0, -w.sign, innerStuff, false], [back, w.sign, outerStuff, true]].forEach(([z, n, stuff, outside]) =>
    body.quad([[a, c, z], [b, c, z], [b, d, z], [a, d, z]], [0, 0, n], stuff, [spot(a, c, outside), spot(b, c, outside), spot(b, d, outside), spot(a, d, outside)]));
  const edge = (a, b, nx, ny) => body.quad([[a[0], a[1], 0], [b[0], b[1], 0], [b[0], b[1], back], [a[0], a[1], back]], [nx, ny, 0], 0);
  // Between one hole's edge and the next, the wall is what the holes leave of its height.
  const near = [0.06, 0.16, 0.32, 0.65], ends = (corner[0] ? near.map(v => w.x0 + v) : []).concat(corner[1] ? near.map(v => w.x1 - v) : []).filter(v => v > x0 && v < x1);
  const cuts = [...new Set([x0, x1].concat(...holes.map(h => [h.x0, h.x1]), ends))].sort((a, b) => a - b);
  const column = (a, b, c, d) => { const ys = [c].concat(atFloor ? near.filter(v => v > c + 1e-4 && v < d - 1e-4) : [], d); for (let i = 1; i < ys.length; i++) face(a, b, ys[i - 1], ys[i]); };
  for (let i = 1; i < cuts.length; i++) {
    const a = cuts[i - 1], b = cuts[i]; if (b - a <= 1e-5) continue;
    let y = foot;
    holes.filter(h => h.x0 < (a + b) / 2 && h.x1 > (a + b) / 2).sort((m, n) => m.y0 - n.y0).forEach(h => { if (h.y0 > y + 1e-5) column(a, b, y, h.y0); y = Math.max(y, h.y1); });
    if (w.y1 > y + 1e-5) column(a, b, y, w.y1);
  }
  edge([x0, w.y1], [x1, w.y1], 0, 1); edge([x0, w.y0], [x0, w.y1], -1, 0); edge([x1, w.y0], [x1, w.y1], 1, 0);
  holes.forEach(h => { edge([h.x0, h.y0], [h.x0, h.y1], 1, 0); edge([h.x1, h.y0], [h.x1, h.y1], -1, 0); edge([h.x0, h.y1], [h.x1, h.y1], 0, -1); edge([h.x0, h.y0], [h.x1, h.y0], 0, 1); });
  const mesh = body.mesh(kinds); mesh.receiveShadow = true; mesh.userData.id = w.id; group.add(mesh);

  w.holes.forEach(h => {
    const k = known(h), shown = !!inner && !!k && k.seen > 0.35, mx = (h.x0 + h.x1) / 2, my = (h.y0 + h.y1) / 2;
    // The part of a wall's picture that shows this door or window.
    const print = (outside, stuff) => { const a = spot(h.x0, h.y1, outside), b = spot(h.x1, h.y0, outside); return { stuff, rect: [Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.max(a[0], b[0]), Math.max(a[1], b[1])] }; };
    const sheetAt = (z, mat) => { const part = new Body(), r = print(false, 0).rect, left = (w.sign < 0 ? h.x0 : h.x1) - mx, right = (w.sign < 0 ? h.x1 : h.x0) - mx, t = h.y1 - my, b = h.y0 - my;
      part.quad([[left, t, z], [right, t, z], [right, b, z], [left, b, z]], [0, 0, -w.sign], 0, [[r[0], r[1]], [r[2], r[1]], [r[2], r[3]], [r[0], r[3]]]); return part.mesh([mat]); };
    let pane;
    if (covered(h)) pane = sheetAt(-w.sign * 0.001 - back / 2, photo(inner));          // nothing new to see; it can still be picked
    else if (h.fill === 'glass') {
      // What was seen through it, as bright as it was; plain glass where no photo looked.
      pane = sheetAt(0, shown ? new THREE.MeshBasicMaterial({ map: inner, side: THREE.DoubleSide }) : new THREE.MeshBasicMaterial({ color: '#9fd0f0', transparent: true, opacity: 0.34, side: THREE.DoubleSide, depthWrite: false }));
      if (!shown) pane.material.userData.glass = 0.34;
    } else if (h.fill === 'leaf') {
      const front = w.sign < 0 ? 4 : 5, stuff = [material({ c: w.own || !real ? '#8a6a4a' : (k && k.color) || real.usual.door || '#8a6a4a', r: 0.7 })], prints = {}, behind = real && real.openings.get(h.id + '.back');
      if (shown) prints[front] = print(false, stuff.push(photo(inner)) - 1);
      if (outer && behind && behind.seen > 0.35) prints[9 - front] = print(true, stuff.push(photo(outer)) - 1);
      const part = new Body(); part.soft([h.x1 - h.x0, h.y1 - h.y0, 0.035], 0.004, 0, HERE, prints); pane = part.mesh(stuff); pane.userData.open = 1;
    } else {                                            // an open doorway: nothing to see, but it can be picked
      pane = new THREE.Mesh(new THREE.PlaneGeometry(h.x1 - h.x0, h.y1 - h.y0), new THREE.MeshBasicMaterial({ visible: false, side: THREE.DoubleSide })); pane.userData.unseen = true;
    }
    pane.position.set(mx, my, back / 2); pane.userData.id = h.id; group.add(pane);
  });
  group.userData = { id: w.id, out: V(w.out[0], 0, w.out[1]), mid: V(w.at[0], (w.y0 + w.y1) / 2, w.at[1]), shown: 1, hidden: false, leaves: group.children.filter(m => m.userData.open === 1) };
  return group;
}
// Shows as much of a wall as is there of it, 0 to 1. The glass in it goes with it, and a door by itself too.
function fade(group) {
  const u = group.userData;
  group.children.forEach(m => {
    if (m.userData.unseen) return;
    const k = u.shown * (m.userData.open == null ? 1 : m.userData.open);
    m.renderOrder = k < 1 ? (m.userData.id === u.id ? 1 : 2) : 0;
    [].concat(m.material).forEach(q => { const glass = q.userData.glass; q.opacity = (glass || 1) * k; if (!glass) { q.transparent = k < 1; q.depthWrite = k >= 1; } });
  });
}

// ---------- things ----------

const SIDES = { right: 0, left: 1, top: 2, bottom: 3, front: 4, back: 5 };

// The dark that gathers where a thing stands on the floor: a soft square, whose middle is stretched to the thing's size.
let contact = null;
function contactPicture() {
  if (contact) return contact;
  contact = texture(drawn(64, 64, x => {
    const d = x.createImageData(64, 64);
    for (let j = 0; j < 64; j++) for (let i = 0; i < 64; i++) { const u = Math.max(0, Math.abs(i - 31.5) - 7.5) / 24, v = Math.max(0, Math.abs(j - 31.5) - 7.5) / 24; d.data[(j * 64 + i) * 4 + 3] = 255 * Math.pow(1 - Math.min(1, Math.hypot(u, v)), 2.4); }
    x.putImageData(d, 0, 0);
  }));
  return contact;
}
function groundUnder(t, legs, floor) {
  const s = t.size, full = Math.min(0.3, 0.1 + s[1] * 0.2), x = s[0] / 2, z = s[2] / 2, inset = legs ? 0.1 : 0.02, a = t.yaw * RAD, right = [Math.cos(a), -Math.sin(a)], front = [Math.sin(a), Math.cos(a)];
  const on = (px, pz) => { let odd = false; for (let i = 0, j = floor.length - 1; i < floor.length; j = i++) { const p = floor[i], q = floor[j]; if ((p[1] > pz) !== (q[1] > pz) && px < (q[0] - p[0]) * (pz - p[1]) / (q[1] - p[1]) + p[0]) odd = !odd; } return odd; };
  // It ends where the floor does.
  const reach = (out, sign, half, along, wide) => { let free = 0; for (let r = 0.02; r <= full + 1e-6; r += 0.02) { if (![-0.8, 0, 0.8].every(q => on(t.at[0] + out[0] * sign * (half + r) + along[0] * wide * q, t.at[2] + out[1] * sign * (half + r) + along[1] * wide * q))) break; free = r; } return free; };
  const xs = [-x - reach(right, -1, x, front, z), -x + inset, x - inset, x + reach(right, 1, x, front, z)], zs = [-z - reach(front, -1, z, right, x), -z + inset, z - inset, z + reach(front, 1, z, right, x)];
  const share = r => 0.375 * (1 - r / full), us = [share(-x - xs[0]), 0.375, 0.625, 1 - share(xs[3] - x)], vs = [share(-z - zs[0]), 0.375, 0.625, 1 - share(zs[3] - z)], body = new Body();
  for (let j = 0; j < 3; j++) for (let i = 0; i < 3; i++) body.quad([[xs[i], 0, zs[j]], [xs[i + 1], 0, zs[j]], [xs[i + 1], 0, zs[j + 1]], [xs[i], 0, zs[j + 1]]], [0, 1, 0], 0, [[us[i], vs[j]], [us[i + 1], vs[j]], [us[i + 1], vs[j + 1]], [us[i], vs[j + 1]]]);
  const mesh = body.mesh([new THREE.MeshBasicMaterial({ map: contactPicture(), transparent: true, opacity: legs ? 0.36 : 0.62, depthWrite: false })]);
  mesh.name = 'dark'; mesh.position.y = 0.003; mesh.renderOrder = -2;
  return mesh;
}

// A thing with its photos on it. `t` is one of scene().things; `floor` the outline of the floor, or null when it stands on nothing.
export function thingOf(t, real, floor) {
  const own = t.own || !real, known = t.like || t.id, faces = own || !real.fronts ? {} : real.faces.get(known) || {}, top = own ? null : real.tops.get(known), first = t.parts[0], s = t.size, onFloor = t.at[1] < 0.05;
  const stuff = [], names = [], number = m => { const name = JSON.stringify([m.c, m.r, m.m, m.e, m.ei, m.two, m.plain]); let i = names.indexOf(name); if (i < 0) { i = names.push(name) - 1; stuff.push(m); } return i; };
  t.parts.forEach(q => number(q.m));
  const prints = {};
  if (top && first) prints[2] = { stuff: number({ c: top, r: first.m.r, m: first.m.m }) };          // a counter, a tabletop: a colour of its own
  Object.keys(faces).forEach(side => { if (side in SIDES) prints[SIDES[side]] = { stuff: stuff.length, rect: faces[side] }; });          // the photos come after all plain colours
  // Open shelves are no box: they are drawn as shelves unless there is a photo of what stands in them.
  const closed = !!first && !!first.s && first.s[0] > s[0] * 0.8 && first.s[1] > s[1] * 0.7 && first.s[2] > s[2] * 0.7, standing = !!first && (!!faces.front || (closed && Object.keys(faces).some(f => f !== 'top')));
  const body = new Body(onFloor ? p => 1 - 0.28 * Math.exp(-Math.max(0, p.y) / 0.14) : null);
  if (standing) body.soft(s, 0.008, number(first.m), { k: HERE.k, o: HERE.o, turn: HERE.turn, p: V(0, s[1] / 2, 0) }, prints, true);          // a cabinet, a refrigerator, an oven: a box with its own photos round it
  else t.parts.forEach(q => {
    // The top of a table is the widest part up there.
    if (prints[2] && q.s && (q.t === 'box' || q.t === 'soft') && !q.e && q.p[1] + q.s[1] / 2 > s[1] - 0.02 && q.s[0] > s[0] * 0.85 && q.s[2] > s[2] * 0.85) body.soft(q.s, q.t === 'soft' ? q.r || 0.02 : 0.006, number(q.m), placeOf(q), { 2: prints[2] }, true);
    else body.part(q, number(q.m));
  });
  const kinds = stuff.map(material); if (Object.keys(faces).length) kinds.push(photo(real.fronts, 0.8));
  const group = new THREE.Group(), mesh = body.mesh(kinds);
  mesh.castShadow = mesh.receiveShadow = true; mesh.renderOrder = -1;
  group.add(mesh); group.position.set(t.at[0], t.at[1], t.at[2]); group.rotation.y = t.yaw * RAD; group.userData = { id: t.id, body: mesh, size: s, hangs: t.at[1] > 0.4 && s[2] < 0.2 };
  if (floor && onFloor && s[1] > 0.12) {
    const legs = !standing && !t.parts.some(q => q.s && q.p[1] - q.s[1] / 2 < 0.13 && q.s[0] * q.s[2] > s[0] * s[2] * 0.4);          // on legs when nothing broad of it is near the floor
    group.add(groundUnder(t, legs, floor));
  }
  return group;
}
// A thing of the catalogue, by itself.
export function furniture(o, color) { return thingOf({ id: o.id || '', at: [0, 0, 0], yaw: 0, size: o.size, parts: shapes.parts(o, color), own: true }, null, null); }

// A flat line round a rectangle with round corners, in metres, standing up and facing +z.
function ring(wide, high, line, corner) {
  const steps = 6, r = Math.min(corner, wide / 2, high / 2), at = [], index = [];
  [[1, 1], [-1, 1], [-1, -1], [1, -1]].forEach(([tx, ty], k) => {
    for (let i = 0; i <= steps; i++) { const a = (k + i / steps) * Math.PI / 2; [r, Math.max(0.002, r - line)].forEach(q => at.push(tx * (wide / 2 - r) + Math.cos(a) * q, ty * (high / 2 - r) + Math.sin(a) * q, 0)); }
  });
  for (let i = 0, n = at.length / 6; i < n; i++) { const a = i * 2, b = (i + 1) % n * 2; index.push(a, b, a + 1, b, b + 1, a + 1); }
  const g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(at, 3)); g.setIndex(index);
  return new THREE.Mesh(g, new THREE.MeshBasicMaterial({ color: '#14c3af', side: THREE.DoubleSide, transparent: true }));
}

// ---------- the whole room ----------

const GLOW = new THREE.Color().setRGB(0.02, 0.30, 0.27, THREE.SRGBColorSpace), HALF = GLOW.clone().multiplyScalar(0.45), DARK = new THREE.Color(0);
const eyeTo = V(), spotOf = V();

export class Room3D {
  constructor() { this.group = new THREE.Group(); this.walls = []; this.things = new Map(); this.hits = []; this.floor = this.lid = this.real = this.shape = this.marked = this.hovered = null; this.under = 0; this.faint = false; }

  // Shows a room. Only what is no longer as it was is made anew, so a moved chair does not cost a new room.
  //   real    the pictures of the real surfaces, or null for plain colours
  //   seen    the colours to use where there are no pictures
  //   look    { things: whether to show the furniture, points: ids shown by their measured points instead, or null }
  set(room, real, seen, look) {
    const shape = this.shape = shapes.scene(room, real ? real.seen : seen || {}), b = shape.bounds, n = real ? real.number : 0, points = look && look.points;
    this.real = real; this.faint = !!points;
    this.middle = V((b[0] + b[2]) / 2, 0, (b[1] + b[3]) / 2); this.reach = Math.hypot(Math.max(0.5, b[2] - b[0]), Math.max(0.5, b[3] - b[1]));
    const key = JSON.stringify([n, shape.floor, b, shape.top, room.floor.material, shape.walls.map(w => [w.at, w.yaw, w.x0, w.x1, w.y0, w.y1, w.holes])]);
    if (key !== this.key) {
      this.key = key; [this.floor, this.lid].forEach(m => m && this.drop(m));
      this.floor = floorOf(shape, real, room.floor.material); this.lid = ceilingOf(shape); this.under = 0; this.group.add(this.floor, this.lid);
    }
    this.floor.position.y = points ? -0.05 : 0;          // the measured points lie on it
    const old = new Map(this.walls.map(w => [w.userData.id, w]));
    this.walls = shape.walls.map(w => {
      const k = n + JSON.stringify(w), was = old.get(w.id); if (was && was.userData.key === k) { old.delete(w.id); return was; }
      const g = wallOf(w, shape.thick, real); g.userData.key = k; if (was) { g.userData.shown = was.userData.shown; fade(g); } this.group.add(g); return g;
    });
    old.forEach(w => this.drop(w));
    const gone = new Map(this.things); this.things = new Map();
    if (!look || look.things !== false) shape.things.forEach(t => {
      const k = n + JSON.stringify([t, shape.floor.outline.length, key.length]); let g = gone.get(t.id);
      if (g && g.userData.key === k) { gone.delete(t.id); g.position.set(t.at[0], t.at[1], t.at[2]); } else {
        g = thingOf(t, real, shape.floor.outline); g.userData.key = k;
        const s = t.size, box = new THREE.Mesh(new THREE.BoxGeometry(s[0], s[1], s[2]), new THREE.MeshBasicMaterial({ visible: false }));          // unseen, so a table can be picked up by the air under it
        box.position.y = s[1] / 2; box.userData.id = t.id; g.add(box); g.userData.box = box; this.group.add(g);
      }
      g.children.forEach(m => { if (m !== g.userData.box) m.visible = !(points && points.has(t.id)); });
      this.things.set(t.id, g);
    });
    gone.forEach(t => this.drop(t));
    this.hits = [...this.things.values()].map(g => g.userData.box);
    const marked = this.marked, hovered = this.hovered; this.marked = this.hovered = null; if (this.frame && !this.frame.parent) this.frame = null;
    this.mark(marked); this.hover(hovered);
    this.group.updateMatrixWorld(true);
  }

  part(id) {
    const t = this.things.get(id); if (t) return t.userData.body;
    for (const w of this.walls) { const m = w.children.find(c => c.userData.id === id); if (m) return m; }
    return null;
  }
  // Lights something up: as much as the picked thing is, half as much for what the pointer is over, or not at all.
  tint(id) {
    const m = this.part(id); if (!m) return;
    const glow = id === this.marked ? GLOW : id === this.hovered ? HALF : null;
    [].concat(m.material).forEach(q => {
      if (q.userData.lamp || q.visible === false) return;
      if (q.emissive) q.emissive.copy(glow || DARK); else if (!q.userData.glass) q.color.set(glow === GLOW ? '#6fd8c4' : glow ? '#b7ece1' : '#ffffff');          // the view in a window shines by itself
    });
  }
  mark(id) {
    const was = this.marked; id = id || null; if (was === id) return;
    this.marked = id;
    if (this.frame) { this.frame.removeFromParent(); this.frame.geometry.dispose(); this.frame.material.dispose(); this.frame = null; }
    const t = this.things.get(id);
    if (t) {                                            // a bright line round its place on the floor, or round the face of one that hangs on a wall
      const { size: s, hangs } = t.userData, f = this.frame = ring(s[0] + 0.1, (hangs ? s[1] : s[2]) + 0.1, 0.03, 0.06);
      if (hangs) f.position.set(0, s[1] / 2, s[2] / 2 + 0.012); else { f.position.y = 0.018; f.rotation.x = -Math.PI / 2; }
      f.name = 'ring'; t.add(f);
    }
    if (was) this.tint(was); if (id) this.tint(id);
  }
  hover(id) { const was = this.hovered; id = id || null; if (was === id) return; this.hovered = id; if (was) this.tint(was); if (id) this.tint(id); }

  // Walls between the eye and the room fade away, so the inside can be seen. For somebody who stands `inside`
  // every wall is there, and the ceiling too, but a door gives way as they come near. Without an eye all is
  // shown. Says whether anything is not as it was.
  see(eye, inside, seconds) {
    if (!this.shape) return false;
    const step = seconds > 5 ? 1 : 1 - Math.exp(-seconds * 11), full = this.faint ? 0.12 : 1, gone = this.faint ? 0.02 : 0.07; let news = false;
    const toward = (now, goal) => { if (now === goal) return now; news = true; return Math.abs(goal - now) < 0.004 ? goal : now + (goal - now) * step; };
    this.walls.forEach(w => {
      const u = w.userData, was = news; news = false;
      u.hidden = !inside && !!eye && eyeTo.copy(eye).sub(u.mid).dot(u.out) > 0; u.shown = toward(u.shown, u.hidden ? gone : full);
      u.leaves.forEach(p => { p.userData.open = toward(p.userData.open, inside && Math.hypot(p.getWorldPosition(spotOf).x - eye.x, spotOf.z - eye.z) < 1.15 ? 0.1 : 1); });
      if (news) fade(w); news = news || was;
    });
    const lid = toward(this.under, inside ? 1 : 0);
    if (lid !== this.under) { this.under = lid; this.lid.visible = lid > 0; this.lid.material.opacity = lid; }
    return news;
  }

  drop(part) {
    const shared = m => m === contact || (!!this.real && (m === this.real.fronts || [...this.real.walls.values()].some(w => w.picture === m)));
    part.traverse(o => { if (o.geometry) o.geometry.dispose(); [].concat(o.material || []).forEach(m => { if (m.map && m.map.userData.mine && !shared(m.map)) m.map.dispose(); m.dispose(); }); });
    part.removeFromParent();
  }
  clear() { [this.floor, this.lid].concat(this.walls, [...this.things.values()]).forEach(p => p && this.drop(p)); this.walls = []; this.things = new Map(); this.hits = []; this.floor = this.lid = this.shape = this.key = this.marked = this.hovered = this.frame = null; }
}
