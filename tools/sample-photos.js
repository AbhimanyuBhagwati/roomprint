// Photos and depth maps of the made-up sample room, as a phone would have taken them.
//
// A small renderer. The light on every dot is gathered from the windows and from whatever
// stands round it, so corners are dim and furniture stands in soft shadow. The furniture is
// the same as in the app's own 3D (roomprint-shapes.js). What is only painted on here, the
// rug, the grain of the floor, the framed prints, the curtains, is in no table of the scan:
// the app has to find it in the photos, as it does in a real room.
//
//   render(room, views)  ->  [{ width, height, rgb: Buffer, depth: Float32Array }]
//
// room:  { W, D, H, things: [{ kind, at: [x, y, z] of its foot, yaw in radians, parts }], holes, rug }
// views: [{ at, right, up, ahead, f, width, height, depth: [w, h] }], upright pictures

'use strict';
const os = require('os');
const { Worker, isMainThread, parentPort, workerData } = require('worker_threads');

const lin = v => (v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4));
const unlin = v => (v <= 0.0031308 ? v * 12.92 : 1.055 * Math.pow(v, 1 / 2.4) - 0.055);
const paint = hex => [1, 3, 5].map(i => lin(parseInt(hex.slice(i, i + 2), 16) / 255));
const mix = (a, b, t) => a + (b - a) * t, clamp = v => (v < 0 ? 0 : v > 1 ? 1 : v), frac = v => v - Math.floor(v), ease = (a, b, v) => { const t = clamp((v - a) / (b - a)); return t * t * (3 - 2 * t); };
const dice = (x, y) => { let h = (Math.imul(x | 0, 374761393) + Math.imul(y | 0, 668265263)) | 0; h = Math.imul(h ^ (h >>> 13), 1274126177); return ((h ^ (h >>> 16)) >>> 0) / 4294967296; };
function noise(x, y) {
  const i = Math.floor(x), j = Math.floor(y), u = x - i, v = y - j, a = u * u * (3 - 2 * u), b = v * v * (3 - 2 * v);
  return mix(mix(dice(i, j), dice(i + 1, j), a), mix(dice(i, j + 1), dice(i + 1, j + 1), a), b);
}
const cloud = (x, y) => noise(x, y) * 0.55 + noise(x * 2.1 + 7, y * 2.1 + 3) * 0.3 + noise(x * 4.3 + 1, y * 4.3 + 9) * 0.15;

// ---------- what the room is made of ----------

const OAK = paint('#c39a6b'), WHITE = paint('#f5f3ee'), WALL = paint('#efeae0'), SAGE = paint('#b7c3b4'), CEILING = paint('#f6f5f1');
const CREAM = paint('#ebe2d0'), RUST = paint('#b5583c'), NAVY = paint('#34495c'), DOOR = paint('#8a5d3b'), LINEN = paint('#ded5c4'), INK = paint('#2a2c2e'), BRASS = paint('#b08d57');
const out = [0, 0, 0];          // the colour the last question was answered with
const set = (c, k = 1) => { out[0] = c[0] * k; out[1] = c[1] * k; out[2] = c[2] * k; };
const over = (c, k) => { out[0] = mix(out[0], c[0], k); out[1] = mix(out[1], c[1], k); out[2] = mix(out[2], c[2], k); };

/// Wood: `u` metres along its grain, `v` across it.
function wood(c, u, v, seed) {
  const s = seed * 17.3, streak = cloud(u * 1.3 + s, v * 34 + s), fine = noise(u * 11 + s, v * 430), ring = 0.5 + 0.5 * Math.sin(v * 70 + cloud(u * 0.8 + s, v * 6) * 11);
  set(c, 0.76 + 0.3 * streak + 0.08 * fine + 0.07 * ring);
}
function planks(x, z) {
  const w = 0.16, long = 1.9, row = Math.floor(z / w), a = x + dice(row, 7) * long, n = Math.floor(a / long), own = dice(row * 31 + n, 5);
  wood(OAK, x, z, own * 40 + row);
  const k = 0.84 + 0.27 * own, dz = Math.min(frac(z / w), 1 - frac(z / w)) * w, dx = Math.min(frac(a / long), 1 - frac(a / long)) * long, d = Math.min(dz, dx);
  const line = mix(0.3, 1, ease(0.0008, 0.0035, d));
  out[0] *= k * line; out[1] *= k * line * mix(0.97, 1.02, own); out[2] *= k * line * mix(0.9, 1.05, own);
}
function floor(room, x, z) {
  const r = room.rug, dx = Math.min(x - r.x0, r.x1 - x), dz = Math.min(z - r.z0, r.z1 - z), e = Math.min(dx, dz);
  planks(x, z);
  if (e <= 0) return;
  if (dx < 0.045) {          // its fringe, with the floor between the threads
    if (Math.abs(frac(z / 0.011 + 0.25 * noise(x * 60, z * 90)) - 0.5) < 0.33) set(CREAM, 0.94); else { out[0] *= 0.6; out[1] *= 0.6; out[2] *= 0.6; }
    return;
  }
  const f = dx - 0.045, b = Math.min(f, dz);
  set(CREAM);
  if (b > 0.05 && b < 0.085) set(NAVY); else if (b > 0.105 && b < 0.117) set(RUST);
  if (b > 0.15) {          // diamonds that fill the field exactly
    const wide = r.x1 - r.x0 - 0.39, deep = r.z1 - r.z0 - 0.3, p = frac((x - r.x0 - 0.195) / wide * Math.round(wide / 0.32)), q = frac((z - r.z0 - 0.15) / deep * Math.round(deep / 0.32)), d = Math.abs(p - 0.5) + Math.abs(q - 0.5);
    if (Math.abs(d - 0.5) < 0.038) set(RUST); else if (d < 0.1) set(NAVY); else if (d > 0.2 && d < 0.235) set(NAVY, 1.5);
  }
  const weave = 0.86 + 0.16 * noise(x * 330, z * 330) + 0.06 * Math.sin(z * 1100) + 0.08 * cloud(x * 5, z * 5);
  out[0] *= weave; out[1] *= weave; out[2] *= weave;
}
/// What is out there, in the direction one looks.
function outside(dx, dy, dz) {
  const turn = Math.atan2(dx, dz), high = Math.atan2(dy, Math.hypot(dx, dz)), hill = 0.03 + 0.17 * cloud(turn * 4 + 20, 1), leaf = cloud(turn * 26, high * 26);
  const t = clamp(high / 0.8);
  set([mix(1.5, 0.62, t), mix(1.62, 0.98, t), mix(1.7, 1.6, t)]);
  over([1.75, 1.75, 1.72], 0.55 * ease(0.42, 0.72, cloud(turn * 3 + 5, high * 7 + 2)));
  const trees = 1 - ease(hill - 0.025, hill + 0.025, high + (leaf - 0.5) * 0.09);
  over([0.17 + 0.3 * leaf, 0.27 + 0.42 * leaf, 0.10 + 0.14 * leaf], trees);
  if (high < -0.12) over([0.42 + 0.1 * leaf, 0.56 + 0.12 * leaf, 0.25], ease(-0.12, -0.2, -Math.abs(high)) || 0.7);
}
function print(u, v, w, h, look) {          // a framed print: 0...1 across and up
  const x = u * w, y = v * h, e = Math.min(x, w - x, y, h - y);
  if (e < 0.018) { set(look.frame, 0.8 + 0.3 * noise(x * 90, y * 90)); return; }
  if (e < 0.02 || e < 0.075) { set(WHITE, e < 0.024 ? 0.7 : 0.97); return; }
  const a = (x - 0.075) / (w - 0.15), b = (y - 0.075) / (h - 0.15);
  look.draw(a, b);
}
const PRINTS = {
  hills: { frame: INK, draw(a, b) {
    set([0.86, 0.72, 0.55]); if (Math.hypot((a - 0.68) * 1.5, b - 0.72) < 0.13) set(paint('#d9764a'));
    [[0.62, '#c9b79a', 3, 0], [0.46, '#8fa39a', 4, 5], [0.3, '#4f6f72', 3.4, 9], [0.15, '#28414c', 5, 14]].forEach(l => { if (b < l[0] + 0.16 * (cloud(a * l[2] + l[3], l[3]) - 0.5)) set(paint(l[1])); });
  } },
  shapes: { frame: OAK, draw(a, b) {
    set(paint('#eee4d2')); if (Math.hypot(a - 0.42, (b - 0.62) * 1.35) < 0.24) set(RUST);
    if (a > 0.5 && a < 0.82 && b > 0.18 && b < 0.18 + 0.5 * Math.sqrt(Math.max(0, 1 - Math.pow((a - 0.66) / 0.16, 2)))) set(NAVY); if (a > 0.16 && a < 0.6 && b > 0.13 && b < 0.2) set(paint('#d3a24c'));
  } }
};
/// A wall: `a` metres along it and `y` up. Answers whether one looks out there.
function wall(room, name, a, y, dx, dy, dz) {
  const long = name === 'top' || name === 'bottom' ? room.W : room.D;
  set(name === 'bottom' ? SAGE : WALL, 0.985 + 0.03 * noise(a * 2.2 + 3, y * 2.2));
  if (y < 0.095) set(WHITE, y < 0.004 ? 0.35 : y > 0.088 ? 0.72 : 1);
  for (const p of room.prints) if (p.wall === name && a > p.a - p.w / 2 && a < p.a + p.w / 2 && y > p.y - p.h / 2 && y < p.y + p.h / 2) {
    const flip = name === 'bottom' || name === 'left', u = (a - p.a) / p.w + 0.5;
    print(flip ? 1 - u : u, (y - p.y) / p.h + 0.5, p.w, p.h, PRINTS[p.look]);
  }
  for (const h of room.holes) {
    if (h.wall !== name) continue;
    const e = Math.max(h.a - a, a - h.b, y - h.y1, h.kind === 'window' ? h.y0 - y : -1), trim = h.kind === 'opening' ? 0 : 0.065;
    if (e < trim && e >= 0) set(WHITE, e > trim - 0.006 ? 0.72 : e < 0.004 ? 0.6 : 0.97);
    if (e >= 0) continue;
    if (h.kind === 'window') {
      const w = h.b - h.a, x = a - h.a, z = y - h.y0, high = h.y1 - h.y0, panes = w > 1.3 ? 3 : 2, bar = Math.min(...Array.from({ length: panes - 1 }, (_, i) => Math.abs(x - w * (i + 1) / panes)));
      const edge = Math.min(x, w - x, z, high - z);
      if (edge < 0.045 || bar < 0.022) { set(WHITE, edge < 0.004 || (edge > 0.041 && edge < 0.045) ? 0.62 : 0.98); continue; }
      outside(dx, dy, dz); return true;
    }
    if (h.kind === 'door') {
      const u = a - h.a, w = h.b - h.a, v = y, m = Math.min(u, w - u);
      wood(DOOR, y, a, 3);
      if (m < 0.004 || v > h.y1 - 0.004 || v < 0.006) { set(INK, 0.6); continue; }
      const col = u < w / 2 ? u - 0.1 : w - u - 0.1, wide = w / 2 - 0.145;
      for (const [lo, hi] of [[0.2, 0.92], [1.06, 1.9]]) {
        const d = Math.min(col, wide - col, v - lo, hi - v);
        if (d > 0) { const k = d < 0.012 ? 0.62 : d < 0.03 ? 1.16 : 1; out[0] *= k; out[1] *= k; out[2] *= k; }
      }
      if (Math.hypot(u - 0.065, v - 1.02) < 0.026 || (u > 0.06 && u < 0.17 && Math.abs(v - 1.02) < 0.009)) set(BRASS, 1.1);
    }
  }
  for (const c of room.curtains) if (c.wall === name) {
    if (Math.abs(y - 2.36) < 0.011 && a > c.a - 0.1 && a < c.b + 0.1) set(INK, 1.4);
    for (const [from, to] of [[c.a, c.a + c.w], [c.b - c.w, c.b]]) if (a > from && a < to && y > 0.03 && y < 2.35) {
      const fold = (a - from) / 0.075 + 0.35 * noise(y * 1.1, from * 9), k = 0.78 + 0.24 * Math.pow(0.5 + 0.5 * Math.cos(fold * 2 * Math.PI), 0.8);
      set(LINEN, k * (0.95 + 0.08 * noise(a * 380, y * 380)));
    }
  }
  return a < 0 || a > long;
}

// ---------- where a ray ends ----------

const T = new Float64Array(1), N = new Float64Array(3);
/// The furniture as simple bodies in their own frames, one bunch for each thing, with a box round it.
function bodies(room) {
  const turnX = a => [1, 0, 0, 0, Math.cos(a), -Math.sin(a), 0, Math.sin(a), Math.cos(a)], turnY = a => [Math.cos(a), 0, Math.sin(a), 0, 1, 0, -Math.sin(a), 0, Math.cos(a)], turnZ = a => [Math.cos(a), -Math.sin(a), 0, Math.sin(a), Math.cos(a), 0, 0, 0, 1];
  const mul = (p, q) => [0, 1, 2].flatMap(r => [0, 1, 2].map(c => p[r * 3] * q[c] + p[r * 3 + 1] * q[3 + c] + p[r * 3 + 2] * q[6 + c])), act = (m, v) => [0, 1, 2].map(r => m[r * 3] * v[0] + m[r * 3 + 1] * v[1] + m[r * 3 + 2] * v[2]);
  return room.things.map((thing, n) => {
    const yaw = turnY(thing.yaw), box = [1e9, 1e9, 1e9, -1e9, -1e9, -1e9];
    const parts = thing.parts.map((part, i) => {
      const e = part.e || [0, 0, 0], own = part.yxz ? mul(mul(turnY(e[1]), turnX(e[0])), turnZ(e[2])) : mul(mul(turnX(e[0]), turnY(e[1])), turnZ(e[2])), R = mul(yaw, own), at = act(yaw, part.p).map((v, k) => v + thing.at[k]);
      const k = part.k || [1, 1, 1], o = part.o || [0, 0, 0], half = part.t === 'ball' ? [part.r, part.r, part.r] : part.t === 'tube' ? [Math.max(part.r0, part.r1), part.h / 2, Math.max(part.r0, part.r1)] : part.s.map(v => v / 2);
      for (let c = 0; c < 8; c++) { const p = act(R, half.map((v, d) => o[d] + k[d] * (c >> d & 1 ? v : -v))); for (let d = 0; d < 3; d++) { box[d] = Math.min(box[d], p[d] + at[d] - 1e-4); box[d + 3] = Math.max(box[d + 3], p[d] + at[d] + 1e-4); } }
      const soft = part.t === 'soft' ? Math.min(part.r, half[0], half[1], half[2]) : 0, m = part.m;
      const cloth = part.t === 'soft' && /sofa|chair/.test(thing.kind), grain = half[0] >= half[2] ? (half[0] >= half[1] ? 0 : 1) : half[2] >= half[1] ? 2 : 1;
      return { t: part.t, R, at, k, o, half, soft, r0: part.r0, r1: part.r1, h: part.h, open: part.open, c: paint(m.c), gloss: thing.kind === 'tv', look: thing.kind === 'tv' ? 'screen' : cloth ? 'cloth' : /table/.test(thing.kind) || (thing.wood && !/^#9a9a98|^#4a4a48/.test(m.c)) ? 'wood' : 'paint', grain, seed: n * 13 + i };
    });
    return { box, parts };
  });
}
function hitBox(ox, oy, oz, dx, dy, dz, hx, hy, hz, far) {
  const ix = 1 / dx, iy = 1 / dy, iz = 1 / dz, ax = Math.abs(ix) * hx, ay = Math.abs(iy) * hy, az = Math.abs(iz) * hz, nx = -ix * ox, ny = -iy * oy, nz = -iz * oz;
  const a = Math.max(nx - ax, ny - ay, nz - az), b = Math.min(nx + ax, ny + ay, nz + az);
  if (!(a < b) || b < 1e-4 || a > far || a < 1e-4) return false;
  T[0] = a; N[0] = N[1] = N[2] = 0;
  if (a === nx - ax) N[0] = -Math.sign(dx); else if (a === ny - ay) N[1] = -Math.sign(dy); else N[2] = -Math.sign(dz);
  return true;
}
/// A box whose edges are round: walked toward in steps that can never go too far.
function hitSoft(ox, oy, oz, dx, dy, dz, p, far) {
  const [hx, hy, hz] = p.half, r = p.soft, ix = hx - r, iy = hy - r, iz = hz - r;
  if (!hitBox(ox, oy, oz, dx, dy, dz, hx, hy, hz, far)) return false;
  let t = T[0];
  for (let i = 0; i < 48 && t < far; i++) {
    const x = ox + dx * t, y = oy + dy * t, z = oz + dz * t, qx = Math.abs(x) - ix, qy = Math.abs(y) - iy, qz = Math.abs(z) - iz, ax = Math.max(qx, 0), ay = Math.max(qy, 0), az = Math.max(qz, 0);
    const d = Math.sqrt(ax * ax + ay * ay + az * az) + Math.min(Math.max(qx, qy, qz), 0) - r;
    if (d < 0.0004) {
      T[0] = t;
      if (ax + ay + az > 0) { N[0] = ax * Math.sign(x); N[1] = ay * Math.sign(y); N[2] = az * Math.sign(z); }
      return true;
    }
    if (qx > r + 0.01 || qy > r + 0.01 || qz > r + 0.01) return false;
    t += d;
  }
  return false;
}
function hitTube(ox, oy, oz, dx, dy, dz, p, far) {
  const h = p.h / 2, k = (p.r1 - p.r0) / p.h, m = (p.r0 + p.r1) / 2; let best = far, found = false;
  const a = dx * dx + dz * dz - k * k * dy * dy, w = m + k * oy, b = ox * dx + oz * dz - w * k * dy, c = ox * ox + oz * oz - w * w, q = b * b - a * c;
  if (q > 0 && Math.abs(a) > 1e-12) for (const s of [-1, 1]) {
    const t = (-b + s * Math.sqrt(q)) / a, y = oy + dy * t;
    if (t > 1e-4 && t < best && Math.abs(y) <= h) { best = t; found = true; N[0] = ox + dx * t; N[2] = oz + dz * t; N[1] = -k * Math.hypot(N[0], N[2]); }
  }
  if (!p.open && Math.abs(dy) > 1e-9) for (const s of [-1, 1]) {
    const t = (s * h - oy) / dy, x = ox + dx * t, z = oz + dz * t, r = s < 0 ? p.r0 : p.r1;
    if (t > 1e-4 && t < best && x * x + z * z <= r * r) { best = t; found = true; N[0] = N[2] = 0; N[1] = s; }
  }
  if (found) T[0] = best;
  return found;
}
function hitBall(ox, oy, oz, dx, dy, dz, r, far) {
  const a = dx * dx + dy * dy + dz * dz, b = ox * dx + oy * dy + oz * dz, c = ox * ox + oy * oy + oz * oz - r * r, q = b * b - a * c;
  if (q <= 0) return false;
  const t = (-b - Math.sqrt(q)) / a;
  if (!(t > 1e-4 && t < far)) return false;
  T[0] = t; N[0] = ox + dx * t; N[1] = oy + dy * t; N[2] = oz + dz * t; return true;
}
const hit = { t: 0, part: null, face: '', nx: 0, ny: 0, nz: 0, lx: 0, ly: 0, lz: 0 };
/// The first piece of furniture a ray meets before `far`. With `any`, whether there is one at all.
function furniture(groups, ox, oy, oz, dx, dy, dz, far, any) {
  const ix = 1 / dx, iy = 1 / dy, iz = 1 / dz; let best = far; hit.part = null;
  for (let g = 0; g < groups.length; g++) {
    const b = groups[g].box, x0 = (b[0] - ox) * ix, x1 = (b[3] - ox) * ix, y0 = (b[1] - oy) * iy, y1 = (b[4] - oy) * iy, z0 = (b[2] - oz) * iz, z1 = (b[5] - oz) * iz;
    const near = Math.max(Math.min(x0, x1), Math.min(y0, y1), Math.min(z0, z1)), end = Math.min(Math.max(x0, x1), Math.max(y0, y1), Math.max(z0, z1));
    if (near > end || end < 1e-4 || near > best) continue;
    const parts = groups[g].parts;
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i], R = p.R, a = ox - p.at[0], c = oy - p.at[1], d = oz - p.at[2], k = p.k, o = p.o;
      const lx = (R[0] * a + R[3] * c + R[6] * d - o[0]) / k[0], ly = (R[1] * a + R[4] * c + R[7] * d - o[1]) / k[1], lz = (R[2] * a + R[5] * c + R[8] * d - o[2]) / k[2];
      const mx = (R[0] * dx + R[3] * dy + R[6] * dz) / k[0], my = (R[1] * dx + R[4] * dy + R[7] * dz) / k[1], mz = (R[2] * dx + R[5] * dy + R[8] * dz) / k[2];
      const met = p.t === 'box' ? hitBox(lx, ly, lz, mx, my, mz, p.half[0], p.half[1], p.half[2], best) : p.t === 'soft' ? hitSoft(lx, ly, lz, mx, my, mz, p, best) : p.t === 'tube' ? hitTube(lx, ly, lz, mx, my, mz, p, best) : hitBall(lx, ly, lz, mx, my, mz, p.half[0], best);
      if (!met) continue;
      if (any) return true;
      best = T[0]; hit.part = p; hit.lx = lx + mx * best; hit.ly = ly + my * best; hit.lz = lz + mz * best;
      const nx = N[0] / k[0], ny = N[1] / k[1], nz = N[2] / k[2], wx = R[0] * nx + R[1] * ny + R[2] * nz, wy = R[3] * nx + R[4] * ny + R[5] * nz, wz = R[6] * nx + R[7] * ny + R[8] * nz, l = Math.hypot(wx, wy, wz) || 1;
      hit.nx = wx / l; hit.ny = wy / l; hit.nz = wz / l;
    }
  }
  hit.t = best;
  return !!hit.part;
}
/// Where a ray from inside the room ends, on a thing or on what the room is built of.
function first(room, groups, ox, oy, oz, dx, dy, dz) {
  const tx = dx > 0 ? (room.W - ox) / dx : dx < 0 ? -ox / dx : 1e9, ty = dy > 0 ? (room.H - oy) / dy : dy < 0 ? -oy / dy : 1e9, tz = dz > 0 ? (room.D - oz) / dz : dz < 0 ? -oz / dz : 1e9, t = Math.min(tx, ty, tz);
  if (furniture(groups, ox, oy, oz, dx, dy, dz, t, false)) { hit.face = ''; return; }
  hit.t = t; hit.nx = hit.ny = hit.nz = 0;
  if (t === ty) { hit.face = dy > 0 ? 'ceiling' : 'floor'; hit.ny = -Math.sign(dy); } else if (t === tx) { hit.face = dx > 0 ? 'right' : 'left'; hit.nx = -Math.sign(dx); } else { hit.face = dz > 0 ? 'bottom' : 'top'; hit.nz = -Math.sign(dz); }
}
/// The colour of what `hit` tells of; whether it shines by itself (a view out of a window, the hall beyond).
function colour(room, x, y, z, dx, dy, dz) {
  if (hit.part) {
    const p = hit.part, u = hit.lx, v = hit.ly, w = hit.lz;
    if (p.look === 'wood') { const g = p.grain; wood(p.c, g === 0 ? u : g === 1 ? v : w, (g === 0 ? w : u) + (g === 1 ? w : v) * 0.7, p.seed); }
    else if (p.look === 'cloth') set(p.c, 0.86 + 0.2 * noise((u + v) * 300, (w - v) * 300) + 0.08 * cloud(u * 7 + p.seed, (v + w) * 7));
    else set(p.c, 0.98 + 0.04 * noise(u * 5 + p.seed, (v + w) * 5));
    return false;
  }
  if (hit.face === 'floor') { floor(room, x, z); return false; }
  if (hit.face === 'ceiling') { set(CEILING); return false; }
  const a = hit.face === 'top' || hit.face === 'bottom' ? x : z;
  for (const h of room.holes) if (h.kind === 'opening' && h.wall === hit.face && a > h.a && a < h.b && y > h.y0 && y < h.y1) {
    // The hall beyond: a box with the same floor, dimmer than the room.
    const deep = 1.35, lo = h.a - 0.7, hi = h.b + 1.4, tx = deep / Math.abs(dx), ty = dy > 0 ? (2.45 - y) / dy : dy < 0 ? -y / dy : 1e9, tz = dz > 0 ? (hi - z) / dz : dz < 0 ? (lo - z) / dz : 1e9, t = Math.min(tx, ty, tz), px = x + dx * t, py = y + dy * t, pz = z + dz * t;
    if (t === ty && dy < 0) planks(px, pz); else set(t === ty ? CEILING : WALL);
    if (t !== ty && py < 0.095) set(WHITE);
    const k = 0.5 * (0.72 + 0.28 * ease(0, 0.5, Math.min(pz - lo, hi - pz, py + 0.15, 2.6 - py))) * mix(1, 0.72, clamp((px - x) / deep));
    out[0] *= k; out[1] *= k * 0.985; out[2] *= k * 0.95; hit.t += t;
    return true;
  }
  return wall(room, hit.face, a, y, dx, dy, dz);
}

// ---------- the light ----------

const SKY = [1.0, 1.06, 1.16], REST = [0.30, 0.285, 0.26];          // what a window sends in, and what all further bounces come to
const light = [0, 0, 0];
/// Light that comes straight in at the windows, `n` x `n` looks at each, in shares of a sheet of paper lying in the open.
function daylight(room, groups, x, y, z, nx, ny, nz, n, seed) {
  let r = 0, g = 0, b = 0;
  for (let w = 0; w < room.panes.length; w++) {
    const p = room.panes[w]; let sum = 0;
    for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) {
      const s = p.a + (p.b - p.a) * (i + dice(seed + w * 7, i * n + j)) / n, h = p.y0 + (p.y1 - p.y0) * (j + dice(seed + w * 7 + 3, j * n + i)) / n;
      const vx = (p.along === 0 ? s : p.at) - x, vy = h - y, vz = (p.along === 0 ? p.at : s) - z, d2 = vx * vx + vy * vy + vz * vz, d = Math.sqrt(d2), here = (vx * nx + vy * ny + vz * nz) / d, there = Math.abs(p.along === 0 ? vz : vx) / d;
      if (here <= 0 || there <= 0 || furniture(groups, x, y, z, vx / d, vy / d, vz / d, d - 0.01, true)) continue;
      sum += here * there / d2;
    }
    const k = sum * (p.b - p.a) * (p.y1 - p.y0) / (n * n * Math.PI) * 11;
    r += k * SKY[0]; g += k * SKY[1]; b += k * SKY[2];
  }
  light[0] = r; light[1] = g; light[2] = b;
}
function gather(room, groups, x, y, z, nx, ny, nz, seed) {
  x += nx * 0.002; y += ny * 0.002; z += nz * 0.002;
  daylight(room, groups, x, y, z, nx, ny, nz, 4, seed);
  let r = light[0], g = light[1], b = light[2]; const many = 40;
  const ux = Math.abs(nx) > 0.9 ? 0 : 1, uy = ux ? 0 : 1; let tx = uy * nz, ty = -ux * nz, tz = ux * ny - uy * nx; const l = Math.hypot(tx, ty, tz); tx /= l; ty /= l; tz /= l;
  const bx = ny * tz - nz * ty, by = nz * tx - nx * tz, bz = nx * ty - ny * tx, spin = dice(seed, 91) * 6.2832, shift = dice(seed, 17);
  let sr = 0, sg = 0, sb = 0;
  for (let i = 0; i < many; i++) {
    const q = (i + shift) / many, s = Math.sqrt(q), f = i * 2.399963 + spin, a = s * Math.cos(f), c = s * Math.sin(f), h = Math.sqrt(1 - q);
    const dx = tx * a + bx * c + nx * h, dy = ty * a + by * c + ny * h, dz = tz * a + bz * c + nz * h;
    first(room, groups, x, y, z, dx, dy, dz);
    const t = hit.t, px = x + dx * t, py = y + dy * t, pz = z + dz * t, mx = hit.nx, my = hit.ny, mz = hit.nz, face = hit.face;
    const own = colour(room, px, py, pz, dx, dy, dz), cr = out[0], cg = out[1], cb = out[2];
    if (own) { if (face === 'right') { sr += cr; sg += cg; sb += cb; } continue; }          // the windows are counted already
    daylight(room, groups, px + mx * 0.002, py + my * 0.002, pz + mz * 0.002, mx, my, mz, 1, seed + i * 5);
    // Close to something the further bounces are cut off too.
    const free = ease(0, 0.5, t) * 0.75 + 0.25;
    sr += cr * (light[0] + REST[0] * free); sg += cg * (light[1] + REST[1] * free); sb += cb * (light[2] + REST[2] * free);
  }
  light[0] = r + sr / many; light[1] = g + sg / many; light[2] = b + sb / many;
}

// ---------- a photo ----------

function photo(room, view, number) {
  const groups = bodies(room), { width, height, f, at, right, up, ahead } = view, [ox, oy, oz] = at;
  const aim = (px, py, d) => { const a = (px - width / 2) / f, b = (height / 2 - py) / f; let x = right[0] * a + up[0] * b + ahead[0], y = right[1] * a + up[1] * b + ahead[1], z = right[2] * a + up[2] * b + ahead[2]; const l = Math.hypot(x, y, z); d[0] = x / l; d[1] = y / l; d[2] = z / l; d[3] = 1 / l; };
  const d = [0, 0, 1, 1];
  // The light changes slowly, so it is worked out for every second dot and smoothed, never across an edge.
  const w = width >> 1, h = height >> 1, count = w * h; let lit = new Float32Array(count * 3), next = new Float32Array(count * 3); const spot = new Float32Array(count * 3), normal = new Float32Array(count * 3);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const i = (y * w + x) * 3; aim(x * 2 + 1, y * 2 + 1, d); first(room, groups, ox, oy, oz, d[0], d[1], d[2]);
    const px = ox + d[0] * hit.t, py = oy + d[1] * hit.t, pz = oz + d[2] * hit.t; spot[i] = px; spot[i + 1] = py; spot[i + 2] = pz; normal[i] = hit.nx; normal[i + 1] = hit.ny; normal[i + 2] = hit.nz;
    gather(room, groups, px, py, pz, hit.nx, hit.ny, hit.nz, (number * 977 + y) * 7919 + x); lit[i] = light[0]; lit[i + 1] = light[1]; lit[i + 2] = light[2];
  }
  const alike = (i, x, y, z, nx, ny, nz, loose) => {
    const same = normal[i] * nx + normal[i + 1] * ny + normal[i + 2] * nz; if (same < 0.7) return 0;
    const off = Math.abs((spot[i] - x) * nx + (spot[i + 1] - y) * ny + (spot[i + 2] - z) * nz); if (off > loose) return 0;
    return same * same * same * same * (1 - off / loose);
  };
  for (const step of [1, 2, 4]) {
    for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
      const i = (y * w + x) * 3; let r = 0, g = 0, b = 0, sum = 0;
      for (let v = -2; v <= 2; v++) for (let u = -2; u <= 2; u++) {
        const p = x + u * step, q = y + v * step; if (p < 0 || q < 0 || p >= w || q >= h) continue;
        const j = (q * w + p) * 3, k = alike(j, spot[i], spot[i + 1], spot[i + 2], normal[i], normal[i + 1], normal[i + 2], 0.03) * (3 - Math.abs(u)) * (3 - Math.abs(v)) / (1 + 60 * step * Math.hypot(spot[j] - spot[i], spot[j + 1] - spot[i + 1], spot[j + 2] - spot[i + 2]) / 4);
        r += lit[j] * k; g += lit[j + 1] * k; b += lit[j + 2] * k; sum += k;
      }
      if (sum > 0) { next[i] = r / sum; next[i + 1] = g / sum; next[i + 2] = b / sum; } else { next[i] = lit[i]; next[i + 1] = lit[i + 1]; next[i + 2] = lit[i + 2]; }
    }
    [lit, next] = [next, lit];
  }
  const rgb = Buffer.alloc(width * height * 3), looks = 3;
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    let r = 0, g = 0, b = 0;
    for (let s = 0; s < looks * looks; s++) {
      const px = x + (s % looks + 0.5) / looks, py = y + (Math.floor(s / looks) + 0.5) / looks; aim(px, py, d); first(room, groups, ox, oy, oz, d[0], d[1], d[2]);
      const nx = hit.nx, ny = hit.ny, nz = hit.nz, hx = ox + d[0] * hit.t, hy = oy + d[1] * hit.t, hz = oz + d[2] * hit.t, gloss = hit.part && hit.part.gloss, own = colour(room, hx, hy, hz, d[0], d[1], d[2]);
      let cr = out[0], cg = out[1], cb = out[2];
      if (!own) {
        const cx = Math.floor((px - 1) / 2), cy = Math.floor((py - 1) / 2); let lr = 0, lg = 0, lb = 0, sum = 0;
        for (let reach = 1; reach < 5 && sum < 1e-3; reach++) for (let v = 1 - reach; v <= reach; v++) for (let u = 1 - reach; u <= reach; u++) {
          const p = cx + u, q = cy + v; if (p < 0 || q < 0 || p >= w || q >= h) continue;
          const j = (q * w + p) * 3, k = alike(j, hx, hy, hz, nx, ny, nz, 0.02 * reach) / (0.3 + Math.hypot(p * 2 + 1 - px, q * 2 + 1 - py)); lr += lit[j] * k; lg += lit[j + 1] * k; lb += lit[j + 2] * k; sum += k;
        }
        if (sum < 1e-3) { gather(room, groups, hx, hy, hz, nx, ny, nz, y * 7919 + x); lr = light[0]; lg = light[1]; lb = light[2]; sum = 1; }
        cr *= lr / sum; cg *= lg / sum; cb *= lb / sum;
        if (gloss) {          // a dark screen shows a little of the room
          const m = 2 * (d[0] * nx + d[1] * ny + d[2] * nz), ex = d[0] - m * nx, ey = d[1] - m * ny, ez = d[2] - m * nz; first(room, groups, hx + nx * 0.003, hy + ny * 0.003, hz + nz * 0.003, ex, ey, ez);
          const shine = colour(room, hx + ex * hit.t, hy + ey * hit.t, hz + ez * hit.t, ex, ey, ez) ? 0.07 : 0.035; cr += out[0] * shine; cg += out[1] * shine; cb += out[2] * shine;
        }
      }
      r += cr; g += cg; b += cb;
    }
    // A camera: bright places are held back a little instead of burning out.
    const i = (y * width + x) * 3, k = 0.86 / (looks * looks), tone = v => { const c = v * k; return unlin(Math.min(1, c < 0.55 ? c : 0.55 + 0.45 * (1 - Math.exp(-(c - 0.55) / 0.45)))); }, grain = (dice(x + number * 31, y) - 0.5) * 2.2;
    rgb[i] = Math.max(0, Math.min(255, tone(r) * 255 + grain + 0.5)); rgb[i + 1] = Math.max(0, Math.min(255, tone(g) * 255 + grain + 0.5)); rgb[i + 2] = Math.max(0, Math.min(255, tone(b) * 255 + grain + 0.5));
  }
  // The depth map lies the way the sensor does: a quarter turn from the upright picture.
  const [dw, dh] = view.depth, depth = new Float32Array(dw * dh);
  for (let v = 0; v < dh; v++) for (let u = 0; u < dw; u++) {
    aim(width - (v + 0.5) * width / dh, (u + 0.5) * height / dw, d); first(room, groups, ox, oy, oz, d[0], d[1], d[2]);
    colour(room, ox + d[0] * hit.t, oy + d[1] * hit.t, oz + d[2] * hit.t, d[0], d[1], d[2]); depth[v * dw + u] = hit.t * d[3];
  }
  return { width, height, rgb, depth };
}

function render(room, views, said = () => {}) {
  room.panes = room.holes.filter(h => h.kind === 'window').map(h => { const flat = h.wall === 'top' || h.wall === 'bottom'; return { along: flat ? 0 : 2, at: h.wall === 'top' || h.wall === 'left' ? 0 : flat ? room.D : room.W, a: h.a, b: h.b, y0: h.y0, y1: h.y1 }; });
  const done = new Array(views.length); let next = 0, ready = 0;
  return new Promise((yes, no) => {
    for (let i = 0; i < Math.min(views.length, Math.max(1, os.cpus().length - 4)); i++) {
      const worker = new Worker(__filename, { workerData: { room, views } }), more = () => { if (next < views.length) worker.postMessage(next++); else worker.terminate(); };
      worker.on('error', no); worker.on('message', m => { m.photo.rgb = Buffer.from(m.photo.rgb); done[m.n] = m.photo; said(++ready, views.length); more(); if (ready === views.length) yes(done); }); more();
    }
  });
}
if (!isMainThread) parentPort.on('message', n => parentPort.postMessage({ n, photo: photo(workerData.room, workerData.views[n], n) }));

module.exports = { render };
