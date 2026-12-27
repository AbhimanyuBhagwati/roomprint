// Roomprint arrange. One file, used by the iPhone app (JavaScriptCore) and the Mac viewer
// (browser): moving things about in a measured room. It needs roomprint-core.js.
//
//   wallGaps, clearGaps   how far a thing is from the walls, or from whatever is nearest, on each side
//   snapMove, snapTurn    where a thing that is being dragged or turned settles
//   freeSpot, wallSpot    a free patch of floor, or a free stretch of wall, for a new thing
//   CATALOGUE             the things that can be added
//   begin(room, edits)    one sitting of moving things about, with undo, for a screen that is touched
//
// The geometry is worked out from the same footprints and wall ends the core uses, in the
// room's own coordinates: x to the right, z down the plan, metres, yaw in degrees.

(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./roomprint-core.js'));
  else root.Roomprint.arrange = factory(root.Roomprint);
})(typeof globalThis !== 'undefined' ? globalThis : this, function (core) {
  'use strict';

  const RAD = Math.PI / 180, r3 = v => Math.round(v * 1000) / 1000 + 0, r2 = v => Math.round(v * 100) / 100 + 0;
  const normDeg = d => { d = ((d % 360) + 360) % 360; return d > 180 ? d - 360 : d; };

  // ---------- lengths between a thing and what is around it ----------

  // The upright box round a footprint.
  function boxOf(corners) {
    let x0 = Infinity, x1 = -Infinity, z0 = Infinity, z1 = -Infinity;
    corners.forEach(c => { x0 = Math.min(x0, c[0]); x1 = Math.max(x1, c[0]); z0 = Math.min(z0, c[1]); z1 = Math.max(z1, c[1]); });
    return { x0, x1, z0, z1, cx: (x0 + x1) / 2, cz: (z0 + z1) / 2 };
  }

  // side, the axis looked along (0 = x, 1 = z), and the direction looked in
  const SIDES = [['left', 0, -1], ['right', 0, 1], ['top', 1, -1], ['bottom', 1, 1]];

  // The nearest wall on each side of a box and the gap to it. A wall counts for a side when
  // part of it lies beside the box, within the box's own span, so a wall round the corner is
  // not measured to. The gap is to the closest point of that part; below zero means the box
  // reaches into the wall. `flat` says the part runs along the box's edge (within 1 in 100),
  // which is when standing flush against it means something. `deep` is how far the box
  // itself reaches back from that edge, for whoever has to write the gap's number somewhere.
  function wallGaps(c, room, b) {
    const walls = room.walls.map(w => ({ id: w.id, e: core.wallEnds(w) })), out = {};
    SIDES.forEach(([side, axis, dir]) => {
      const o = 1 - axis, lo = o ? b.z0 : b.x0, hi = o ? b.z1 : b.x1, mid = axis ? b.cz : b.cx, middle = o ? b.cz : b.cx;
      const edge = axis ? (dir < 0 ? b.z0 : b.z1) : (dir < 0 ? b.x0 : b.x1), slack = Math.min(0.02, (hi - lo) / 4);
      let best = null;
      walls.forEach(({ id, e }) => {
        let p = e[0], q = e[1];
        if (p[o] > q[o]) { const t = p; p = q; q = t; }
        const a = Math.max(p[o], lo + slack), z = Math.min(q[o], hi - slack);
        if (a > z) return;                                         // no part of it is beside the box
        const run = q[o] - p[o];
        let v0, v1, s0, s1;                                        // how far the part reaches along the look, and where on the span
        if (run < 1e-9) { v0 = Math.min(p[axis], q[axis]); v1 = Math.max(p[axis], q[axis]); s0 = s1 = p[o]; }
        else {
          const va = p[axis] + (a - p[o]) / run * (q[axis] - p[axis]), vz = p[axis] + (z - p[o]) / run * (q[axis] - p[axis]);
          if (va <= vz) { v0 = va; v1 = vz; s0 = a; s1 = z; } else { v0 = vz; v1 = va; s0 = z; s1 = a; }
        }
        if (dir < 0 ? v0 > mid : v1 < mid) return;                 // it is on the other side
        const near = dir < 0 ? Math.min(v1, mid) : Math.max(v0, mid), gap = dir < 0 ? edge - near : near - edge;
        const flat = run >= 1e-9 && v1 - v0 <= Math.max(0.005, 0.01 * (z - a));
        const at = flat ? Math.max(a, Math.min(z, middle)) : dir < 0 ? s1 : s0;
        if (!best || gap < best.gap - 1e-9) best = { wall: id, gap, flat, at, near, lo: a, hi: z };
      });
      if (best) {
        const pt = (v, s) => (axis ? [s, v] : [v, s]);
        out[side] = { wall: best.wall, gap: best.gap, flat: best.flat, from: pt(edge, best.at), to: pt(best.near, best.at), along: [pt(best.near, best.lo), pt(best.near, best.hi)], deep: axis ? b.z1 - b.z0 : b.x1 - b.x0 };
      }
    });
    return out;
  }

  // The same, but to whatever is nearest: another thing that stands in the way before the wall
  // does. `others` are the things that count; what lies flat or hangs overhead does not.
  function clearGaps(room, b, others) {
    const out = wallGaps(core, room, b);
    others.forEach(p => {
      const t = boxOf(core.footprint(p));
      SIDES.forEach(([side, axis, dir]) => {
        const lo = axis ? 'x0' : 'z0', hi = axis ? 'x1' : 'z1', a = Math.max(b[lo], t[lo]), z = Math.min(b[hi], t[hi]);
        if (z - a < 0.02) return;                                  // it is not beside the box
        const edge = axis ? (dir < 0 ? b.z0 : b.z1) : (dir < 0 ? b.x0 : b.x1), face = axis ? (dir < 0 ? t.z1 : t.z0) : (dir < 0 ? t.x1 : t.x0);
        const gap = dir < 0 ? edge - face : face - edge, at = Math.max(a, Math.min(z, axis ? b.cx : b.cz));
        if (gap < -0.02 || (out[side] && out[side].gap <= gap)) return;
        const pt = (v, s) => (axis ? [s, v] : [v, s]);
        out[side] = { thing: p.id, gap, flat: true, from: pt(edge, at), to: pt(face, at), along: [pt(face, a), pt(face, z)], deep: axis ? b.z1 - b.z0 : b.x1 - b.x0 };
      });
    });
    return out;
  }

  // ---------- where a thing settles ----------

  // Where a dragged thing settles: flush against a wall beside it, or lined up with the edges
  // or the middle of another thing, whichever is nearest and within `reach` metres. `o` is
  // the thing (its size and yaw are used), (x, z) the centre the pointer asks for, `others`
  // the things it may line up with. Returns the centre to use, which axes were caught, the
  // lines to draw for it, and the box it ends in.
  function snapMove(c, room, o, x, z, reach, others) {
    const out = { x, z, caught: [false, false], guides: [] };
    const mine = (cx, cz) => boxOf(core.rectCorners(cx, cz, o.size[0], o.size[2], o.yaw));
    const theirs = (others || []).map(p => ({ id: p.id, b: boxOf(core.footprint(p)) }));
    [0, 1].forEach(axis => {
      const b = mine(out.x, out.z), g = wallGaps(core, room, b);
      let best = null;
      const take = (shift, guide) => { if (Math.abs(shift) <= reach && (!best || Math.abs(shift) < Math.abs(best.shift) - 1e-6)) best = { shift, guide }; };
      // walls first, so a wall wins a tie
      (axis ? ['top', 'bottom'] : ['left', 'right']).forEach((side, k) => { const w = g[side]; if (w && w.flat) take(k ? w.gap : -w.gap, { type: 'wall', side, wall: w.wall }); });
      const keys = axis ? ['z0', 'cz', 'z1'] : ['x0', 'cx', 'x1'], span = axis ? ['x0', 'x1'] : ['z0', 'z1'];
      theirs.forEach(t => {
        // only things near enough to be lined up with by eye
        if (Math.max(t.b[span[0]] - b[span[1]], b[span[0]] - t.b[span[1]]) > 2.5) return;
        [[0, 0], [2, 2], [0, 2], [2, 0], [1, 1]].forEach(([i, j]) => take(t.b[keys[j]] - b[keys[i]], { type: 'thing', id: t.id, axis, at: t.b[keys[j]], middle: i === 1 }));
      });
      if (best) { if (axis) out.z += best.shift; else out.x += best.shift; out.caught[axis] = true; out.guides.push(best.guide); }
    });
    out.box = mine(out.x, out.z);
    out.guides.forEach(gd => {
      if (gd.type !== 'thing') return;
      const t = theirs.find(q => q.id === gd.id).b, s = gd.axis ? ['x0', 'x1'] : ['z0', 'z1'];
      const lo = Math.min(t[s[0]], out.box[s[0]]) - 0.12, hi = Math.max(t[s[1]], out.box[s[1]]) + 0.12;
      gd.line = gd.axis ? [[lo, gd.at], [hi, gd.at]] : [[gd.at, lo], [gd.at, hi]];
    });
    return out;
  }

  // Where a turned thing settles: square to a wall, or at 45° to one, when within `reach` degrees.
  function snapTurn(room, yaw, reach) {
    let best = null;
    (room.walls.length ? room.walls : [{ yaw: 0 }]).forEach(w => {
      for (let k = 0; k < 8; k++) {
        const off = normDeg(w.yaw + k * 45 - yaw), near = Math.abs(off) + (k % 2 ? 1 : 0);      // square wins a close call
        if (Math.abs(off) <= reach && (!best || near < best.near - 1e-9)) best = { near, off };
      }
    });
    return best ? { yaw: normDeg(yaw + best.off), caught: true } : { yaw: normDeg(yaw), caught: false };
  }

  // ---------- where a new thing can stand ----------

  const reachesFloor = o => o.size[1] > 0.04 && o.center[1] - o.size[1] / 2 < 1.2;                 // not a rug, and nothing that hangs overhead
  // What has to stay clear in front of a door or an open doorway: the core's own rule.
  const doorways = room => room.openings.filter(o => o.kind !== 'window').map(o => core.rectCorners(o.center[0], o.center[2], o.width, 1.4, o.yaw));
  const apart = (p, q, gap) => p.x1 + gap <= q.x0 || q.x1 + gap <= p.x0 || p.z1 + gap <= q.z0 || q.z1 + gap <= p.z0;

  // The middle of a free patch of floor near a point, for something w by d. Null when there is none.
  function freeSpot(room, x, z, w, d, skip) {
    const b = core.bounds(room), taken = room.objects.filter(o => o.id !== skip && reachesFloor(o)).map(o => boxOf(core.footprint(o)));
    let best = null;
    for (let i = b.minX + 0.2; i < b.maxX; i += 0.2) for (let j = b.minZ + 0.2; j < b.maxZ; j += 0.2) {
      const q = Math.hypot(i - x, j - z); if (best && q >= best[0]) continue;
      const me = core.rectCorners(i, j, w, d, 0), mine = boxOf(me);
      if (!taken.every(t => apart(mine, t, 0.02)) || !me.every(c => core.math.inPoly(c, room.floor.outline))) continue;
      best = [q, i, j];
    }
    return best ? [r2(best[1]), r2(best[2])] : null;
  }

  // The free stretch of wall nearest to a point where something w wide and d deep can stand
  // with its back flush to the wall, clear of things, doors and (when it is tall enough to
  // hide them) windows. Null when there is none.
  function wallSpot(room, x, z, w, d, base, top, skip) {
    const outline = room.floor.outline, doors = doorways(room);
    const taken = room.objects.filter(o => o.id !== skip && o.size[1] > 0.04 && Math.min(o.center[1] + o.size[1] / 2, top) - Math.max(o.center[1] - o.size[1] / 2, base) > 0.02).map(o => core.footprint(o));
    const windows = room.openings.filter(o => o.kind === 'window' && top > o.center[1] - o.height / 2 + 0.1).map(o => core.rectCorners(o.center[0], o.center[2], o.width, 0.6, o.yaw));
    const blocked = taken.concat(doors, windows).map(p => ({ p, b: boxOf(p) })), found = [];
    room.walls.forEach(wall => {
      if (wall.width < w) return;
      const e = core.wallEnds(wall), a = wall.yaw * RAD, n = [Math.sin(a), Math.cos(a)], u = [(e[1][0] - e[0][0]) / wall.width, (e[1][1] - e[0][1]) / wall.width];
      [1, -1].forEach(s => {
        const mid = [wall.center[0] + n[0] * s * 0.2, wall.center[2] + n[1] * s * 0.2];
        if (!core.math.inPoly(mid, outline)) return;                // that side of it is not this room
        for (let t = w / 2; t <= wall.width - w / 2 + 1e-9; t += Math.min(0.15, Math.max(0.05, wall.width - w))) {
          const c = [e[0][0] + u[0] * t + n[0] * s * d / 2, e[0][1] + u[1] * t + n[1] * s * d / 2];
          found.push({ far: Math.hypot(c[0] - x, c[1] - z), at: c, yaw: normDeg(wall.yaw + (s > 0 ? 0 : 180)), wall: wall.id });
        }
      });
    });
    found.sort((p, q) => p.far - q.far);
    const hit = found.find(f => {
      const me = core.rectCorners(f.at[0], f.at[1], w, d, f.yaw), b = boxOf(me), inner = me.map(c => [c[0] + (f.at[0] - c[0]) * 0.1, c[1] + (f.at[1] - c[1]) * 0.1]);
      return inner.every(c => core.math.inPoly(c, outline)) && blocked.every(q => apart(b, q.b, -0.03) || !core.math.polysOverlap(me, q.p, 0.03));
    });
    return hit ? { at: [r3(hit.at[0]), r3(hit.at[1])], yaw: core.math.r1(hit.yaw), wall: hit.wall } : null;
  }

  // Things to add with one touch. size is [width, height, depth] in metres; the last figure,
  // where there is one, is how high it hangs.
  const CATALOGUE = [
    ['Seating', [['Sofa', 'sofa', [2.1, 0.82, 0.92], '#8fa3a6'], ['Love seat', 'sofa', [1.5, 0.82, 0.88], '#b8a590'], ['Armchair', 'armchair', [0.82, 0.85, 0.85], '#b7694a'], ['Dining chair', 'chair', [0.48, 0.88, 0.54], '#a98058'], ['Desk chair', 'desk chair', [0.66, 1.08, 0.66], '#3f454c'], ['Bar stool', 'bar stool', [0.44, 1.0, 0.48], '#2e2f31'], ['Bench', 'bench', [1.2, 0.45, 0.38], '#c9b79c']]],
    ['Tables', [['Dining table', 'table', [1.8, 0.75, 0.9], '#a77b52'], ['Round table', 'round table', [1.1, 0.75, 1.1], '#a77b52'], ['Coffee table', 'coffee table', [1.1, 0.4, 0.6], '#8f6a48'], ['Side table', 'round table', [0.45, 0.52, 0.45], '#3c3f43'], ['Desk', 'desk', [1.4, 0.75, 0.7], '#c8a06a']]],
    ['Storage', [['Bookcase', 'bookcase', [0.9, 1.9, 0.32], '#b98d62'], ['Sideboard', 'sideboard', [1.6, 0.78, 0.42], '#8f6a48'], ['Dresser', 'dresser', [1.2, 0.85, 0.48], '#d9cfbf'], ['Wardrobe', 'wardrobe', [1.2, 2.05, 0.6], '#e7e2d8'], ['Nightstand', 'nightstand', [0.46, 0.52, 0.4], '#a77b52'], ['TV', 'tv', [1.25, 0.72, 0.05], '#16181b', 1.0]]],
    ['Bedroom', [['Double bed', 'bed', [1.6, 0.52, 2.05], '#7f94a3'], ['Single bed', 'bed', [0.95, 0.52, 2.0], '#a3836f'], ['Crib', 'crib', [1.3, 0.9, 0.7], '#efeae0']]],
    ['Soft and light', [['Rug', 'rug', [2.4, 0.01, 1.7], '#c9bda6'], ['Round rug', 'round rug', [2.0, 0.01, 2.0], '#a8b0a0'], ['Floor lamp', 'floor lamp', [0.42, 1.6, 0.42], '#f1e4c8'], ['Table lamp', 'table lamp', [0.3, 0.48, 0.3], '#f1e4c8'], ['Pendant lamp', 'pendant lamp', [0.45, 0.6, 0.45], '#d9b27c', 1.75], ['Plant', 'plant', [0.7, 1.5, 0.7], ''], ['Small plant', 'plant', [0.35, 0.5, 0.35], ''], ['Christmas tree', 'christmas tree', [1.0, 1.9, 1.0], ''], ['Picture', 'picture', [0.8, 0.6, 0.03], '#7d97a5', 1.3], ['Mirror', 'mirror', [0.7, 1.1, 0.03], '#cfdde4', 0.9], ['Curtains', 'curtain', [1.8, 2.2, 0.1], '#cabfae']]]
  ];
  // What belongs with its back to a wall, and what can only hang on one.
  const HANGS = /^(picture|mirror|tv)$/, BACKED = /^(sofa|bed|crib|cabinet|drawers|shelves|desk|fridge|oven|stove|dishwasher|washer|sink|toilet|fireplace|picture|mirror|tv)$/;

  // ---------- one sitting of moving things about ----------

  // `edits` is a design to go on from. The room that comes in is never changed: what is
  // done here comes out of `edits()` as the same list of changes a language model writes.
  // Every step can be undone. What goes to the screen goes as JSON text.
  function begin(roomOrJson, startEdits) {
    const base = typeof roomOrJson === 'string' ? JSON.parse(roomOrJson) : roomOrJson;
    const given = typeof startEdits === 'string' ? (startEdits.trim() ? JSON.parse(startEdits) : []) : startEdits || [];
    const from = core.applyEdits(base, given).room, original = {};
    base.objects.forEach(o => { original[o.id] = o; });
    let now = from.objects, past = [], next = [], touched = {};
    const room = () => Object.assign({}, from, { objects: now });
    const find = id => now.find(o => o.id === id) || null;
    const copy = v => JSON.parse(JSON.stringify(v));
    const remember = () => { past.push(JSON.stringify([now, touched])); if (past.length > 200) past.shift(); next = []; };
    const restore = text => { const s = JSON.parse(text); now = s[0]; touched = s[1]; };
    // Things that go along when something is moved: what stands on top of it, and its own chairs.
    function riders(o) {
      const fp = core.footprint(o), top = o.center[1] + o.size[1] / 2, seats = /chair|stool/;
      return now.filter(p => p !== o && ((p.on === o.id && seats.test(p.kind) && !seats.test(o.kind)) ||
        (o.size[1] > 0.15 && Math.abs(p.center[1] - p.size[1] / 2 - top) < 0.08 && core.math.inPoly([p.center[0], p.center[2]], fp))));
    }
    // Puts a thing somewhere, with what goes along with it carried round its middle.
    function place(o, x, z, yaw) {
      const a = (yaw - o.yaw) * RAD, c = Math.cos(a), s = Math.sin(a), ox = o.center[0], oz = o.center[2], along = riders(o);
      along.forEach(p => {
        const dx = p.center[0] - ox, dz = p.center[2] - oz;
        p.center[0] = r3(x + dx * c + dz * s); p.center[2] = r3(z - dx * s + dz * c); p.yaw = core.math.r1(normDeg(p.yaw + yaw - o.yaw)); touched[p.id] = 1;
      });
      o.center[0] = r3(x); o.center[2] = r3(z); o.yaw = core.math.r1(normDeg(yaw)); touched[o.id] = 1;
    }
    const neighbours = (o, along) => now.filter(p => p !== o && along.indexOf(p) < 0 && reachesFloor(p));
    // What a thing would be in the way of there, in as few words as the screen needs.
    function trouble(o) { return core.check(room(), [o.id]).map(w => ({ type: w.type, other: w.other || null, say: w.say, sayFt: w.sayFt })); }
    const gap = (g, side) => ({ side, m: r3(g.gap), s: core.shown(Math.max(0, g.gap), 'm'), ft: core.feet(Math.max(0, g.gap), true), from: g.from.map(r3), to: g.to.map(r3), to_: g.wall || g.thing, wall: !!g.wall });
    // Four gaps at most, and none that says nothing: a thing that is flush has no gap to letter.
    function gapsOf(o, others) {
      const g = clearGaps(room(), boxOf(core.footprint(o)), others);
      return SIDES.map(s => s[0]).filter(s => g[s] && g[s].gap > 0.004 && g[s].gap < 30).map(s => gap(g[s], s));
    }
    // Pushes a thing back out of the walls it reaches into, when there is room for it.
    function backIn(o) {
      [0, 1].forEach(axis => {
        const g = wallGaps(core, from, boxOf(core.footprint(o))), p = g[axis ? 'top' : 'left'], q = g[axis ? 'bottom' : 'right'];
        const over = p && p.gap < -0.001 && p.gap > -1 ? -p.gap : 0, under = q && q.gap < -0.001 && q.gap > -1 ? -q.gap : 0;
        if (over && !under && (!q || q.gap >= over)) o.center[axis ? 2 : 0] = r3(o.center[axis ? 2 : 0] + over);
        else if (under && !over && (!p || p.gap >= under)) o.center[axis ? 2 : 0] = r3(o.center[axis ? 2 : 0] - under);
      });
    }
    function newId(kind) { let n = 1; while (original[kind + '-' + n] || find(kind + '-' + n)) n++; return kind + '-' + n; }
    const slug = s => String(s || 'item').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'item';

    const api = {
      // A finger on a thing: where it settles, what it lines up with, and the gaps round it. Nothing is kept yet.
      drag(id, x, z, reach, free) {
        const o = find(id); if (!o) return 'null';
        const along = riders(o), others = neighbours(o, along), was = [o.center[0], o.center[2]];
        const s = free ? { x: r2(x), z: r2(z), caught: [false, false], guides: [] } : snapMove(core, from, o, x, z, reach, others);
        const at = [s.caught[0] ? r3(s.x) : r2(s.x), s.caught[1] ? r3(s.z) : r2(s.z)];
        o.center[0] = at[0]; o.center[2] = at[1];
        const answer = { x: at[0], z: at[1], yaw: o.yaw, caught: s.caught, guides: s.guides.map(g => (g.type === 'thing' ? { line: g.line, with: g.id, middle: !!g.middle } : { wall: g.wall, side: g.side })),
          gaps: gapsOf(o, others), trouble: trouble(o), along: along.map(p => p.id) };
        o.center[0] = was[0]; o.center[2] = was[1];
        return JSON.stringify(answer);
      },
      // Two fingers turning a thing: the angle it settles at.
      turning(id, yaw, reach) {
        const o = find(id); if (!o) return 'null';
        const s = snapTurn(from, yaw, reach), was = o.yaw, others = neighbours(o, riders(o)); o.yaw = s.yaw;
        const answer = { x: o.center[0], z: o.center[2], yaw: core.math.r1(s.yaw), caught: [s.caught, s.caught], guides: [], gaps: gapsOf(o, others), trouble: trouble(o), along: riders(o).map(p => p.id) };
        o.yaw = was;
        return JSON.stringify(answer);
      },
      // Lets go: this is a step, and can be undone.
      put(id, x, z, yaw) {
        const o = find(id); if (!o) return false;
        const to = yaw == null ? o.yaw : yaw;
        if (Math.abs(o.center[0] - x) < 5e-4 && Math.abs(o.center[2] - z) < 5e-4 && Math.abs(normDeg(o.yaw - to)) < 0.05) return false;
        remember(); place(o, x, z, to); return true;
      },
      // A quarter turn, or whatever is asked for, about its own middle; out of the wall again if it reached into one.
      turn(id, by) {
        const o = find(id); if (!o) return false;
        remember();
        const probe = copy(o); probe.yaw = snapTurn(from, o.yaw + by, 3).yaw; backIn(probe);
        place(o, probe.center[0], probe.center[2], probe.yaw); return true;
      },
      // Adds something near a point: `e` is { kind, size, color?, elevation?, label? }. What belongs
      // against a wall goes to the nearest free stretch of one. Returns the new thing's id.
      add(json, x, z) {
        const e = typeof json === 'string' ? JSON.parse(json) : json, size = e.size.slice(), kind = slug(e.kind), shape = core.shapeName({ kind: e.kind, label: e.label || e.kind });
        let elevation = e.elevation || 0, spot = null;
        if (shape === 'curtain') {
          // Curtains go to the nearest window that has none, a hand wider than it on each side.
          const bare = from.openings.filter(o => o.kind === 'window' && !now.some(p => /curtain/.test(p.kind) && Math.hypot(p.center[0] - o.center[0], p.center[2] - o.center[2]) < 0.5))
            .sort((p, q) => Math.hypot(p.center[0] - x, p.center[2] - z) - Math.hypot(q.center[0] - x, q.center[2] - z))[0];
          if (bare) {
            const a = bare.yaw * RAD, n = [Math.sin(a), Math.cos(a)], s = core.math.inPoly([bare.center[0] + n[0] * 0.2, bare.center[2] + n[1] * 0.2], from.floor.outline) ? 1 : -1;
            size[0] = r2(bare.width + 0.4); size[1] = r2(bare.center[1] + bare.height / 2 + 0.12);
            spot = { at: [r3(bare.center[0] + n[0] * s * size[2] / 2), r3(bare.center[2] + n[1] * s * size[2] / 2)], yaw: core.math.r1(normDeg(bare.yaw + (s > 0 ? 0 : 180))) };
          }
        }
        if (!spot && BACKED.test(shape)) spot = wallSpot(room(), x, z, size[0], size[2], HANGS.test(shape) ? elevation : 0, elevation + size[1]);
        if (!spot) { const free = shape === 'rug' || shape === 'roundrug' || shape === 'pendant' ? [r2(x), r2(z)] : freeSpot(room(), x, z, size[0], size[2]); spot = { at: free || [r2(x), r2(z)], yaw: 0 }; }
        remember();
        const o = { id: newId(kind), kind, label: e.label || e.kind, size: size.map(r3), center: [spot.at[0], r3(elevation + size[1] / 2), spot.at[1]], yaw: spot.yaw, added: true };
        if (e.color) o.color = String(e.color);
        now.push(o); touched[o.id] = 1; return o.id;
      },
      // A second one beside it, where there is room.
      again(id) {
        const o = find(id); if (!o) return '';
        const c = Math.cos(o.yaw * RAD), s = Math.sin(o.yaw * RAD), w = o.size[0] + 0.05, others = now.filter(reachesFloor).map(p => boxOf(core.footprint(p)));
        const tries = [[c * w, -s * w], [-c * w, s * w], [s * (o.size[2] + 0.05), c * (o.size[2] + 0.05)], [-s * (o.size[2] + 0.05), -c * (o.size[2] + 0.05)]].map(v => [o.center[0] + v[0], o.center[2] + v[1]]);
        const free = tries.find(p => { const me = core.rectCorners(p[0], p[1], o.size[0], o.size[2], o.yaw), b = boxOf(me); return me.every(q => core.math.inPoly(q, from.floor.outline)) && others.every(t => apart(b, t, 0)); });
        const at = free || freeSpot(room(), o.center[0], o.center[2], o.size[0], o.size[2]) || [o.center[0] + 0.3, o.center[2] + 0.3];
        remember();
        const twin = copy(o); delete twin.on; delete twin.measured; delete twin.scanId; delete twin.confidence;
        if (!o.added) twin.like = o.id;          // so it is drawn as the photos show that one
        twin.id = newId(o.kind); twin.added = true; twin.center[0] = r3(at[0]); twin.center[2] = r3(at[1]);
        now.push(twin); touched[twin.id] = 1; return twin.id;
      },
      remove(id) { const o = find(id); if (!o) return false; remember(); now = now.filter(p => p !== o); now.forEach(p => { if (p.on === id) delete p.on; }); delete touched[id]; return true; },
      // A new size, from the floor (or wherever its underside is) up and about its middle.
      resize(id, w, h, d) {
        const o = find(id); if (!o || !(w > 0) || !(h > 0) || !(d > 0)) return false;
        remember(); const bottom = o.center[1] - o.size[1] / 2; o.size = [r3(w), r3(h), r3(d)]; o.center[1] = r3(bottom + h / 2); delete o.measured; if (!o.added) o.resized = true; backIn(o); touched[id] = 1; return true;
      },
      colour(id, hex) { const o = find(id); if (!o) return false; remember(); if (hex) o.color = String(hex); else delete o.color; touched[id] = 1; return true; },
      // Goes on from a list of changes that was kept while the app was closed: one step, which can be undone like any other.
      resume(edits) {
        const list = typeof edits === 'string' ? JSON.parse(edits) : edits; if (!Array.isArray(list) || !list.length) return false;
        const was = {}, key = o => JSON.stringify([o.center, o.yaw, o.size, o.color || null]); from.objects.forEach(o => { was[o.id] = key(o); });
        remember(); now = core.applyEdits(base, list).room.objects; touched = {}; now.forEach(o => { if (was[o.id] !== key(o)) touched[o.id] = 1; }); return true;
      },
      undo() { if (!past.length) return false; next.push(JSON.stringify([now, touched])); restore(past.pop()); return true; },
      redo() { if (!next.length) return false; past.push(JSON.stringify([now, touched])); restore(next.pop()); return true; },
      // Everything the screen draws, the lowest thing first.
      state() {
        const ids = Object.keys(touched).filter(find), name = core.namer(room());
        return JSON.stringify({
          things: now.slice().sort((a, b) => (a.center[1] + a.size[1] / 2) - (b.center[1] + b.size[1] / 2)).map(o => ({
            id: o.id, name: name(o), kind: o.kind, at: [r3(o.center[0]), r3(o.center[2])], yaw: o.yaw, size: o.size, base: r3(o.center[1] - o.size[1] / 2),
            fill: core.fillFor(o), own: !!o.color, added: !!o.added, moved: !!touched[o.id], look: core.symbol(o) })),
          warnings: ids.length ? core.check(room(), ids).map(w => ({ id: w.id, other: w.other || null, type: w.type, say: w.say, sayFt: w.sayFt })) : [],
          undo: past.length, redo: next.length, changes: api.list().length
        });
      },
      // The gaps round something that is standing still.
      gaps(id) { const o = find(id); return JSON.stringify(o ? gapsOf(o, neighbours(o, riders(o))) : []); },
      // What was done, as the shortest list of changes that gives the same room: one line for a
      // thing however often it was moved. New things come first, so none can take over the name
      // of something that was removed.
      list() {
        const out = [], here = {};
        now.forEach(o => { here[o.id] = 1; });
        now.filter(o => !original[o.id]).forEach(o => {
          const e = { op: 'add', kind: o.kind, size: o.size.slice(), at: [o.center[0], o.center[2]], yaw: o.yaw }, up = r3(o.center[1] - o.size[1] / 2);
          if (o.label && o.label !== o.kind) e.label = o.label;
          if (Math.abs(up) > 0.002) e.elevation = up;
          ['color', 'material', 'notes', 'like'].forEach(k => { if (o[k] != null) e[k] = o[k]; });
          out.push(e);
        });
        now.filter(o => original[o.id]).forEach(o => {
          const was = original[o.id], same = (a, b) => Math.abs(a - b) < 5e-4, up = r3(o.center[1] - o.size[1] / 2);
          if (!o.size.every((v, i) => same(v, was.size[i]))) out.push({ op: 'resize', id: o.id, size: o.size.slice() });
          if (Math.abs(normDeg(o.yaw - was.yaw)) > 0.04) out.push({ op: 'rotate', id: o.id, yaw: o.yaw });
          const lifted = !same(up, r3(was.center[1] - was.size[1] / 2));
          if (!same(o.center[0], was.center[0]) || !same(o.center[2], was.center[2]) || lifted) { const e = { op: 'move', id: o.id, to: [o.center[0], o.center[2]] }; if (lifted) e.elevation = up; out.push(e); }
          const set = {}; ['color', 'material', 'label', 'notes'].forEach(k => { if ((o[k] == null ? null : o[k]) !== (was[k] == null ? null : was[k])) set[k] = o[k] == null ? null : o[k]; });
          if (Object.keys(set).length) out.push(Object.assign({ op: 'set', id: o.id }, set));
        });
        // What a design said about walls and the floor stays as it was.
        given.filter(e => e && e.op === 'set' && e.id && (e.id === 'floor' || !original[e.id])).forEach(e => { if (!here[e.id]) out.push(e); });
        base.objects.filter(o => !here[o.id]).forEach(o => out.push({ op: 'remove', id: o.id }));
        return out;
      },
      edits() { return JSON.stringify(api.list()); },
      roomText() { return JSON.stringify(room()); }
    };
    return api;
  }

  return { boxOf, wallGaps, clearGaps, snapMove, snapTurn, freeSpot, wallSpot, CATALOGUE, catalogue: () => JSON.stringify(CATALOGUE), begin };
});
