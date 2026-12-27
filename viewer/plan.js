// The plan, drawn the way the iPhone app draws it (PlanView.swift): the photographed floor under
// clear glass, things as a draughtsman draws them, walls at their true thickness. What is drawn
// where comes from core.drawing, which the phone uses too; this file only holds the pencil.

const core = globalThis.Roomprint;
const TAU = Math.PI * 2;

const INK = {
  light: { paper: '#F6F5F1', floor: '#FFFFFF', wall: '#20262B', line: '#59636B', faint: '#9AA3AA', label: '#14181B', sub: '#5A646C', glass: '#4B93CC', accent: '#0F766E', warn: '#B45309' },
  dark: { paper: '#0E1113', floor: '#1C2226', wall: '#DDE2E6', line: '#9AA5AD', faint: '#66717A', label: '#ECEEEF', sub: '#A3ADB5', glass: '#7DB7EA', accent: '#2DD4BF', warn: '#FBBF24' }
};
export const FONT = '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Arial, sans-serif';

const parts = hex => { const n = parseInt(hex.slice(1), 16); return [n >> 16 & 255, n >> 8 & 255, n & 255]; };
const mix = (a, b, t) => { const p = parts(a), q = parts(b); t = Math.min(1, t); return '#' + p.map((v, k) => Math.round(v + (q[k] - v) * t).toString(16).padStart(2, '0')).join(''); };
const clear = (hex, a) => 'rgba(' + parts(hex).join(',') + ',' + a + ')';

// Textiles cool, wood warm, plants green, metal and porcelain grey.
const USUAL = [
  [/sofa|armchair|couch|bed|crib/, '#CFDCDA'], [/chair|stool|bench/, '#DDE3DC'], [/plant|tree/, '#BFD8BB'], [/rug|curtain/, '#E2D9C8'], [/lamp/, '#F3E3B8'],
  [/fridge|stove|oven|washer|sink|toilet|bathtub/, '#D5DCE1'], [/table|desk/, '#E6D3B8'], [/storage|case|shel|cabinet|dresser|wardrobe|nightstand|sideboard|fireplace/, '#EADFCD']
];
const usual = kind => (USUAL.find(([words]) => words.test(kind || '')) || [0, '#E3E2DC'])[1];

// The shades one thing is drawn in.
function tones(shape, picked, ink, dark) {
  const hex = shape.own && /^#[0-9a-f]{6}$/i.test(shape.fill || '') ? shape.fill : usual(shape.kind);
  // On a dark screen the same tints are seen as if by lamplight.
  const t = shape.own ? (dark ? 0.62 : 0.55) : dark ? 0.2 : 0.85, out = { base: mix(ink.floor, hex, t), light: mix(ink.floor, hex, t * 0.36), deep: mix(ink.floor, hex, dark ? t * 1.5 : 1), dark: mix(ink.floor, dark ? '#05070A' : '#3A4046', dark ? 0.8 : 1) };
  if (picked) { const k = dark ? 0.3 : 0.2; out.base = mix(out.base, ink.accent, k); out.light = mix(out.light, ink.accent, k * 0.6); out.deep = mix(out.deep, ink.accent, k * 1.4); out.dark = mix(out.dark, ink.accent, 0.35); }
  return out;
}

// One stroke of a thing's drawing, in the thing's own metres.
function pencil(q) {
  const p = new Path2D(), a = q.p;
  if (q.s === 'box') p.roundRect(a[0], a[1], a[2] - a[0], a[3] - a[1], q.r || 0);
  else if (q.s === 'oval') p.ellipse((a[0] + a[2]) / 2, (a[1] + a[3]) / 2, Math.abs(a[2] - a[0]) / 2, Math.abs(a[3] - a[1]) / 2, 0, 0, TAU);
  else { p.moveTo(a[0], a[1]); for (let i = 2; i + 1 < a.length; i += 2) p.lineTo(a[i], a[i + 1]); if (q.s === 'area') p.closePath(); }
  return p;
}
// A room's drawing, sorted by what each piece is. Kept as long as the room is.
const scenes = new WeakMap();
export function planOf(room, measures) {
  let s = scenes.get(room); if (s && s.measures === measures) return s;
  const d = core.drawing(room, { measures });
  s = { measures, bounds: d.bounds, thick: d.thick || 0.11, floor: [], thing: [], wall: [], gap: [], door: [], swing: [], names: [], spots: [] };
  d.items.forEach(it => {
    if (it.t === 'poly' && s[it.role]) s[it.role].push(it);
    else if (it.t === 'text' && it.role !== 'room') s.names.push(it);
    else if (it.t === 'spot') s.spots.push(it);
  });
  s.thing.forEach(t => { t.strokes = (t.look && t.look.length ? t.look : null); if (t.strokes) t.paths = t.strokes.map(pencil); });
  s.names.sort((a, b) => b.w * b.h - a.w * a.h);          // where two names would touch, the bigger thing keeps its name
  scenes.set(room, s);
  return s;
}

const long = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1]);
const touching = (a, b) => a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1];

// How wide a line of words is, in pixels. Figures count as wide as a nought, as they are all set as wide as each other.
const ruler = document.createElement('canvas').getContext('2d'), widths = new Map();
export function wide(text, font) {
  const plain = text.replace(/\d/g, '0'), key = font + plain; let w = widths.get(key);
  if (w == null) { ruler.font = font; w = ruler.measureText(plain).width; if (widths.size > 4000) widths.clear(); widths.set(key, w); }
  return w;
}

// Draws a plan and gives back the boxes of the names it wrote on it. `o` says what and how:
//   scene     from planOf
//   frame     { s, x, y }: a place on the floor is at [p[0] * s + x, p[1] * s + y] on the canvas
//   dark      by lamplight, or by day
//   real      the photographed floor { image, at, size }, or null
//   selected  the picked thing, wall, door or window
//   held      { id, x, z } a thing that is being moved, and where it is
//   things, names, fine       whether to draw things, their names, and fine lines (a small plan has none)
//   bare      only lines: the measured points show through from behind
//   ghosts    outlines of where moved things used to stand
//   spots     photo spots to draw, from spotsOf
//   taken     boxes on the canvas that have words in them already: no name goes there
export function drawPlan(c, o) {
  const { scene, frame: f, dark } = o, ink = dark ? INK.dark : INK.light, fine = o.fine !== false, at = p => [p[0] * f.s + f.x, p[1] * f.s + f.y];
  const dpr = c.getTransform().a, thick = scene.thick * f.s, wall = Math.max(thick, fine ? 2.6 : 1.7), onCanvas = new DOMMatrix([f.s, 0, 0, f.s, f.x, f.y]);
  const shape = (pts, open) => { const p = new Path2D(); pts.forEach((q, i) => { const [x, y] = at(q); if (i) p.lineTo(x, y); else p.moveTo(x, y); }); if (!open) p.closePath(); return p; };
  const stroke = (path, color, width, dash, cap, join) => { c.strokeStyle = color; c.lineWidth = width; c.setLineDash(dash || []); c.lineCap = cap || 'butt'; c.lineJoin = join || 'round'; c.stroke(path); };
  const shadow = (a, blur, y) => { c.shadowColor = a ? 'rgba(0,0,0,' + a + ')' : 'transparent'; c.shadowBlur = blur * 2 * dpr; c.shadowOffsetY = y * dpr; };

  // ---------- the floor: the plan lies on the page like a sheet of card ----------
  const ground = new Path2D(); scene.floor.forEach(s => ground.addPath(shape(s.pts)));
  if (!o.bare) {
    c.save(); if (fine) shadow(dark ? 0.5 : 0.1, 16, 7); c.fillStyle = ink.floor; c.fill(ground); c.restore();
    // A design that wants another floor shows that one, and not the one in the photos.
    const own = scene.floor.find(s => s.own), real = own ? null : o.real, lamp = () => { if (dark) { c.fillStyle = 'rgba(0,0,0,.3)'; c.fill(ground); } };          // in the evening it is seen by lamplight, like the rest
    if (own && own.fill) { c.fillStyle = own.fill; c.fill(ground); lamp(); }
    else if (real && real.image) {
      c.save(); c.clip(ground); c.imageSmoothingQuality = 'high';
      const [x, y] = at(real.at); c.drawImage(real.image, x, y, real.size[0] * f.s, real.size[1] * f.s);
      c.restore(); lamp();
    }
  }
  (o.ghosts || []).forEach(pts => { stroke(shape(pts), clear(ink.paper, 0.9), 3); stroke(shape(pts), ink.sub, 1.2, [5, 4]); });

  // ---------- things ----------
  const middle = t => (o.held && o.held.id === t.id ? [o.held.x, o.held.z] : t.at);
  const placing = t => { const a = (t.yaw || 0) * Math.PI / 180, s = Math.sin(a), k = Math.cos(a), m = middle(t); return onCanvas.multiply(new DOMMatrix([k, -s, s, k, m[0], m[1]])); };
  const box = (t, grow) => {                                // the thing's measured box, a few pixels larger
    const w = long(t.pts[0], t.pts[1]) * f.s + grow * 2, d = long(t.pts[1], t.pts[2]) * f.s + grow * 2, a = (t.yaw || 0) * Math.PI / 180, [x, y] = at(middle(t)), flat = new Path2D(), p = new Path2D();
    flat.roundRect(-w / 2, -d / 2, w, d, Math.min(5, Math.min(w, d) / 3)); p.addPath(flat, new DOMMatrix([Math.cos(a), -Math.sin(a), Math.sin(a), Math.cos(a), x, y])); return p;
  };
  // A thing as a draughtsman draws it. When it is small on the screen its fine lines are left out.
  function thing(t, picked) {
    const q = tones(t, picked, ink, dark), w = long(t.pts[0], t.pts[1]) * f.s, d = long(t.pts[1], t.pts[2]) * f.s, small = Math.min(w, d), detail = fine ? Math.max(w, d) > 22 && small > 7 : Math.max(w, d) > 30;
    const line = picked ? ink.accent : ink.line, m = t.paths ? placing(t) : null, strokes = t.strokes || [{ f: 'base' }];
    strokes.forEach((s, i) => {
      if (s.thin && !detail && i > 0) return;
      let p; if (m) { p = new Path2D(); p.addPath(t.paths[i], m); } else p = shape(t.pts);
      if (s.f && !o.bare) { c.fillStyle = q[s.f] || q.base; c.fill(p); c.shadowColor = 'transparent'; }
      const weight = s.thin ? (fine ? 0.5 : 0.35) : fine ? 0.9 : 0.55;
      stroke(p, s.thin ? clear(line, 0.62) : line, picked && !s.thin ? weight + 0.7 : weight, s.dash && fine ? [3.5, 2.5] : [], 'round');
    });
    if (!fine || picked) return;
    if (t.added) stroke(box(t, 3), clear(ink.accent, 0.85), 1.1, [4, 3]);
    else if (t.unsure) stroke(box(t, 2.5), clear(ink.warn, 0.6), 0.8, [2, 2.5]);
  }
  const held = o.held && scene.thing.find(t => t.id === o.held.id), picked = !held && o.things !== false && scene.thing.find(t => t.id === o.selected);
  if (o.things !== false) scene.thing.forEach(t => { if (t !== held && t !== picked) thing(t, false); });

  // ---------- walls, with their doors and windows ----------
  const middleOf = s => { const p = s.pts.map(at); return [[(p[0][0] + p[3][0]) / 2, (p[0][1] + p[3][1]) / 2], [(p[1][0] + p[2][0]) / 2, (p[1][1] + p[2][1]) / 2]]; };
  const along = (s, color, width, dash, cap) => { const [a, b] = middleOf(s), p = new Path2D(); p.moveTo(a[0], a[1]); p.lineTo(b[0], b[1]); stroke(p, color, width, dash, cap); };
  const band = (list, color, width) => {                     // all of them are one shape, so no seam shows where two walls meet
    const p = new Path2D(); list.forEach(w => p.addPath(shape(w.pts)));
    c.fillStyle = color; c.fill(p); stroke(p, color, Math.max(0.6, width - thick), [], 'butt', 'miter');
  };
  if (picked) thing(picked, true);          // over its neighbours, under the walls
  band(scene.wall, ink.wall, wall);
  const lit = scene.wall.find(w => w.id === o.selected); if (lit) band([lit], ink.accent, wall + 1);
  scene.gap.forEach(g => {                   // the wall is cut, then the symbol goes in the cut
    along(g, ink.floor, wall + 1.5);
    if (g.kind === 'window') { along(g, ink.wall, wall); along(g, ink.floor, Math.max(0.8, wall - 1.6)); along(g, ink.glass, fine ? 1.3 : 1); }
    else if (g.kind === 'opening' && fine) along(g, ink.faint, 0.8, [3, 3]);
  });
  if (fine) scene.swing.forEach(s => stroke(shape(s.pts, true), ink.faint, 0.7));
  scene.door.forEach(s => stroke(shape(s.pts, true), ink.wall, fine ? 1.4 : 0.9, [], 'round'));
  const gap = scene.gap.find(g => g.id === o.selected); if (gap) along(gap, ink.accent, wall + 2.5, [], 'round');
  if (held) { c.save(); shadow(dark ? 0.6 : 0.26, 11, 8); thing(held, true); c.restore(); }          // it is off the floor, in the hand

  // ---------- where photos were taken ----------
  (o.spots || []).forEach(s => {
    const [x, y] = at([s.x, s.z]), a = (s.deg || 0) * Math.PI / 180, look = new Path2D(), dot = new Path2D();
    look.moveTo(x, y); look.lineTo(x + Math.cos(a) * 11, y - Math.sin(a) * 11); stroke(look, clear(ink.paper, 0.85), 3.6, [], 'round'); stroke(look, ink.accent, 1.5, [], 'round');
    dot.arc(x, y, 4.2, 0, TAU); c.fillStyle = ink.accent; c.fill(dot); stroke(dot, '#FFFFFF', 1.4);
  });

  // ---------- names ----------
  // A thing's name goes on it when the thing is big enough on the screen to hold it. On a thing that is
  // taller than it is wide the name may run up it instead. Lettering never runs into other lettering.
  const names = []; if (!o.names || !fine || o.things === false) return names;
  const taken = (o.taken || []).slice(), font = '500 11px ' + FONT, byId = new Map(scene.thing.map(t => [t.id, t])), high = 13;
  c.font = font; c.textAlign = 'center'; c.textBaseline = 'middle'; c.setLineDash([]); c.lineJoin = 'round';
  scene.names.forEach(n => {
    const t = byId.get(n.id); if (n.hide || !t) return;
    const w = wide(n.s, font), across = w + 8 <= n.w * f.s && high + 2 <= n.h * f.s; if (!across && !(w + 8 <= n.h * f.s && high + 2 <= n.w * f.s)) return;
    const shift = t === held ? [o.held.x - t.at[0], o.held.z - t.at[1]] : [0, 0], p = at([n.x + shift[0], n.z + shift[1]]), bw = across ? w : high, bh = across ? high : w, spot = [p[0] - bw / 2, p[1] - bh / 2, p[0] + bw / 2, p[1] + bh / 2];
    // Nor does it go on another thing: one that stands on this one, or, where this one is only a dashed outline
    // because it hangs overhead, one that shows beneath it.
    const half = (w / 2 - 2) / f.s, on = [-half, 0, half].map(k => [n.x + shift[0] + (across ? k : 0), n.z + shift[1] + (across ? 0 : k)]), place = scene.thing.indexOf(t), clearThrough = !!t.strokes && !t.strokes.some(s => s.f);
    if (t !== picked && t !== held && scene.thing.some((q, i) => (i > place || (clearThrough && i !== place)) && q !== held && on.some(a => core.math.inPoly(a, q.pts)))) return;
    if (taken.some(q => touching(q, [spot[0] - 3, spot[1] - 1, spot[2] + 3, spot[3] + 1]))) return;
    taken.push(spot); names.push(spot);
    const q = tones(t, t === held || t === picked, ink, dark); let under = q.base;
    if (t.paths) {                                           // what the thing is filled with there: the last of its strokes that has the place in it
      const a = (t.yaw || 0) * Math.PI / 180, dx = n.x - t.at[0], dz = n.z - t.at[1], x = Math.cos(a) * dx - Math.sin(a) * dz, z = Math.sin(a) * dx + Math.cos(a) * dz;
      c.save(); c.setTransform(1, 0, 0, 1, 0, 0); t.strokes.forEach((s, i) => { if (s.f && c.isPointInPath(t.paths[i], x, z)) under = q[s.f] || under; }); c.restore();
    }
    c.save(); c.translate(p[0], p[1]); if (!across) c.rotate(-Math.PI / 2);
    // The thing's own colour round the letters, so its fine lines stop short of them.
    c.strokeStyle = under; c.lineWidth = 3.6; c.strokeText(n.s, 0, 0.5); c.fillStyle = ink.label; c.fillText(n.s, 0, 0.5); c.restore();
  });
  return names;
}

// The photo spots that are far enough apart to be told apart when a metre is `s` pixels long. A walk
// round a room leaves a spot every few steps; zooming in brings out the ones in between.
export function spotsOf(scene, s, apart = 17) {
  const kept = []; scene.spots.forEach(p => { if (!kept.some(q => Math.hypot(q.x - p.x, q.z - p.z) * s < apart)) kept.push(p); });
  return kept;
}
