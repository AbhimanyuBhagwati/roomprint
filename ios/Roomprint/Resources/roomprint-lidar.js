// Roomprint LiDAR check. One file, used by the iPhone app (JavaScriptCore) and the Mac
// tools (Node). It needs roomprint-core.js and the depth maps saved beside each photo.
//
// Apple's scanner hands over a tidy model: walls squared up, one height for every wall, a
// box for each piece of furniture. The depth maps are the measurements underneath. This
// file goes back to them and does two things:
//
//   align(room, read)   lines the photos up with the finished plan. The scanner turns and
//                       shifts its model when the scan ends (about 9 degrees in the first
//                       real scan), so the camera positions it recorded no longer fit.
//   check(room, read)   measures again, straight from the depth points, the sizes those
//                       points can settle: the ceiling above the floor, the top of every
//                       flat-topped thing and how wide and deep that top is, and where each
//                       wall's surface really is.
//
// `read(file)` returns the bytes of a file in the scan folder (ArrayBuffer, Uint8Array or
// Buffer), or null. Lengths are metres. Nothing here changes raw.json: the answers are
// kept beside it as alignment.json and lidar.json, and roomprint-core.js applies them.

(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./roomprint-core.js'));
  else root.Roomprint.lidar = factory(root.Roomprint);
})(typeof globalThis !== 'undefined' ? globalThis : this, function (core) {
  'use strict';

  const VERSION = 1, RAD = Math.PI / 180;
  const r4 = v => Math.round(v * 1e4) / 1e4, r3 = v => Math.round(v * 1e3) / 1e3, r2 = v => Math.round(v * 100) / 100;

  function median(a) {
    if (!a.length) return 0;
    const s = Float64Array.from(a).sort(), m = s.length >> 1;
    return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
  }
  // How far the values scatter around their middle, as a standard deviation would say it.
  function spreadOf(a) {
    if (a.length < 2) return 0;
    if (a.length < 4) return (Math.max.apply(null, a) - Math.min.apply(null, a)) / 2;
    const m = median(a);
    return 1.4826 * median(a.map(v => Math.abs(v - m)));
  }
  function bytes(b) {
    if (!b) return null;
    if (b instanceof ArrayBuffer) return new Uint8Array(b);
    return new Uint8Array(b.buffer, b.byteOffset, b.byteLength);
  }
  function floats(b) {
    const u = bytes(b);
    if (!u) return null;
    if (u.byteOffset % 4 === 0) return new Float32Array(u.buffer, u.byteOffset, u.byteLength >> 2);
    return new Float32Array(u.slice().buffer);
  }
  // The depth map of one photo, or null. A depth is the distance along the camera's own
  // forward axis; confidence is 0, 1 or 2 and only 2 (high) is used.
  function depthOf(p, read) {
    if (!p.depth || !p.depth.file || p.unplaced) return null;
    let depth = null, conf = null;
    try {
      depth = floats(read(p.depth.file));
      conf = p.depth.confidenceFile ? bytes(read(p.depth.confidenceFile)) : null;
    } catch (e) { return null; }
    const w = p.depth.size[0], h = p.depth.size[1];
    if (!depth || depth.length < w * h) return null;
    const K = p.intrinsics, off = p.depth.offset || [0, 0];
    // pixel (u, v) at depth d is at camera point (ax u + bx, ay v + by, -1) d
    return { depth: depth, conf: conf && conf.length >= w * h ? conf : null, w: w, h: h, T: p.cameraToRoom,
      ax: p.imageSize[0] / w / K[0], bx: ((0.5 + off[0]) * p.imageSize[0] / w - K[2]) / K[0],
      ay: -p.imageSize[1] / h / K[1], by: -((0.5 + off[1]) * p.imageSize[1] / h - K[3]) / K[1] };
  }

  // Whether any of a box can be in the picture at all: `corners` are its corners in the room. A photo sees
  // a small part of a home, and each of its points is then held against that part only.
  function viewOf(m) {
    const T = m.T, at = [T[12], T[13], T[14]], rays = [[0, 0], [m.w, 0], [m.w, m.h], [0, m.h]].map(c => {
      const x = m.ax * c[0] + m.bx, y = m.ay * c[1] + m.by;
      return [T[0] * x + T[4] * y - T[8], T[1] * x + T[5] * y - T[9], T[2] * x + T[6] * y - T[10]];
    });
    const middle = [0, 1, 2].map(k => rays.reduce((s, r) => s + r[k], 0));
    const sides = rays.map((a, i) => {
      const b = rays[(i + 1) % 4], n = [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
      return n[0] * middle[0] + n[1] * middle[1] + n[2] * middle[2] < 0 ? n.map(v => -v) : n;
    });
    return corners => !sides.some(n => corners.every(c => (c[0] - at[0]) * n[0] + (c[1] - at[1]) * n[1] + (c[2] - at[2]) * n[2] < 0));
  }

  // ---------- lining the photos up with the plan ----------

  const CELL = 0.04;
  // Photos of walls that all run one way lie on them just as well a little further along. A group
  // that can be pushed 30 cm in some direction and is then less than this much further from the
  // walls (the mean distance, in metres) does not say where it was taken from.
  const HOLD = 0.008;

  // Points on upright surfaces (walls, cabinet fronts) and the floor level, thinly sampled.
  function samples(photos, read, every, tick) {
    const wall = [], floor = [];
    photos.forEach((p, n) => {
      const m = depthOf(p, read);
      if (tick) tick(n);
      if (!m) return;
      const depth = m.depth, conf = m.conf, w = m.w, T = m.T;
      const at = (u, v) => {
        const d = depth[v * w + u];
        if (!(d > 0.2 && d < 4.5) || (conf && conf[v * w + u] < 2)) return null;
        const x = (m.ax * u + m.bx) * d, y = (m.ay * v + m.by) * d, z = -d;
        return [T[0] * x + T[4] * y + T[8] * z + T[12], T[1] * x + T[5] * y + T[9] * z + T[13], T[2] * x + T[6] * y + T[10] * z + T[14]];
      };
      for (let v = 4; v < m.h - 4; v += every) for (let u = 4; u < w - 4; u += every) {
        const c = at(u, v), r = c && at(u + 3, v), b = r && at(u, v + 3);
        if (!b) continue;
        const a1 = r[0] - c[0], a2 = r[1] - c[1], a3 = r[2] - c[2], b1 = b[0] - c[0], b2 = b[1] - c[1], b3 = b[2] - c[2];
        const nx = a2 * b3 - a3 * b2, ny = a3 * b1 - a1 * b3, nz = a1 * b2 - a2 * b1, l = Math.hypot(nx, ny, nz);
        if (!l) continue;
        if (Math.abs(ny / l) < 0.12 && c[1] > 0.2) wall.push(c[0], c[2]);
        else if (Math.abs(ny / l) > 0.97 && Math.abs(c[1]) < 0.35) floor.push(c[1]);
      }
    });
    return { wall: wall, floor: floor };
  }

  // Distance to the nearest wall on a grid, so that trying a pose is quick.
  function field(sides) {
    const segs = sides.map(w => { const a = w.yaw * RAD, dx = Math.cos(a) * w.width / 2, dz = -Math.sin(a) * w.width / 2; return [w.center[0] - dx, w.center[2] - dz, w.center[0] + dx, w.center[2] + dz]; });
    if (!segs.length) return null;
    let x0 = Infinity, z0 = Infinity, x1 = -Infinity, z1 = -Infinity;
    segs.forEach(s => { x0 = Math.min(x0, s[0], s[2]); x1 = Math.max(x1, s[0], s[2]); z0 = Math.min(z0, s[1], s[3]); z1 = Math.max(z1, s[1], s[3]); });
    const pad = 1.5; x0 -= pad; z0 -= pad;
    const nx = Math.ceil((x1 + pad - x0) / CELL), nz = Math.ceil((z1 + pad - z0) / CELL), g = new Float32Array(nx * nz).fill(1.5);
    // Each wall only matters to the cells within 1.5 m of it.
    segs.forEach(s => {
      const ex = s[2] - s[0], ez = s[3] - s[1], l2 = ex * ex + ez * ez || 1;
      const i0 = Math.max(0, Math.floor((Math.min(s[0], s[2]) - 1.5 - x0) / CELL)), i1 = Math.min(nx - 1, Math.ceil((Math.max(s[0], s[2]) + 1.5 - x0) / CELL));
      const j0 = Math.max(0, Math.floor((Math.min(s[1], s[3]) - 1.5 - z0) / CELL)), j1 = Math.min(nz - 1, Math.ceil((Math.max(s[1], s[3]) + 1.5 - z0) / CELL));
      for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) {
        const px = x0 + (i + 0.5) * CELL, pz = z0 + (j + 0.5) * CELL;
        const t = Math.max(0, Math.min(1, ((px - s[0]) * ex + (pz - s[1]) * ez) / l2)), d = Math.hypot(px - s[0] - t * ex, pz - s[1] - t * ez);
        if (d < g[j * nx + i]) g[j * nx + i] = d;
      }
    });
    return { g: g, x0: x0, z0: z0, nx: nx, nz: nz };
  }

  // One group of photos against the walls: the turn and shift, seen from above, that puts
  // the upright surfaces they measured onto the plan's walls. `before` and `after` are the
  // median distance from a measured wall point to the nearest wall.
  function fit(sides, photos, read, tick) {
    const F = field(sides), all = samples(photos, read, 9, tick);
    if (!F || all.wall.length < 1000) return null;
    const total = all.wall.length / 2, step = Math.max(1, Math.floor(total / 6000));
    const n = Math.ceil(total / step), px = new Float64Array(n), pz = new Float64Array(n);
    for (let i = 0, k = 0; i < total; i += step, k++) { px[k] = all.wall[i * 2]; pz[k] = all.wall[i * 2 + 1]; }
    const cx = median(px), cz = median(pz);
    for (let i = 0; i < n; i++) { px[i] -= cx; pz[i] -= cz; }
    const g = F.g, gx = F.nx, gz = F.nz, ox = cx - F.x0, oz = cz - F.z0, inv = 1 / CELL;
    // Distance to the nearest wall at grid position (a, b), read between the four cells
    // around it: with whole cells only, a pose could not be told from one 2 cm away.
    function at(a, b) {
      a -= 0.5; b -= 0.5;
      const i = Math.floor(a), j = Math.floor(b);
      if (i < 0 || j < 0 || i >= gx - 1 || j >= gz - 1) return 1.5;
      const u = a - i, v = b - j, k = j * gx + i;
      return (g[k] * (1 - u) + g[k + 1] * u) * (1 - v) + (g[k + gx] * (1 - u) + g[k + gx + 1] * u) * v;
    }
    // Mean distance to a wall, capped, for the pose q = [turn, shift x, shift z], over every `skip`th point.
    function cost(q, cap, skip) {
      const c = Math.cos(q[0]), s = Math.sin(q[0]), tx = ox + q[1], tz = oz + q[2];
      let t = 0, m = 0;
      for (let i = 0; i < n; i += skip) {
        const a = (c * px[i] + s * pz[i] + tx) * inv - 0.5, b = (-s * px[i] + c * pz[i] + tz) * inv - 0.5, ia = Math.floor(a), ib = Math.floor(b);
        let d = 1.5;
        if (ia >= 0 && ib >= 0 && ia < gx - 1 && ib < gz - 1) {
          const u = a - ia, v = b - ib, k = ib * gx + ia;
          d = (g[k] * (1 - u) + g[k + 1] * u) * (1 - v) + (g[k + gx] * (1 - u) + g[k + gx + 1] * u) * v;
        }
        t += d < cap ? d : cap; m++;
      }
      return t / m;
    }
    // The same by whole cells: rougher, quicker, and good enough to choose where to start.
    function rough(q, cap, skip) {
      const c = Math.cos(q[0]), s = Math.sin(q[0]), tx = ox + q[1], tz = oz + q[2];
      let t = 0, m = 0;
      for (let i = 0; i < n; i += skip) {
        const a = Math.floor((c * px[i] + s * pz[i] + tx) * inv), b = Math.floor((-s * px[i] + c * pz[i] + tz) * inv);
        const d = a < 0 || b < 0 || a >= gx || b >= gz ? 1.5 : g[b * gx + a];
        t += d < cap ? d : cap; m++;
      }
      return t / m;
    }
    // A coarse look around, then a pattern search that shrinks its steps and its tolerance.
    const starts = [];
    for (let a = -20; a <= 20; a += 2) for (let x = -1.2; x <= 1.21; x += 0.2) for (let z = -1.2; z <= 1.21; z += 0.2) { const q = [a * RAD, x, z]; starts.push([rough(q, 0.4, 6), q]); }
    starts.sort((a, b) => a[0] - b[0]);
    function settle(q, cap, skip, steps, fine) {
      let c = cost(q, cap, skip), s = steps.slice();
      while (s[1] > fine) {
        let moved = false;
        for (let k = 0; k < 3; k++) for (let sg = 1; sg >= -1; sg -= 2) { const t = q.slice(); t[k] += sg * s[k]; const ct = cost(t, cap, skip); if (ct < c - 1e-7) { c = ct; q = t; moved = true; } }
        if (!moved) s = s.map(v => v / 2);
      }
      return q;
    }
    // The twelve likeliest starts are each walked downhill on a third of the points; the
    // three that end lowest are finished on all of them, to under a millimetre.
    const tried = starts.slice(0, 12).map(start => {
      const q = settle(settle(start[1].slice(), 0.4, 3, [0.03, 0.15, 0.15], 0.004), 0.2, 3, [0.01, 0.05, 0.05], 0.004);
      return { c: cost(q, 0.12, 3), q: q };
    }).sort((a, b) => a.c - b.c);
    let best = null;
    tried.slice(0, 3).forEach(t => {
      const q = settle(t.q, 0.12, 1, [0.01, 0.05, 0.05], 0.0008), c = cost(q, 0.12, 1);
      if (!best || c < best.c) best = { c: c, q: q };
    });
    function near(q) {
      const c = Math.cos(q[0]), s = Math.sin(q[0]), out = new Float64Array(n);
      for (let i = 0; i < n; i++) out[i] = at((c * px[i] + s * pz[i] + ox + q[1]) * inv, (-s * px[i] + c * pz[i] + oz + q[2]) * inv);
      return out;
    }
    const q = best.q, y = all.floor.length > 200 ? -median(all.floor) : 0, c = Math.cos(q[0]), s = Math.sin(q[0]);
    const tx = cx + q[1] - (c * cx + s * cz), tz = cz + q[2] - (-s * cx + c * cz);
    const d0 = near([0, 0, 0]), d1 = near(q), share = d => { let k = 0; for (let i = 0; i < d.length; i++) if (d[i] < 0.1) k++; return k / d.length; };
    let hold = Infinity;
    for (let k = 0; k < 16; k++) hold = Math.min(hold, cost([q[0], q[1] + 0.3 * Math.cos(k * Math.PI / 8), q[2] + 0.3 * Math.sin(k * Math.PI / 8)], 0.12, 1) - best.c);
    // How the same points lie under another placement.
    const under = M => {
      const d = new Float64Array(n);
      for (let i = 0; i < n; i++) { const X = px[i] + cx, Z = pz[i] + cz; d[i] = at((M[0] * X + M[8] * Z + M[12] - F.x0) * inv, (M[2] * X + M[10] * Z + M[14] - F.z0) * inv); }
      return { after: median(d), closeAfter: share(d) };
    };
    return { yaw: q[0] / RAD, x: tx, y: y, z: tz, hold: hold, under: under, matrix: [c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, tx, y, tz, 1],
      before: median(d0), after: median(d1), closeBefore: share(d0), closeAfter: share(d1), points: n };
  }

  // A scan that was interrupted (a call, the screen switched off, a long pause) carries on
  // with the phone thinking it is somewhere slightly else. A long gap, or a move no person
  // makes, starts a new group, and each group is fitted by itself.
  function splitGroups(photos) {
    const groups = []; let first = 0;
    for (let i = 1; i <= photos.length; i++) {
      const a = photos[i - 1], b = photos[i];
      if (b) {
        const m = Math.hypot(a.position[0] - b.position[0], a.position[1] - b.position[1], a.position[2] - b.position[2]);
        const dt = a.time == null || b.time == null ? 1 : b.time - a.time;
        if (dt < 20 && m / Math.max(dt, 0.2) < 2.5) continue;
      }
      groups.push([first, i]); first = i;
    }
    return groups;
  }

  // The answer kept beside a scan as alignment.json. `room` is the scan before any
  // alignment. A group that cannot be fitted well has no matrix; its photos stay, but are
  // not used to colour, describe or measure the room.
  function align(room, read, progress) {
    // Cabinets and appliances hide much of a kitchen's walls, so their sides count as well.
    const sides = room.walls.slice();
    room.objects.filter(o => /storage|fridge|oven|dishwasher|washer|fireplace/.test(o.kind)).forEach(o => {
      const a = o.yaw * RAD, c = Math.cos(a), s = Math.sin(a), hw = o.size[0] / 2, hd = o.size[2] / 2;
      [[0, hd, 0], [0, -hd, 0], [hw, 0, 90], [-hw, 0, 90]].forEach(e => sides.push({ width: e[2] ? o.size[2] : o.size[0], yaw: o.yaw + e[2], center: [o.center[0] + c * e[0] + s * e[1], 1, o.center[2] - s * e[0] + c * e[1]] }));
    });
    const total = room.photos.length || 1;
    const groups = splitGroups(room.photos).map(span => {
      const g = { first: span[0] + 1, last: span[1] };
      const f = fit(sides, room.photos.slice(span[0], span[1]), read, progress ? k => progress((span[0] + k + 1) / total) : null);
      if (!f) { g.matrix = null; g.why = 'too little wall seen'; return g; }
      g.turnedDeg = r4(f.yaw); g.movedX = r4(f.x); g.movedY = r4(f.y); g.movedZ = r4(f.z);
      g.errorBefore = r4(f.before); g.errorAfter = r4(f.after); g.onWall = r4(f.closeAfter);
      g.matrix = f.after < 0.06 && f.closeAfter > 0.6 ? f.matrix : null;
      if (!g.matrix) g.why = 'no good fit'; else if (f.hold < HOLD) g.loose = f;
      return g;
    });
    // One that could lie anywhere along its walls goes with the nearest group that is held firmly, or
    // stays where the phone thought it was, whichever puts it on the walls too.
    const firm = groups.filter(g => g.matrix && !g.loose);
    groups.filter(g => g.loose).forEach(g => {
      const f = g.loose, near = firm.slice().sort((a, b) => Math.abs(a.first - g.first) - Math.abs(b.first - g.first));
      const from = near.concat([{ matrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, f.y, 0, 1], turnedDeg: 0, movedX: 0, movedZ: 0 }]);
      delete g.loose; g.matrix = null; g.why = 'only walls in one direction seen';
      for (const q of from) {
        const got = f.under(q.matrix);
        if (!(got.after < 0.06 && got.closeAfter > 0.6)) continue;
        // Along the walls and round as the other group; the floor it saw itself.
        g.matrix = q.matrix.slice(); g.matrix[13] = f.y;
        g.turnedDeg = q.turnedDeg; g.movedX = q.movedX; g.movedZ = q.movedZ; g.errorAfter = r4(got.after); g.onWall = r4(got.closeAfter);
        if (q.first) g.as = q.first; else g.kept = true;
        delete g.why;
        break;
      }
    });
    return { version: 1, groups: groups };
  }

  // ---------- measuring again from the depth points ----------

  // Where a level surface is, from a count of heights in 1 mm steps: the fullest 1 cm, then
  // the middle of what lies within `tol` of it. Returns [level, share of all points, count].
  function levelOf(hist, lo, tol) {
    const n = hist.length, win = 10;
    let total = 0, run = 0, best = -1, bestAt = 0, i;
    for (i = 0; i < n; i++) { total += hist[i]; run += hist[i]; if (i >= win) run -= hist[i - win]; if (run > best) { best = run; bestAt = i; } }
    if (!total) return null;
    const mid = bestAt - win / 2, t = Math.round(tol * 1000), a = Math.max(0, Math.round(mid - t)), b = Math.min(n - 1, Math.round(mid + t));
    let inside = 0; for (i = a; i <= b; i++) inside += hist[i];
    let half = inside / 2, acc = 0;
    for (i = a; i <= b; i++) { acc += hist[i]; if (acc >= half) break; }
    return [lo + (i + 0.5) / 1000, inside / total, inside];
  }

  // The level of the broadest flat surface among the heights of the points over a thing's
  // footprint (1 mm steps from `lo`). A level surface shows as a sharp peak. A wall or a
  // cupboard front inside the footprint shows as an even count at every height, and is
  // taken off first. Null when nothing stands out.
  function topOf(hist, lo, min) {
    const n = hist.length, cms = Math.floor(n / 10), sums = [];
    let i;
    for (i = 0; i < cms; i++) { let t = 0; for (let k = 0; k < 10; k++) t += hist[i * 10 + k]; sums.push(t); }
    const even = median(sums) / 10;
    let run = 0, best = 0, bestAt = -1;
    for (i = 0; i < n; i++) {
      run += Math.max(0, hist[i] - even);
      if (i >= 10) run -= Math.max(0, hist[i - 10] - even);
      if (run > best) { best = run; bestAt = i; }
    }
    if (bestAt < 0 || best < min || best < 1.5 * even * 10) return null;
    const a = Math.max(0, bestAt - 20), b = Math.min(n - 1, bestAt + 10);
    let inside = 0, acc = 0;
    for (i = a; i <= b; i++) inside += Math.max(0, hist[i] - even);
    for (i = a; i <= b; i++) { acc += Math.max(0, hist[i] - even); if (acc >= inside / 2) break; }
    return lo + (i + 0.5) / 1000;
  }

  // One wall seen in one photo: the surface as a straight line d = A + B u in the wall's own
  // frame (u along the wall, d out of it towards the camera), by a least-squares fit that
  // keeps only the points close to it. Furniture stands in front of a wall, never behind,
  // so of several surfaces the one farthest from the camera is the wall.
  function faceOf(pts, n, min) {
    if (n < min) return null;
    const bins = new Float64Array(84);
    let i, k;
    for (i = 0; i < n; i++) { k = Math.floor((pts[i * 2 + 1] + 0.21) / 0.005); if (k >= 0 && k < 84) bins[k]++; }
    let top = 0; for (k = 1; k < 83; k++) top = Math.max(top, bins[k - 1] + bins[k] + bins[k + 1]);
    let start = -1;
    for (k = 1; k < 83; k++) { const s = bins[k - 1] + bins[k] + bins[k + 1]; if (s >= 0.25 * top && s >= bins[k - 2 < 0 ? 0 : k - 2] + bins[k - 1] + bins[k] && s >= bins[k] + bins[k + 1] + bins[k + 2 > 83 ? 83 : k + 2]) { start = k; break; } }
    if (start < 0) return null;
    let A = -0.21 + (start + 0.5) * 0.005, B = 0, m = 0, su, sd, suu, sud;
    for (let pass = 0; pass < 4; pass++) {
      const tol = pass < 2 ? 0.03 : 0.015;
      su = sd = suu = sud = 0; m = 0;
      for (i = 0; i < n; i++) { const u = pts[i * 2], d = pts[i * 2 + 1]; if (Math.abs(d - A - B * u) < tol) { su += u; sd += d; suu += u * u; sud += u * d; m++; } }
      if (m < min * 0.6) return null;
      const den = m * suu - su * su;
      if (Math.abs(den) < 1e-9) return null;
      B = (m * sud - su * sd) / den; A = (sd - B * su) / m;
    }
    let ss = 0, lo = Infinity, hi = -Infinity;
    const us = new Float64Array(m); k = 0;
    for (i = 0; i < n; i++) { const u = pts[i * 2], e = pts[i * 2 + 1] - A - B * u; if (Math.abs(e) < 0.015) { ss += e * e; us[k++] = u; } }
    us.sort(); lo = us[Math.floor(m * 0.05)]; hi = us[Math.floor(m * 0.95)];
    return { at: A + B * su / m, slope: B, n: m, share: m / n, lo: lo, hi: hi, sd: Math.sqrt(ss / m) };
  }

  // ---------- how wide and how deep a flat top is ----------

  // The scanner draws its box around a thing and whatever stands at it. In both scans of the
  // first real home the chairs at the dining table made that box 20 cm too deep. A depth map
  // shows where the top itself ends, to about a centimetre, so its size is taken from there.

  const ON = 1, BELOW = 2, ABOVE = 3;

  // Where the top of `t` ends in one photo. The part of the picture the top can be in is
  // walked along its rows and its columns, both ways. Where a run of points on the top
  // stops, there is one of three things:
  //   - an open edge, with the floor or a chair seen past it. A depth map does not jump
  //     there, it slides across in three or four pixels; the edge is half way down the
  //     slide, set on the level of the top. Held against the photos, which are seven times
  //     finer, that is right to about a third of a pixel: 3 mm.
  //   - the wall known to stand behind the thing. The edge is where the wall begins.
  //   - a front that drops straight down (a cabinet, seen from its own side). A depth map
  //     rounds such an edge off, and begins to anywhere from one to five pixels before it:
  //     several centimetres. So nothing is taken from it, and a thing with a solid front
  //     keeps the scanner's figure.
  // Each edge is five numbers in the thing's own frame: x, z, the way the picture was
  // crossing it (dx, dz), and 1 for an open edge or 0 for a wall.
  function edgesOf(m, t, level) {
    const depth = m.depth, T = m.T, w = m.w, up = T[13] - level, ox = T[12] - t.x, oz = T[14] - t.z, half = [t.hx, t.hz];
    const cam = [t.c * ox - t.s * oz, t.s * ox + t.c * oz];
    let u0 = Infinity, u1 = -Infinity, v0 = Infinity, v1 = -Infinity, behind = 0;
    [[-1, -1], [1, -1], [1, 1], [-1, 1]].forEach(q => {
      const lx = q[0] * (t.hx + 0.25), lz = q[1] * (t.hz + 0.25), x = t.c * lx + t.s * lz - ox, z = t.c * lz - t.s * lx - oz;
      const d = -(T[8] * x - T[9] * up + T[10] * z);
      if (d < 0.15) { behind++; return; }
      const u = ((T[0] * x - T[1] * up + T[2] * z) / d - m.bx) / m.ax, v = ((T[4] * x - T[5] * up + T[6] * z) / d - m.by) / m.ay;
      u0 = Math.min(u0, u); u1 = Math.max(u1, u); v0 = Math.min(v0, v); v1 = Math.max(v1, v);
    });
    if (behind === 4) return null;
    if (behind) { u0 = v0 = 0; u1 = w; v1 = m.h; }
    u0 = Math.max(0, Math.floor(u0)); v0 = Math.max(0, Math.floor(v0)); u1 = Math.min(w - 1, Math.ceil(u1)); v1 = Math.min(m.h - 1, Math.ceil(v1));
    const W = u1 - u0 + 1, H = v1 - v0 + 1;
    if (W < 12 || H < 12) return null;

    // How far each pixel is above the top, and what that makes it: the top itself, something
    // below it, something above it, or neither for sure.
    const st = new Uint8Array(W * H), above = new Float32Array(W * H);
    for (let j = 0; j < H; j++) {
      const row = T[5] * (m.ay * (v0 + j) + m.by) - T[9];
      for (let i = 0; i < W; i++) {
        const d = depth[(v0 + j) * w + u0 + i];
        if (!(d > 0.2 && d < 5)) { above[j * W + i] = NaN; continue; }
        const y = above[j * W + i] = (T[1] * (m.ax * (u0 + i) + m.bx) + row) * d + up;
        st[j * W + i] = y > -0.013 && y < 0.013 ? ON : y < -0.05 ? BELOW : y > 0.04 ? ABOVE : 0;
      }
    }

    const edges = [];
    const levelAt = (u, v) => -up / (T[1] * (m.ax * u + m.bx) + T[5] * (m.ay * v + m.by) - T[9]); // how far along the view the level of the top is
    const place = (u, v, d) => {
      const xc = (m.ax * u + m.bx) * d, yc = (m.ay * v + m.by) * d;
      const x = T[0] * xc + T[4] * yc - T[8] * d + ox, z = T[2] * xc + T[6] * yc - T[10] * d + oz;
      return [t.c * x - t.s * z, t.s * x + t.c * z];
    };
    // Walks one row or column of `len` pixels from (i0, j0), by (di, dj).
    const walk = (i0, j0, di, dj, len) => {
      const spot = n => (j0 + dj * n) * W + i0 + di * n, seen = n => st[spot(n)], y = n => above[spot(n)];
      const U = n => u0 + i0 + di * n, V = n => v0 + j0 + dj * n, on = n => place(U(n), V(n), depth[Math.round(V(n)) * w + Math.round(U(n))]);
      const flat = n => place(U(n), V(n), levelAt(U(n), V(n)));
      const add = (at, from, open) => { if (Math.abs(at[0]) < t.hx + 0.25 && Math.abs(at[1]) < t.hz + 0.25) edges.push(at[0], at[1], at[0] - from[0], at[1] - from[1], open); };
      let run = 0;
      for (let k = 0; k < len - 9; k++) {
        if (seen(k) === ON) { run++; continue; }
        const was = run; run = 0;
        if (was < 5) continue;
        const from = flat(k - 4), last = flat(k - 1);

        // A solid front, seen from its own side? It keeps its place on the plan while it falls.
        let front = false;
        for (let a = 0; a < 2 && !front; a++) {
          const sign = last[a] > from[a] ? 1 : -1, d = Math.hypot(last[0] - from[0], last[1] - from[1]);
          if (sign * (last[a] - from[a]) < 0.3 * d || sign * cam[a] < sign * last[a] + 0.02 || Math.abs(sign * last[a] - half[a]) > 0.25) continue;
          const p0 = on(k), p1 = on(k + 1), rim = sign * (p0[a] + p1[a]) / 2;
          if (!(Math.abs(p0[a] - p1[a]) < 0.01 && Math.abs(rim - sign * last[a]) < 0.03 && y(k + 1) < y(k) && y(k + 6) < -0.03)) continue;
          front = true;
          for (let q = k + 2; q < k + 7 && front; q++) { const p = sign * on(q)[a]; front = p < rim + 0.015 && p > rim - 0.07; }
        }
        if (front) continue;

        // An open edge? The steepest step of the slide, what it settles to, and half way down.
        let steep = k - 1, step = 0;
        for (let q = k - 1; q < k + 6; q++) { const f = y(q) - y(q + 1); if (f > step) { step = f; steep = q; } }
        const end = steep + 2, drop = y(end);
        if (step > 0.03 && seen(end) === BELOW && seen(end + 1) === BELOW && depth[V(end) * w + U(end)] - levelAt(U(end), V(end)) > 0.06) {
          let q = k - 1;
          while (q < end && !(y(q + 1) <= drop / 2)) q++;
          const n = q + (drop / 2 - y(q)) / (y(q + 1) - y(q));
          if (n > k - 1.5 && n < end) add(flat(n), from, 1);
          continue;
        }

        // The wall behind it?
        if (!t.backs.length) continue;
        let e = k; while (e < k + 7 && !seen(e)) e++;
        if (seen(e) !== ABOVE || seen(e + 1) !== ABOVE) continue;
        const p = on(e), q = on(k - 1);
        if (Math.hypot(p[0] - q[0], p[1] - q[1]) < 0.08 && t.backs.some(b => Math.abs(b.sign * p[b.axis] - b.at) < 0.06)) add(p, from, 0);
      }
    };
    for (let j = 1; j < H - 1; j++) { walk(0, j, 1, 0, W); walk(W - 1, j, -1, 0, W); }
    for (let i = 1; i < W - 1; i++) { walk(i, 0, 0, 1, H); walk(i, H - 1, 0, -1, H); }
    return edges.length < 60 ? null : { edges: edges, up: up, cam: cam, pixel: Math.abs(m.ax) };
  }

  // The walls that stand right behind a thing: along which side of it, and how far their
  // surface is from its middle.
  function wallsBehind(t, walls, faces) {
    const out = [];
    walls.forEach(W => {
      for (let axis = 0; axis < 2; axis++) for (let sign = 1; sign > -2; sign -= 2) {
        const ax = sign * (axis ? t.s : t.c), az = sign * (axis ? t.c : -t.s), dot = ax * W.nx + az * W.nz;
        if (Math.abs(dot) < 0.994) continue;                                // not alongside (6 degrees)
        const face = (faces[W.id] || {})[dot < 0 ? 'front' : 'back'], off = (face ? face.off : 0) * (dot < 0 ? 1 : -1);
        const at = (W.x + W.nx * off - t.x) * ax + (W.z + W.nz * off - t.z) * az, half = axis ? t.hz : t.hx;
        const along = Math.abs((W.x - t.x) * W.ux + (W.z - t.z) * W.uz);
        if (Math.abs(at - half) < 0.2 && along < W.length / 2 + 0.1) out.push({ axis: axis, sign: sign, at: at, id: W.id });
      }
    });
    return out;
  }

  // The fullest stretch of `width` in a sorted list, from entry `from` on: [first, after the last].
  function fullest(list, from, width) {
    let best = [from, from], j = from;
    for (let i = from; i < list.length; i++) { while (list[i][0] - list[j][0] > width) j++; if (i + 1 - j > best[1] - best[0]) best = [j, i + 1]; }
    return best;
  }

  // Where each photo puts each side of the thing, if the thing is turned by `turn` from the
  // scanner's box. A side shows as many edge points at one distance from the middle; where
  // two distances stand out, the outer one is the side and the inner one is something
  // hiding part of the top. Only the middle half of a side counts, and a good part of it has
  // to be in the photo: many tables curve in towards their corners, and are as wide as they
  // are at the middle. `points` says how well the turn fits.
  function sidesOf(t, turn) {
    const c = Math.cos(turn), s = Math.sin(turn), sides = [];
    let points = 0;
    t.seen.forEach(p => {
      const E = p.edges, cam = [c * p.cam[0] - s * p.cam[1], s * p.cam[0] + c * p.cam[1]];
      for (let axis = 0; axis < 2; axis++) for (let sign = 1; sign > -2; sign -= 2) {
        const half = axis ? t.hz : t.hx, other = axis ? t.hx : t.hz, list = [];
        const slant = Math.abs(half - sign * cam[axis]) / p.up, blur = p.pixel * p.up * (1 + slant * slant);
        if (slant > 4) continue;
        for (let i = 0; i < E.length; i += 5) {
          const x = c * E[i] - s * E[i + 1], z = s * E[i] + c * E[i + 1], dx = c * E[i + 2] - s * E[i + 3], dz = s * E[i + 2] + c * E[i + 3];
          const pos = sign * (axis ? z : x), along = axis ? x : z;
          if (pos < half * 0.55 || pos > half + 0.2 || Math.abs(along) > other * 0.5 || sign * (axis ? dz : dx) < 0.3 * Math.hypot(dx, dz)) continue;
          list.push([pos, along, E[i + 4]]);
        }
        if (list.length < 12) continue;
        list.sort((a, b) => a[0] - b[0]);
        const width = Math.max(0.012, Math.min(0.04, 1.2 * blur));
        let pick = fullest(list, 0, width);
        for (;;) { const next = fullest(list, pick[1], width), n = next[1] - next[0]; if (n >= 12 && n >= 0.6 * (pick[1] - pick[0])) pick = next; else break; }
        const got = list.slice(pick[0], pick[1]), al = got.map(q => q[1]).sort((a, b) => a - b);
        if (got.length < 12 || al[Math.floor(al.length * 0.95)] - al[Math.floor(al.length * 0.05)] < Math.max(0.12, 0.3 * other)) continue;
        points += got.length;
        const near = sign * cam[axis] > half, open = got.reduce((n, q) => n + q[2], 0) / got.length;
        sides.push({ photo: p.photo, drift: p.drift, axis: axis, sign: sign, pos: got.length % 2 ? got[got.length >> 1][0] : (got[got.length / 2 - 1][0] + got[got.length / 2][0]) / 2,
          // Seen from its own side, an open edge shows its rim, and the slide begins at the
          // rim's lower edge: the thicker the rim and the more slantwise the view, the
          // further out it seems. So much further, for each metre of rim:
          rim: near ? slant * open : 0,
          // how far out it may be: the depth's own error, more so the more slantwise the view;
          // part of a pixel; two thirds of a degree of turn, which matters to a reading taken
          // off the middle of its side; and a centimetre more for where a wall begins
          v: 0.006 * 0.006 * (1 + slant * slant) + 0.09 * blur * blur + Math.pow(0.012 * al[al.length >> 1], 2) + (open < 0.5 ? 1e-4 : 0) });
      }
    });
    return { sides: sides, points: points };
  }

  // A phone's idea of where it is wanders by a centimetre between photos, and a photo taken
  // while turning is off by more: its depth is some hundredths of a second away from the
  // camera's position. Scans made before the app noted `turning` are taken to have turned at
  // 35 degrees a second (they allowed 50).
  function driftOf(photo, distance) {
    const turning = photo.turning == null ? 35 : photo.turning;
    return Math.hypot(0.012, 0.015 * turning * RAD * distance);
  }

  // Such an error moves both sides of a thing together, so two sides seen in one photo give
  // its size without it, and sides seen in different photos give it less surely. This weighs
  // them so: least squares for the two sides and the thickness of the rim (2.5 cm, give or
  // take 1.5, unless the photos say otherwise), with each photo's own error as an unknown. A
  // side that does not fit the others is set aside, one at a time. Returns the size, where
  // its middle is, and how far out the size may be: two standard errors, and more for few
  // readings (Student's t, with five readings' worth known beforehand).
  const RIM = 0.025, RIM_SD = 0.015;
  function spanOf(sides) {
    const solve = list => {
      const photos = new Map(), N = [[0, 0, 0], [0, 0, 0], [0, 0, 1 / (RIM_SD * RIM_SD)]], b = [0, 0, RIM / (RIM_SD * RIM_SD)], rows = [];
      let both = 0, chi = 0, worst = null;
      list.forEach(q => { const g = photos.get(q.photo) || [null, null]; g[q.sign > 0 ? 0 : 1] = q; photos.set(q.photo, g); });
      photos.forEach(g => {
        const p = g[0], m = g[1], dd = Math.pow((p || m).drift, 2);
        let a = 0, k = 0, d = 0;
        if (p && m) { const det = (p.v + dd) * (m.v + dd) - dd * dd; a = (m.v + dd) / det; d = (p.v + dd) / det; k = -dd / det; both++; }
        else if (p) a = 1 / (p.v + dd); else d = 1 / (m.v + dd);
        // what each reading is made of: the side itself and so much rim
        const J = [[1, 0, p ? p.rim : 0], [0, 1, m ? -m.rim : 0]], y = [p ? p.pos : 0, m ? -m.pos : 0], C = [[a, k], [k, d]];
        for (let r = 0; r < 2; r++) for (let q = 0; q < 2; q++) for (let i = 0; i < 3; i++) {
          b[i] += J[r][i] * C[r][q] * y[q];
          for (let j = 0; j < 3; j++) N[i][j] += J[r][i] * C[r][q] * J[q][j];
        }
        rows.push([g, C, J, y]);
      });
      const V = inverse(N);
      if (!V) return null;
      const x = V.map(r => r[0] * b[0] + r[1] * b[1] + r[2] * b[2]);
      rows.forEach(r => {
        const e = r[3].map((y, i) => r[0][i] ? y - r[2][i][0] * x[0] - r[2][i][1] * x[1] - r[2][i][2] * x[2] : 0), C = r[1], n = (r[0][0] ? 1 : 0) + (r[0][1] ? 1 : 0);
        const q = C[0][0] * e[0] * e[0] + 2 * C[0][1] * e[0] * e[1] + C[1][1] * e[1] * e[1];
        chi += q; if (!worst || q / n > worst[0]) worst = [q / n, r[0]];
      });
      const free = list.length - 2, se = Math.sqrt(V[0][0] + V[1][1] - 2 * V[0][1]) * (free > 0 ? Math.max(1, Math.sqrt(chi / free)) : 1.3);
      return { m: x[0] - x[1], mid: (x[0] + x[1]) / 2, rim: x[2], error: 2 * se * (1 + 1.4 / (Math.max(0, free) + 5)), chi: chi, worst: worst, photos: photos.size, both: both, sides: list.length };
    };
    const two = list => list.some(q => q.sign > 0) && list.some(q => q.sign < 0);
    let list = sides, got = two(list) ? solve(list) : null;
    while (got && got.worst[0] > 6 && sides.length - list.length < sides.length / 3) {
      let best = null;
      got.worst[1].forEach(q => { const rest = list.filter(r => r !== q), r = q && two(rest) ? solve(rest) : null; if (r && (!best || r.chi < best[0].chi)) best = [r, rest]; });
      if (!best) break;
      got = best[0]; list = best[1];
    }
    return got && got.photos >= 2 && got.sides >= 3 ? got : null;
  }
  function inverse(m) {
    const a = m.map((r, i) => r.concat([0, 1, 2].map(j => i === j ? 1 : 0)));
    for (let i = 0; i < 3; i++) {
      let p = i; for (let r = i + 1; r < 3; r++) if (Math.abs(a[r][i]) > Math.abs(a[p][i])) p = r;
      const q = a[i]; a[i] = a[p]; a[p] = q;
      if (!(Math.abs(a[i][i]) > 1e-6)) return null;
      const f = a[i][i]; for (let c = 0; c < 6; c++) a[i][c] /= f;
      for (let r = 0; r < 3; r++) if (r !== i) { const g = a[r][i]; for (let c = 0; c < 6; c++) a[r][c] -= g * a[i][c]; }
    }
    return a.map(r => r.slice(3));
  }

  // The width and depth of one top, from all the photos that saw it: { width, depth }, each
  // only where both sides were seen well enough to say it to 5 cm or better, or to 8 cm when
  // that is enough to show that the scanner's figure is wrong.
  function extentOf(t) {
    if (t.seen.length < 2) return {};
    // The scanner squares things up with the walls; a thing may stand a few degrees off. It is
    // taken to only if its edges then line up clearly better: at least a sixth more of them.
    let turn = 0, best = sidesOf(t, 0).points * 7 / 6;
    const tryTurn = d => { const n = sidesOf(t, d * RAD).points; if (n > best) { best = n; turn = d; } };
    for (let d = 1; d <= 6; d++) { tryTurn(d); tryTurn(-d); }
    if (turn) { const near = turn; tryTurn(near - 0.5); tryTurn(near + 0.5); }
    const sides = sidesOf(t, turn * RAD).sides, out = {}, mid = [0, 0];
    [['width', 0, 2 * t.hx], ['depth', 1, 2 * t.hz]].forEach(q => {
      const s = spanOf(sides.filter(r => r.axis === q[1]));
      if (!s || s.error > (Math.abs(s.m - q[2]) > 1.5 * s.error ? 0.08 : 0.05) || s.m < 0.6 * q[2] || s.m > 1.15 * q[2]) return;
      mid[q[1]] = s.mid;
      out[q[0]] = { m: r3(s.m), error: r4(Math.max(0.015, s.error)), photos: s.photos, both: s.both, scan: r3(q[2]) };
      const wall = t.backs.filter(b => b.axis === q[1])[0];
      if (wall) out[q[0]].wall = wall.id;
    });
    // Where the middle of the top is from the middle of the scanner's box, in the box's own frame.
    if (out.width || out.depth) { const c = Math.cos(turn * RAD), s = Math.sin(turn * RAD); out.shift = [r3(c * mid[0] + s * mid[1]), r3(c * mid[1] - s * mid[0])]; }
    return out;
  }

  const FLAT_TOPPED = /^(table|storage|oven|stove|dishwasher|washer|fridge)$/;

  // `room` is the scan with its photos already lined up (core.fromRoomPlan of the raw scan
  // with its alignment), and opts.alignment is that alignment. opts.stride of 2 reads every
  // second depth pixel each way, which is what process() asks for: four times quicker, and
  // no figure in the first real scan moved by more than a millimetre. Returns what is kept
  // beside the scan as lidar.json.
  function check(room, read, progress, opts) {
    const stride = (opts && opts.stride) || 1, need = k => Math.max(40, k / (stride * stride));
    const wallH = room.walls.length ? median(room.walls.map(w => w.height)) : 2.5;
    const cLo = Math.max(1.85, wallH - 0.6), cBins = Math.round((wallH + 0.35 - cLo) * 1000);

    const things = room.objects.map(o => {
      const a = o.yaw * RAD;
      return { id: o.id, x: o.center[0], z: o.center[2], c: Math.cos(a), s: Math.sin(a), hx: o.size[0] / 2, hz: o.size[2] / 2,
        bottom: o.center[1] - o.size[1] / 2, top: o.center[1] + o.size[1] / 2, r: Math.hypot(o.size[0], o.size[2]) / 2 + 0.1,
        flat: FLAT_TOPPED.test(o.kind) && !o.on && o.size[0] > 0.25 && o.size[2] > 0.25, levels: [] };
    });
    const tops = things.filter(t => t.flat);
    // For each: the heights seen in this photo, and the heights seen over each 10 cm square
    // of its footprint in the whole scan (in 1 cm steps), to tell a top from a thing on it.
    tops.forEach(t => {
      t.hist = new Int32Array(340); t.lo = t.top - 0.26;
      t.gx = Math.max(1, Math.ceil((t.hx - 0.03) * 20)); t.gz = Math.max(1, Math.ceil((t.hz - 0.03) * 20));
      t.squares = new Int32Array(t.gx * t.gz * 34);
      t.corners = [-t.r, t.r].reduce((all, x) => all.concat([-t.r, t.r].reduce((two, z) => two.concat([t.lo, t.lo + 0.34].map(y => [t.x + x, y, t.z + z])), [])), []);
    });

    const walls = room.walls.map(w => {
      const a = w.yaw * RAD, ux = Math.cos(a), uz = -Math.sin(a), nx = Math.sin(a), nz = Math.cos(a);
      return { id: w.id, ux: ux, uz: uz, nx: nx, nz: nz, x: w.center[0], z: w.center[2], half: w.width / 2 - 0.05, length: w.width,
        yTop: Math.min(2.2, w.height - 0.25),
        // Everything a point has to lie in to be of this wall.
        corners: [-1, 1].reduce((all, e) => all.concat([-0.2, 0.2].reduce((two, off) => two.concat([0.3, 2.2].map(y => [w.center[0] + ux * e * w.width / 2 + nx * off, y, w.center[2] + uz * e * w.width / 2 + nz * off])), [])), []),
        holes: room.openings.filter(o => o.wall === w.id).map(o => ({ u: (o.center[0] - w.center[0]) * ux + (o.center[2] - w.center[2]) * uz, y: o.center[1], hw: o.width / 2 + 0.1, hh: o.height / 2 + 0.1 })),
        // Things standing within reach of this wall; their fronts are not the wall.
        near: things.filter(t => Math.abs((t.x - w.center[0]) * nx + (t.z - w.center[2]) * nz) < t.r + 0.3 && Math.abs((t.x - w.center[0]) * ux + (t.z - w.center[2]) * uz) < w.width / 2 + t.r),
        pts: new Float32Array(4096), n: 0, faces: [[], []] };
    });

    // A wall's surface is placed on the plan through the photo's position, so only photos
    // whose part of the scan sat well on the plan are asked where the walls are. Heights
    // are measured against the floor in the same photos and do not depend on this.
    const loose = {};
    (((opts && opts.alignment) || {}).groups || []).forEach(g => { if (!g.matrix || g.errorAfter > 0.025) for (let i = g.first; i <= g.last; i++) loose[i - 1] = true; });

    const floorHist = new Int32Array(300), floors = [], ceilings = [], times = [];
    let points = 0, used = 0;
    const total = room.photos.length || 1;

    room.photos.forEach((p, index) => {
      const m = depthOf(p, read);
      if (progress) progress((index + 1) / total * 0.85);
      if (!m) return;
      used++;
      const depth = m.depth, conf = m.conf, w = m.w, h = m.h, T = m.T, camX = T[12], camY = T[13], camZ = T[14];
      floorHist.fill(0);
      tops.forEach(t => { t.hist.fill(0); t.count = 0; });
      const cells = new Map(), inView = viewOf(m);
      walls.forEach(W => { W.n = 0; W.dcam = (camX - W.x) * W.nx + (camZ - W.z) * W.nz; W.live = !loose[index] && Math.abs(W.dcam) > 0.3 && inView(W.corners); });
      const liveWalls = walls.filter(W => W.live), liveTops = tops.filter(t => camY > t.lo + 0.1 && Math.hypot(t.x - camX, t.z - camZ) < 5.5 + t.r && inView(t.corners));

      for (let v = 0; v < h; v += stride) for (let u = 0; u < w; u += stride) {
        const d = depth[v * w + u];
        if (!(d > 0.2 && d < 5) || (conf && conf[v * w + u] < 2)) continue;
        const xn = m.ax * u + m.bx, yn = m.ay * v + m.by, cxp = xn * d, cyp = yn * d;
        const x = T[0] * cxp + T[4] * cyp - T[8] * d + T[12], y = T[1] * cxp + T[5] * cyp - T[9] * d + T[13], z = T[2] * cxp + T[6] * cyp - T[10] * d + T[14];
        points++;
        if (y < 0.15) {
          if (y > -0.15 && d < 4) floorHist[Math.floor((y + 0.15) * 1000)]++;
          continue;
        }
        if (y >= cLo) {
          // The ceiling, by half-metre squares of the plan. Only what the camera looks up at.
          const k = Math.floor((y - cLo) * 1000);
          if (k < cBins && camY < y - 0.3 && d < 4.5) {
            const key = (Math.floor(x * 2) + 1024) * 4096 + Math.floor(z * 2) + 1024;
            let c = cells.get(key);
            if (!c) cells.set(key, c = new Int32Array(cBins));
            c[k]++;
          }
        }
        let onThing = false, i;
        for (i = 0; i < liveTops.length; i++) {
          const t = liveTops[i], dx = x - t.x, dz = z - t.z;
          if (dx > t.r || dx < -t.r || dz > t.r || dz < -t.r) continue;
          const lx = t.c * dx - t.s * dz, lz = t.s * dx + t.c * dz;
          if (Math.abs(lx) < t.hx - 0.03 && Math.abs(lz) < t.hz - 0.03) {
            const k = Math.floor((y - t.lo) * 1000);
            if (k >= 0 && k < 340 && camY > y + 0.1) {
              t.hist[k]++; t.count++;
              t.squares[(Math.min(t.gz - 1, Math.floor((lz + t.hz - 0.03) * 10)) * t.gx + Math.min(t.gx - 1, Math.floor((lx + t.hx - 0.03) * 10))) * 34 + Math.floor(k / 10)]++;
            }
          }
        }
        if (y < 0.3) continue;
        const range2 = d * d * (1 + xn * xn + yn * yn);
        for (i = 0; i < liveWalls.length; i++) {
          const W = liveWalls[i];
          if (y > W.yTop) continue;
          const dx = x - W.x, dz = z - W.z, dd = dx * W.nx + dz * W.nz;
          if (dd > 0.2 || dd < -0.2) continue;
          const uu = dx * W.ux + dz * W.uz;
          if (uu > W.half || uu < -W.half) continue;
          if (W.dcam * W.dcam < 0.09 * range2) continue;            // seen too slantwise
          let skip = false, j;
          for (j = 0; j < W.holes.length; j++) { const o = W.holes[j]; if (Math.abs(uu - o.u) < o.hw && Math.abs(y - o.y) < o.hh) { skip = true; break; } }
          if (skip) continue;
          for (j = 0; j < W.near.length; j++) {
            const t = W.near[j];
            if (y > t.top + 0.08 || y < t.bottom - 0.05) continue;
            const ex = x - t.x, ez = z - t.z, lx = t.c * ex - t.s * ez, lz = t.s * ex + t.c * ez;
            if (Math.abs(lx) < t.hx + 0.06 && Math.abs(lz) < t.hz + 0.06) { skip = true; break; }
          }
          if (skip) continue;
          if (W.n * 2 + 2 > W.pts.length) { const bigger = new Float32Array(W.pts.length * 2); bigger.set(W.pts); W.pts = bigger; }
          W.pts[W.n * 2] = uu; W.pts[W.n * 2 + 1] = W.dcam > 0 ? dd : -dd; W.n++;
        }
      }

      times.push(p.time == null ? index : p.time);
      const here = times.length - 1;
      let fl = null;
      { let n = 0; for (let i = 0; i < 300; i++) n += floorHist[i];
        if (n >= need(1500)) { const L = levelOf(floorHist, -0.15, 0.015); if (L && L[1] > 0.6) fl = L[0]; } }
      floors.push(fl);
      cells.forEach((hist, key) => {
        let n = 0; for (let i = 0; i < cBins; i++) n += hist[i];
        if (n < need(300)) return;
        const L = levelOf(hist, cLo, 0.012);
        if (L && L[1] >= 0.7) ceilings.push({ key: key, photo: here, y: L[0] });
      });
      liveTops.forEach(t => {
        if (t.count < need(250)) return;
        const y = topOf(t.hist, t.lo, need(150));
        if (y != null && camY > y + 0.1) t.levels.push({ photo: here, y: y, index: index });
      });
      liveWalls.forEach(W => {
        const f = faceOf(W.pts, W.n, need(500));
        if (f && f.share > 0.5 && f.hi - f.lo >= 0.4 && f.sd < 0.012) W.faces[W.dcam > 0 ? 0 : 1].push(f);
      });
    });

    // The floor under each photo: the level seen by photos taken within a few seconds, when
    // the phone has hardly drifted; failing that, the floor of the whole scan (zero).
    const floorAt = k => {
      for (const reach of [3, 8]) {
        const near = [];
        for (let i = 0; i < floors.length; i++) if (floors[i] != null && Math.abs(times[i] - times[k]) <= reach) near.push(floors[i]);
        if (near.length) return median(near);
      }
      return 0;
    };
    const floorSeen = floors.filter(f => f != null);

    const out = { version: VERSION, photos: used, points: points, stride: stride,
      floor: { photos: floorSeen.length, spread: r4(spreadOf(floorSeen)) }, ceiling: null, tops: {}, walls: {} };

    // The ceiling: one height for each half-metre square, from every photo that saw it.
    const byCell = new Map(), seenBy = new Set();
    ceilings.forEach(c => { let a = byCell.get(c.key); if (!a) byCell.set(c.key, a = []); a.push(c.y - floorAt(c.photo)); seenBy.add(c.photo); });
    let cellList = [];
    byCell.forEach((a, key) => cellList.push({ x: (Math.floor(key / 4096) - 1024 + 0.5) / 2, z: ((key % 4096) - 1024 + 0.5) / 2, m: median(a), n: a.length, spread: a.length >= 3 ? spreadOf(a) : null }));
    if (cellList.length >= 3) {
      // A beam, a soffit or the top of a tall cupboard is lower than the ceiling around it.
      // So is the ceiling of a lowered hall: what is off the middle is told apart, and the plan says whose it is.
      const mid = median(cellList.map(c => c.m)), off = cellList.filter(c => Math.abs(c.m - mid) >= 0.15);
      cellList = cellList.filter(c => Math.abs(c.m - mid) < 0.15).sort((a, b) => a.m - b.m);
      const hs = cellList.map(c => c.m), within = cellList.filter(c => c.spread != null).map(c => c.spread);
      out.ceiling = { m: r3(median(hs)), low: r3(hs[Math.floor((hs.length - 1) * 0.1)]), high: r3(hs[Math.ceil((hs.length - 1) * 0.9)]),
        places: hs.length, photos: seenBy.size, spread: r4(within.length ? median(within) : spreadOf(hs)), scan: r3(wallH),
        cells: cellList.map(c => [r2(c.x), r2(c.z), r3(c.m), c.n]) };
      if (off.length) out.ceiling.others = off.map(c => [r2(c.x), r2(c.z), r3(c.m), c.n]);
    }

    tops.forEach(t => {
      const all = t.levels.map(l => l.y - floorAt(l.photo));
      if (all.length < 2) return;
      // Most photos have to agree on one level ...
      const m = median(all), agree = t.levels.filter((l, i) => Math.abs(all[i] - m) <= 0.02), hs = all.filter(h => Math.abs(h - m) <= 0.02), sp = spreadOf(hs);
      if (hs.length < 2 || hs.length < 0.6 * all.length) return;
      // ... and that level has to cover the thing. A crate on a desk is level too, but it
      // covers only part of the footprint, and the rest shows a second level beside it.
      const level = median(agree.map(l => l.y)), per = t.gx * t.gz;
      let seen = 0, same = 0;
      for (let c = 0; c < per; c++) {
        let n = 0, best = 0, at = 0;
        for (let k = 0; k < 34; k++) n += t.squares[c * 34 + k];
        if (n < Math.max(3, 12 / (stride * stride))) continue;
        for (let k = 1; k < 33; k++) { const v = t.squares[c * 34 + k - 1] + t.squares[c * 34 + k] + t.squares[c * 34 + k + 1]; if (v > best) { best = v; at = k; } }
        if (best < 0.5 * n) continue;                          // an upright surface, not a level one
        seen++;
        if (Math.abs(t.lo + (at + 0.5) / 100 - level) <= 0.03) same++;
      }
      if (seen < Math.max(6, 0.15 * per) || same < 0.7 * seen) return;
      // The scanner's box is drawn around a thing and whatever stands on it, so the real
      // top is at the box's top or below it, never well above.
      if (m - t.bottom < 0.05 || m > t.top + 0.03) return;
      out.tops[t.id] = { m: r3(m), spread: r4(sp), photos: hs.length, cover: r2(same / per), scan: r3(t.top) };
      t.known = agree;
    });

    walls.forEach(W => {
      const sides = {};
      W.faces.forEach((list, k) => {
        if (list.length < 3) return;
        const at = list.map(f => f.at), covered = new Uint8Array(Math.ceil(W.length / 0.1));
        list.forEach(f => { for (let i = Math.max(0, Math.floor((f.lo + W.length / 2) / 0.1)); i <= Math.min(covered.length - 1, Math.floor((f.hi + W.length / 2) / 0.1)); i++) covered[i] = 1; });
        let c = 0; covered.forEach(v => { c += v; });
        sides[k ? 'back' : 'front'] = { off: r4(median(at)), spread: r4(spreadOf(at)), photos: list.length, cover: r2(c / covered.length) };
      });
      if (sides.front || sides.back) out.walls[W.id] = sides;
    });

    // Last, how wide and how deep each of those tops is. This takes every depth pixel near
    // the top, so only the photos that saw its level are read, a second time.
    const again = new Map(), wide = tops.filter(t => t.known);
    wide.forEach(t => {
      t.seen = []; t.backs = wallsBehind(t, walls, out.walls);
      t.known.forEach(l => { if (!again.has(l.index)) again.set(l.index, []); again.get(l.index).push([t, l.y]); });
    });
    let done = 0;
    again.forEach((list, index) => {
      const m = depthOf(room.photos[index], read);
      if (m) list.forEach(q => { const e = edgesOf(m, q[0], q[1]); if (e) { e.photo = index; e.drift = driftOf(room.photos[index], Math.hypot(e.up, e.cam[0], e.cam[1])); q[0].seen.push(e); } });
      if (progress) progress(0.85 + 0.15 * (++done) / again.size);
    });
    wide.forEach(t => { Object.assign(out.tops[t.id], extentOf(t)); t.seen = null; });
    if (progress) progress(1);
    return out;
  }

  // What the phone calls: the raw scan in, both answers out, as JSON text.
  // progress(share from 0 to 1, what is being done)
  function process(rawJson, read, progress, opts) {
    const raw = Object.assign({}, typeof rawJson === 'string' ? JSON.parse(rawJson) : rawJson);
    delete raw.alignment; delete raw.lidar;
    // Whoever listens can answer false: then it stops where it is.
    const say = (part, words) => { if (progress && progress(part, words) === false) throw new Error('stopped'); };
    const alignment = align(core.fromRoomPlan(raw), read, p => say(p * 0.35, 'Lining the photos up with the plan'));
    raw.alignment = alignment;
    const lidar = check(core.fromRoomPlan(raw), read, p => say(0.35 + p * 0.65, 'Measuring from the depth points'), Object.assign({ stride: 2 }, opts, { alignment: alignment }));
    return JSON.stringify({ alignment: alignment, lidar: lidar });
  }

  // The same, as the two files that are kept beside the scan, in the very text that is
  // written, so that the phone and the Mac write the same bytes.
  function processFiles(rawJson, read, progress, opts) {
    const got = JSON.parse(process(rawJson, read, progress, opts));
    return JSON.stringify({ 'alignment.json': JSON.stringify(got.alignment, null, 1), 'lidar.json': JSON.stringify(got.lidar) });
  }

  return { VERSION: VERSION, align: align, check: check, process: process, processFiles: processFiles, splitGroups: splitGroups };
});
