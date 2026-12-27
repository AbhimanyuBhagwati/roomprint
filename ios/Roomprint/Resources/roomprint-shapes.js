// Roomprint shapes. One file, used by the iPhone app (JavaScriptCore) and the Mac viewer
// (browser): what a room looks like in three dimensions, as plain lists of simple parts that
// SceneKit and three.js both know how to draw. It needs roomprint-core.js.
//
//   parts(thing, colour)   a piece of furniture, sized to its measured box
//   wallPlan(room, wall)   which side of a wall is outside, how far it runs on at its corners
//                          and the holes in it for doors and windows
//   scene(room)            the whole room: floor, walls and things, with everything above
//
// Every piece of furniture stands on y = 0, is centred on x and z, and faces +z: the side a
// chair is entered from, a cabinet opens to, a bed's foot. That matches how the scanner turns
// things. They are stand-ins with the right kind, size and colour, not copies of the real piece.
//
// A part is one of these, in metres:
//   { t: 'box',  s: [w, h, d] }
//   { t: 'soft', s: [w, h, d], r }          a box with rounded edges
//   { t: 'tube', r0, r1, h, n, open }       r0 at the bottom, r1 at the top, n sides; open: no lids
//   { t: 'ball', r, n, up }                n steps round it and `up` from top to bottom
// and carries where it goes and what it is made of. In this order it is stretched, moved, turned and put in place:
//   k [x, y, z]  o [x, y, z]  e [x, y, z] in radians (about x, then y, then z of its own axes, or
//   y, x, z when `yxz`)  p [x, y, z]
//   m { c: colour, r: roughness, m: metalness, e: colour it glows in, ei: how much, two: seen from both sides, plain: never shaded }

(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./roomprint-core.js'));
  else root.Roomprint.shapes = factory(root.Roomprint);
})(typeof globalThis !== 'undefined' ? globalThis : this, function (core) {
  'use strict';

  const RAD = Math.PI / 180, WALL_T = core.WALL;

  const std = (c, r = 0.8, m = 0) => ({ c, r, m });
  // Lighter (k > 0, toward white) or darker (k < 0), worked out in light rather than in the numbers a colour is written with.
  const lin = v => (v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)), unlin = v => (v <= 0.0031308 ? v * 12.92 : 1.055 * Math.pow(v, 1 / 2.4) - 0.055);
  function shade(color, k) {
    const s = String(color).replace('#', ''), full = s.length === 3 ? s.replace(/./g, '$&$&') : s;
    return '#' + [0, 2, 4].map(i => {
      const v = lin(parseInt(full.slice(i, i + 2), 16) / 255), w = k < 0 ? v * (1 + k) : v + (1 - v) * k;
      return Math.round(Math.max(0, Math.min(1, unlin(w))) * 255).toString(16).padStart(2, '0');
    }).join('');
  }

  function kit(out) {
    const put = part => { out.push(part); return part; }, some = v => Math.max(v, 0.002);
    return {
      box: (w, h, d, x, y, z, m) => put({ t: 'box', s: [some(w), some(h), some(d)], p: [x, y + h / 2, z], m }),
      soft: (w, h, d, x, y, z, m, r = 0.05) => put({ t: 'soft', s: [w, h, d], r, p: [x, y + h / 2, z], m }),
      cyl: (r0, r1, h, x, y, z, m, n = 28) => put({ t: 'tube', r0, r1, h, n, p: [x, y + h / 2, z], m }),
      // A round bar lying down, with its middle at (x, y, z): ALONG the width, or front to BACK.
      bar: (r, long, x, y, z, m, e, n = 28) => put({ t: 'tube', r0: r, r1: r, h: long, n, p: [x, y, z], e, m }),
      ball: (r, x, y, z, m, sy = 1) => put(Object.assign({ t: 'ball', r, n: 20, up: 14, p: [x, y, z], m }, sy === 1 ? null : { k: [1, sy, 1] })),
      put
    };
  }

  const ALONG = [0, 0, Math.PI / 2], BACK = [Math.PI / 2, 0, 0];

  // Repeatable "random" numbers, so a plant keeps its leaves between redraws.
  function dice(seed) { let s = seed; return () => { s = (s * 16807) % 2147483647; return s / 2147483647; }; }

  const METAL = '#3a3d42', WOOD = '#8a6242';
  function legs(k, w, d, h, t, mat, inset = 0.03) { [[1, 1], [1, -1], [-1, 1], [-1, -1]].forEach(s => k.box(t, h, t, s[0] * (w / 2 - t / 2 - inset), 0, s[1] * (d / 2 - t / 2 - inset), mat)); }

  // Doors or drawers on the front of a carcass.
  function fronts(k, w, h, d, color, y0, drawers) {
    const face = std(shade(color, 0.07), 0.6), knob = std('#9a9a98', 0.35, 0.7);
    if (drawers) {
      const cols = w > 1.1 ? 2 : 1, rows = Math.max(2, Math.round(h / 0.24)), cw = w / cols, rh = h / rows;
      for (let c = 0; c < cols; c++) for (let r = 0; r < rows; r++) {
        const x = -w / 2 + cw * (c + 0.5), y = y0 + rh * r;
        k.box(cw - 0.012, rh - 0.012, 0.016, x, y + 0.006, d / 2 + 0.002, face); k.box(Math.min(0.14, cw * 0.4), 0.012, 0.018, x, y + rh / 2, d / 2 + 0.018, knob);
      }
    } else {
      const n = Math.max(1, Math.round(w / 0.45)), cw = w / n;
      for (let c = 0; c < n; c++) {
        const x = -w / 2 + cw * (c + 0.5);
        k.box(cw - 0.012, h - 0.012, 0.016, x, y0 + 0.006, d / 2 + 0.002, face);
        k.box(0.012, Math.min(0.14, h * 0.4), 0.018, x + (c % 2 ? -1 : 1) * (cw / 2 - 0.045), y0 + h * (h > 1.2 ? 0.45 : 0.6), d / 2 + 0.018, knob);
      }
    }
  }

  const S = {
    chair(k, w, h, d, c) {
      const seat = Math.min(0.46, h * 0.5), m = std(c), leg = std(METAL, 0.45, 0.5), sw = Math.min(w, 0.56) * 0.9;
      k.soft(sw, 0.07, d * 0.78, 0, seat - 0.05, d * 0.04, m, 0.03);
      k.soft(sw * 0.95, h - seat - 0.08, 0.055, 0, seat + 0.08, -d / 2 + 0.05, m, 0.027);
      legs(k, sw, d * 0.86, seat - 0.05, 0.028, leg, 0.01);
      [1, -1].forEach(s => k.box(0.026, 0.13, 0.026, s * (sw / 2 - 0.06), seat, -d / 2 + 0.06, leg));
    },
    swivel(k, w, h, d, c) {
      const seat = Math.min(0.48, h * 0.45), m = std(c), leg = std(METAL, 0.45, 0.5), sw = w * 0.72;
      k.soft(sw, 0.09, d * 0.66, 0, seat - 0.06, 0.02, m, 0.04); k.soft(sw * 0.92, h - seat - 0.1, 0.07, 0, seat + 0.1, -d * 0.33, m, 0.034);
      k.box(0.05, 0.16, 0.03, 0, seat - 0.02, -d * 0.36, leg); k.cyl(0.03, 0.03, seat - 0.1, 0, 0.06, 0, leg);
      for (let i = 0; i < 5; i++) { const a = i * Math.PI * 2 / 5, L = Math.min(w, d) * 0.44, b = k.box(L, 0.03, 0.04, Math.cos(a) * L / 2, 0.06, Math.sin(a) * L / 2, leg); b.e = [0, -a, 0]; k.ball(0.03, Math.cos(a) * L, 0.03, Math.sin(a) * L, leg); }
      [1, -1].forEach(s => { k.box(0.05, 0.03, d * 0.4, s * w * 0.42, seat + 0.18, 0, leg); k.box(0.03, 0.2, 0.03, s * w * 0.42, seat - 0.02, 0, leg); });
    },
    stool(k, w, h, d, c) {
      const seat = h * 0.68, m = std(c, 0.6), leg = std('#b9bcc0', 0.25, 0.85);
      k.soft(w * 0.9, 0.08, d * 0.8, 0, seat - 0.05, 0.02, m, 0.035); k.soft(w * 0.88, h - seat - 0.03, 0.06, 0, seat + 0.03, -d * 0.38, m, 0.028);
      k.cyl(0.028, 0.028, seat - 0.05, 0, 0.02, 0, leg); k.cyl(Math.min(w, d) * 0.42, Math.min(w, d) * 0.4, 0.02, 0, 0, 0, leg); k.box(w * 0.5, 0.02, 0.02, 0, seat * 0.38, d * 0.26, leg);
    },
    roundstool(k, w, h, d, c) { const m = std(c), r = Math.min(w, d) / 2; k.cyl(r, r, 0.05, 0, h - 0.05, 0, m); legs(k, r * 1.5, r * 1.5, h - 0.05, 0.03, std(WOOD), 0); },
    sofa(k, w, h, d, c) {
      const m = std(c, 0.95), m2 = std(shade(c, 0.06), 0.95), arm = Math.min(0.2, w * 0.14), seat = Math.min(0.44, h * 0.55), back = Math.min(0.24, d * 0.28);
      k.soft(w, seat - 0.16, d - 0.02, 0, 0.08, 0, m, 0.04); k.soft(w - arm, h - 0.1, back, 0, 0.1, -d / 2 + back / 2, m, 0.07);
      [1, -1].forEach(s => k.soft(arm, Math.min(h * 0.75, seat + 0.18) - 0.08, d, s * (w / 2 - arm / 2), 0.08, 0, m, 0.06));
      const inner = w - arm * 2, n = Math.max(1, Math.round(inner / 0.72)), cw = inner / n;
      for (let i = 0; i < n; i++) { const x = -inner / 2 + cw * (i + 0.5); k.soft(cw - 0.015, 0.16, d - back - 0.02, x, seat - 0.1, back / 2, m2, 0.05); k.soft(cw - 0.03, h - seat - 0.02, 0.15, x, seat + 0.04, -d / 2 + back + 0.05, m2, 0.06); }
      legs(k, w, d, 0.09, 0.04, std('#3b2d22'), 0.05);
    },
    bed(k, w, h, d, c) {
      const frame = std(WOOD), sheet = std('#f3f1ec', 0.95), head = Math.max(h, 0.95), top = Math.min(0.55, h);
      k.box(w, top * 0.45, d, 0, 0.06, 0, frame); legs(k, w, d, 0.07, 0.06, frame); k.box(w, head, 0.06, 0, 0, -d / 2 + 0.03, frame);
      k.soft(w - 0.06, top * 0.5, d - 0.1, 0, top * 0.48, 0.02, sheet, 0.07); k.soft(w - 0.01, top * 0.36, d * 0.66, 0, top * 0.66, d * 0.165, std(c, 0.95), 0.07);
      const n = w > 1.2 ? 2 : 1; for (let i = 0; i < n; i++) k.soft(Math.min(0.68, w / n - 0.1), 0.14, 0.42, (i - (n - 1) / 2) * w / 2, top * 0.95, -d / 2 + 0.32, sheet, 0.065);
    },
    crib(k, w, h, d, c) { const m = std(c); legs(k, w, d, h, 0.045, m, 0); k.soft(w - 0.08, 0.12, d - 0.08, 0, h * 0.35, 0, std('#f3f1ec'), 0.05); [1, -1].forEach(s => { k.box(w, 0.04, 0.03, 0, h - 0.04, s * (d / 2 - 0.02), m); for (let x = -w / 2 + 0.09; x < w / 2 - 0.05; x += 0.08) k.box(0.015, h * 0.7, 0.015, x, h * 0.28, s * (d / 2 - 0.02), m); }); },
    table(k, w, h, d, c) { const m = std(c, 0.6), t = Math.min(0.045, h * 0.12), l = Math.min(0.07, w * 0.1); k.box(w, t, d, 0, h - t, 0, m); legs(k, w, d, h - t, l, std(shade(c, -0.12), 0.65)); if (h > 0.5) k.box(w - 0.14, 0.06, d - 0.14, 0, h - t - 0.06, 0, std(shade(c, -0.12))); },
    roundtable(k, w, h, d, c) { const m = std(c, 0.6), t = Math.min(0.04, h * 0.12); const top = k.cyl(0.5, 0.5, t, 0, h - t, 0, m, 48); top.k = [w, 1, d]; k.cyl(0.05, 0.05, h - t, 0, 0, 0, m); const b = k.cyl(0.26, 0.24, 0.03, 0, 0, 0, m, 40); b.k = [w, 1, d]; },
    desk(k, w, h, d, c) { const m = std(c, 0.6); k.box(w, 0.035, d, 0, h - 0.035, 0, m); [1, -1].forEach(s => { k.box(0.04, h - 0.035, 0.04, s * (w / 2 - 0.05), 0, d / 2 - 0.05, std(METAL)); k.box(0.04, h - 0.035, 0.04, s * (w / 2 - 0.05), 0, -d / 2 + 0.05, std(METAL)); }); if (w > 0.9) { const g = 0.36; k.box(g, 0.24, d - 0.12, w / 2 - g / 2 - 0.09, h - 0.275, 0, std(shade(c, 0.1))); k.box(0.1, 0.012, 0.02, w / 2 - g / 2 - 0.09, h - 0.16, d / 2 - 0.055, std('#777777')); } },
    bench(k, w, h, d, c) { k.soft(w, Math.min(0.08, h * 0.25), d, 0, h - Math.min(0.08, h * 0.25), 0, std(c), 0.03); legs(k, w, d, h - 0.07, 0.045, std(WOOD)); },
    cabinet(k, w, h, d, c, o) {
      const low = o.base < 0.05, foot = low ? Math.min(0.08, h * 0.1) : 0, top = low && h > 0.6 && h < 1.1 ? 0.03 : 0;
      k.box(w, h - foot - top, d - 0.02, 0, foot, -0.01, std(shade(c, -0.05))); if (foot) k.box(w - 0.04, foot, d - 0.08, 0, 0, -0.03, std('#4a4a48'));
      if (top) k.box(w, top, d + 0.01, 0, h - top, 0, std(o.counter ? '#b9b2a8' : c, 0.45)); fronts(k, w, h - foot - top, d - 0.02, c, foot, false);
    },
    drawers(k, w, h, d, c) { const foot = Math.min(0.1, h * 0.15), m = std(c); k.box(w, h - foot, d - 0.02, 0, foot, -0.01, std(shade(c, -0.05))); legs(k, w, d - 0.02, foot, 0.04, std(WOOD)); fronts(k, w, h - foot - 0.02, d - 0.02, c, foot, true); k.box(w + 0.01, 0.02, d, 0, h - 0.02, 0, m); },
    shelves(k, w, h, d, c, o) {
      const m = std(c), t = 0.022, n = Math.max(1, Math.round(h / 0.36)), rnd = dice(Math.round(w * 1000 + h * 77) + 11), hues = ['#8c4a3c', '#3f5d6b', '#c9a45c', '#5d6b4a', '#d8d0c2', '#6b5876', '#2f3b46'];
      if (h < 0.12) { k.box(w, h, d, 0, 0, 0, m); return; }
      [1, -1].forEach(s => k.box(t, h, d, s * (w / 2 - t / 2), 0, 0, m)); k.box(w, h, 0.008, 0, 0, -d / 2 + 0.004, std(shade(c, -0.12)));
      for (let i = 0; i <= n; i++) k.box(w - t * 2, t, d, 0, Math.min(h - t, i * (h - t) / n), 0, m);
      if (/book|shelv|shelf/.test(o.words)) for (let i = 0; i < n; i++) { let x = -w / 2 + t + 0.02; const y = i * (h - t) / n + t, room = (h - t) / n - t; const end = -w / 2 + w * (0.45 + rnd() * 0.45); while (x < end) { const bw = 0.018 + rnd() * 0.03; k.box(bw - 0.002, room * (0.55 + rnd() * 0.3), d * 0.65, x + bw / 2, y, -d * 0.1, std(hues[Math.floor(rnd() * hues.length)])); x += bw; } }
    },
    tv(k, w, h, d) { const m = std('#16181b', 0.25, 0.2); k.box(w, h, Math.min(d, 0.05), 0, 0, 0, m); k.box(w - 0.02, h - 0.02, 0.004, 0, 0.01, Math.min(d, 0.05) / 2 + 0.001, std('#0a0d14', 0.12, 0.3)); },
    fridge(k, w, h, d, c) { const m = std(c, 0.35, 0.45), H = std('#6e7276', 0.3, 0.8); k.box(w, h, d - 0.05, 0, 0, -0.025, std(shade(c, -0.25), 0.5, 0.3)); const f = h * 0.36; [1, -1].forEach(s => { k.box(w / 2 - 0.006, h - f - 0.01, 0.045, s * w / 4, f + 0.005, d / 2 - 0.025, m); k.box(0.02, (h - f) * 0.6, 0.03, s * 0.035, f + 0.12, d / 2 + 0.012, H); }); k.box(w - 0.006, f - 0.03, 0.045, 0, 0.03, d / 2 - 0.025, m); k.box(w * 0.75, 0.02, 0.03, 0, f - 0.09, d / 2 + 0.012, H); },
    oven(k, w, h, d, c) { const m = std(c, 0.35, 0.45); k.box(w, h, d - 0.03, 0, 0, -0.015, m); k.box(w * 0.8, h * 0.42, 0.01, 0, h * 0.26, d / 2 - 0.012, std('#121417', 0.15, 0.3)); k.box(w * 0.8, 0.022, 0.035, 0, h * 0.73, d / 2, std('#6e7276', 0.3, 0.8)); for (let i = 0; i < 5; i++) k.bar(0.02, 0.03, (i - 2) * w * 0.17, h * 0.86, d / 2, std('#2b2d30'), BACK); },
    washer(k, w, h, d, c) { k.box(w, h, d, 0, 0, 0, std(c, 0.4)); const r = Math.min(w, h) * 0.3; k.bar(r, 0.03, 0, h * 0.45, d / 2, std('#8b9096', 0.3, 0.6), BACK); k.bar(r * 0.8, 0.04, 0, h * 0.45, d / 2, std('#1d2126', 0.15), BACK); },
    dishwasher(k, w, h, d, c) { k.box(w, h - 0.03, d - 0.02, 0, 0, -0.01, std(c, 0.35, 0.45)); k.box(w, 0.03, d, 0, h - 0.03, 0, std('#b9b2a8', 0.45)); k.box(w * 0.8, 0.02, 0.03, 0, h * 0.82, d / 2, std('#6e7276', 0.3, 0.8)); },
    stove(k, w, h, d) { const y = Math.max(0, h - 0.06); k.box(w, y + 0.012, d, 0, 0, 0, std('#1c1e21', 0.35, 0.3)); [[-1, -1], [1, -1], [-1, 1], [1, 1]].forEach(s => { k.cyl(0.055, 0.05, 0.015, s[0] * w * 0.25, y + 0.012, s[1] * d * 0.22, std('#33363a')); k.box(w * 0.36, 0.012, 0.014, s[0] * w * 0.25, y + 0.035, s[1] * d * 0.22, std('#0f1012')); k.box(0.014, 0.012, d * 0.34, s[0] * w * 0.25, y + 0.035, s[1] * d * 0.22, std('#0f1012')); }); },
    sink(k, w, h, d) { const m = std('#d9dcdf', 0.25, 0.4), t = 0.02; k.box(w, t, d, 0, h * 0.25, 0, m); [1, -1].forEach(s => { k.box(t, h * 0.75, d, s * (w / 2 - t / 2), h * 0.25, 0, m); k.box(w, h * 0.75, t, 0, h * 0.25, s * (d / 2 - t / 2), m); }); k.cyl(0.014, 0.014, 0.24, 0, h, -d / 2 + 0.03, m); k.box(0.022, 0.02, 0.15, 0, h + 0.22, -d / 2 + 0.1, m); },
    toilet(k, w, h, d) { const m = std('#f4f4f2', 0.3); k.soft(w, h - 0.38, d * 0.28, 0, 0.38, -d / 2 + d * 0.14, m, 0.03); const b = k.cyl(0.32, 0.5, 0.36, 0, 0, d * 0.1, m); b.k = [w * 0.95, 1, d * 0.72]; const s = k.cyl(0.5, 0.5, 0.035, 0, 0.37, d * 0.1, m, 36); s.k = [w, 1, d * 0.76]; },
    bathtub(k, w, h, d) { const m = std('#f6f6f4', 0.25), t = 0.06; k.box(w, 0.08, d, 0, 0, 0, m); [1, -1].forEach(s => { k.box(t, h, d, s * (w / 2 - t / 2), 0, 0, m); k.box(w, h, t, 0, 0, s * (d / 2 - t / 2), m); }); },
    fireplace(k, w, h, d, c) { const m = std(c, 0.6), dk = std('#15130f'); const t = Math.min(0.1, h * 0.08), side = w * 0.22, op = h * 0.55; k.box(w, t, d, 0, h - t, 0, m); [1, -1].forEach(s => k.box(side, h - t, d * 0.7, s * (w / 2 - side / 2 - 0.04), 0, -d * 0.1, m)); k.box(w - side * 2, h - t - op, d * 0.7, 0, op, -d * 0.1, m); k.box(w - side * 1.6, op, d * 0.3, 0, 0, -d * 0.3, dk); [1, -1].forEach(s => k.bar(0.035, w * 0.3, s * 0.05, 0.045, -d * 0.02 + s * 0.04, std('#5b3d26'), ALONG)); },
    floorlamp(k, w, h, d, c) { const m = std(METAL, 0.4, 0.6), r = Math.min(w, d) / 2; k.cyl(r * 0.7, r * 0.7, 0.025, 0, 0, 0, m); k.cyl(0.012, 0.012, h - 0.2, 0, 0.02, 0, m); lampshade(k, r, Math.min(0.28, h * 0.4), h, c); },
    tablelamp(k, w, h, d, c) { const r = Math.min(w, d) / 2; k.ball(r * 0.55, 0, h * 0.28, 0, std('#b8a48c', 0.5), Math.min(1.6, h * 0.26 / (r * 0.55))); k.cyl(0.01, 0.01, h * 0.6, 0, 0, 0, std(METAL)); lampshade(k, r, h * 0.42, h, c); },
    pendant(k, w, h, d, c) { const r = Math.min(w, d) / 2, sh = Math.min(h, Math.max(0.12, r * 0.9)); lampshade(k, r, sh, sh, c); if (h > sh) k.cyl(0.005, 0.005, h - sh, 0, sh, 0, std('#222222')); },
    plant(k, w, h, d, c, o) {
      const r = Math.min(w, d) / 2, ph = Math.min(0.32, h * 0.28), rnd = dice(Math.round(h * 1000) + 5), leaf = std(o.color ? c : '#4c7a45', 0.7), leaf2 = std(shade(o.color ? c : '#4c7a45', -0.2), 0.7); leaf.two = leaf2.two = true;
      k.cyl(r * 0.42, r * 0.55, ph, 0, 0, 0, std('#d7cfc3')); k.cyl(r * 0.5, r * 0.5, 0.01, 0, ph - 0.012, 0, std('#4a372a'));
      const n = Math.round(14 + h * 12);
      for (let i = 0; i < n; i++) {
        const a = i * 2.4 + rnd() * 0.5, up = i / n, L = (h - ph) * (0.45 + 0.5 * up), lean = (1 - up) * 1.0 + 0.12, reach = Math.min(r * 0.9, Math.sin(lean) * L), y = Math.sqrt(Math.max(0.01, L * L - reach * reach));
        const e = [Math.atan2(reach, y), a, 0];
        k.put({ t: 'ball', r: 0.5, n: 8, up: 6, k: [Math.min(0.12, r * 0.4), L * 0.62, 0.012], o: [0, L * 0.69, 0], e, yxz: true, p: [0, ph, 0], m: i % 2 ? leaf : leaf2 });
        k.put({ t: 'tube', r0: 0.007, r1: 0.005, h: L * 0.5, n: 5, o: [0, L * 0.25, 0], e, yxz: true, p: [0, ph, 0], m: leaf2 });
      }
    },
    xmas(k, w, h, d, c, o) {
      const r = Math.min(w, d) / 2, rnd = dice(Math.round(h * 991) + 3), g = std(o.color ? c : '#24482f', 0.95), hues = ['#c6283a', '#e2b84c', '#f2f2f0', '#c6283a']; k.cyl(0.04, 0.035, h * 0.2, 0, 0, 0, std('#5b3d26'));
      const n = 7; for (let i = 0; i < n; i++) { const t = i / n, rr = r * (1 - t * 0.88), y = h * (0.08 + t * 0.8), hh = h * 0.24; k.put({ t: 'tube', r0: rr, r1: 0, h: hh, n: 18, p: [0, y + hh / 2, 0], m: g }); if (!/plain|bare/.test(o.words)) for (let j = 0; j < 7 - i * 0.7; j++) { const a = rnd() * 6.28; k.ball(0.028, Math.cos(a) * rr * 0.86, y + hh * 0.14, Math.sin(a) * rr * 0.86, std(hues[Math.floor(rnd() * 4)], 0.3, 0.2)); } }
      k.ball(0.05, 0, h - 0.04, 0, std('#e2b84c', 0.3, 0.5));
    },
    rug(k, w, h, d, c) { const t = Math.min(0.012, h); k.box(w, t, d, 0, 0, 0, std(c, 1)); const b = Math.min(0.07, w * 0.05), e = std(shade(c, -0.16), 1); [1, -1].forEach(s => { k.box(w - b * 2, 0.001, 0.02, 0, t, s * (d / 2 - b), e); k.box(0.02, 0.001, d - b * 2, s * (w / 2 - b), t, 0, e); }); },
    roundrug(k, w, h, d, c) { const t = Math.min(0.012, h); k.cyl(0.5, 0.5, t, 0, 0, 0, std(c, 1), 64).k = [w, 1, d]; k.cyl(0.42, 0.42, 0.001, 0, t, 0, std(shade(c, 0.12), 1), 64).k = [w, 1, d]; },
    picture(k, w, h, d, c) { k.box(w, h, Math.min(d, 0.035), 0, 0, 0, std('#23211f')); const m = Math.min(w, h) * 0.12; k.box(w - 0.04, h - 0.04, 0.004, 0, 0.02, Math.min(d, 0.035) / 2 + 0.001, std('#f5f2ea')); k.box(w - 0.04 - m * 2, h - 0.04 - m * 2, 0.004, 0, 0.02 + m, Math.min(d, 0.035) / 2 + 0.003, std(c)); },
    mirror(k, w, h, d) { k.box(w, h, Math.min(d, 0.035), 0, 0, 0, std('#b08d57', 0.4, 0.6)); k.box(w - 0.05, h - 0.05, 0.004, 0, 0.025, Math.min(d, 0.035) / 2 + 0.002, std('#cfdde4', 0.08, 0.55)); },
    curtain(k, w, h, d, c) { const m = std(c, 0.95); k.bar(0.012, w + 0.1, 0, h - 0.02, 0, std(METAL), ALONG); [1, -1].forEach(s => { const side = w * 0.27, n = Math.max(3, Math.round(side / 0.07)), p = side / n; for (let i = 0; i < n; i++) k.cyl(p * 0.6, p * 0.55, h - 0.04, s * (w / 2 - p * (i + 0.5)), 0, (i % 2 ? 1 : -1) * 0.012, m, 10); }); },
    // Which way they go up is not in the scan, so stairs stay the box they were measured as.
    stairs(k, w, h, d, c) { S.plain(k, w, h, d, c); },
    plain(k, w, h, d, c) { k.soft(w, h, d, 0, 0, 0, std(c), Math.min(0.025, h / 3)); }
  };
  // A lampshade whose top is at height h, with its bulb.
  function lampshade(k, r, sh, h, c) {
    k.put({ t: 'tube', r0: r, r1: r * 0.72, h: sh, n: 32, open: true, p: [0, h - sh / 2, 0], m: { c, r: 0.9, m: 0, e: '#ffcf8a', ei: 0.45, two: true } });
    k.ball(Math.min(0.045, r * 0.4), 0, h - sh * 0.5, 0, { c: '#fff3d6', plain: true });
  }

  // Which shape for which words is the core's to say: the plan draws the same thing from above.
  const { shapeName, wordsOf } = core;
  const OWN = { sink: 1, toilet: 1, bathtub: 1, tv: 1, stove: 1 };       // these colour themselves
  const ownColour = o => !o.color && !!OWN[shapeName(o)];

  function parts(o, color) {
    const out = [], s = o.size, base = o.center ? o.center[1] - s[1] / 2 : 0;
    S[shapeName(o)](kit(out), s[0], s[1], s[2], color, { base, color: o.color, words: wordsOf(o), counter: base < 0.05 && s[1] > 0.85 && s[1] < 1.05 && o.kind === 'storage' });
    return out;
  }

  // Everyday colours for things no photo shows.
  const USUAL = { storage: '#d6cbb9', bed: '#8d9fac', chair: '#8a8d91', table: '#b18b63', fridge: '#c3c7ca', oven: '#a9adb1', dishwasher: '#c3c7ca', washer: '#eceded', fireplace: '#e4e0d8', sofa: '#97a5a8', armchair: '#97a5a8' };
  // The colour a design gave a thing, else the one the photos show (`seen`, by id), else a usual one.
  function colourOf(o, seen) { return o.color || (ownColour(o) ? '#ffffff' : (seen || {})[o.id]) || USUAL[o.kind] || core.fillFor(o); }

  // How a wall stands: `sign` is the side of it, along its own z, that is outside, and `out`
  // that direction in the room; `grow` is how far each end runs on past the measured wall so
  // that corners are whole; `holes` are its doors, windows and open doorways, in metres along
  // the wall from its middle and up from the floor.
  function wallPlan(room, w) {
    const hw = w.width / 2, y0 = w.center[1] - w.height / 2, y1 = y0 + w.height, a = w.yaw * RAD, nx = Math.sin(a), nz = Math.cos(a);
    const away = core.wallOut(room, w), sign = away[0] * nx + away[1] * nz > 0 ? 1 : -1;
    // Where two walls meet at a corner each runs on by its own thickness, so the corner is whole;
    // not where that would put wall on the floor (the inner corner of an L-shaped room).
    const grow = core.wallEnds(w).map((p, k) => {
      const meets = room.walls.some(q => q.id !== w.id && Math.abs(Math.cos((q.yaw - w.yaw) * RAD)) < 0.5 && core.wallEnds(q).some(c => Math.hypot(c[0] - p[0], c[1] - p[1]) < 0.15));
      const dir = k ? 1 : -1, ax = Math.cos(a) * dir, az = -Math.sin(a) * dir;
      return meets && !core.math.inPoly([p[0] + (ax + nx * sign) * WALL_T / 2, p[1] + (az + nz * sign) * WALL_T / 2], room.floor.outline) ? WALL_T : 0;
    });
    const holes = [];
    room.openings.filter(o => o.wall === w.id).forEach(o => {
      const dx = (o.center[0] - w.center[0]) * Math.cos(a) - (o.center[2] - w.center[2]) * Math.sin(a);
      const x0 = Math.max(-hw + 0.01, dx - o.width / 2), x1 = Math.min(hw - 0.01, dx + o.width / 2);
      const lo = Math.max(y0 + 0.006, o.center[1] - o.height / 2), hi = Math.min(y1 - 0.01, o.center[1] + o.height / 2);
      if (x1 - x0 < 0.05 || hi - lo < 0.05) return;
      holes.push({ id: o.id, fill: o.kind === 'window' ? 'glass' : o.kind === 'door' && !o.isOpen ? 'leaf' : null, kind: o.kind, x0, x1, y0: lo, y1: hi });
    });
    return { sign, out: [nx * sign, nz * sign], grow, x0: -hw, x1: hw, y0, y1, holes };
  }

  // Everything a screen needs to draw the room in three dimensions. `seen` holds colours taken
  // from the photos, by id, with the floor's under 'floor'. `own` marks what a design added
  // or gave a colour or another material, so that no photo is laid over it. A copy of something
  // that was scanned looks as that does: `like` names it.
  function scene(roomOrJson, seen) {
    const room = typeof roomOrJson === 'string' ? JSON.parse(roomOrJson) : roomOrJson, b = core.bounds(room), found = seen || {}, own = x => x.color || x.material || x.added ? true : undefined;
    const thing = o => {
      const like = o.added && o.like && !o.color && !o.material ? o.like : undefined;
      // A new thing may have the id of one that was taken away, so its colour is never looked up by that.
      return { id: o.id, at: [o.center[0], o.center[1] - o.size[1] / 2, o.center[2]], yaw: o.yaw, size: o.size, like, own: like ? undefined : own(o), parts: parts(o, colourOf(like ? Object.assign({}, o, { id: like }) : o, o.added && !like ? null : found)) };
    };
    return {
      bounds: [b.minX, b.minZ, b.maxX, b.maxZ], top: core.summary(room).ceilingHeight || 2.5, thick: WALL_T,
      floor: { outline: room.floor.outline, c: room.floor.color || found.floor || '#d9cdb8', own: own(room.floor) },
      walls: room.walls.map(w => Object.assign({ id: w.id, at: [w.center[0], w.center[2]], yaw: w.yaw, c: w.color || found[w.id] || '#eceae4', own: own(w) }, wallPlan(room, w))),
      things: room.objects.map(thing)
    };
  }
  const sceneText = (json, seen) => JSON.stringify(scene(json, seen ? JSON.parse(seen) : null));

  return { WALL_T, parts, shapeName, ownColour, colourOf, wallPlan, scene, sceneText };
});
