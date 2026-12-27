// The Roomprint viewer: one scanned room as a plan or in 3D, with its real floor and walls from
// the photos, things you can drag with live dimension lines, a walk inside, every size with how
// sure it is, and the two-way exchange with a language model (description out, list of changes
// back in).
//
// Everything about the room itself (coordinates, edits, warnings, sizes and how they are
// known, the description, the drawing of the plan) comes from /core.js, the same file the
// phone runs. plan.js draws the plan and room3d.js the room, both as the iPhone app does.
// The interface pieces are in ui.js, the icons in icons.js, and lengths in measure.js.

import * as THREE from 'three';
import { OrbitControls } from './vendor/OrbitControls.js';
import { Room3D, realSurfaces, light, shine, furniture } from './room3d.js';
import { drawPlan, planOf, spotsOf, wide, FONT } from './plan.js';
import { Ground } from './ground.js';
import { $, el, ic, decorate, store, tips, toast, busy, openMenu, closeMenu, picker, popover, escCloses, closeTop, isOn, setOn, switches, press, pills, dialogs, showDialog, themeInit } from './ui.js';
import { boxOf, wallGaps, snapMove, parseLength } from './measure.js';

const core = window.Roomprint, { ownColour, colourOf: usualColour, WALL_T } = core.shapes, { CATALOGUE } = core.arrange;
const RAD = Math.PI / 180;

const f2 = v => (Math.round(v * 100) / 100).toFixed(2), f1 = v => (Math.round(v * 10) / 10).toFixed(1);
const r2 = v => Math.round(v * 100) / 100, r3 = v => Math.round(v * 1000) / 1000;
const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const capital = s => String(s).charAt(0).toUpperCase() + String(s).slice(1);

const state = {
  scans: [], scan: null,
  base: null,          // the room as scanned
  edits: [],           // the current design: changes on top of the scan
  room: null,          // base with the edits carried out
  log: [], warnings: [],
  selected: null, hover: null, hot: null, view: '3d', showBase: false, saved: true,
  real: null,          // the pictures of its real floor, walls and fronts, made from the photos
  cloud: null, cloudFor: null, cloudBusy: false,
  colors: {},          // id -> the colour it has in the photos
  talk: [], job: null, // what was asked of an AI and what it answered
  tape: {},            // sizes measured by hand
  units: store.get('units', 'm') === 'ft' ? 'ft' : 'm',
  layers: Object.assign({ real: true, called: true, names: false, photos: false, dims: true }, store.get('layers', {}), { cloud: false, things: true }),      // called: names on the plan, names: names in 3D
  find: '', shut: { 'Doors and windows': true, Walls: true }      // the list: what is searched for, which groups are folded
};
// The measurements sheet: what is searched for, which kind is shown, which row is open for
// tape sizes, and in that row: what stands in a box where that is not simply the saved size
// (typed), the size that was asked about (ask), the box whose text is not a size (wrong),
// and the text that has been dealt with already (done). All four by the size's name.
const sizes = { q: '', filter: 'all', open: null, typed: {}, ask: {}, wrong: {}, done: {} };

// ---------- lengths, the way the person chose to read them ----------

const feet = () => state.units === 'ft';
const len = (m, fine) => (m < -0.0005 ? '\u2212' : '') + core.shown(Math.abs(m), state.units, fine);
const pmText = pm => core.shownPm(pm, state.units);
// A floor's area comes from the scanner's outline, so it is an estimate: said to a tenth of a square metre, with its "about" sign.
const areaText = a => '≈\u00a0' + (feet() ? Math.round(a * 10.7639).toLocaleString('en-US') + ' sq ft' : f1(a) + ' m²');
const pairText = (a, b) => (feet() ? len(a) + ' × ' + len(b) : f2(a) + ' × ' + f2(b) + ' m');
const noteOf = d => (feet() && d.noteFt) || d.note;
const exact = d => d.sure !== 'scan' && d.sure !== 'differs';      // known well enough for half inches, and for no "≈"
const sizeText = d => core.shown(d.m, state.units, exact(d));
// A size read off a tape, written the way the phone writes it: "208 cm", 6' 9⅞", 13/16".
const tapeShown = m => { const t = core.tapeText(m, state.units); return !feet() ? t + ' cm' : t.endsWith("'") ? t : t + '"'; };
// The app's own figure for a size, the one it would show were there no tape, said the way
// the phone says it: as sure as it is and no surer. The scanner's estimate is not good to
// the millimetre, so it is given to the centimetre with its "about" sign.
const ownOf = d => (d.tape != null ? d.m + (d.off || 0) : d.m);
const ownRough = d => (d.tape != null ? d.lidar == null : !exact(d));
const ownShown = d => [ownRough(d) ? '≈' : '', feet() ? core.shown(ownOf(d), 'ft', !ownRough(d)) : Math.round(ownOf(d) * 100) + ' cm', d.pm != null ? pmText(d.pm) : ''].filter(Boolean).join('\u00a0');
// What was typed into a tape box, with its unit where the text does not say it itself.
const typedShown = text => { const t = text.trim(); return feet() ? (/['′’"″a-z]/i.test(t) ? t : t + ' in') : /[a-z]/i.test(t) ? t : t + ' cm'; };
// How far the app was from the tape.
const offWords = off => { const t = core.tapeText(Math.abs(off), state.units); return !t || t === '0' ? 'had the same' : 'was ' + tapeShown(Math.abs(off)) + (off > 0 ? ' too big' : ' too small'); };

// Sizes, names and rooms worked out by the core, kept until the room or the tape changes.
const known = new WeakMap();
function factsOf(room) {
  let f = known.get(room);
  if (!f || f.tape !== state.tape) {
    const m = core.measures(room, state.tape), byId = new Map();
    m.groups.forEach(g => g.rows.forEach(r => byId.set(r.id, r)));
    known.set(room, f = { tape: state.tape, m, byId, sp: core.spaces(room), dims: null });
  }
  return f;
}
const facts = () => factsOf(state.room);
const nameOf = id => { const r = state.room && facts().byId.get(id); return r ? r.name : id; };

// The chip that says how a size is known: tape, ± from the LiDAR points or the photos, or "check this".
function chipFor(d) {
  const c = d.sure === 'tape' ? ['tape', 'tape'] : d.sure === 'lidar' || d.sure === 'agrees' ? ['good', pmText(d.pm)] : d.sure === 'differs' ? ['warn', 'LiDAR ' + len(d.lidar)] : null;
  if (!c) return null;
  const e = el('span', { className: 'chip ' + c[0] }, c[1]); e.dataset.tip = capital(noteOf(d)); e.dataset.sure = d.sure;
  return e;
}
function approx() { const a = el('i', { className: 'approx' }, '≈'); a.dataset.tip = 'The scanner\'s estimate, not yet checked'; return a; }

// ---------- three.js stage ----------

const stage = $('stage');
const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true, preserveDrawingBuffer: true });
renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
renderer.shadowMap.enabled = true;
renderer.shadowMap.type = THREE.PCFSoftShadowMap;
renderer.shadowMap.autoUpdate = false;          // only when something in the room has moved
renderer.domElement.className = 'gl';
stage.prepend(renderer.domElement);

const planCv = $('plan'), planPen = planCv.getContext('2d');          // the plan is drawn, not photographed from above
const LENS = 42, INSIDE = 60;          // how much the camera sees from top to bottom, in degrees: over the room, and in it
const scene = new THREE.Scene();
const persp = new THREE.PerspectiveCamera(LENS, 1, 0.05, 200);
const ortho = new THREE.OrthographicCamera(-1, 1, 1, -1, 0.1, 200);
ortho.up.set(0, 0, -1);
const ctl3d = new OrbitControls(persp, renderer.domElement);
ctl3d.maxPolarAngle = Math.PI / 2 - 0.02; ctl3d.enableDamping = true; ctl3d.dampingFactor = 0.12; ctl3d.minDistance = 0.6; ctl3d.maxDistance = 90;
const ctlPlan = new OrbitControls(ortho, renderer.domElement);
ctlPlan.enableRotate = false; ctlPlan.screenSpacePanning = true; ctlPlan.enabled = false; ctlPlan.minZoom = 0.35; ctlPlan.maxZoom = 40;
ctlPlan.mouseButtons = { LEFT: THREE.MOUSE.PAN, MIDDLE: THREE.MOUSE.DOLLY, RIGHT: THREE.MOUSE.PAN };
let morph = null;         // set while the view turns between the plan and 3D
const camera = () => (state.view === 'plan' && !morph ? ortho : persp);
const controls = () => (state.view === 'plan' ? ctlPlan : ctl3d);
const flatLook = () => state.view === 'plan' && !morph;            // the plan is drawn as a drawing
const walk = { yaw: 0, pitch: 0, keys: new Set(), back: null, ground: null };

const sun = light(renderer, scene), model = new Room3D();
const gGhosts = new THREE.Group(), gPhotos = new THREE.Group(), gCloud = new THREE.Group();
scene.add(model.group, gGhosts, gPhotos, gCloud);
let labels = [];          // { el, at: Vector3, id }
let ver = 0;              // goes up whenever what is drawn over the room must be drawn again
let sized = 0;            // when the room's place on the page last changed size
const touch = () => { ver++; };

const dark = () => document.documentElement.dataset.theme === 'dark';
// The page's colours, for the parts of the room that follow the theme.
let pal = null;
function colours() {
  if (!pal) { const s = getComputedStyle(document.documentElement), v = n => s.getPropertyValue(n).trim(); pal = { ink2: v('--ink-2'), accent: v('--accent') }; }
  return pal;
}

function clear(group) {
  group.traverse(o => { if (o.geometry) o.geometry.dispose(); if (o.material) [].concat(o.material).forEach(m => { if (m !== cloudMaterial) m.dispose(); }); });
  group.clear();
}
function shown() { return state.showBase ? state.base : state.room; }

// The part of the stage that is free of what floats over it: the tools on the left, the status line below. In pixels from each edge.
const FREE = { l: 84, r: 30, t: 16, b: 66 };
// Where the whole room is seen from, turned `turn` and tilted `tilt` from straight above: as near as its corners
// allow, with the room in the middle of what is free.
function whole(turn, tilt) {
  const b = core.bounds(state.base), top = core.summary(state.base).ceilingHeight || 2.5, w = stage.clientWidth || 800, h = stage.clientHeight || 600, { l, r: right, t: above, b: below } = FREE;
  const target = new THREE.Vector3((b.minX + b.maxX) / 2, top * 0.3, (b.minZ + b.maxZ) / 2), back = new THREE.Vector3(Math.sin(tilt) * Math.sin(turn), Math.cos(tilt), Math.sin(tilt) * Math.cos(turn));
  const x = new THREE.Vector3(Math.cos(turn), 0, -Math.sin(turn)), y = new THREE.Vector3().crossVectors(back, x), half = Math.tan(LENS / 2 * RAD), px = 2 * half / h;          // px: what a pixel is worth a metre away
  // How far off the camera has to be for the corners to fit, and where the room then lies between the edges.
  const pts = [b.minX, b.maxX].flatMap(X => [0, top].flatMap(Y => [b.minZ, b.maxZ].map(Z => new THREE.Vector3(X, Y, Z).sub(target)))).map(c => [c.dot(x), c.dot(y), c.dot(back)]);
  const span = (r, k) => { const v = pts.map(c => c[k] / (r - c[2]) / px); return [Math.min(...v), Math.max(...v)]; }, wide = Math.max(w - l - right, w * 0.4), high = Math.max(h - above - below, h * 0.4);
  let near = Math.max(...pts.map(c => c[2])) + 0.3, far = 400;
  for (let i = 0; i < 40; i++) { const r = (near + far) / 2, X = span(r, 0), Y = span(r, 1); if (X[1] - X[0] > wide || Y[1] - Y[0] > high) near = r; else far = r; }
  const X = span(far, 0), Y = span(far, 1);
  target.addScaledVector(x, ((X[0] + X[1]) / 2 - (l - right) / 2) * px * far).addScaledVector(y, ((Y[0] + Y[1]) / 2 - (below - above) / 2) * px * far);
  return { target, pos: target.clone().addScaledVector(back, far), r: far, turn };
}
// Where a room is first seen from: three quarters round and well above, so its inside and its depth both show. Of
// the ways to turn it, the one that fills the stage best: a long home stands across it cornerwise.
function fit3d() {
  const cost = f => f.r * (1 + Math.abs(Math.abs(f.turn) - 0.55) * 0.12);
  return [0.4, 0.55, 0.7, 0.85, 1, 1.15].flatMap(t => [t, -t]).map(t => whole(t, 0.76)).reduce((a, b) => (cost(b) < cost(a) - 1e-9 ? b : a));
}
// Where 3D is seen from. While the view turns between the plan and 3D the camera is on its way, and its place waits for it.
const seat3d = () => (morph ? morph.home : persp.position);
function sit3d() { const f = persp.userData.fit = fit3d(); ctl3d.target.copy(f.target); seat3d().copy(f.pos); if (!morph) persp.lookAt(f.target); }
// Whether 3D is seen as it was fitted: not once the person has moved it.
const fitted3d = () => { const f = persp.userData.fit; return !!f && seat3d().distanceTo(f.pos) < 1e-3 && ctl3d.target.distanceTo(f.target) < 1e-3; };
// The plan at zoom 1 shows the whole room in the part of the stage that is free: clear of
// the tools on the left, of the dimension lines above and to the right, and of the status
// line and the scale below. `s` is how many pixels a metre takes.
function planFit(w, h) {
  const b = core.bounds(state.base), l = Math.min(FREE.l + 6, w * 0.25), r = Math.min(66, w * 0.14), t = Math.min(66, h * 0.12), under = Math.min(FREE.b, h * 0.12);
  const s = Math.min((w - l - r) / Math.max(b.maxX - b.minX, 0.5), (h - t - under) / Math.max(b.maxZ - b.minZ, 0.5));
  return { s, x: (b.minX + b.maxX) / 2 - (l - r) / (2 * s), z: (b.minZ + b.maxZ) / 2 - (t - under) / (2 * s), zoom: 1 };
}
function fitPlan() { return planFit(stage.clientWidth || 800, stage.clientHeight || 600); }
function planTo(x, z, zoom) { ctlPlan.target.set(x, 0, z); ortho.position.set(x, 50, z); ortho.zoom = zoom; ortho.updateProjectionMatrix(); }
function fitCameras() {
  const b = core.bounds(state.base);
  ortho.userData.fit = null;
  resize();
  sit3d();
  shine(sun, new THREE.Vector3((b.minX + b.maxX) / 2, 0, (b.minZ + b.maxZ) / 2), Math.hypot(b.maxX - b.minX, b.maxZ - b.minZ));
  ortho.userData.fit = null;
  resize();
  ctl3d.update(); ctlPlan.update();
}
let refit = false;         // the stage changed size while the camera was on its way
function resize() {
  const w = stage.clientWidth, h = stage.clientHeight;
  if (!w || !h) return;
  renderer.setSize(w, h);
  persp.aspect = w / h; persp.updateProjectionMatrix();
  // Both views are fitted again where they were fitted before, and left where the person has moved them. A camera that
  // is on its way somewhere is let arrive first.
  const away = v => !!glideNow && !morph && state.view === v;
  if (state.base && state.view !== 'walk' && !away('3d') && fitted3d()) sit3d();
  const was = ortho.userData.fit, fitted = !was || (Math.abs(ortho.zoom - 1) < 1e-3 && Math.abs(ctlPlan.target.x - was.x) < 1e-3 && Math.abs(ctlPlan.target.z - was.z) < 1e-3);
  const f = state.base ? planFit(w, h) : { s: w / 8, x: 0, z: 0, zoom: 1 }, half = w / (2 * f.s);
  ortho.left = -half; ortho.right = half; ortho.top = half * h / w; ortho.bottom = -half * h / w;
  refit = away(state.view);
  if (!refit) ortho.userData.fit = f;
  if (state.base && fitted && !away('plan')) planTo(f.x, f.z, 1); else ortho.updateProjectionMatrix();
  sized = performance.now(); touch(); if (state.room) picture(0);          // at once: a stage of another size starts empty
}
new ResizeObserver(resize).observe(stage);
// A panel that has just been told to open or fold is about to change the room's size.
new MutationObserver(() => { sized = performance.now(); }).observe($('app'), { attributes: true, attributeFilter: ['class'] });

// ---------- moving the camera gracefully ----------

const calm = matchMedia('(prefers-reduced-motion: reduce)');
let glideNow = null, fading = 0;
const ease = k => (k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2);
// Runs step(0..1) over `ms`, eased, then done(). A new glide, or a press on the room,
// takes the one in flight straight to its end.
function glide(ms, step, done) {
  finishGlide();
  if (calm.matches || !ms) { step(1); if (done) done(); return; }
  glideNow = { t0: performance.now(), ms, step, done };
}
function finishGlide() { const g = glideNow; if (!g) return; glideNow = null; g.step(1); if (g.done) g.done(); refit = false; }
function stepGlide(now) {
  const g = glideNow; if (!g) return;
  const k = Math.min(1, (now - g.t0) / g.ms);
  g.step(ease(k));
  if (k >= 1 && glideNow === g) {
    glideNow = null; if (g.done) g.done();
    // It has arrived where the whole room was in view, but the stage has another size by now.
    if (refit && !glideNow) { const f = ortho.userData.fit; refit = false; if (state.view === '3d' ? fitted3d() : f && Math.abs(ortho.zoom - 1) < 1e-3 && Math.abs(ctlPlan.target.x - f.x) < 1e-3 && Math.abs(ctlPlan.target.z - f.z) < 1e-3) fitView(); }
  }
}
// Resolves when the camera has come to rest and the picture has finished changing over.
function settled() { return new Promise(res => { const look = () => (glideNow || fading || stirring || performance.now() - sized < 160 ? requestAnimationFrame(look) : res(true)); look(); }); }

// The picture as it is now stays on top and fades away over what comes next.
function dissolve() {
  if (calm.matches) return;
  const f = $('fade'), c = renderer.domElement, x = f.getContext('2d');
  f.width = c.width; f.height = c.height;
  x.drawImage(c, 0, 0); if (!planCv.hidden) x.drawImage(planCv, 0, 0, c.width, c.height);
  f.style.transition = 'none'; f.style.opacity = '1'; f.style.display = 'block';
  f.getBoundingClientRect();
  f.style.transition = 'opacity 240ms ease-out'; f.style.opacity = '0';
  const mine = ++fading;
  setTimeout(() => { if (fading === mine) { fading = 0; f.style.display = 'none'; } }, 260);
}

// Turning between the plan and 3D. The perspective camera swings between its own place and
// straight above the plan while its lens narrows, so at the plan's end of the swing it
// shows what the flat plan camera shows and the two change over without a jump.
const WIDE = Math.tan(LENS / 2 * RAD), FLAT = Math.tan(1.5 * RAD);
function orbitPose(pos, target) {
  const d = pos.clone().sub(target), r = d.length() || 1;
  return { target: target.clone(), theta: Math.atan2(d.x, d.z), phi: Math.acos(Math.max(-1, Math.min(1, d.y / r))), h: 2 * r * WIDE, tan: WIDE };
}
function planPose() { return { target: new THREE.Vector3(ctlPlan.target.x, 0, ctlPlan.target.z), theta: 0, phi: 0, h: (ortho.top - ortho.bottom) / ortho.zoom, tan: FLAT }; }
function setPose(a, b, k) {
  const t = a.target.clone().lerp(b.target, k);
  const turn = Math.atan2(Math.sin(b.theta - a.theta), Math.cos(b.theta - a.theta));
  const th = a.theta + turn * k, ph = a.phi + (b.phi - a.phi) * k, tan = a.tan + (b.tan - a.tan) * k, r = (a.h + (b.h - a.h) * k) / (2 * tan);
  persp.position.set(t.x + r * Math.sin(ph) * Math.sin(th), t.y + r * Math.cos(ph), t.z + r * Math.sin(ph) * Math.cos(th));
  persp.up.set(-Math.cos(ph) * Math.sin(th), Math.sin(ph), -Math.cos(ph) * Math.cos(th));
  persp.fov = 2 * Math.atan(tan) / RAD; persp.near = Math.max(0.05, r / 200); persp.far = r + 200;
  persp.lookAt(t); persp.updateProjectionMatrix();
}
function lens3d() { persp.up.set(0, 1, 0); persp.fov = LENS; persp.near = 0.05; persp.far = 200; persp.updateProjectionMatrix(); }
function swingToPlan() {
  const from = orbitPose(persp.position, ctl3d.target);
  morph = { to: 'plan', home: persp.position.clone() }; ctl3d.enabled = ctlPlan.enabled = false;
  glide(540, k => setPose(from, planPose(), k), () => {
    persp.position.copy(morph.home); lens3d(); persp.lookAt(ctl3d.target);       // back in its own place for the way back
    dissolve(); morph = null; ctlPlan.enabled = true; touch();
  });
}
function swingTo3d() {
  const home = persp.position.clone(), from = planPose();
  dissolve(); morph = { to: '3d', home }; ctl3d.enabled = ctlPlan.enabled = false;
  setPose(from, orbitPose(home, ctl3d.target), 0); touch();
  glide(540, k => setPose(from, orbitPose(home, ctl3d.target), k), () => { persp.position.copy(home); lens3d(); persp.lookAt(ctl3d.target); morph = null; ctl3d.enabled = true; ctl3d.update(); touch(); });
}

// ---------- building the room ----------

const colourOf = o => usualColour(o, state.colors);

// The room as it is now, in 3D. The plan is drawn from the same room, by drawOver.
function rebuild() {
  const room = shown();
  clear(gGhosts); $('labels').textContent = ''; labels = []; walk.ground = null;
  touch();
  if (!room) { model.clear(); return; }
  const cloud = state.layers.cloud && !!state.cloud, things = state.layers.things;
  // With the measured points on, a scanned thing is shown by its own points; it gets a drawn shape only if the photos hardly saw it.
  model.set(room, state.layers.real ? state.real : null, state.colors, { things, points: cloud ? new Set([...cloudParts].filter(([, p]) => p.userData.count > 400).map(([id]) => id)) : null });
  model.mark(state.selected); model.hover(state.hover);
  renderer.shadowMap.needsUpdate = true;
  if (things && state.layers.names) room.objects.forEach(o => {
    const e = el('div', { className: 'lab' + (o.id === state.selected ? ' on' : '') }, nameOf(o.id));
    $('labels').appendChild(e);
    labels.push({ el: e, id: o.id, at: new THREE.Vector3(o.center[0], o.center[1] + o.size[1] / 2 + 0.06, o.center[2]) });
  });
  movedFrom(room).forEach(was => {
    const line = new THREE.LineLoop(new THREE.BufferGeometry().setFromPoints(was.map(c => new THREE.Vector3(c[0], 0.012, c[1]))), new THREE.LineDashedMaterial({ color: 0x475467, dashSize: 0.09, gapSize: 0.06 }));
    line.computeLineDistances(); gGhosts.add(line);
  });
  gCloud.visible = cloud;
  placeCloud(room, things);
}
// Where moved things used to stand.
function movedFrom(room) {
  if (state.showBase || !state.layers.things) return [];
  return room.objects.map(o => {
    const was = !o.added && core.find(state.base, o.id);
    return was && (Math.hypot(was.center[0] - o.center[0], was.center[2] - o.center[2]) >= 0.02 || Math.abs(was.yaw - o.yaw) >= 0.5) ? core.footprint(was) : null;
  }).filter(Boolean);
}

function buildPhotoSpots() {
  clear(gPhotos);
  if (!state.layers.photos || !state.base) return;
  const tint = new THREE.Color(colours().accent);
  state.base.photos.forEach(p => {
    const T = p.cameraToRoom, pos = new THREE.Vector3(T[12], T[13], T[14]), dir = new THREE.Vector3(-T[8], -T[9], -T[10]);
    const dot = new THREE.Mesh(new THREE.SphereGeometry(0.06, 16, 12), new THREE.MeshBasicMaterial({ color: tint }));
    dot.position.copy(pos); dot.userData.photo = p; gPhotos.add(dot);
    const line = new THREE.Line(new THREE.BufferGeometry().setFromPoints([pos, pos.clone().addScaledVector(dir, 0.35)]), new THREE.LineBasicMaterial({ color: tint }));
    gPhotos.add(line);
  });
}

// ---------- the coloured point cloud ----------

// Each point remembers the direction it was seen from. A point is drawn only when the
// viewer looks at it from roughly the same side, so the near walls and the ceiling do not
// hide the room, exactly as the solid walls fade when the camera is behind them.
const cloudMaterial = new THREE.ShaderMaterial({
  uniforms: { uScale: { value: 1000 }, uPx: { value: 100 }, uOrtho: { value: false } },
  vertexShader: `
    attribute vec3 aColor; attribute vec3 aSeen; attribute float aSize;
    uniform float uScale; uniform float uPx; uniform bool uOrtho;
    varying vec3 vColor;
    void main() {
      vColor = aColor;
      vec4 mv = modelViewMatrix * vec4(position, 1.0);
      gl_Position = projectionMatrix * mv;
      vec3 look = uOrtho ? vec3(0.0, -1.0, 0.0) : normalize((modelMatrix * vec4(position, 1.0)).xyz - cameraPosition);
      if (dot(mat3(modelMatrix) * aSeen, look) < -0.12) gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
      gl_PointSize = max(1.5, uOrtho ? aSize * uPx : aSize * uScale / -mv.z);
    }`,
  fragmentShader: `varying vec3 vColor; void main() { gl_FragColor = vec4(vColor, 1.0); }`
});
function loadImage(url) {
  return new Promise((res, rej) => { const im = new Image(); im.onload = () => res(im); im.onerror = () => rej(new Error('could not load ' + url)); im.src = url; });
}
// The points inside a scanned thing's box belong to that thing: when it is moved, turned or
// removed in a design, its real surface goes with it. The points on a wall, and those seen close behind
// it through a window, belong to the wall: they are hidden with it when it stands between the eye and the room.
let cloudParts = new Map(), cloudWalls = new Map();
function placeCloud(room, model) {
  cloudParts.forEach((part, id) => {
    const o = core.find(room, id), was = core.find(state.base, id);
    part.visible = !!o && model; if (!o) return;
    part.position.set(o.center[0], o.center[1] - o.size[1] / 2, o.center[2]); part.rotation.y = o.yaw * RAD;
    part.scale.set(o.size[0] / was.size[0], o.size[1] / was.size[1], o.size[2] / was.size[2]);
  });
}
function splitCloud(pos, col, seen, size, n) {
  const things = state.base.objects.map(o => ({ o, c: Math.cos(o.yaw * RAD), s: Math.sin(o.yaw * RAD), y0: o.center[1] - o.size[1] / 2, r: Math.hypot(o.size[0], o.size[2]) / 2 + 0.06 }))
    .sort((a, b) => a.o.size[0] * a.o.size[1] * a.o.size[2] - b.o.size[0] * b.o.size[1] * b.o.size[2]);
  const walls = state.base.walls.map(w => ({ w, c: Math.cos(w.yaw * RAD), s: Math.sin(w.yaw * RAD) })), many = things.length;
  // The walls that pass near a place, by squares of a quarter of a metre: every point asks.
  const near = new Map(), square = (x, z) => Math.floor(x * 4) * 4096 + Math.floor(z * 4);
  walls.forEach((t, m) => { for (let u = -t.w.width / 2 - 0.1; u < t.w.width / 2 + 0.2; u += 0.1) for (let v = -0.4; v < 0.45; v += 0.1) { const k = square(t.w.center[0] + t.c * u + t.s * v, t.w.center[2] - t.s * u + t.c * v), l = near.get(k); if (!l) near.set(k, [m]); else if (!l.includes(m)) l.push(m); } });
  // Whose a point is: a thing's, then (counted on from the things) a wall's, or nobody's.
  const owner = new Int16Array(n).fill(-1), counts = new Array(many + walls.length).fill(0); let loose = 0;
  for (let i = 0; i < n; i++) {
    const x = pos[i * 3], y = pos[i * 3 + 1], z = pos[i * 3 + 2];
    if (y > 0.035) {
      for (let k = 0; k < many; k++) {
        const t = things[k], dx = x - t.o.center[0], dz = z - t.o.center[2];
        if (Math.abs(dx) > t.r || Math.abs(dz) > t.r) continue;
        if (Math.abs(t.c * dx - t.s * dz) < t.o.size[0] / 2 + 0.04 && Math.abs(t.s * dx + t.c * dz) < t.o.size[2] / 2 + 0.04 && y > t.y0 - 0.03 && y < t.y0 + t.o.size[1] + 0.06) { owner[i] = k; break; }
      }
      const by = owner[i] < 0 && near.get(square(x, z));
      if (by) for (let k = 0, far = 1; k < by.length; k++) {
        const t = walls[by[k]], dx = x - t.w.center[0], dz = z - t.w.center[2], off = t.s * dx + t.c * dz, behind = off * (t.s * seen[i * 3] + t.c * seen[i * 3 + 2]) > 0;
        if (Math.abs(off) < Math.min(far, behind ? 0.4 : 0.09) && Math.abs(t.c * dx - t.s * dz) < t.w.width / 2 + 0.05) { far = Math.abs(off); owner[i] = many + by[k]; }
      }
    }
    if (owner[i] < 0) loose++; else counts[owner[i]]++;
  }
  // colours seen in the photos: a middle value for each thing, wall and the floor
  const hex = (list, at = 0.5) => { const m = [0, 1, 2].map(k => { const a = list.map(i => col[i * 3 + k]).sort((p, q) => p - q); return a[Math.floor(a.length * at)]; }); return '#' + m.map(v => v.toString(16).padStart(2, '0')).join(''); };
  const picks = things.map(() => []), onFloor = [], onWall = walls.map(() => []);
  const pile = k => ({ pos: new Float32Array(k * 3), col: new Uint8Array(k * 3), seen: new Int8Array(k * 3), size: new Float32Array(k), n: 0 }), parts = counts.map(pile), rest = pile(loose);
  for (let i = 0; i < n; i++) {
    const k = owner[i], p = k < 0 ? rest : parts[k], j = p.n++ * 3, o = i * 3;
    let x = pos[o], y = pos[o + 1], z = pos[o + 2], sx = seen[o], sz = seen[o + 2];
    if (k >= many) { if (i % 11 === 0 && y > 0.4) onWall[k - many].push(i); }
    else if (k >= 0) {
      const t = things[k], dx = x - t.o.center[0], dz = z - t.o.center[2]; x = t.c * dx - t.s * dz; z = t.s * dx + t.c * dz; y -= t.y0;
      const q = sx; sx = t.c * q - t.s * sz; sz = t.s * q + t.c * sz;
      if (i % 3 === 0 && picks[k].length < 6000) picks[k].push(i);
    } else if (i % 9 === 0 && Math.abs(y) < 0.03) onFloor.push(i);
    p.pos[j] = x; p.pos[j + 1] = y; p.pos[j + 2] = z; p.col[j] = col[o]; p.col[j + 1] = col[o + 1]; p.col[j + 2] = col[o + 2];
    p.seen[j] = Math.max(-127, Math.min(127, sx)); p.seen[j + 1] = seen[o + 1]; p.seen[j + 2] = Math.max(-127, Math.min(127, sz)); p.size[p.n - 1] = size[i];
  }
  if (!state.real) {                       // the pictures of the real surfaces know the colours better
    state.colors = {};
    things.forEach((t, k) => { if (picks[k].length > 120) state.colors[t.o.id] = hex(picks[k]); });
    // Walls take a brighter value than the middle one: shadows make them look darker than they are.
    walls.forEach((t, m) => { if (onWall[m].length > 60) state.colors[t.w.id] = hex(onWall[m], 0.8); });
    if (onFloor.length > 200) state.colors.floor = hex(onFloor);
  }
  const make = p => {
    const geo = new THREE.BufferGeometry();
    geo.setAttribute('position', new THREE.BufferAttribute(p.pos, 3)); geo.setAttribute('aColor', new THREE.BufferAttribute(p.col, 3, true));
    geo.setAttribute('aSeen', new THREE.BufferAttribute(p.seen, 3, true)); geo.setAttribute('aSize', new THREE.BufferAttribute(p.size, 1));
    const pts = new THREE.Points(geo, cloudMaterial); pts.frustumCulled = false; pts.userData.count = p.n; gCloud.add(pts); return pts;
  };
  cloudParts = new Map(); things.forEach((t, k) => { if (parts[k].n) cloudParts.set(t.o.id, make(parts[k])); });
  cloudWalls = new Map(); walls.forEach((t, m) => { if (parts[many + m].n) cloudWalls.set(t.w.id, make(parts[many + m])); });
  return make(rest);
}
async function buildCloud(quiet) {
  const room = state.base, id = state.scan.id;
  if (state.cloudFor === id || state.cloudBusy) return;
  const photos = room.photos.filter(p => p.depth && p.depth.file && !p.unplaced);
  if (!photos.length) { if (quiet === true) return; say('This scan has no depth maps, so there are no measured points to show.'); setLayer('cloud', false); return; }
  state.cloudBusy = true;
  const total = photos.reduce((s, p) => s + p.depth.size[0] * p.depth.size[1], 0);
  const stride = Math.max(1, Math.ceil(Math.sqrt(total / 3e6)));
  const cap = Math.ceil(total / (stride * stride)) + photos.length * 4;
  const pos = new Float32Array(cap * 3), col = new Uint8Array(cap * 3), seen = new Int8Array(cap * 3), size = new Float32Array(cap);
  let n = 0;
  const cv = document.createElement('canvas'), cx = cv.getContext('2d', { willReadFrequently: true });
  for (let i = 0; i < photos.length; i++) {
    if (state.scan.id !== id) { state.cloudBusy = false; progress(null); return buildCloud(quiet); }
    const p = photos[i];
    say('Reading the measured points: photo ' + (i + 1) + ' of ' + photos.length); progress((i + 1) / photos.length);
    let depth, conf = null, img;
    try {
      depth = new Float32Array(await (await fetch('/scan/' + id + '/' + p.depth.file)).arrayBuffer());
      if (p.depth.confidenceFile) conf = new Uint8Array(await (await fetch('/scan/' + id + '/' + p.depth.confidenceFile)).arrayBuffer());
      img = await loadImage('/scan/' + id + '/' + p.file);
    } catch (e) { continue; }
    const k = Math.min(1, 640 / Math.max(img.naturalWidth, img.naturalHeight));
    cv.width = Math.round(img.naturalWidth * k); cv.height = Math.round(img.naturalHeight * k);
    cx.drawImage(img, 0, 0, cv.width, cv.height);
    const px = cx.getImageData(0, 0, cv.width, cv.height).data, cw = cv.width, ch = cv.height;
    const [dw, dh] = p.depth.size, T = p.cameraToRoom, K = p.intrinsics, W = p.imageSize[0], H = p.imageSize[1], rot = ((p.rotation || 0) % 360 + 360) % 360;
    for (let v = 0; v < dh; v += stride) for (let u = 0; u < dw; u += stride) {
      const d = depth[v * dw + u];
      if (!(d > 0.15 && d < 6.5)) continue;
      if (conf && conf[v * dw + u] < 1) continue;
      const s = (u + 0.5) / dw, t = (v + 0.5) / dh;
      const xc = (s * W - K[2]) / K[0] * d, yc = -(t * H - K[3]) / K[1] * d, zc = -d;
      const o = n * 3;
      pos[o] = T[0] * xc + T[4] * yc + T[8] * zc + T[12];
      pos[o + 1] = T[1] * xc + T[5] * yc + T[9] * zc + T[13];
      pos[o + 2] = T[2] * xc + T[6] * yc + T[10] * zc + T[14];
      // The saved picture is the sensor image turned `rot` degrees clockwise.
      const fx = rot === 90 ? 1 - t : rot === 180 ? 1 - s : rot === 270 ? t : s;
      const fy = rot === 90 ? s : rot === 180 ? 1 - t : rot === 270 ? 1 - s : t;
      const q = (Math.min(ch - 1, Math.floor(fy * ch)) * cw + Math.min(cw - 1, Math.floor(fx * cw))) * 4;
      col[o] = px[q]; col[o + 1] = px[q + 1]; col[o + 2] = px[q + 2];
      const sx = pos[o] - T[12], sy = pos[o + 1] - T[13], sz = pos[o + 2] - T[14], sl = 127 / (Math.hypot(sx, sy, sz) || 1);
      seen[o] = sx * sl; seen[o + 1] = sy * sl; seen[o + 2] = sz * sl;
      size[n] = d / (K[0] * dw / W) * stride * 1.7;      // the patch of surface one depth pixel covers
      n++;
    }
    await new Promise(r => setTimeout(r));
  }
  clear(gCloud);
  const points = splitCloud(pos, col, seen, size, n);
  state.cloud = { points, count: n }; state.cloudFor = id; state.cloudBusy = false; progress(null);
  say(n.toLocaleString() + ' measured points, coloured from ' + photos.length + ' photos');
  rebuild(); renderPanels();
}

// ---------- state changes ----------

const exists = id => !!state.room && (!!core.find(state.room, id) || facts().byId.has(id));
function recompute(keepSaved) {
  const r = core.applyEdits(state.base, state.edits);
  state.room = r.room; state.log = r.log; state.warnings = r.warnings;
  if (!keepSaved) state.saved = false;
  if (state.selected && !exists(state.selected)) state.selected = null;
  if (state.hover && !exists(state.hover)) state.hover = null;
  rebuild(); renderPanels();
}
function pushEdit(e) {
  const last = state.edits[state.edits.length - 1];
  const same = last && last.op === e.op && last.id === e.id && e.op !== 'add' && e.op !== 'remove' &&
    Object.keys(last).sort().join() === Object.keys(e).sort().join();
  if (same) state.edits[state.edits.length - 1] = e; else state.edits.push(e);
  recompute();
}
function select(id) { state.selected = id || null; model.mark(state.selected); markSelected(true); renderInspector(); touch(); }
const rowIn = (host, id) => host.querySelector('[data-id="' + CSS.escape(id) + '"]');
function setHover(id) {
  id = id || null; if (id === state.hover) return;
  const was = state.hover && rowIn($('things'), state.hover), now = id && rowIn($('things'), id);
  if (was) was.classList.remove('hov'); if (now) now.classList.add('hov');
  state.hover = id; model.hover(id); touch();
}
// The list, the measurements and the names in the room all show which thing is selected.
function markSelected(reveal) {
  const id = state.selected;
  if (reveal && id) { const g = listGroups().find(q => q.rows.some(r => r.id === id)); if (g && state.shut[g.title] && !state.find.trim()) { state.shut[g.title] = false; renderThings(); } }
  [$('things'), $('sizesList')].forEach(host => host.querySelectorAll('[data-id]').forEach(e => {
    const on = e.dataset.id === id; e.classList.toggle('on', on);
    if (on && reveal) e.scrollIntoView({ block: 'nearest' });
  }));
  labels.forEach(l => l.el.classList.toggle('on', l.id === id));
}
function say(s) { $('status').textContent = s; }
function progress(k) { const p = $('progress'); p.hidden = k == null; if (k != null) p.firstElementChild.style.width = Math.round(k * 100) + '%'; }
function undo() { if (!state.edits.length) return; state.edits.pop(); recompute(); toast('Undone'); }
function clearAll() {
  if (!state.edits.length) return;
  const was = state.edits.slice(); state.edits = []; recompute();
  toast('Back to the room as scanned', { action: { label: 'Undo', run() { state.edits = was; recompute(); } } });
}

// ---------- rooms and designs ----------

const scanPick = picker($('scan'), { label: 'Room', onPick: id => loadScan(id),
  more: () => [
    { label: 'Copy scans from the iPhone', hint: phoneBusy === 'pull' ? 'Copying now' : 'By cable, or on the same Wi-Fi', icon: 'phone', disabled: !!phoneBusy, run: pullPhone },
    { label: 'Put the app on the iPhone', hint: phoneBusy === 'phone' ? 'Working on it' : appHint(), icon: 'down', disabled: !!phoneBusy, run: putApp }] });
const designPick = picker($('design'), { label: 'Design', onPick: name => loadDesign(name) });
function fillScans() {
  scanPick.options(state.scans.map(s => ({
    value: s.id, label: s.name + (s.error ? ' (unreadable)' : ''), tag: s.kind === 'sample' ? 'sample' : null,
    hint: s.summary ? areaText(s.summary.floorArea) + ' · ' + s.summary.objects + ' things · ' + s.summary.photos + ' photos' : s.error || ''
  })));
}
// What the server does with the phone. Both take a while: a note says how far it has got, and
// `phoneJob` hands back the last step, done or failed.
let phoneBusy = null, appUntil = null;
async function phoneJob(kind, first, words) {
  if (phoneBusy) return null;
  phoneBusy = kind; $('pullFirst').disabled = true;
  const note = busy(first), ask = async o => { const r = await fetch('/api/' + kind, o); if (!r.ok) throw new Error('the server answered ' + r.status); return r.json(); };
  let s;
  try {
    s = await ask({ method: 'POST' });
    while (s.step !== 'done' && s.step !== 'failed') { note.say(words(s) || first); await new Promise(r => setTimeout(r, 300)); s = await ask(); }
  } catch (e) { s = { step: 'failed', why: 'The viewer\'s server did not answer. Is Roomprint still running?' }; }
  note.done(); phoneBusy = null; $('pullFirst').disabled = false;
  return s;
}
// Brings over the scans this Mac does not have yet, measures them, and shows what is new. A room
// with changes that are not saved is never swapped for another by itself.
async function pullPhone() {
  const s = await phoneJob('pull', 'Looking for the iPhone…', s => (s.step === 'copying' ? 'Copying from ' + s.phone + (s.n ? ', ' + s.n + ' of ' + s.of + ' files' : '') + '…'
    : s.step === 'measuring' ? 'Measuring “' + s.name + '”' + (s.of > 1 ? ', ' + s.n + ' of ' + s.of : '') + '…' : ''));
  if (!s) return;
  const again = { label: 'Try again', run: pullPhone };
  if (s.step === 'failed') { say(s.why); toast(s.why, { kind: 'bad', ms: 9000, action: again }); return; }
  try { state.scans = await fetchJson('/api/scans', 'The list of rooms'); } catch (e) { toast(e.message, { kind: 'bad', action: again }); return; }
  const here = state.scan && state.scans.find(q => q.id === state.scan.id);
  if (here) { here.designs = state.scan.designs; state.scan = here; }
  fillScans(); if (here) scanPick.set(here.id);
  const fresh = s.added.map(id => state.scans.find(q => q.id === id)).filter(Boolean), last = fresh[fresh.length - 1];
  const news = !last ? '' : fresh.length === 1 ? '“' + last.name + '” is here' : fresh.length + ' new rooms are here';
  if (!s.scans.length) toast('There are no scans on ' + s.phone + ' yet', { kind: 'warn', ms: 5000 });
  else if (!last) toast('Nothing new on ' + s.phone + '. ' + (s.scans.length === 1 ? 'Its one scan is' : (s.scans.length === 2 ? 'Both' : 'All ' + s.scans.length) + ' scans are') + ' already here', { ms: 5000 });
  else if (!here || (state.scan.kind === 'sample' && (!state.edits.length || state.saved))) { await loadScan(last.id); toast(news); }
  else toast(news, { ms: 12000, action: { label: 'Open', run() { loadScan(last.id); } } });
  // sizes typed on the phone for the room that is open
  if (here && state.scan === here && s.scans.includes(here.id)) { try { state.tape = await fetchJson('/api/scans/' + here.id + '/tape', 'The tape sizes (tape.json)'); recompute(); } catch (e) { say(e.message); } }
}
// Apple lets an app signed with a free Apple ID open for seven days. After that it has to be put
// on the phone again; the scans on the phone stay.
const day = iso => new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
function appHint() { return !appUntil ? 'Takes a few minutes' : new Date(appUntil) > new Date() ? 'The one on it opens until ' + day(appUntil) : 'The one on it stopped opening on ' + day(appUntil); }
async function putApp() {
  const s = await phoneJob('phone', 'Looking for the iPhone…', s => (s.step === 'building' ? 'Building the app…' : s.step === 'installing' ? 'Putting it on ' + s.phone + '…' : ''));
  if (!s) return;
  if (s.step === 'failed') { say(s.why); toast(s.why, { kind: 'bad', ms: 12000, action: { label: 'Try again', run: putApp } }); return; }
  appUntil = s.until || null;
  toast('Roomprint is on ' + s.phone + (s.until ? '. It opens until ' + day(s.until) : ''), { ms: 6000 });
}
fetch('/api/phone').then(r => r.json()).then(s => { appUntil = s.until || null; }, () => {});
$('pullFirst').addEventListener('click', pullPhone);
// Nothing to show: the message takes the room's place and the panels and tools step back.
function blank(on) { $('app').classList.toggle('blank', on); for (const b of $('views').querySelectorAll('button')) b.disabled = on; $('left').inert = on || !panelOpen('left'); $('right').inert = on || (!panelOpen('right') && !$('app').classList.contains('sizes')); }
const emptyWords = [$('empty').querySelector('h2').textContent, $('empty').querySelector('p').innerHTML];      // "No rooms yet", and how to get one
function emptyState(title, text) {
  const e = $('empty');
  $('pullFirst').hidden = !!title;
  if (title) { e.querySelector('h2').textContent = title; e.querySelector('p').textContent = text; }
  else { e.querySelector('h2').textContent = emptyWords[0]; e.querySelector('p').innerHTML = emptyWords[1]; }
  e.style.display = 'grid'; $('loading').style.display = 'none'; closeSizes(); blank(true);
}
// One of the server's files, read as JSON. When it cannot be had, the reason in plain words.
async function fetchJson(url, what) {
  let r;
  try { r = await fetch(url); } catch (e) { throw new Error('The viewer\'s server did not answer. Is roomprint still running?'); }
  if (!r.ok) throw new Error(what + ' could not be read: the server answered ' + r.status + '.');
  try { return await r.json(); } catch (e) { throw new Error(what + ' is damaged: it is not the JSON it should be.'); }
}
async function loadScan(id) {
  const scan = state.scans.find(s => s.id === id) || state.scans[0];
  if (!scan) { $('scan').querySelector('.pk-tx').textContent = 'No rooms'; emptyState(); return; }
  finishGlide(); if (state.view === 'walk') setView('3d');
  $('empty').style.display = 'none';
  const slow = setTimeout(() => { $('loading').style.display = ''; }, 250);
  state.scan = scan; scanPick.set(scan.id); history.replaceState(null, '', '#' + encodeURIComponent(scan.id));
  const dress = pictures(scan);                          // asked for at once, while the room itself is being read
  let base, tape;
  try {
    const raw = await fetchJson('/scan/' + scan.id + '/raw.json', 'The scan (raw.json)');
    try { base = core.fromRoomPlan(raw); } catch (e) { throw new Error('The scan (raw.json) is not a room the viewer can read: ' + e.message); }
    tape = await fetchJson('/api/scans/' + scan.id + '/tape', 'The tape sizes (tape.json)');
  } catch (e) {
    clearTimeout(slow);
    if (state.scan === scan) emptyState('This room could not be opened', scan.error || e.message);
    return;
  }
  clearTimeout(slow);
  if (state.scan !== scan) return;                       // another room was chosen meanwhile
  const early = await Promise.race([dress, new Promise(r => setTimeout(r, 600))]);
  if (state.scan !== scan) return;
  blank(false);
  if (state.real) state.real.drop();
  state.base = base; state.room = null; state.tape = tape; rule.pts = []; drag = null; live = null;
  state.edits = []; state.selected = null; state.hover = null; state.cloud = null; state.cloudFor = null; cloudParts = new Map(); cloudWalls = new Map(); clear(gCloud);
  state.talk = []; renderTalk();
  state.layers.cloud = false; setOn($('tCloud'), false); $('dname').value = ''; tapeRow(null); $('photo').style.display = 'none';
  wear(early || { real: null });
  fillDesigns('');
  fitCameras(); buildPhotoSpots(); recompute(true);
  $('loading').style.display = 'none';
  const s = core.summary(state.base), withDepth = state.base.photos.filter(p => p.depth).length;
  const about = s.photos + ' photos' + (withDepth ? ', ' + withDepth + ' with depth' : ', no depth maps') + (scan.kind === 'sample' ? ' · made-up sample room' : '');
  if (early) say(about);
  const got = early || await dress; if (state.scan !== scan) { if (got.real) got.real.drop(); return; }
  if (!early) { if (got.real) dissolve(); wear(got); progress(null); say(about); rebuild(); renderPanels(); }
  if (!got.real) buildCloud(true);                       // then the colours come from the measured points
}
// The photos laid on the room: its real floor, walls, windows and cabinet fronts, as the iPhone app has them. They
// are made once, on this Mac, which takes some seconds; until then the room is shown in plain colours.
async function pictures(scan) {
  const what = 'The real floor and walls', here = () => state.scan === scan;
  try {
    let s;
    while ((s = await fetchJson('/api/scans/' + scan.id + '/surfaces', what)).state === 'making' && here()) {
      if (state.base && state.room && here()) { progress(s.part || 0); say(s.first ? 'Getting ready to lay the photos on the floor and the walls. This takes about 20 seconds, once.' : 'Laying the photos on the floor and the walls…'); }
      await new Promise(r => setTimeout(r, 200));
    }
    if (s.state !== 'ready' || !here()) return { real: null, why: s.why };
    const real = await realSurfaces('/scan/' + scan.id + '/', await fetchJson('/scan/' + scan.id + '/surfaces.json', what));
    return { real, why: real ? '' : 'None of the photos shows the floor or a wall well enough.' };
  } catch (e) { return { real: null, why: e.message }; }
}
function wear({ real, why }) {
  state.real = real || null; state.colors = real ? real.seen : {};
  const b = $('tReal'); b.disabled = !real; setOn(b, !!real && state.layers.real); b.dataset.tip = real ? 'The photos you took, laid on the floor, the walls and the cabinets' : why || 'They are still being made';
}
function fillDesigns(current) {
  designPick.options([{ value: '', label: 'As scanned', hint: 'The room as the phone measured it' }].concat(state.scan.designs.map(d => ({ value: d, label: d, hint: 'Saved design' }))));
  designPick.set(current); designText();
}
// What the design button says: the scan, a saved design, or changes not saved yet.
function designText() {
  const b = $('design'), name = b.value, changed = !!state.edits.length && !state.saved;
  b.querySelector('.pk-tx').textContent = name ? name + (state.saved ? '' : ' · edited') : changed ? 'Unsaved changes' : 'As scanned';
  b.classList.toggle('unset', !name && !changed);
}
async function loadDesign(name) {
  if (!name) { state.edits = []; $('dname').value = ''; }
  else {
    const d = await (await fetch('/api/scans/' + state.scan.id + '/designs/' + encodeURIComponent(name))).json();
    state.edits = d.edits || []; $('dname').value = d.name || name;
  }
  state.selected = null; recompute(true); state.saved = true; renderPanels();
}
async function saveDesign() {
  const name = $('dname').value.trim();
  if (!name) { $('dname').focus(); say('Give the design a name first.'); toast('Give the design a name first', { kind: 'warn' }); return; }
  let r;
  try {
    r = await (await fetch('/api/scans/' + state.scan.id + '/designs/' + encodeURIComponent(name), {
      method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name, edits: state.edits })
    })).json();
  } catch (e) { r = { error: e.message }; }
  if (r.ok) { state.scan.designs = r.designs; state.saved = true; fillDesigns(r.name || ''); say('Saved design "' + name + '"'); toast('Saved “' + name + '”'); renderPanels(); }
  else { say('Could not save: ' + (r.error || 'unknown error')); toast('Could not save: ' + (r.error || 'unknown error'), { kind: 'bad' }); }
}

// ---------- layers, units, theme, the two side panels ----------

const LAYERS = { real: 'tReal', cloud: 'tCloud', things: 'tBoxes', names: 'tNames', photos: 'tPhotos', dims: 'tDims' };
const layerKey = name => (name === 'names' && state.view === 'plan' ? 'called' : name);          // names are on in the plan and off in 3D until the person says otherwise
async function setLayer(name, on) {
  state.layers[layerKey(name)] = on; setOn($(LAYERS[name]), on);
  const { real, called, names, photos, dims } = state.layers; store.set('layers', { real, called, names, photos, dims });
  if (name === 'cloud' && on) await buildCloud();
  if (name === 'real') dissolve();
  if (name === 'photos') buildPhotoSpots();
  rebuild();
}
function setUnits(u) {
  const was = state.units;
  state.units = u === 'ft' ? 'ft' : 'm'; store.set('units', state.units);
  if (was !== state.units) {             // what stands in the tape boxes is the same size in the other unit
    for (const k of Object.keys(sizes.typed)) {
      const m = core.tapeParse(sizes.typed[k], was); if (m === null) continue;
      sizes.typed[k] = core.tapeText(m, state.units);
      if (sizes.ask[k] === m) sizes.ask[k] = core.tapeParse(sizes.typed[k], state.units);
    }
    sizes.done = {};
  }
  press('uM', !feet()); press('uFt', feet());
  $('kNudge').textContent = 'Nudge ' + (feet() ? '2 in' : '5 cm'); $('kFine').textContent = 'Nudge ' + (feet() ? '½ in' : '1 cm');
  $('aW').value = fieldText(1.2); $('aD').value = fieldText(0.6); $('aH').value = fieldText(0.75);
  document.querySelectorAll('#shop .item small').forEach(e => { e.textContent = sizeOfItem(JSON.parse(e.dataset.size)); });
  if (state.scans.length) fillScans();
  if (state.scan) scanPick.set(state.scan.id);
  if (rule.on && rule.pts.length === 2) say(ruleText());
  if (state.room) { rebuild(); renderPanels(); }
}
const theme = themeInit(() => { pal = null; themeLook(); if (state.room) { buildPhotoSpots(); rebuild(); } });
function themeLook() {
  const dark = document.documentElement.dataset.theme === 'dark', b = $('theme');
  b.textContent = ''; b.append(ic(dark ? 'sun' : 'moon')); b.dataset.tip = dark ? 'Light theme' : 'Dark theme';
}
function setPanel(side, open) {
  $('app').classList.toggle('no-' + side, !open); store.set('panel.' + side, open);
  const b = $(side === 'left' ? 'tLeft' : 'tRight');
  b.setAttribute('aria-expanded', open ? 'true' : 'false'); b.dataset.tip = (open ? 'Hide' : 'Show') + (side === 'left' ? ' the list' : ' the inspector');
  $(side).inert = !open && !(side === 'right' && $('app').classList.contains('sizes'));
}
const panelOpen = side => !$('app').classList.contains('no-' + side);

// ---------- putting a fresh picture of a panel in place of the old one ----------

// Makes `a` look like `b` while keeping the elements that are already on the page, so a
// field being typed in keeps its caret and a button being pressed is still there when the
// mouse comes up. Rows that stand for different things (data-id) are swapped, not reused.
function patch(a, b) {
  if (a.nodeType !== b.nodeType || a.nodeName !== b.nodeName || (a.nodeType === 1 && a.getAttribute('data-id') !== b.getAttribute('data-id'))) { a.replaceWith(b); return; }
  if (a.nodeType === 3) { if (a.data !== b.data) a.data = b.data; return; }
  if (a.nodeType !== 1) return;
  const field = a.nodeName === 'INPUT', keep = field && a.getAttribute('data-v') === b.getAttribute('data-v') && a.getAttribute('data-u') === b.getAttribute('data-u');
  [...a.attributes].forEach(at => { if (!b.hasAttribute(at.name)) a.removeAttribute(at.name); });
  [...b.attributes].forEach(at => { if (a.getAttribute(at.name) !== at.value) a.setAttribute(at.name, at.value); });
  if (field && !keep) a.value = b.value;                 // what is being typed stays unless the room's own figure, or its unit, changed
  const ac = [...a.childNodes], bc = [...b.childNodes];
  for (let i = 0; i < bc.length; i++) { if (ac[i]) patch(ac[i], bc[i]); else a.append(bc[i]); }
  for (let i = bc.length; i < ac.length; i++) ac[i].remove();
}
function render(host, build) { const fresh = host.cloneNode(false); build(fresh); patch(host, fresh); }

// ---------- side panels ----------

// The top bar: when the room's or the design's name does not fit, the word "Roomprint"
// gives way to it (the mark stays).
function fitBar() {
  const bar = document.querySelector('header'), names = [...bar.querySelectorAll('.bar-l .pk-tx')];
  bar.classList.remove('tight');
  if (names.some(t => t.scrollWidth > t.clientWidth + 1)) bar.classList.add('tight');
}
document.querySelectorAll('header .bar-l .pk-tx').forEach(t => new MutationObserver(fitBar).observe(t, { childList: true, characterData: true, subtree: true }));
window.addEventListener('resize', fitBar);

function renderPanels() {
  if (!state.room) return;
  renderFacts(); renderThings(); renderInspector(); renderChanges();
  if (!$('sizesDlg').hidden) drawSizes();
}

// The headline numbers: floor area, ceiling with its plus-or-minus, and the counts.
function renderFacts() {
  const room = state.room, s = core.summary(room), f = facts(), a = f.m.accuracy;
  const big = (host, text, unit, rough) => render(host, h => { if (rough) h.append(approx()); h.append(text); if (unit) h.append(el('small', null, unit)); });
  if (feet()) big($('fArea'), Math.round(s.floorArea * 10.7639).toLocaleString('en-US'), 'sq ft', true); else big($('fArea'), f1(s.floorArea), 'm²', true);
  const c = (f.byId.get('ceiling') || { dims: [] }).dims[0];
  if (!c) big($('fCeil'), '–'); else if (feet()) big($('fCeil'), sizeText(c), '', !exact(c)); else big($('fCeil'), f2(c.m), 'm', !exact(c));
  render($('fCeilSure'), h => { const chip = c && chipFor(c); if (chip) h.append(chip); });
  render($('facts'), h => [['Walls', s.walls], ['Doors', s.doors + s.openings], ['Windows', s.windows], ['Photos', s.photos]].forEach(([k, v]) => { const d = el('div'); d.append(el('b', null, String(v)), el('span', null, k)); h.append(d); }));
  render($('fSize'), h => { h.append(el('span', null, 'Overall ' + pairText(s.width, s.depth))); if (room.capturedAt) h.append(el('span', null, 'Scanned ' + new Date(core.dayOf(room.capturedAt) + 'T12:00').toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }))); });
  const backed = a.checked + a.lidar + a.agrees;
  $('sizesHint').textContent = backed + ' of ' + (backed + a.differs + a.rough) + ' sizes backed';
}

// The list: furniture room by room, then doors and windows, then walls.
function listGroups() {
  const m = facts().m, out = [], rooms = m.groups.find(g => g.title === 'Rooms');
  if (rooms) { const rows = rooms.rows.filter(r => r.id !== 'ceiling'); if (rows.length > 1) out.push({ title: 'Rooms', rows, kind: 'room' }); }
  m.groups.filter(g => /^Furniture/.test(g.title) && g.rows.length).forEach(g => out.push({ title: g.title === 'Furniture' ? 'Furniture' : capital(g.title.replace(/^Furniture: /, '')), rows: g.rows, kind: 'thing' }));
  [['Doors and windows', 'opening'], ['Walls', 'wall']].forEach(([t, kind]) => { const g = m.groups.find(q => q.title === t); if (g && g.rows.length) out.push({ title: t, rows: g.rows, kind }); });
  return out;
}
function rowDims(r, kind) {
  const d = r.dims;
  if (kind === 'room') return areaText(r.area);
  if (kind === 'thing') return feet() ? sizeText(d[0]) + ' × ' + sizeText(d[1]) : f2(d[0].m) + ' × ' + f2(d[1].m) + ' m';      // a size that is known well reads to the half inch, here as in Measurements
  return sizeText(d[0]);
}
function renderThings() {
  const room = state.room, q = state.find.trim().toLowerCase();
  $('count').textContent = String(room.objects.length);
  render($('things'), h => {
    listGroups().forEach(g => {
      const rows = q ? g.rows.filter(r => (r.name + ' ' + r.id).toLowerCase().includes(q)) : g.rows;
      if (!rows.length) return;
      const open = !!q || !state.shut[g.title];
      const head = el('button', { className: 'grp', type: 'button', 'aria-expanded': open ? 'true' : 'false', 'data-g': g.title });
      head.append(ic('chevR', 14), el('span', { className: 't' }, g.title), el('span', { className: 'n' }, String(rows.length)));
      h.append(head);
      if (open) rows.forEach(r => {
        const b = el('button', { className: 'thing' + (r.id === state.selected ? ' on' : '') + (r.id === state.hover ? ' hov' : ''), type: 'button', 'data-id': r.id });
        const sw = el('span', { className: 'swatch' + (g.kind === 'wall' ? ' line' : g.kind === 'opening' ? ' gap' : g.kind === 'room' ? ' room' : '') });
        if (g.kind === 'thing') { const o = core.find(room, r.id); sw.style.background = o.color || state.colors[o.id] || (ownColour(o) ? '#3a4046' : colourOf(o)); }
        b.append(sw, el('span', { className: 'nm' }, r.name));
        if (r.added) b.append(el('span', { className: 'tag-new' }, 'new'));
        b.append(el('span', { className: 'dm' }, rowDims(r, g.kind)));
        h.append(b);
      });
    });
    if (!h.firstChild) h.append(el('div', { className: 'none' }, q ? 'Nothing called “' + state.find.trim() + '”.' : 'Nothing in this room yet. Press + to add furniture.'));
  });
}
const thingsEl = $('things');
thingsEl.addEventListener('click', ev => {
  const g = ev.target.closest('.grp'), t = ev.target.closest('.thing');
  if (g) { state.shut[g.dataset.g] = g.getAttribute('aria-expanded') === 'true'; renderThings(); } else if (t) select(t.dataset.id);
});
thingsEl.addEventListener('dblclick', ev => { const t = ev.target.closest('.thing'); if (t) focusOn(t.dataset.id); });
thingsEl.addEventListener('pointerover', ev => { const t = ev.target.closest('.thing'); setHover(t ? t.dataset.id : null); });
thingsEl.addEventListener('pointerleave', () => setHover(null));
$('find').addEventListener('input', () => { state.find = $('find').value; renderThings(); });
$('findClear').addEventListener('click', () => { $('find').value = ''; state.find = ''; renderThings(); $('find').focus(); });

// ---------- the inspector ----------

// A length the way it stands in a box that can be typed in: to the millimetre when it is
// not a whole centimetre, to the half inch in feet and inches.
function fieldText(m) {
  if (feet()) return (m < -0.0005 ? '-' : '') + core.feet(Math.abs(m), true);
  return (Math.abs(m * 100 - Math.round(m * 100)) > 1e-6 ? m.toFixed(3) : m.toFixed(2)) + ' m';
}
const lengthBox = (f, m, label) => { const t = fieldText(m); return el('input', { type: 'text', className: 'field', value: t, autocomplete: 'off', 'aria-label': label, 'data-f': f, 'data-v': t }); };
// A size stands in its box as sure as it is, as it does everywhere else: to the centimetre when
// it is the scanner's estimate or carries a ±, to the millimetre once a tape or a design set it.
const sizeInBox = (m, d) => (d && d.sure !== 'tape' && d.sure !== 'design' ? Math.round(m * 100) / 100 : m);
const well = (f, value, label) => { const v = /^#[0-9a-f]{6}$/i.test(value || '') ? value.toLowerCase() : '#cccccc'; return el('input', { type: 'color', className: 'well', value: v, 'aria-label': label, 'data-f': f, 'data-v': v }); };
// One labelled box or read-out, with the "≈" of a rough size before it and its chip under it.
// The pieces are always there, shown or not, so the box keeps its place while typing.
function fld(label, body, d, own) {
  const l = el('label', { className: 'fld' }), box = el('span', { className: 'box' }), slot = el('span', { className: 'slot' });
  const pre = el('span', { className: 'pre' }, '≈'); pre.hidden = !d || exact(d);
  box.append(pre, body); l.append(el('span', { className: 'k' }, label), box, slot);
  const chip = d && chipFor(d);
  // a taped size that differs from the size the model uses says what the tape read
  if (chip) { if (d.sure === 'tape' && own != null && Math.abs(d.m - own) > 0.0005) chip.textContent = 'tape ' + len(d.m, true); slot.append(chip); }
  return l;
}
const readout = (label, d) => fld(label, el('span', { className: 'val' }, sizeText(d)), d);
function insHead(h, name, id, more, colour) {
  const head = el('div', { className: 'ins-head' }), text = el('div'), sub = el('div', { className: 'ins-sub' });
  sub.append(el('code', null, id), more ? ' · ' + more : '');
  text.append(el('div', { className: 'ins-name' }, name), sub);
  if (colour) head.append(colour); head.append(text); h.append(head);
}
const actBtn = (act, icon, tip, key, more) => { const b = el('button', { className: 'ib' + (more ? ' ' + more : ''), type: 'button', 'data-act': act, 'aria-label': tip, 'data-tip': tip, 'data-key': key }); b.append(ic(icon)); return b; };
function notes(h, id, unsure) {
  const list = state.warnings.filter(w => w.id === id || w.other === id).map(told);
  if (unsure) list.unshift('The scanner was unsure about this one. Check it against the photos.');
  list.forEach(t => { const n = el('div', { className: 'ins-warn' }); n.append(ic('alert', 16), el('span', null, t)); h.append(n); });
}
function renderInspector() {
  const room = state.room; if (!room) return;
  render($('inspector'), h => {
    const id = state.selected, o = id ? core.find(room, id) : null, r = id ? facts().byId.get(id) : null, dim = k => (r ? r.dims.find(d => d.key === k) : null);
    if (o && o.size) {
      insHead(h, r ? r.name : o.id, o.id, o.added ? 'added in this design' : o.resized ? 'resized in this design' : o.confidence ? 'scanner confidence ' + o.confidence : '', well('color', colourOf(o), 'Colour'));
      h.append(el('div', { className: 'lbl' }, 'Size'));
      const sz = el('div', { className: 'cols c3' });
      [['Width', 0, 'width'], ['Depth', 2, 'depth'], ['Height', 1, 'height']].forEach(([label, i, key]) => sz.append(fld(label, lengthBox('size:' + i, sizeInBox(o.size[i], dim(key)), label), dim(key), o.size[i])));
      h.append(sz, el('div', { className: 'lbl' }, 'Position'));
      const pos = el('div', { className: 'cols c2' }), yaw = String(r2(o.yaw)) + '°', at = live && live.id === o.id ? [live.x, live.z] : [o.center[0], o.center[2]];      // where it is, or where it is being dragged to
      pos.append(fld('X, to the right', lengthBox('x', at[0], 'X, to the right')), fld('Z, down the plan', lengthBox('z', at[1], 'Z, down the plan')),
        fld('Turned', el('input', { type: 'text', className: 'field', value: yaw, autocomplete: 'off', 'aria-label': 'Turned, in degrees', 'data-f': 'yaw', 'data-v': yaw })),
        fld('Off the floor', lengthBox('lift', Math.max(0, o.center[1] - o.size[1] / 2), 'Height of the underside off the floor')));
      h.append(pos);
      const g = wallGaps(core, room, boxOf(core.rectCorners(at[0], at[1], o.size[0], o.size[2], o.yaw))), gp = el('div', { className: 'gaps' });
      [['left', '←', 'Left edge to '], ['right', '→', 'Right edge to '], ['top', '↑', 'Top edge to '], ['bottom', '↓', 'Bottom edge to ']].forEach(([side, arrow, words]) => {
        const w = g[side], s = el('span', { className: w && w.gap < -0.0015 ? 'bad' : '', 'data-tip': w ? words + nameOf(w.wall).toLowerCase() : 'No wall on this side' });
        s.append(el('i', null, arrow), el('b', null, !w ? '–' : Math.abs(w.gap) < 0.0015 ? 'flush' : len(w.gap))); gp.append(s);
      });
      h.append(el('div', { className: 'lbl' }, 'Gaps to the walls'), gp);
      const acts = el('div', { className: 'ins-acts' });
      acts.append(actBtn('turnL', 'turnL', 'Turn 15° to the left', 'R'), actBtn('turnR', 'turnR', 'Turn 15° to the right', '⇧ R'), actBtn('dup', 'copy', 'Duplicate', 'D'), actBtn('focus', 'target', 'Go to it', '↩'),
        el('span', { className: 'sp' }), actBtn('remove', 'trash', 'Remove', '⌫', 'danger'));
      h.append(acts); notes(h, o.id, r && r.unsure);
    } else if (o && (room.walls.indexOf(o) >= 0 || room.openings.indexOf(o) >= 0)) {
      const wall = room.walls.indexOf(o) >= 0;
      insHead(h, r ? r.name : o.id, o.id, r && r.detail, wall ? well('color', o.color || state.colors[o.id] || '#eceae4', 'Colour') : null);
      const cols = el('div', { className: 'cols c3' });
      (r ? r.dims : []).forEach(d => cols.append(readout(capital(d.key), d)));
      if (!wall && o.kind === 'window') cols.append(fld('Sill', el('span', { className: 'val' }, len(o.center[1] - o.height / 2))));
      h.append(el('div', { className: 'lbl' }, 'Size'), cols);
      h.append(el('p', { className: 'ins-note' }, wall ? 'Walls stay where they are in this version; their colour can change.' : 'Doors and windows stay where they are in this version.'));
      const acts = el('div', { className: 'ins-acts' }); acts.append(actBtn('focus', 'target', 'Go to it', '↩')); h.append(acts);
      notes(h, o.id, r && r.unsure);
    } else if (r) {                                       // a room of the home, or the ceiling
      insHead(h, r.name, r.id, r.area ? areaText(r.area) : '');
      const cols = el('div', { className: 'cols c3' });
      r.dims.forEach(d => cols.append(readout(capital(d.key), d)));
      h.append(el('div', { className: 'lbl' }, 'Size'), cols);
      const d = r.dims[0], more = r.id === 'ceiling' ? r.detail + (d.range ? '. Lowest ' + len(d.range[0]) + ', highest ' + len(d.range[1]) : '') + '.' : r.uneven ? 'Not a plain rectangle, so these are its longest and widest.' : '';
      if (more) h.append(el('p', { className: 'ins-note' }, more));
      if (r.id !== 'ceiling') { const acts = el('div', { className: 'ins-acts' }); acts.append(actBtn('focus', 'target', 'Go to it', '↩')); h.append(acts); }
    } else {
      h.append(el('p', { className: 'hint' }, 'Click a thing or a wall in the room, or pick one from the list. Double-click goes to it.'));
      const row = el('div', { className: 'row2' }); row.append(el('span', null, 'Floor colour'), well('floor', room.floor.color || state.colors.floor || '#d9cdb8', 'Floor colour')); h.append(row);
    }
  });
}
function curThing() { const o = state.selected && state.room ? core.find(state.room, state.selected) : null; return o && o.size ? o : null; }
// A typed length put to use. Says whether it changed anything.
function setLength(o, f, m) {
  m = r3(m);
  if (f === 'x' || f === 'z') { const to = [o.center[0], o.center[2]], k = f === 'x' ? 0 : 1; if (Math.abs(to[k] - m) < 0.0005) return 'same'; to[k] = m; pushEdit({ op: 'move', id: o.id, to }); return 'done'; }
  if (f === 'lift') { if (m < 0) return 'bad'; if (Math.abs(o.center[1] - o.size[1] / 2 - m) < 0.0005) return 'same'; pushEdit({ op: 'move', id: o.id, elevation: m }); return 'done'; }
  const k = +f.slice(5); if (!(m >= 0.01 && m < 100)) return 'bad';
  if (Math.abs(o.size[k] - m) < 0.0005) return 'same';
  const size = o.size.slice(); size[k] = m; pushEdit({ op: 'resize', id: o.id, size }); return 'done';
}
function typed(i) {
  const f = i.dataset.f, text = i.value.trim(), o = curThing();
  if (!o || text === i.dataset.v) return;
  let did;
  if (f === 'yaw') {
    const v = parseFloat(text.replace(',', '.').replace('\u2212', '-'));
    did = !isFinite(v) ? 'bad' : Math.abs(v - o.yaw) < 1e-9 ? 'same' : 'done';
    if (did === 'done') pushEdit({ op: 'rotate', id: o.id, yaw: v });
  } else { const m = parseLength(text, feet() ? 'in' : 'm'); did = m === null || !isFinite(m) ? 'bad' : setLength(o, f, m); }
  if (did === 'bad') i.classList.add('wrong'); else if (did === 'same') i.value = i.dataset.v;
}
// The arrow keys in a box: a centimetre (or half an inch) at a time, ten with Shift.
function stepField(i, dir, big) {
  const o = curThing(), f = i.dataset.f; if (!o) return;
  if (f === 'yaw') { pushEdit({ op: 'rotate', id: o.id, yaw: o.yaw + dir * (big ? 15 : 1) }); return; }
  const grid = feet() ? 0.0127 : 0.01, now = f === 'x' ? o.center[0] : f === 'z' ? o.center[2] : f === 'lift' ? o.center[1] - o.size[1] / 2 : o.size[+f.slice(5)];
  setLength(o, f, Math.round((now + dir * grid * (big ? 10 : 1)) / grid) * grid);
}
function turn(by) { const o = curThing(); if (o) pushEdit({ op: 'rotate', id: o.id, yaw: o.yaw + by }); }
function duplicate() {
  const o = curThing(); if (!o) return;
  const b = boxOf(core.footprint(o)), at = freeSpot(o.center[0] + 0.3, o.center[2] + 0.3, b.x1 - b.x0, b.z1 - b.z0);
  const e = { op: 'add', kind: o.kind, label: o.label || o.kind, size: o.size.slice(), at, yaw: o.yaw, elevation: Math.max(0, r3(o.center[1] - o.size[1] / 2)) };
  if (o.color) e.color = o.color;
  const name = nameOf(o.id);
  state.edits.push(e); recompute(); select(state.room.objects[state.room.objects.length - 1].id);
  toast('Duplicated ' + name.toLowerCase());
}
function removeSelected() {
  const o = curThing(); if (!o) return;
  const e = { op: 'remove', id: o.id }, name = nameOf(o.id);
  pushEdit(e);
  toast('Removed ' + name.toLowerCase(), { action: { label: 'Undo', run() { const i = state.edits.indexOf(e); if (i >= 0) { state.edits.splice(i, 1); recompute(); select(o.id); } } } });
}
function act(name) {
  if (name === 'turnL') turn(15); else if (name === 'turnR') turn(-15); else if (name === 'dup') duplicate();
  else if (name === 'remove') removeSelected(); else if (name === 'focus' && state.selected) focusOn(state.selected);
}
const insEl = $('inspector');
insEl.addEventListener('click', ev => { const b = ev.target.closest('[data-act]'); if (b) act(b.dataset.act); });
insEl.addEventListener('input', ev => {
  const i = ev.target;
  if (i.type === 'color') pushEdit({ op: 'set', id: i.dataset.f === 'floor' ? 'floor' : state.selected, color: i.value }); else i.classList.remove('wrong');
});
insEl.addEventListener('change', ev => { if (ev.target.matches('input[type=text][data-f]')) typed(ev.target); });
insEl.addEventListener('focusin', ev => { if (ev.target.matches('input[type=text]')) ev.target.select(); });
insEl.addEventListener('keydown', ev => {
  const i = ev.target; if (!i.matches('input[type=text][data-f]')) return;
  if (ev.key === 'Enter') { typed(i); i.select(); }
  else if (ev.key === 'Escape') { ev.stopPropagation(); i.value = i.dataset.v; i.classList.remove('wrong'); i.blur(); }
  else if (ev.key === 'ArrowUp' || ev.key === 'ArrowDown') { ev.preventDefault(); stepField(i, ev.key === 'ArrowUp' ? 1 : -1, ev.shiftKey); }
});

// ---------- warnings and the list of changes ----------

// What a change did, or what a warning warns of, in the core's plain words and the chosen units.
const told = l => (l.ok === false ? 'Not done: ' + (feet() ? l.sayFt : l.say).replace(/^[A-Z]/, c => c.toLowerCase()) : feet() ? l.sayFt : l.say);
function renderChanges() {
  render($('warns'), h => state.warnings.forEach(w => { const li = el('li', { 'data-go': w.id }); li.append(ic('alert', 16), el('span', null, told(w))); h.append(li); }));
  render($('changes'), h => {
    if (!state.log.length) h.append(el('li', { className: 'quiet' }, 'None. This is the room as scanned.'));
    state.log.forEach((l, i) => { const li = el('li', { className: l.ok ? '' : 'bad' }); li.append(el('span', { className: 'i' }, String(i + 1)), el('span', null, told(l))); h.append(li); });
  });
  $('undo').disabled = $('reset').disabled = !state.edits.length;
  $('save').disabled = !state.edits.length || state.saved;
  $('compare').disabled = !state.edits.length;
  designText();
}
$('warns').addEventListener('click', ev => { const li = ev.target.closest('[data-go]'); if (li && exists(li.dataset.go)) select(li.dataset.go); });

// ---------- measurements ----------

// Every size in the room with how it is known, in a sheet that takes the inspector's place.
// The same kinds, by the same names, as on the phone. A thing is shown when any of its sizes is of that kind.
const FILTERS = {
  all: () => true,
  backed: r => r.dims.some(d => !d.shared && (d.sure === 'lidar' || d.sure === 'agrees')),
  check: r => r.dims.some(d => d.sure === 'differs'),
  tape: r => r.dims.some(d => d.sure === 'tape'),
  rough: r => r.dims.some(d => d.sure === 'scan')
};
function openSizes() {
  const d = $('sizesDlg'); if (!state.room || !d.hidden) return;
  tapeRow(null); sizesSay('', true); d.hidden = false; $('app').classList.add('sizes'); $('right').inert = false; press('sizes', true);
  drawSizes(); markSelected(true);
}
function closeSizes() {
  const d = $('sizesDlg'); if (d.hidden) return;
  d.hidden = true; $('app').classList.remove('sizes'); $('right').inert = !panelOpen('right'); press('sizes', false);
}
function sizesSay(text, good) { const s = $('sizesSaid'); s.textContent = text; s.className = 'said ' + (good ? 'good' : 'bad'); }
// ----- sizes typed in from a tape -----
// The boxes take what the phone's take and show what the phone's show: the core reads the
// text (centimetres; or inches, or feet and inches) and writes a saved size the way it
// would be typed. Which of the two it is follows the units switch, as it does on the phone.

// Opens one row's boxes, or none. What was typed in another row's boxes is let go.
function tapeRow(id) { sizes.open = id; sizes.typed = {}; sizes.ask = {}; sizes.wrong = {}; sizes.done = {}; }
function forget(key) { delete sizes.typed[key]; delete sizes.ask[key]; delete sizes.wrong[key]; delete sizes.done[key]; }
const dimOf = (id, key) => { const r = state.room && facts().byId.get(id); return (r && r.dims.find(d => d.key === key)) || null; };
const tapeBox = key => $('sizesList').querySelector('input[data-tape-key="' + key + '"]');
// What to do with the text in a box: nothing, take the tape size back, say it is not a
// size, ask about it (it is far from the app's own figure), or save it. `sure` is true
// when the person pressed Enter or the question's own button: that answers the question.
function judge(d, text, sure) {
  text = text.trim();
  if (!text) return { act: d.tape != null ? 'back' : 'none' };
  if (d.tape != null && text === core.tapeText(d.tape, state.units)) return { act: 'none' };      // untouched: left exactly as it was, not rounded again
  const m = core.tapeParse(text, state.units);
  if (m === null || !(m < 100)) return { act: 'wrong' };
  if (d.tape != null && Math.abs(m - d.tape) < 1e-9) return { act: 'none' };                      // the same size, typed another way
  return { act: core.tapeDoubt(m, ownOf(d)) && !(sure && sizes.ask[d.key] === m) ? 'ask' : 'save', m };
}
function commitTape(id, key, text, sure) {
  const d = dimOf(id, key); if (!d || sizes.open !== id) return 'none';
  const v = judge(d, text, sure);
  if (v.act === 'none') { forget(key); drawSizes(); const i = tapeBox(key); if (i) i.value = i.dataset.v; return v.act; }
  sizes.done[key] = text.trim();
  if (v.act === 'wrong') { sizes.typed[key] = text; sizes.wrong[key] = true; sizesSay('', true); drawSizes(); }
  else if (v.act === 'ask') { sizes.typed[key] = text; sizes.ask[key] = v.m; delete sizes.wrong[key]; sizesSay('', true); drawSizes(); }
  else putTape(id, key, v.act === 'back' ? null : v.m, text.trim());
  return v.act;
}
// Tape sizes go to the server one at a time, in the order they were typed.
let tapeLine = Promise.resolve();
function putTape(id, key, m, text) { const scan = state.scan; tapeLine = tapeLine.then(() => sendTape(scan, id, key, m, text)); }
async function sendTape(scan, id, key, m, text) {
  const failed = why => { if (state.scan !== scan) return; delete sizes.done[key]; sizesSay('Could not save: ' + why, false); toast('The tape size was not saved', { kind: 'bad' }); };
  let r, j;
  try {
    r = await fetch('/api/scans/' + scan.id + '/tape', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id, key, m }) });
    j = await r.json();
  } catch (e) { failed(e.message); return; }
  if (!r.ok) { failed(j.error || 'the server answered ' + r.status); return; }
  if (state.scan !== scan) return;
  state.tape = j;
  if (sizes.open === id && (sizes.typed[key] === undefined || sizes.typed[key].trim() === text)) forget(key);      // unless something newer is being typed there
  sizesSay(m === null ? 'Taken back.' : 'Saved.', true); toast(m === null ? 'Tape size taken back' : 'Tape size saved');
  renderPanels(); touch();
}
function sizeRow(r) {
  const open = sizes.open === r.id, row = el('div', { className: 'sz' + (r.id === state.selected ? ' on' : ''), 'data-id': r.id });
  const name = el('div', { className: 'sz-name' }); name.append(el('b', null, r.name));
  const plain = r.uneven ? ' · not a plain rectangle, so these are its longest and widest' : '';
  const more = [r.area ? areaText(r.area) + plain : r.detail, r.added ? 'added in this design' : r.fixed ? 'resized in this design' : ''].filter(Boolean).join(' · ');
  if (more) name.append(el('span', { className: 'sz-sub' }, more));
  if (r.unsure) name.append(el('span', { className: 'sz-sub un' }, 'The scanner was unsure about this one'));
  const dims = el('div', { className: 'sz-dims' });
  r.dims.forEach(d => {
    const c = el('div', { className: 'sz-dim', 'data-key': d.key, 'data-sure': d.sure }), v = el('span', { className: 'v' });
    if (!exact(d)) v.append(approx());
    v.append(sizeText(d)); c.append(el('span', { className: 'k' }, d.key), v);
    const chip = chipFor(d); if (chip) c.append(chip);
    dims.append(c);
  });
  row.append(name, dims);
  if (r.fixed) row.append(el('span', { className: 'sz-no' }));
  else {
    const b = el('button', { className: 'ib', type: 'button', 'data-tape': r.id, 'aria-expanded': open ? 'true' : 'false', 'aria-label': 'Sizes of ' + r.name + ' measured by hand', 'data-tip': 'Type what the tape says', 'data-tip-at': 'left' });
    b.append(ic('tape')); row.append(b);
  }
  if (open) {
    const t = el('div', { className: 'sz-edit' + (feet() ? ' ft' : '') }), says = [];
    r.dims.forEach(d => {
      const base = d.tape != null ? core.tapeText(d.tape, state.units) : '', text = d.key in sizes.typed ? sizes.typed[d.key] : base;
      const wrong = !!sizes.wrong[d.key], asked = !wrong && sizes.ask[d.key] != null && core.tapeParse(text, state.units) === sizes.ask[d.key];
      const l = el('label'), box = el('span', { className: 'tbox' });
      const i = el('input', { type: 'text', className: 'field' + (wrong ? ' wrong' : asked ? ' ask' : ''), inputMode: feet() ? 'text' : 'decimal', autocomplete: 'off', value: text,
        'aria-label': r.name + ' ' + d.key + ' by tape, in ' + (feet() ? 'inches, or feet and inches' : 'centimetres'), 'data-tape-key': d.key, 'data-v': base, 'data-u': state.units });
      i.setAttribute('spellcheck', 'false');
      const unit = el('span', { className: 'unit' }, feet() ? 'in' : 'cm'); unit.hidden = feet() && text.includes("'");      // with a feet mark in it the number says its own units
      box.append(i, unit);
      l.append(el('span', null, capital(d.key) + ' by tape'), box, el('small', null, 'The app says ' + ownShown(d)));
      t.append(l);
      if (wrong) says.push({ key: d.key, bad: true, text: 'The ' + d.key + ' is not a size. ' + (feet() ? 'Type inches, like 81.5 or 81⅞, or feet and inches, like 6\' 9⅞.' : 'Type centimetres, like 208 or 207.5.') });
      else if (asked) says.push({ key: d.key, text: 'The app says the ' + d.key + ' is ' + ownShown(d) + ', and ' + typedShown(text) + ' is far from that. If the tape is right, press Enter again.' });
    });
    says.forEach(q => {
      const line = el('div', { className: 'sz-ask' + (q.bad ? ' bad' : ''), role: 'alert', 'data-about': q.key });
      line.append(ic(q.bad ? 'alert' : 'help', 16), el('span', null, q.text));
      if (!q.bad) line.append(el('button', { className: 'btn small', type: 'button', 'data-yes': q.key }, 'Save it anyway'));
      t.append(line);
    });
    t.append(el('span', { className: 'hint' }, (feet() && !says.some(q => q.bad) ? 'Inches alone, like 81⅞ or 81 7/8, or feet and inches, like 6\' 9⅞. ' : '') + 'Enter saves. Empty a box to take a tape size back.'));
    row.append(t);
  }
  const known = r.dims.filter(d => d.tape != null);
  if (known.length) row.append(el('div', { className: 'sz-known' }, known.map(d => capital(d.key) + ' by tape ' + tapeShown(d.tape) + ': the app ' + offWords(d.off)).join('. ') + '.'));
  return row;
}
function drawSizes() {
  const m = facts().m, a = m.accuracy, q = sizes.q.trim().toLowerCase(), pass = FILTERS[sizes.filter] || FILTERS.all;
  // A bar that shows how many sizes are known how well, and what its colours stand for.
  render($('sizesTally'), h => {
    const bar = el('div', { className: 'bar', 'aria-hidden': 'true' }), legend = el('div', { className: 'legend' });
    [[a.checked, 'tape', 'by tape'], [a.lidar + a.agrees, 'good', 'measured'], [a.differs, 'warn', 'to check'], [a.rough, 'rough', 'estimates']].forEach(([n, dot, words]) => {
      const part = el('i', { className: dot + '-c' }), d = el('div', { 'data-n': dot }); part.style.flex = n + ' 0 0'; part.hidden = !n; bar.append(part);
      d.append(el('i', { className: 'dot ' + dot + '-c' }), el('b', null, String(n)), el('span', null, words)); d.hidden = !n; legend.append(d);
    });
    h.append(bar, legend);
  });
  $('sizesNote').textContent = (feet() && a.messageFt) || a.message;
  // The chips count sizes, as the tally above them does, and a kind this room has none of is not offered.
  const kinds = { backed: a.lidar + a.agrees, check: a.differs, tape: a.checked, rough: a.rough };
  document.querySelectorAll('#sizesFilter .fchip').forEach(b => {
    const f = b.dataset.f, on = f === sizes.filter, n = b.querySelector('.n');
    b.setAttribute('aria-pressed', on ? 'true' : 'false');
    if (n) n.textContent = String(kinds[f]);
    b.hidden = f !== 'all' && !kinds[f] && !on;
  });
  $('tapeIn').textContent = feet() ? 'in inches, or in feet and inches' : 'in centimetres';
  drawing = true;
  try { render($('sizesList'), h => {
    m.groups.forEach(g => {
      const rows = g.rows.filter(r => pass(r) && (!q || (r.name + ' ' + r.id).toLowerCase().includes(q)));
      if (!rows.length) return;
      const head = el('div', { className: 'sz-head' }); head.append(el('h3', null, g.title));
      if (g.note) head.append(el('div', { className: 'hint' }, g.note));
      const card = el('div', { className: 'sz-card' }); rows.forEach(r => card.append(sizeRow(r))); h.append(head, card);
    });
    if (!h.firstChild) h.append(el('div', { className: 'none' }, q ? 'Nothing called “' + sizes.q.trim() + '” here.' : 'No sizes of this kind.'));
  }); } finally { drawing = false; }
}
let drawing = false;       // the list is being redrawn: a box that loses its place in it is not asking to be saved
const listEl = $('sizesList');
listEl.addEventListener('click', ev => {
  const row = ev.target.closest('.sz'); if (!row) return;
  const id = row.dataset.id, yes = ev.target.closest('[data-yes]');
  if (yes) { const i = tapeBox(yes.dataset.yes); if (i) commitTape(id, yes.dataset.yes, i.value, true); }
  else if (ev.target.closest('[data-tape]')) {
    tapeRow(sizes.open === id ? null : id);
    if (state.selected !== id && exists(id)) select(id);
    drawSizes();
    const first = sizes.open && rowIn(listEl, id).querySelector('input'); if (first) first.focus();
  } else if (!ev.target.closest('.sz-edit') && exists(id)) { select(id); focusOn(id); }
});
// What is typed is kept as it is typed, so a redraw of the list (or a change of units) has it.
listEl.addEventListener('input', ev => {
  const i = ev.target; if (!i.dataset || !i.dataset.tapeKey) return;
  sizes.typed[i.dataset.tapeKey] = i.value; delete sizes.wrong[i.dataset.tapeKey]; delete sizes.done[i.dataset.tapeKey];
  drawSizes();
});
// Leaving a box saves it (or asks). Enter does too, and goes on to the next box.
listEl.addEventListener('focusout', ev => {
  const i = ev.target; if (drawing || !i.dataset || !i.dataset.tapeKey || !i.isConnected) return;
  const row = i.closest('.sz'), key = i.dataset.tapeKey;
  if (!row || sizes.open !== row.dataset.id) return;
  if (sizes.done[key] === i.value.trim() || (!(key in sizes.typed) && i.value === i.dataset.v)) return;      // dealt with already, or never touched
  commitTape(row.dataset.id, key, i.value, false);
});
listEl.addEventListener('keydown', ev => {
  const i = ev.target; if (!i.dataset || !i.dataset.tapeKey) return;
  const key = i.dataset.tapeKey;
  if (ev.key === 'Enter') {
    ev.preventDefault();
    const did = commitTape(i.closest('.sz').dataset.id, key, i.value, true), all = [...listEl.querySelectorAll('.sz-edit input')], me = tapeBox(key) || i;
    if (did === 'ask' || did === 'wrong') { me.focus(); me.select(); return; }      // it stays where the question is
    const next = all[all.indexOf(me) + 1]; if (next) next.focus(); else me.blur();
  } else if (ev.key === 'Escape') { ev.stopPropagation(); forget(key); i.value = i.dataset.v; drawSizes(); i.blur(); }
});
$('sizes').addEventListener('click', () => ($('sizesDlg').hidden ? openSizes() : closeSizes()));
$('sizesClose').addEventListener('click', closeSizes);
$('sizesFind').addEventListener('input', () => { sizes.q = $('sizesFind').value; drawSizes(); });
$('sizesFindClear').addEventListener('click', () => { $('sizesFind').value = ''; sizes.q = ''; drawSizes(); $('sizesFind').focus(); });
$('sizesFilter').addEventListener('click', ev => { const b = ev.target.closest('.fchip'); if (b) { sizes.filter = b.dataset.f; drawSizes(); } });
// Text onto the clipboard: the browser's own way, or, where it refuses that, by selecting
// the text in a box of its own and copying the selection.
async function copyText(text) {
  try { await navigator.clipboard.writeText(text); return true; } catch (e) { /* the older way, below */ }
  const was = document.activeElement, box = el('textarea', { className: 'offscreen', readOnly: true, 'aria-hidden': 'true', tabindex: '-1' });
  box.value = text; (document.querySelector('dialog[open]') || document.body).append(box); box.select();
  let ok = false;
  try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
  box.remove(); if (was && was.focus) was.focus();
  return ok;
}
$('sizesCopy').addEventListener('click', async () => {
  if (await copyText(core.measuresText(state.room, state.tape))) { sizesSay('Copied.', true); toast('Copied the list of sizes'); }
  else { sizesSay('The browser would not copy.', false); toast('The browser would not copy', { kind: 'bad' }); }
});
listEl.addEventListener('focusin', ev => { if (ev.target.dataset && ev.target.dataset.tapeKey) ev.target.select(); });

// The ruler: two clicks on the plan. It catches corners of walls and furniture nearby.
const rule = { on: false, pts: [], hover: null };
function setRuler(on) {
  rule.on = on; rule.pts = []; rule.hover = null; press('ruler', on); press('select', !on);
  if (on && state.view !== 'plan') setView('plan');
  say(on ? 'Click two points on the plan. The ruler catches nearby corners. Esc puts it away.' : '');
  pointerLook(); touch();
}
const ruleLength = () => Math.hypot(rule.pts[1][0] - rule.pts[0][0], rule.pts[1][1] - rule.pts[0][1]);
function ruleText() { const m = ruleLength(); return (feet() ? core.feet(m) + ' (' + f2(m) + ' m)' : f2(m) + ' m (' + core.feet(m) + ')') + '. Click again to start another.'; }
function rulePoint(ev) {
  setRay(ev); const p = floorPoint(); if (!p) return null;
  const r = stage.getBoundingClientRect(), mx = ev.clientX - r.left, my = ev.clientY - r.top;
  let best = [p.x, p.z], d = 12;
  [].concat(state.room.floor.outline, ...state.room.walls.map(core.wallEnds), ...state.room.objects.map(core.footprint)).forEach(c => { const s = toScreen(c), q = Math.hypot(s[0] - mx, s[1] - my); if (q < d) { d = q; best = c; } });
  return best;
}
function ruleClick(ev) {
  const p = rulePoint(ev); if (!p) return;
  if (rule.pts.length === 2) rule.pts = [];
  rule.pts.push(p);
  if (rule.pts.length === 2) say(ruleText());
  touch();
}

// ---------- what is drawn over the room ----------

// Outlines, dimension lines, gaps and guides are drawn as crisp lines over the picture, in
// the page's own colours, from the same room coordinates the picture is made from.
const FIGURE = '600 11px ' + FONT, TITLE = '600 13px ' + FONT, AREA = '400 11px ' + FONT, RULED = '600 13px ' + FONT;
let taken = [];           // boxes on the stage that have words in them already: the names on the plan keep clear of them
const took = (x, y, w, h) => { taken.push([x - w / 2, y - h / 2, x + w / 2, y + h / 2]); };
const pv = new THREE.Vector3();
function P(x, y, z) { pv.set(x, y, z).project(camera()); return pv.z > 1 || pv.z < -1 ? null : [(pv.x + 1) / 2 * stage.clientWidth, (1 - pv.y) / 2 * stage.clientHeight]; }
const toScreen = p => P(p[0], 0, p[1]) || [-9999, -9999];
const n1 = v => Math.round(v * 10) / 10;
const path = (pts, close) => (pts.some(p => !p) ? '' : 'M' + pts.map(p => n1(p[0]) + ' ' + n1(p[1])).join('L') + (close ? 'Z' : ''));
// A line across the plan stops short of the names it would run through, as on any drawing. The names are written only
// after the lines have been laid out, so a line stands in the picture as a mark until then.
let across = [];
const line = (a, b) => (a && b ? '\u0001' + (across.push([a, b]) - 1) + '\u0002' : '');
function broken([a, b], names) {
  const dx = b[0] - a[0], dy = b[1] - a[1], holes = [], at = t => [a[0] + dx * t, a[1] + dy * t]; let h = '', from = 0;
  names.forEach(w => {
    let t0 = 0, t1 = 1;
    for (const [p, q] of [[-dx, a[0] - w[0] + 3], [dx, w[2] + 3 - a[0]], [-dy, a[1] - w[1] + 1], [dy, w[3] + 1 - a[1]]]) { if (Math.abs(p) < 1e-9) { if (q < 0) return; } else if (p < 0) t0 = Math.max(t0, q / p); else t1 = Math.min(t1, q / p); }
    if (t0 < t1) holes.push([t0, t1]);
  });
  holes.sort((p, q) => p[0] - q[0]).forEach(o => { if (o[0] > from) h += path([at(from), at(o[0])]); from = Math.max(from, o[1]); });
  return from < 1 ? h + path([at(from), b]) : h;
}
// Metres to one pixel of the screen, at a place on the floor.
function mPerPx(x, z) {
  if (camera() === ortho) return (ortho.right - ortho.left) / ortho.zoom / stage.clientWidth;
  return 2 * persp.position.distanceTo(pv.set(x, 0, z)) * Math.tan(persp.fov * RAD / 2) / stage.clientHeight;
}

// The shape that stands for a thing, a wall, a door, a window, a room or the ceiling.
function shapeOf(id, room) {
  const o = core.find(room, id);
  if (o && o.size) return { kind: 'box', pts: core.footprint(o), y0: o.center[1] - o.size[1] / 2, y1: o.center[1] + o.size[1] / 2 };
  if (o && o.width && o.center) return { kind: 'quad', pts: core.wallEnds(o), y0: o.center[1] - o.height / 2, y1: o.center[1] + o.height / 2 };
  const s = facts().sp.list.find(q => q.id === id);
  if (s) return { kind: 'floor', pts: [[s.x0, s.z0], [s.x1, s.z0], [s.x1, s.z1], [s.x0, s.z1]], y0: 0, y1: 0 };
  if (id === 'ceiling') { const y = room.ceiling ? room.ceiling.height : core.summary(room).ceilingHeight || 0; return { kind: 'floor', pts: room.floor.outline, y0: y, y1: y }; }
  return null;
}
function outline(g, cls, flat) {
  if (!g) return '';
  const at = y => g.pts.map(p => P(p[0], y, p[1]));
  if (g.kind === 'quad' && flat) return '<path class="' + cls + ' flat" d="' + path(at(0)) + '"/>';
  if (g.kind === 'quad') { const a = at(g.y0), b = at(g.y1); return '<path class="' + cls + '" d="' + path([a[0], a[1], b[1], b[0]], true) + '"/>'; }
  if (flat || g.kind === 'floor') return '<path class="' + cls + '" d="' + path(at(flat ? 0 : g.y0), true) + '"/>';
  const a = at(g.y0), b = at(g.y1);
  return '<path class="' + cls + '" d="' + path(b, true) + '"/><path class="' + cls + ' thin" d="' + path(a, true) + a.map((p, i) => path([p, b[i]])).join('') + '"/>';
}

// Where each room's length and width are drawn, worked out once for a room: across it from side to side, a step
// away from the walls along its way where the room is wide enough for that.
function rowFor(sp, s, axis) {        // axis 0: the z of a line across; axis 1: the x of a line down
  const lo = axis ? s.x0 : s.z0, hi = axis ? s.x1 : s.z1, a0 = axis ? s.z0 : s.x0, a1 = axis ? s.z1 : s.x1;
  const inside = (u, v) => { const f = sp.at(axis ? [v, u] : [u, v], 0.01); return !!f && f.id === s.id; };
  const clear = v => { for (let u = a0 + 0.3; u < a1 - 0.08; u += 0.3) if (!inside(u, v)) return false; return true; };
  let through = null, some = null;
  for (let v = lo + 0.35; v < hi - 0.2; v += 0.1) {
    if (!inside(a0 + 0.08, v) || !inside(a1 - 0.08, v)) continue;
    if (some == null) some = v;
    if (!clear(v)) continue;
    if (through == null) through = v;
    if (clear(v - 0.28) && clear(v + 0.28)) return v;
  }
  return through != null ? through : some != null ? some : Math.min(lo + 0.35, (lo + hi) / 2);
}
function middleOf(sp, s) {
  const cx = (s.x0 + s.x1) / 2, cz = (s.z0 + s.z1) / 2, inside = (x, z) => { const f = sp.at([x, z], 0.01); return !!f && f.id === s.id; };
  if (inside(cx, cz)) return [cx, cz];
  let best = null;
  for (let x = s.x0 + 0.3; x < s.x1; x += 0.3) for (let z = s.z0 + 0.3; z < s.z1; z += 0.3) if (inside(x, z)) { const q = Math.hypot(x - cx, z - cz); if (!best || q < best[0]) best = [q, x, z]; }
  return best ? [best[1], best[2]] : [cx, cz];
}
function dimsOf() {
  const f = facts(); if (f.dims) return f.dims;
  const b = core.bounds(state.room), list = f.sp.list, out = { lines: [], names: [], boxes: [], zoom: null }, single = list.length === 1;
  list.forEach(s => {
    const row = f.byId.get(s.id); if (!row) return;
    const dx = row.dims[s.along === 'x' ? 0 : 1], dz = row.dims[s.along === 'x' ? 1 : 0];     // the length runs along s.along
    if (single) out.lines.push({ axis: 0, a: [s.x0, b.minZ], b: [s.x1, b.minZ], d: dx, of: s.id, out: -1 }, { axis: 1, a: [b.maxX, s.z0], b: [b.maxX, s.z1], d: dz, of: s.id, out: 1 });
    else {
      const z = rowFor(f.sp, s, 0), x = rowFor(f.sp, s, 1);
      out.lines.push({ axis: 0, a: [s.x0, z], b: [s.x1, z], d: dx, of: s.id, cross: x }, { axis: 1, a: [x, s.z0], b: [x, s.z1], d: dz, of: s.id, cross: z });
      // every place the name could go, nearest the middle of the room first
      const at = middleOf(f.sp, s), spots = [];
      for (let x = s.x0 + 0.125; x < s.x1; x += 0.25) for (let z = s.z0 + 0.125; z < s.z1; z += 0.25) { const q = f.sp.at([x, z], 0.01); if (q && q.id === s.id) spots.push([x, z, Math.hypot(x - at[0], z - at[1])]); }
      spots.sort((p, q) => p[2] - q[2]);
      out.names.push({ id: s.id, name: s.name, area: s.area, spots, far: Math.max(1.5, 0.35 * Math.max(s.x1 - s.x0, s.z1 - s.z0)) });
    }
  });
  out.boxes = state.room.objects.map(o => boxOf(core.footprint(o)));
  out.walls = state.room.walls.map(core.wallEnds);
  if (!single && list.length) out.lines.push({ axis: 0, a: [b.minX, b.minZ], b: [b.maxX, b.minZ], m: b.maxX - b.minX, out: -1 }, { axis: 1, a: [b.maxX, b.minZ], b: [b.maxX, b.maxZ], m: b.maxZ - b.minZ, out: 1 });
  return (f.dims = out);
}
// The words on a dimension line and the class that colours it, by how the size is known.
function dimLook(d) {
  const t = sizeText(d);
  return d.sure === 'tape' ? [t + ' tape', 'tape'] : d.sure === 'lidar' || d.sure === 'agrees' ? [t + ' ' + pmText(d.pm), 'ok']
    : d.sure === 'differs' ? ['≈ ' + t + ' · LiDAR ' + len(d.lidar), 'warn'] : d.sure === 'design' ? [t, ''] : ['≈ ' + t, ''];
}
function drawDim(L) {
  const a = toScreen(L.a), b = toScreen(L.b), k = L.axis, s = L.out || 0, off = s * 30;
  const p = [a[0] + (k ? off : 0), a[1] + (k ? 0 : off)], q = [b[0] + (k ? off : 0), b[1] + (k ? 0 : off)];
  const look = L.d ? dimLook(L.d) : ['≈ ' + len(L.m), ''], px = Math.abs(k ? q[1] - p[1] : q[0] - p[0]);
  const tw = wide(look[0], FIGURE) + 16;                         // the number sits on the line, in a capsule of paper
  if (tw + 8 > px) return '';                                    // no room for it: the line says nothing without it
  const hot = L.of && (L.of === state.selected || L.of === state.hover);
  let h = '<g class="dim ' + look[1] + (s ? ' out' : '') + (hot ? ' hot' : '') + '" data-of="' + esc(L.of || 'overall') + '" data-key="' + (L.d ? L.d.key : k ? 'depth' : 'width') + '">';
  if (s) [a, b].forEach(c => { h += '<path class="ext" d="' + (k ? 'M' + n1(c[0] + 10 * s) + ' ' + n1(c[1]) + 'H' + n1(c[0] + 37 * s) : 'M' + n1(c[0]) + ' ' + n1(c[1] + 10 * s) + 'V' + n1(c[1] + 37 * s)) + '"/>'; });
  const d = (s ? path([p, q]) : line(p, q)) + 'M' + n1(p[0] - 4) + ' ' + n1(p[1] + 4) + 'l8 -8M' + n1(q[0] - 4) + ' ' + n1(q[1] + 4) + 'l8 -8';
  h += (s ? '' : '<path class="under" d="' + d + '"/>') + '<path d="' + d + '"/>';          // over a photographed floor the line has a light edge
  let c = (p[k] + q[k]) / 2;
  if (L.cross != null) {                                         // where the room's other line crosses, the number moves along, clear of it
    const at = toScreen(k ? [L.a[0], L.cross] : [L.cross, L.a[1]])[k], half = tw / 2 + 7, lo = Math.min(p[k], q[k]), hi = Math.max(p[k], q[k]);
    if (Math.abs(c - at) < half) { c = at + half <= hi - tw / 2 - 5 ? at + half : at - half >= lo + tw / 2 + 5 ? at - half : null; if (c == null) return ''; }
  }
  if (k) took(p[0], c, 18, tw); else took(c, p[1], tw, 18);
  h += '<g transform="translate(' + n1(k ? p[0] : c) + ' ' + n1(k ? c : p[1]) + ')' + (k ? ' rotate(-90)' : '') + '"><rect class="bg" x="' + n1(-tw / 2) + '" y="-9" width="' + n1(tw) + '" height="18" rx="9"/><text y="4" text-anchor="middle">' + esc(look[0]) + '</text></g>';
  return h + '</g>';
}
// A room's name on the plan: how far apart its lines are, and how far under it its area goes.
const NAME_LINE = 15, AREA_LINE = 17;
// A long name may go on two lines, broken at the gap nearest its middle.
function twoLines(name) {
  if (name.length < 14) return null;
  let cut = -1;
  for (let i = 1; i < name.length - 1; i++) if (name[i] === ' ' && (cut < 0 || Math.abs(i - name.length / 2) < Math.abs(cut - name.length / 2))) cut = i;
  return cut < 0 ? null : [name.slice(0, cut), name.slice(cut + 1)];
}
// Whether the line from a to b passes through the box x0…x1, z0…z1.
function cutsBox(a, b, x0, x1, z0, z1) {
  const dx = b[0] - a[0], dz = b[1] - a[1]; let t0 = 0, t1 = 1;
  for (const [p, q] of [[-dx, a[0] - x0], [dx, x1 - a[0]], [-dz, a[1] - z0], [dz, z1 - a[1]]]) {
    if (Math.abs(p) < 1e-12) { if (q < 0) return false; continue; }
    const r = q / p;
    if (p < 0) { if (r > t1) return false; if (r > t0) t0 = r; } else { if (r < t0) return false; if (r < t1) t1 = r; }
  }
  return true;
}
// A room's name goes as near the middle of the room as a box of this size fits: inside the
// room, clear of the walls and the dimension lines, and off the furniture when such a place
// is near enough. `air` is the clear space kept between the words and a wall.
function nameSpot(nm, D, hw, hh, pad, air) {
  const sp = facts().sp, inside = (x, z) => { const q = sp.at([x, z], 0.01); return !!q && q.id === nm.id; };
  // a wall can run into the box between its corners (the end of a wall that stands out into the room, the inner corner of an L)
  const onWall = (x, z) => D.walls.some(e => cutsBox(e[0], e[1], x - hw - air, x + hw + air, z - hh - air, z + hh + air));
  const onLine = (x, z) => D.lines.some(L => !L.out && (L.axis ? Math.abs(x - L.a[0]) < hw + pad && z + hh > L.a[1] && z - hh < L.b[1] : Math.abs(z - L.a[1]) < hh + pad && x + hw > L.a[0] && x - hw < L.b[0]));
  const onThing = (x, z) => D.boxes.some(b => x + hw > b.x0 && x - hw < b.x1 && z + hh > b.z0 && z - hh < b.z1);
  let first = null;
  for (const p of nm.spots) {
    const x = p[0], z = p[1];
    if (!inside(x - hw, z - hh) || !inside(x + hw, z - hh) || !inside(x - hw, z + hh) || !inside(x + hw, z + hh) || onLine(x, z) || onWall(x, z)) continue;
    if (!first) first = p;
    if (p[2] > nm.far) break;
    if (!onThing(x, z)) return { at: p, clear: true };
  }
  return first && { at: first, clear: false };
}
function drawDims() {
  const D = dimsOf(), ppm = 1 / mPerPx(0, 0), zoom = Math.round(ppm * 8) + ':' + state.units; let h = '';
  if (D.zoom !== zoom) {                                           // the places only change with the zoom
    D.zoom = zoom;
    D.names.forEach(nm => {
      const area = areaText(nm.area), wa = wide(area, AREA) + 16, pad = 11 / ppm, air = WALL_T + 5 / ppm, one = [nm.name], two = twoLines(nm.name);
      // In order of liking: with its area and off the furniture, on one line or two; then the
      // name alone; and only then over a piece of furniture.
      const ways = [[one, true, true], [two, true, true], [one, false, true], [two, false, true], [one, false, false], [two, false, false]].filter(w => w[0]);
      nm.put = null;
      for (const [lines, withArea, clear] of ways) {
        const wn = Math.max(...lines.map(l => wide(l, TITLE))) + 16, tall = lines.length * NAME_LINE + (withArea ? AREA_LINE : 0), w = withArea ? Math.max(wn, wa) : wn;
        const got = nameSpot(nm, D, w / 2 / ppm, (tall / 2 + 3) / ppm, pad, air);
        if (got && (got.clear || !clear)) { nm.put = { at: got.at, lines, area: withArea ? area : '', w }; break; }
      }
    });
  }
  D.names.forEach(nm => {
    if (!nm.put) return;
    // the lines of the name, then the area, as one block with its middle on the spot, on a patch of floor colour, so it reads over anything
    const p = toScreen(nm.put.at), lines = nm.put.lines, tall = lines.length * NAME_LINE + (nm.put.area ? AREA_LINE : 0) + 8, y = p[1] - tall / 2 + 15;
    took(p[0], p[1], nm.put.w, tall);
    h += '<g class="title" data-of="' + esc(nm.id) + '"><rect x="' + n1(p[0] - nm.put.w / 2) + '" y="' + n1(p[1] - tall / 2) + '" width="' + n1(nm.put.w) + '" height="' + tall + '" rx="8"/><text class="room" x="' + n1(p[0]) + '" y="' + n1(y) + '" text-anchor="middle">' +
      lines.map((l, i) => (i ? '<tspan x="' + n1(p[0]) + '" dy="' + NAME_LINE + '">' + esc(l) + '</tspan>' : esc(l))).join('') + '</text>' +
      (nm.put.area ? '<text class="room-a" x="' + n1(p[0]) + '" y="' + n1(y + (lines.length - 1) * NAME_LINE + AREA_LINE - 1) + '" text-anchor="middle">' + esc(nm.put.area) + '</text>' : '') + '</g>';
  });
  return h + D.lines.map(drawDim).join('');
}
// The gaps from a thing's edges to the walls beside it, and what a dragged thing caught on.
// Comes in two parts: the lines, which go under the thing's outline, and the numbers, which
// go over everything so that no line is ever drawn through one.
const INWARD = { left: [1, 0], right: [-1, 0], top: [0, 1], bottom: [0, -1] };
function drawGaps(g, snap, still) {
  let h = '', nums = '';
  const lift = (p) => P(p[0], 0.01, p[1]), full = [];
  const free = (x, y, tw) => !full.some(r => Math.abs(r[0] - x) < (r[2] + tw) / 2 + 2 && Math.abs(r[1] - y) < 20);
  ['left', 'right', 'top', 'bottom'].forEach(side => {
    const w = g[side]; if (!w) return;
    if (Math.abs(w.gap) < 0.0015) { if (w.flat) h += '<path class="flush" data-side="' + side + '" d="' + path(w.along.map(lift)) + '"/>'; return; }
    const a = lift(w.from), b = lift(w.to); if (!a || !b) return;
    const text = len(w.gap), tw = wide(text, FIGURE) + 14, mx = (a[0] + b[0]) / 2, my = (a[1] + b[1]) / 2, l = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
    const across = Math.abs(a[1] - b[1]) < Math.abs(a[0] - b[0]), nx = (b[1] - a[1]) / l * 4, ny = -(b[0] - a[0]) / l * 4;
    // The number sits beside its line, never on it: above a line that runs across, to the right of one that runs down
    // (below or to the left when another gap's number is already there). Beside a gap too short for that it goes just
    // inside the thing's own edge, when the thing is big enough to hold it.
    const spots = across ? [[mx, my - 14], [mx, my + 14]] : [[mx + tw / 2 + 7, my], [mx - tw / 2 - 7, my]];
    if (l < (across ? tw + 6 : 24)) {
      const c = lift([w.from[0] + INWARD[side][0] * w.deep, w.from[1] + INWARD[side][1] * w.deep]) || a, ux = c[0] - a[0], uy = c[1] - a[1], ul = Math.hypot(ux, uy) || 1;
      const reach = Math.abs(ux / ul) * tw / 2 + Math.abs(uy / ul) * 9 + 6;
      if (ul >= 2 * reach - 4) spots.unshift([a[0] + ux / ul * reach, a[1] + uy / ul * reach]);
    }
    const spot = spots.find(s => free(s[0], s[1], tw)) || spots[0], tx = spot[0], ty = spot[1];
    full.push([tx, ty, tw]); took(tx, ty, tw, 20);
    h += '<path class="gapline' + (w.gap < 0 ? ' bad' : '') + '" d="' + line(a, b) + path([[a[0] - nx, a[1] - ny], [a[0] + nx, a[1] + ny]]) + path([[b[0] - nx, b[1] - ny], [b[0] + nx, b[1] + ny]]) + '"/>';
    nums += '<g class="gap' + (w.gap < 0 ? ' bad' : '') + (still ? ' still' : '') + '" data-side="' + side + '" data-wall="' + esc(w.wall) + '">' +
      '<rect x="' + n1(tx - tw / 2) + '" y="' + n1(ty - 10) + '" width="' + n1(tw) + '" height="20" rx="10"/><text x="' + n1(tx) + '" y="' + n1(ty + 4) + '" text-anchor="middle">' + esc(text) + '</text></g>';
  });
  if (snap) snap.guides.forEach(gd => { if (gd.type === 'thing' && gd.line) h += '<path class="guide" data-with="' + esc(gd.id) + '" d="' + path(gd.line.map(lift)) + '"/>'; });
  return [h, nums];
}
function drawRule() {
  const pts = rule.on ? (rule.pts.length === 2 ? rule.pts : rule.pts.concat(rule.hover ? [rule.hover] : [])) : [];
  if (!pts.length) return '';
  const s = pts.map(toScreen); let h = '<g class="rule">';
  if (s.length === 2) {
    const m = Math.hypot(pts[1][0] - pts[0][0], pts[1][1] - pts[0][1]), text = feet() ? core.feet(m) + ' · ' + f2(m) + ' m' : f2(m) + ' m · ' + core.feet(m), tw = wide(text, RULED) + 22;
    // The figure stands beside the middle of the line, on its upper side.
    const l = Math.hypot(s[1][0] - s[0][0], s[1][1] - s[0][1]) || 1; let ux = (s[1][1] - s[0][1]) / l, uy = -(s[1][0] - s[0][0]) / l;
    if (uy > 0.01 || (Math.abs(uy) <= 0.01 && ux < 0)) { ux = -ux; uy = -uy; }
    const off = Math.abs(ux) * tw / 2 + Math.abs(uy) * 13 + 11, mx = (s[0][0] + s[1][0]) / 2 + ux * off, my = (s[0][1] + s[1][1]) / 2 + uy * off;
    took(mx, my, tw, 26);
    h += '<path class="under" d="' + path(s) + '"/><path d="' + path(s) + '"/><rect x="' + n1(mx - tw / 2) + '" y="' + n1(my - 13) + '" width="' + n1(tw) + '" height="26" rx="13"/><text x="' + n1(mx) + '" y="' + n1(my + 4.5) + '" text-anchor="middle">' + esc(text) + '</text>';
  }
  return h + s.map(p => '<circle class="ring" cx="' + n1(p[0]) + '" cy="' + n1(p[1]) + '" r="9"/><circle cx="' + n1(p[0]) + '" cy="' + n1(p[1]) + '" r="2.5"/>').join('') + '</g>';
}
function drawScale() {
  const s = $('scale'), plan = flatLook(); s.hidden = !plan; if (!plan) return;
  const ppm = 1 / mPerPx(0, 0);
  const steps = feet() ? [[0.0762, '3 in'], [0.1524, '6 in']].concat([1, 2, 5, 10, 20, 50, 100].map(v => [v * 0.3048, v + ' ft'])) : [[0.1, '10 cm'], [0.2, '20 cm'], [0.5, '50 cm'], [1, '1 m'], [2, '2 m'], [5, '5 m'], [10, '10 m'], [20, '20 m']];
  const pick = steps.find(q => q[0] * ppm >= 72) || steps[steps.length - 1];
  s.firstElementChild.style.width = Math.round(pick[0] * ppm) + 'px'; s.lastElementChild.textContent = pick[1];
}
let written = [];         // the boxes of the names that stand on the plan now
function drawOver() {
  const svg = $('overlay'), room = shown(), plan = flatLook(), busy = !!morph, moving = drag && drag.moved ? drag : null;
  planCv.hidden = !plan || !room; taken = []; across = [];
  if (!room) { svg.textContent = ''; return; }
  let h = '';
  if (plan && state.layers.dims && !state.showBase) h += drawDims();
  if (!busy && state.view !== 'walk') {
    // On the plan things are outlined; in 3D they light up by themselves, and only a room or the ceiling needs a line.
    const sel = state.selected, hov = state.hover, mark = (id, cls) => { const g = shapeOf(id, room); return g && (g.kind === 'floor' || (plan && !(cls === 'sel' && g.kind === 'quad'))) ? outline(g, cls, plan) : ''; };
    if (!moving && hov && hov !== sel) h += mark(hov, 'hov');
    if (moving) {
      const o = core.find(room, moving.id);
      if (o) { const gp = drawGaps(moving.gaps, moving.snap, false); h += gp[0] + (plan ? outline({ kind: 'box', pts: core.rectCorners(moving.x, moving.z, o.size[0], o.size[2], o.yaw) }, 'sel', true) : '') + gp[1]; }
    } else if (sel) {
      const o = core.find(room, sel);
      const gp = plan && state.layers.dims && o && o.size && !state.showBase ? drawGaps(wallGaps(core, room, boxOf(core.footprint(o))), null, true) : ['', ''];
      h += gp[0] + mark(sel, 'sel') + gp[1];
    }
  }
  h += drawRule();
  written = plan ? paintPlan(room, moving) : [];
  svg.innerHTML = h.replace(/\u0001(\d+)\u0002/g, (all, i) => broken(across[i], written));
  drawScale();
}
// The plan itself, drawn anew whenever it moves, so its lines stay as fine at every zoom.
const planFrame = () => { const w = stage.clientWidth, h = stage.clientHeight, s = w * ortho.zoom / (ortho.right - ortho.left); return { s, x: w / 2 - ortho.position.x * s, y: h / 2 - ortho.position.z * s }; };
function sheet(cv, pen, w, h) {          // a clean sheet of w × h pixels of the page
  const k = renderer.getPixelRatio(), W = Math.round(w * k), H = Math.round(h * k);
  if (cv.width !== W || cv.height !== H) { cv.width = W; cv.height = H; } else { pen.setTransform(1, 0, 0, 1, 0, 0); pen.clearRect(0, 0, W, H); }
  pen.setTransform(k, 0, 0, k, 0, 0);
}
function shownSpots(s) { return state.layers.photos ? spotsOf(planOf(state.base, factsOf(state.base).m), s) : []; }
function paintPlan(room, moving) {
  sheet(planCv, planPen, stage.clientWidth, stage.clientHeight);
  const frame = planFrame();
  return drawPlan(planPen, { scene: planOf(room, factsOf(room).m), frame, dark: dark(), real: state.layers.real && state.real ? state.real.floor : null, things: state.layers.things, names: state.layers.called, selected: state.showBase ? null : state.selected,
    held: moving ? { id: moving.id, x: moving.x, z: moving.z } : null, bare: gCloud.visible, ghosts: movedFrom(room), spots: shownSpots(frame.s), taken });
}

// A small plan with a light cone where somebody stands who walks through the room. A click on it goes there.
const miniCv = $('mini').querySelector('canvas'), miniPen = miniCv.getContext('2d'); let miniAt = null;
function drawMini() {
  const room = shown(), box = $('mini'); if (!room || state.view !== 'walk') { box.hidden = true; return; }
  const plan = planOf(room, factsOf(room).m), b = plan.bounds, w = b[2] - b[0], d = b[3] - b[1], pad = 12, s = Math.min((196 - pad * 2) / Math.max(w, 0.5), (156 - pad * 2) / Math.max(d, 0.5)), W = Math.ceil(w * s) + pad * 2, H = Math.ceil(d * s) + pad * 2;
  box.hidden = false; miniCv.style.width = W + 'px'; miniCv.style.height = H + 'px'; sheet(miniCv, miniPen, W, H);
  const f = miniAt = { s, x: pad - b[0] * s, y: pad - b[1] * s }, c = miniPen, x = persp.position.x * s + f.x, y = persp.position.z * s + f.y;
  drawPlan(c, { scene: plan, frame: f, dark: dark(), fine: false, things: state.layers.things });
  const tint = colours().accent, half = Math.atan(Math.tan(INSIDE / 2 * RAD) * persp.aspect), to = -Math.PI / 2 - walk.yaw, far = 46, glow = c.createRadialGradient(x, y, 2, x, y, far);
  glow.addColorStop(0, tint); glow.addColorStop(1, 'transparent');
  c.globalAlpha = 0.65; c.fillStyle = glow; c.beginPath(); c.moveTo(x, y); c.arc(x, y, far, to - half, to + half); c.closePath(); c.fill(); c.globalAlpha = 1;
  c.beginPath(); c.arc(x, y, 5, 0, Math.PI * 2); c.fillStyle = tint; c.fill(); c.lineWidth = 2; c.strokeStyle = '#FFFFFF'; c.setLineDash([]); c.stroke();
}
miniCv.addEventListener('click', ev => { const r = miniCv.getBoundingClientRect(); if (miniAt && state.view === 'walk') { finishGlide(); goTo([(ev.clientX - r.left - miniAt.x) / miniAt.s, (ev.clientY - r.top - miniAt.y) / miniAt.s]); } });

// ---------- fitting the room in view, and going to one thing ----------

function glidePlan(x, z, zoom, ms) { const x0 = ctlPlan.target.x, z0 = ctlPlan.target.z, k0 = ortho.zoom; glide(ms, k => planTo(x0 + (x - x0) * k, z0 + (z - z0) * k, k0 * Math.pow(zoom / k0, k))); }
function glide3d(pos, target, ms) {
  const a = orbitPose(persp.position, ctl3d.target), b = orbitPose(pos, target);
  glide(ms, k => { setPose(a, b, k); ctl3d.target.copy(a.target).lerp(b.target, k); }, () => { lens3d(); persp.lookAt(ctl3d.target); ctl3d.update(); });
}
function fitView() {
  if (!state.base || state.view === 'walk' || morph) return;
  if (state.view === 'plan') { const f = fitPlan(); ortho.userData.fit = f; glidePlan(f.x, f.z, f.zoom, 480); } else { const f = persp.userData.fit = fit3d(); glide3d(f.pos, f.target, 560); }
}
function focusOn(id) {
  const room = state.room, g = room && shapeOf(id, room);
  if (!g || state.view === 'walk' || morph) return;
  const b = boxOf(g.pts), size = Math.max(b.x1 - b.x0, b.z1 - b.z0, 0.3), whole = g.kind === 'floor';
  if (state.view === 'plan') {
    const across = Math.min(ortho.right - ortho.left, ortho.top - ortho.bottom), want = Math.max(3.2, size * (whole ? 1.3 : 2.4));
    glidePlan(b.cx, b.cz, Math.max(ctlPlan.minZoom, Math.min(ctlPlan.maxZoom, across / want)), 520);
    return;
  }
  const target = new THREE.Vector3(b.cx, whole ? 0.4 : Math.min(1.3, (g.y0 + g.y1) / 2), b.cz), now = orbitPose(persp.position, ctl3d.target);
  let theta = now.theta;
  if (g.kind === 'quad') {              // stand on the room's side of a wall, a door or a window
    const o = core.find(room, id), w = model.walls.find(q => q.userData.id === (o.wall || id));
    if (w) theta = Math.atan2(-w.userData.out.x, -w.userData.out.z);
  }
  const phi = Math.max(0.5, Math.min(1.08, now.phi)), dist = Math.max(whole ? 4 : 2.6, size * (whole ? 1.25 : 2.1));
  glide3d(new THREE.Vector3(target.x + dist * Math.sin(phi) * Math.sin(theta), target.y + dist * Math.cos(phi), target.z + dist * Math.sin(phi) * Math.cos(theta)), target, 560);
}

// ---------- pointer: pick, hover, drag with live sizes and snapping, photo spots ----------

const cv = renderer.domElement, ray = new THREE.Raycaster(), ptr = new THREE.Vector2(), floorPlane = new THREE.Plane(new THREE.Vector3(0, 1, 0), 0);
let drag = null, down = null, live = null, over = null, dropped = false;      // dropped: the last press ended in a move
function setRay(ev) {
  const r = cv.getBoundingClientRect();
  ptr.set((ev.clientX - r.left) / r.width * 2 - 1, -((ev.clientY - r.top) / r.height) * 2 + 1);
  ray.setFromCamera(ptr, camera());
}
function floorPoint() { const p = new THREE.Vector3(); return ray.ray.intersectPlane(floorPlane, p) ? p : null; }
// What is under the pointer: a thing first, then a door, a window or a wall that can be seen.
function thingAt() { const hit = ray.intersectObjects(model.hits, false)[0]; return hit ? hit.object.userData.id : null; }
function fixedAt() {
  if (flatLook()) {                                       // on the plan: a door or a window near the pointer, then a wall
    const p = floorPoint(); if (!p) return null;
    const plan = planOf(shown(), factsOf(shown()).m), reach = mPerPx(0, 0), near = (list, px) => list.find(q => beside([p.x, p.z], q.pts, px * reach));
    const g = near(plan.gap, 6) || near(plan.wall, 5); return g ? g.id : null;
  }
  const hit = ray.intersectObjects(model.walls, true).find(h => h.object.userData.id && !h.object.parent.userData.hidden);
  return hit && !model.faint ? hit.object.userData.id : null;
}
// Whether a place is in a shape on the floor, or at most `reach` metres from its edge.
function beside(p, pts, reach) {
  if (core.math.inPoly(p, pts)) return true;
  return pts.some((a, i) => { const b = pts[(i + 1) % pts.length], dx = b[0] - a[0], dz = b[1] - a[1], t = Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / (dx * dx + dz * dz || 1))); return Math.hypot(p[0] - a[0] - dx * t, p[1] - a[1] - dz * t) <= reach; });
}
// The photo spot under the pointer, if spots are shown.
function spotAt(ev) {
  if (!state.layers.photos || !state.base) return null;
  if (!flatLook()) { const h = ray.intersectObjects(gPhotos.children, false).find(q => q.object.userData.photo); return h ? h.object.userData.photo : null; }
  const r = cv.getBoundingClientRect(), f = planFrame(), x = ev.clientX - r.left, y = ev.clientY - r.top, s = shownSpots(f.s).find(q => Math.hypot(q.x * f.s + f.x - x, q.z * f.s + f.y - y) < 9);
  return s ? state.base.photos.find(q => q.id === s.id) || null : null;
}
function pointerLook() {
  cv.style.cursor = state.view === 'walk' ? (walk.drag ? 'grabbing' : 'grab') : rule.on ? 'crosshair' : drag && drag.moved ? 'grabbing' : over === 'thing' ? 'grab' : over ? 'pointer' : 'default';
}
// A size being typed is put to use before the room takes the pointer.
function settleTyping() { const a = document.activeElement; if (a && a.matches('input, textarea')) a.blur(); }

cv.addEventListener('pointerdown', ev => {
  if (!state.room) return;
  settleTyping(); finishGlide(); dropped = false;
  if (ev.button !== 0 || ev.ctrlKey) return;
  if (state.view === 'walk') { walk.drag = { x: ev.clientX, y: ev.clientY, x0: ev.clientX, y0: ev.clientY, still: true }; cv.setPointerCapture(ev.pointerId); pointerLook(); return; }
  if (rule.on) { ruleClick(ev); return; }
  setRay(ev); down = { x: ev.clientX, y: ev.clientY };
  const spot = spotAt(ev);
  if (spot) { showPhoto(spot); down = null; return; }
  if (state.showBase) return;
  const id = thingAt(), o = id && core.find(state.room, id), p = o && floorPoint();
  if (o && p) {
    drag = { id, dx: o.center[0] - p.x, dz: o.center[2] - p.z, moved: false, x: o.center[0], z: o.center[2], snap: null, gaps: null };
    controls().enabled = false; cv.setPointerCapture(ev.pointerId);
  }
});
// A dragged thing follows the pointer, settles flush against walls and in line with other
// things (Alt lets it go where it is put), and shows how far its edges are from the walls.
function dragTo(ev) {
  const first = !drag.moved;
  if (first && Math.hypot(ev.clientX - down.x, ev.clientY - down.y) < 4) return;
  setRay(ev); const p = floorPoint(), o = core.find(state.room, drag.id); if (!p || !o) return;
  let x = p.x + drag.dx, z = p.z + drag.dz, snap = null;
  if (ev.altKey) { x = r2(x); z = r2(z); }
  else {
    snap = snapMove(core, state.room, o, x, z, Math.max(0.015, Math.min(0.12, 7 * mPerPx(x, z))), state.room.objects.filter(q => q.id !== o.id));
    x = snap.caught[0] ? r3(snap.x) : r2(snap.x); z = snap.caught[1] ? r3(snap.z) : r2(snap.z);
  }
  const group = model.things.get(drag.id), part = cloudParts.get(drag.id), name = labels.find(l => l.id === drag.id);
  if (group) { group.position.x = x; group.position.z = z; group.updateMatrixWorld(true); renderer.shadowMap.needsUpdate = true; }
  if (part) { part.position.x = x; part.position.z = z; }
  if (name) { name.at.x = x; name.at.z = z; }
  const gaps = wallGaps(core, state.room, boxOf(core.rectCorners(x, z, o.size[0], o.size[2], o.yaw)));
  Object.assign(drag, { moved: true, x, z, snap, gaps });
  live = { id: drag.id, x, z, free: !!ev.altKey, caught: snap ? snap.caught.slice() : [false, false], gaps: {},
    guides: snap ? snap.guides.map(g => ({ type: g.type, with: g.wall || g.id, side: g.side || null, middle: !!g.middle })) : [] };
  Object.keys(gaps).forEach(k => { live.gaps[k] = { wall: gaps[k].wall, gap: r3(gaps[k].gap), shown: len(gaps[k].gap) }; });
  say(nameOf(drag.id) + ' at ' + fieldText(x) + ', ' + fieldText(z) + (ev.altKey ? ' · moving freely' : snap.caught[0] || snap.caught[1] ? ' · caught' : ''));
  if (first && state.selected !== drag.id) { state.selected = drag.id; model.mark(drag.id); markSelected(true); }      // what is picked up is the selection, and the inspector follows it
  renderInspector();
  setHover(null); pointerLook(); touch();
}
function cancelDrag() { if (!drag) return; drag = null; live = null; if (!morph && state.view !== 'walk') controls().enabled = true; say(''); rebuild(); renderInspector(); pointerLook(); }
cv.addEventListener('pointermove', ev => {
  if (walk.drag) {
    const d = walk.drag; if (Math.hypot(ev.clientX - d.x0, ev.clientY - d.y0) >= 4) d.still = false;
    if (!d.still) { walk.yaw += (ev.clientX - d.x) * 0.0032; walk.pitch = Math.max(-1.2, Math.min(1.2, walk.pitch + (ev.clientY - d.y) * 0.0032)); }
    d.x = ev.clientX; d.y = ev.clientY; return;
  }
  if (!state.room) return;
  if (rule.on) { rule.hover = rulePoint(ev); touch(); return; }
  if (drag) { dragTo(ev); return; }
  if (ev.buttons || state.view === 'walk' || morph) return;
  setRay(ev);
  const spot = spotAt(ev), id = spot || state.showBase ? null : thingAt() || fixedAt();
  setHover(id); over = spot ? 'spot' : !id ? null : (core.find(state.room, id) || {}).size ? 'thing' : 'fixed'; pointerLook();
});
cv.addEventListener('pointerleave', () => { if (!drag) { setHover(null); over = null; pointerLook(); } });
cv.addEventListener('pointerup', ev => {
  if (walk.drag) { const still = walk.drag.still; walk.drag = null; pointerLook(); if (still) { setRay(ev); goToClick(); } return; }
  if (drag) {
    const d = drag, was = state.selected; drag = null; down = null; live = null;
    if (!morph && state.view !== 'walk') controls().enabled = true;
    state.selected = d.id;
    if (d.moved) { dropped = true; pushEdit({ op: 'move', id: d.id, to: [d.x, d.z] }); if (was !== d.id) markSelected(true); } else select(d.id);
    pointerLook(); return;
  }
  if (!down || state.showBase) { down = null; return; }
  const still = Math.hypot(ev.clientX - down.x, ev.clientY - down.y) < 4; down = null;
  if (!still) return;
  setRay(ev); select(fixedAt());
});
cv.addEventListener('pointercancel', () => { walk.drag = null; down = null; cancelDrag(); });
cv.addEventListener('dblclick', ev => {
  if (!state.room || state.view === 'walk' || rule.on || morph || dropped) return;
  setRay(ev); const id = state.showBase ? null : thingAt() || fixedAt();
  if (id) { if (state.selected !== id) select(id); focusOn(id); } else fitView();
});

// Right-click: what can be done with the thing under the pointer.
function thingMenu(id, x, y) {
  const o = core.find(state.room, id), items = [{ head: nameOf(id) }, { label: 'Go to it', icon: 'target', key: '↩', run: () => focusOn(id) }];
  if (o && o.size) items.push({ label: 'Turn 15° to the left', icon: 'turnL', key: 'R', run: () => turn(15) }, { label: 'Turn 15° to the right', icon: 'turnR', key: '⇧ R', run: () => turn(-15) }, { label: 'Duplicate', icon: 'copy', key: 'D', run: duplicate });
  items.push({ label: 'Show its sizes', icon: 'ruler', key: 'S', run: () => { openSizes(); markSelected(true); } });
  if (o && o.size) items.push({ sep: true }, { label: 'Remove', icon: 'trash', key: '⌫', danger: true, run: removeSelected });
  openMenu(items, { at: [x, y], width: 220, label: nameOf(id) });
}
// A right press on a thing is for its menu, not for sliding the view.
stage.addEventListener('pointerdown', ev => {
  if (ev.button !== 2 || ev.target !== cv || !state.room || state.view === 'walk' || state.showBase || rule.on) return;
  setRay(ev); if (thingAt() || fixedAt()) ev.stopPropagation();
}, true);
cv.addEventListener('contextmenu', ev => {
  ev.preventDefault();
  if (!state.room || state.view === 'walk' || state.showBase || rule.on || morph) return;
  setRay(ev); const id = thingAt() || fixedAt(); if (!id) return;
  if (state.selected !== id) select(id);
  thingMenu(id, ev.clientX, ev.clientY);
});

let photoShown = null;
function showPhoto(p) {
  const box = $('photo'); box.style.display = 'block'; photoShown = p;
  box.querySelector('img').src = '/scan/' + state.scan.id + '/' + p.file;
  $('photoSays').textContent = p.id + ' · looking ' + p.looking + (p.sees.length ? ' · shows ' + p.sees.join(', ') : '');
}
$('photoStand').addEventListener('click', () => { if (photoShown) standAt(photoShown); });
$('photoClose').addEventListener('click', () => { $('photo').style.display = 'none'; });

// ---------- keys ----------

function openAdd() { if (!state.room) return; $('addSaid').textContent = ''; showDialog('addDlg'); drawCatalogue(); }
window.addEventListener('keydown', ev => {
  const t = ev.target, typing = !!(t.matches && t.matches('input, textarea')), dlg = document.querySelector('dialog[open]');
  if ($('app').classList.contains('blank') && ev.key !== 'Escape' && ev.key !== '?') return;      // no room on the page
  if (ev.key === 'Escape') {                              // closes what is on top, then puts the tool away, then lets go of the thing
    if (closeTop()) { ev.preventDefault(); return; }
    if (dlg) return;
    if (typing) { if (t.closest('.search') && t.value) { t.value = ''; t.dispatchEvent(new Event('input', { bubbles: true })); } else t.blur(); return; }
    if (drag) return cancelDrag();
    if (state.view === 'walk') return setView('3d');
    if (rule.on) return setRuler(false);
    if ($('photo').style.display === 'block') { $('photo').style.display = 'none'; return; }
    if (!$('sizesDlg').hidden) return closeSizes();
    if (state.selected) select(null);
    return;
  }
  if (typing || dlg) return;
  if ((ev.metaKey || ev.ctrlKey) && ev.key === 'z') { ev.preventDefault(); undo(); return; }
  if (ev.metaKey || ev.ctrlKey || ev.altKey) return;
  const k = ev.key.length === 1 ? ev.key.toLowerCase() : ev.key;
  if (k === '?') { showDialog('keysDlg'); return; }
  if (k === '1' || k === '2' || k === '3') { setView(k === '1' ? 'plan' : k === '2' ? '3d' : 'walk'); return; }
  if (state.view === 'walk') { if (/^(Arrow|Key[WASDQE])/.test(ev.code)) { ev.preventDefault(); walk.keys.add(ev.code); } return; }
  const row = t.closest ? t.closest('#things .thing') : null;
  if (row && (k === 'ArrowDown' || k === 'ArrowUp')) {     // up and down the list
    ev.preventDefault();
    const all = [...thingsEl.querySelectorAll('.thing')], next = all[all.indexOf(row) + (k === 'ArrowDown' ? 1 : -1)];
    if (next) { select(next.dataset.id); const e = rowIn(thingsEl, next.dataset.id); if (e) e.focus(); }
    return;
  }
  const o = curThing();
  if (k === 'v') setRuler(false);
  else if (k === 'm') setRuler(!rule.on);
  else if (k === 'a') openAdd();
  else if (k === 'l') layersPop.toggle();
  else if (k === 'f') fitView();
  else if (k === 'u') setUnits(feet() ? 'm' : 'ft');
  else if (k === 's') { if ($('sizesDlg').hidden) openSizes(); else closeSizes(); }
  else if (k === '[') setPanel('left', !panelOpen('left'));
  else if (k === ']') { if (!$('sizesDlg').hidden) closeSizes(); else setPanel('right', !panelOpen('right')); }
  else if (k === 'Enter') { if (state.selected && !(t.closest && t.closest('button, a'))) focusOn(state.selected); }
  else if (!o) return;
  else if (k === 'r') turn(ev.shiftKey ? -15 : 15);
  else if (k === 'd') duplicate();
  else if (k === 'Backspace' || k === 'Delete') removeSelected();
  else if (k.startsWith('Arrow')) {
    ev.preventDefault();
    const grid = feet() ? 0.0127 : 0.01, step = grid * (ev.shiftKey ? 1 : feet() ? 4 : 5);      // 5 cm or 2 in; 1 cm or half an inch with Shift
    const dx = k === 'ArrowLeft' ? -step : k === 'ArrowRight' ? step : 0, dz = k === 'ArrowUp' ? -step : k === 'ArrowDown' ? step : 0;
    const on = (c, d) => (d ? r3(Math.round((c + d) / grid) * grid) : c);
    pushEdit({ op: 'move', id: o.id, to: [on(o.center[0], dx), on(o.center[2], dz)] });
  }
});
window.addEventListener('keyup', ev => walk.keys.delete(ev.code));
window.addEventListener('blur', () => walk.keys.clear());

// The middle of a free patch of floor near a point, for standing or for putting things down.
function freeSpot(x, z, w, d, id) {
  const room = state.room, b = core.bounds(room), taken = room.objects.filter(o => o.id !== id && o.size[1] > 0.04).map(o => boxOf(core.footprint(o))); let best = null;
  for (let i = b.minX + 0.2; i < b.maxX; i += 0.2) for (let j = b.minZ + 0.2; j < b.maxZ; j += 0.2) {
    const me = core.rectCorners(i, j, w, d, 0); if (!me.every(c => core.math.inPoly(c, room.floor.outline))) continue;
    if (taken.some(t => i + w / 2 > t.x0 - 0.02 && i - w / 2 < t.x1 + 0.02 && j + d / 2 > t.z0 - 0.02 && j - d / 2 < t.z1 + 0.02)) continue;
    const q = Math.hypot(i - x, j - z); if (!best || q < best[0]) best = [q, i, j];
  }
  return best ? [r2(best[1]), r2(best[2])] : [r2(x), r2(z)];
}

// ---------- the views ----------

function setView(v, from) {
  const was = state.view; if (v === was || !state.base) return;
  finishGlide(); cancelDrag();
  if (v === 'walk' || was === 'walk') dissolve();        // the picture as it is stays for a moment over the next one
  state.view = v;
  if (v !== 'plan' && rule.on) setRuler(false);
  press('v3d', v === '3d'); press('vplan', v === 'plan'); press('vwalk', v === 'walk');
  $('fit').disabled = v === 'walk'; setOn($('tNames'), state.layers[layerKey('names')]); $('mini').hidden = v !== 'walk';
  if (was === 'walk') {
    walk.keys.clear(); walk.drag = null; say('');
    persp.position.copy(walk.back[0]); ctl3d.target.copy(walk.back[1]); lens3d(); if (fitted3d()) sit3d(); else persp.lookAt(ctl3d.target);      // the stage may have another size by now
    ctl3d.enabled = v === '3d'; ctlPlan.enabled = v === 'plan'; model.see(v === '3d' ? persp.position : null, false, 9);
  } else if (v === 'walk') {
    walk.back = [persp.position.clone(), ctl3d.target.clone()]; ctl3d.enabled = ctlPlan.enabled = false;
    persp.near = 0.03; persp.far = 200; persp.fov = INSIDE; persp.updateProjectionMatrix();
    // Where the most of the place is seen from, looking the way the person looked until now; or where a photo was taken.
    const seen = 2 * Math.atan(Math.tan(INSIDE / 2 * RAD) * persp.aspect), at = from || ground().look.best(Math.min(seen, 1.9), Math.atan2(walk.back[0].x - walk.back[1].x, walk.back[0].z - walk.back[1].z));
    walk.yaw = at.turn; walk.pitch = at.pitch == null ? -0.14 : at.pitch; persp.position.set(at.at[0], at.high || ground().look.eyes, at.at[1]); turnHead();
    model.see(persp.position, true, 9);
    say('Drag to look around, click the floor to go there, or walk with W A S D or the arrow keys. Esc leaves.');
  } else if (v === 'plan') swingToPlan(); else swingTo3d();
  setHover(null); over = null; pointerLook(); touch();
}
// The floor of the room as it is now: what one can see across, and where one can go. Doors are no hindrance to somebody who walks.
function ground() { if (!walk.ground) walk.ground = { look: new Ground(model.shape, false), go: new Ground(model.shape, true) }; return walk.ground; }
function turnHead() { persp.rotation.set(walk.pitch, walk.yaw, 0, 'YXZ'); }
// Goes to a place on the floor: walks there when nothing is in the way, and is simply there when something is.
function goTo(p) {
  const g = ground().go, to = g.free(p), a = [persp.position.x, persp.position.z]; if (!to) return;
  const far = Math.hypot(to[0] - a[0], to[1] - a[1]), high = persp.position.y, eyes = ground().look.eyes; if (far < 0.02) return;
  const d = [(to[0] - a[0]) / far, (to[1] - a[1]) / far];
  if (g.sight(a, d, far + 1) < far - 0.01) { dissolve(); persp.position.set(to[0], eyes, to[1]); touch(); return; }
  glide(Math.min(1100, 320 + far * 190), k => persp.position.set(a[0] + (to[0] - a[0]) * k, high + (eyes - high) * k, a[1] + (to[1] - a[1]) * k));
}
function goToClick() {
  const p = floorPoint(); if (!p) return;
  const wall = ray.intersectObjects(model.walls, true)[0], thing = ray.intersectObjects(model.hits, false)[0], far = p.distanceTo(persp.position);
  if ((wall && wall.distance < far - 0.05) || (thing && thing.distance < far - 0.05)) return;      // that is not the floor
  goTo([p.x, p.z]);
}
// Stands where a photo was taken, and looks the way the camera looked.
function standAt(photo) {
  const T = photo.cameraToRoom, d = [-T[8], -T[9], -T[10]], at = { at: [T[12], T[14]], high: Math.max(0.5, T[13]), turn: Math.atan2(-d[0], -d[2]), pitch: Math.asin(Math.max(-1, Math.min(1, d[1]))) };
  if (state.view !== 'walk') { setView('walk', at); return; }
  finishGlide(); dissolve(); walk.yaw = at.turn; walk.pitch = at.pitch; persp.position.set(at.at[0], at.high, at.at[1]); turnHead(); touch();
}
$('vwalk').addEventListener('click', () => setView('walk'));
$('v3d').addEventListener('click', () => setView('3d'));
$('vplan').addEventListener('click', () => setView('plan'));
$('uM').addEventListener('click', () => setUnits('m'));
$('uFt').addEventListener('click', () => setUnits('ft'));
$('theme').addEventListener('click', () => theme.toggle());
$('help').addEventListener('click', () => showDialog('keysDlg'));
$('keysClose').addEventListener('click', () => $('keysDlg').close());
$('tLeft').addEventListener('click', () => setPanel('left', !panelOpen('left')));
$('tRight').addEventListener('click', () => { if (!$('sizesDlg').hidden) closeSizes(); else setPanel('right', !panelOpen('right')); });
const layersPop = popover($('layers'), $('layersPop'), { onOpen() { $('layersPop').style.top = Math.max(8, $('tools').offsetTop + $('layers').offsetTop - 12) + 'px'; } });
Object.keys(LAYERS).forEach(k => $(LAYERS[k]).addEventListener('change', () => setLayer(k, isOn($(LAYERS[k])))));
$('select').addEventListener('click', () => setRuler(false));
$('ruler').addEventListener('click', () => setRuler(!rule.on));
$('fit').addEventListener('click', fitView);
$('undo').addEventListener('click', undo);
$('reset').addEventListener('click', clearAll);
$('save').addEventListener('click', saveDesign);
$('dname').addEventListener('keydown', ev => { if (ev.key === 'Enter') saveDesign(); });
const cmp = $('compare');
cmp.addEventListener('pointerdown', () => { if (!cmp.disabled) { state.showBase = true; rebuild(); } });
['pointerup', 'pointerleave', 'blur'].forEach(t => cmp.addEventListener(t, () => { if (state.showBase) { state.showBase = false; rebuild(); } }));

// ---------- adding furniture ----------

function addThing(e) {
  const near = state.view === 'walk' ? persp.position.clone().add(new THREE.Vector3(-Math.sin(walk.yaw), 0, -Math.cos(walk.yaw)).multiplyScalar(2)) : controls().target;
  e.at = freeSpot(near.x, near.z, e.size[0], e.size[2]);
  state.edits.push(Object.assign({ op: 'add', yaw: 0 }, e)); $('addDlg').close();
  recompute(); select(state.room.objects[state.room.objects.length - 1].id);
  say('Added. Drag it into place; R turns it.'); toast('Added ' + nameOf(state.selected).toLowerCase());
}
const sizeOfItem = s => (feet() ? len(s[0]) + ' × ' + len(s[2]) + ' × ' + len(s[1]) : f2(s[0]) + ' × ' + f2(s[2]) + ' × ' + f2(s[1]) + ' m');
let drawn = false;
function drawCatalogue() {
  if (drawn) return; drawn = true;
  const r = new THREE.WebGLRenderer({ antialias: true, alpha: true, preserveDrawingBuffer: true }), sc = new THREE.Scene(); r.setPixelRatio(2); r.setSize(132, 96); r.shadowMap.enabled = true; r.shadowMap.type = THREE.PCFSoftShadowMap;
  const cam = new THREE.PerspectiveCamera(28, 132 / 96, 0.05, 60), l = light(r, sc);
  CATALOGUE.forEach(([group, items]) => {
    $('shop').append(el('h3', null, group)); const grid = el('div', { className: 'shop' }); $('shop').append(grid);
    items.forEach(([name, kind, size, color, elevation]) => {
      const g = furniture({ kind, label: kind, size, center: [0, size[1] / 2, 0], color }, color || '#4c7a45'); sc.add(g); shine(l, new THREE.Vector3(0, size[1] / 2, 0), Math.hypot(...size));
      const R = Math.hypot(...size) / 2, far = R / Math.sin(14 * RAD) * 1.02; cam.position.set(far * 0.5, size[1] / 2 + far * 0.42, far * 0.76); cam.lookAt(0, size[1] / 2, 0); r.render(sc, cam);
      const b = el('button', { className: 'item', type: 'button' }); b.append(el('img', { src: r.domElement.toDataURL(), alt: '' }), el('span', null, name), el('small', { 'data-size': JSON.stringify(size) }, sizeOfItem(size))); clear(g); sc.remove(g);
      b.addEventListener('click', () => { const e = { kind, size: size.slice() }; if (color) e.color = color; if (elevation) e.elevation = elevation; addThing(e); });
      grid.append(b);
    });
  });
  r.dispose(); r.forceContextLoss();
}
$('add').addEventListener('click', openAdd);
$('addClose').addEventListener('click', () => $('addDlg').close());
$('addGo').addEventListener('click', () => {
  const unit = feet() ? 'in' : 'm', w = parseLength($('aW').value, unit), d = parseLength($('aD').value, unit), h = parseLength($('aH').value, unit);
  if (w > 0 && d > 0 && h > 0) addThing({ kind: $('aKind').value.trim() || 'thing', size: [r3(w), r3(h), r3(d)], color: $('aColor').value });
  else $('addSaid').textContent = 'Type a width, a depth and a height, like ' + fieldText(1.2) + '.';
});

// ---------- the exchange with a language model ----------

function currentBrief() {
  const name = state.edits.length ? ($('dname').value.trim() || 'work in progress') : undefined;
  return core.brief(state.room, { photos: core.pickPhotos(state.room, 8), design: name, tape: state.tape });
}
async function planPng() {
  const pl = core.plan(state.room, { photos: core.pickPhotos(state.room, 8), design: state.edits.length ? ($('dname').value.trim() || 'work in progress') : undefined });
  const img = await loadImage(URL.createObjectURL(new Blob([core.svg(pl)], { type: 'image/svg+xml' })));
  const c = document.createElement('canvas'); c.width = pl.width; c.height = pl.height;
  c.getContext('2d').drawImage(img, 0, 0);
  return c.toDataURL('image/png');
}
// ---------- asking for a change in plain words ----------

function renderTalk() {
  const box = $('talk'); box.textContent = '';
  state.talk.forEach(t => {
    box.append(el('div', { className: 'me' }, t.request));
    const a = el('div', { className: 'it' + (t.failed ? ' bad' : '') }, t.answer); box.append(a);
    if (t.made) a.append(el('div', { className: 'hint' }, t.made));
    if (t.before) { const u = el('button', { className: 'btn small', type: 'button' }, 'Undo this'); u.addEventListener('click', () => { state.edits = t.before; t.before = null; recompute(); renderTalk(); say('Back to before that answer.'); toast('Back to before that answer'); }); a.append(u); }
  });
  box.scrollTop = box.scrollHeight;
}
const enginePick = picker($('engine'), { label: 'Which AI answers', onPick: () => engineNote() });
function engineNote() {
  const e = (state.engines || []).find(q => q.id === $('engine').value);
  $('photosLabel').style.display = e && e.photos ? '' : 'none';
  $('engineNote').textContent = !e ? '' : e.local ? 'Runs on this Mac; nothing is sent out. Local models are slower and make more mistakes.' : 'Sends the description, the plan' + (isOn($('sendPhotos')) ? ' and up to 12 photos of your home' : '') + ' to Anthropic through your Claude account.';
}
async function loadEngines() {
  try { state.engines = await (await fetch('/api/engines')).json(); } catch (e) { state.engines = []; }
  enginePick.options(state.engines.map(e => ({ value: e.id, label: e.name, hint: e.local ? 'Runs on this Mac' : 'Through your Claude account' })));
  if (!state.engines.length) { $('askGo').disabled = true; $('engine').disabled = true; $('engineNote').textContent = 'No AI found on this Mac. "Use another AI" works with any chat.'; }
  else { enginePick.set(state.engines[0].id); engineNote(); }
}
$('sendPhotos').addEventListener('change', engineNote);
async function askAI() {
  const request = $('askText').value.trim(); if (!request || state.job) return;
  const e = state.engines.find(q => q.id === $('engine').value), scanId = state.scan.id, turn = { request, answer: 'Thinking…' };
  const history = state.talk.filter(t => !t.failed).map(t => ({ request: t.request, answer: t.answer }));
  state.talk.push(turn); state.job = 'starting'; $('askText').value = ''; $('askGo').textContent = 'Stop'; renderTalk();
  const finish = (answer, failed) => { turn.answer = answer; turn.failed = failed; };
  try {
    const photos = e.photos && isOn($('sendPhotos')) ? core.pickPhotos(state.room, 12) : [];
    const brief = core.brief(state.room, { photos, design: state.edits.length ? 'work in progress' : undefined }) + coloursInWords();
    const r = await (await fetch('/api/scans/' + scanId + '/ask', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ engine: e.id, request, history, brief, planPng: e.photos ? await planPng() : null, photos: photos.map(p => p.file) }) })).json();
    if (r.error) throw new Error(r.error);
    state.job = r.job; let j;
    do { await new Promise(k => setTimeout(k, 1000)); j = await (await fetch('/api/jobs/' + r.job)).json(); turn.answer = 'Thinking… ' + (j.seconds || 0) + ' s'; if (state.scan.id === scanId) renderTalk(); } while (j.state === 'working');
    if (j.state !== 'done') throw new Error(j.error || 'no answer');
    if (state.scan.id !== scanId) return;
    const parsed = core.parseEdits(j.text);
    if (!parsed) finish(j.text.slice(0, 1500), false);
    else {
      finish(parsed.notes || (parsed.edits.length ? 'Done.' : 'No changes.'), false);
      if (parsed.edits.length) {
        const n = state.edits.length; turn.before = state.edits.slice(); state.edits = state.edits.concat(parsed.edits);
        if (parsed.name && !$('dname').value.trim()) $('dname').value = String(parsed.name).slice(0, 80);
        recompute(); const mine = state.log.slice(n), ok = mine.filter(l => l.ok).length;
        turn.made = ok + ' of ' + mine.length + ' changes made in ' + j.seconds + ' s' + (state.warnings.length ? '. ' + state.warnings.length + ' warning' + (state.warnings.length > 1 ? 's' : '') + ' below' : '');
      }
    }
  } catch (err) { finish(err.message, true); }
  finally { state.job = null; $('askGo').textContent = 'Ask'; renderTalk(); }
}
function coloursInWords() {
  const c = Object.entries(state.colors); if (!c.length) return '';
  return '\n## Colours measured from the photos\n\nThe middle colour of what the camera saw on each thing, in the light of the scan (clutter on a table counts too): ' + c.map(([id, h]) => id + ' ' + h).join(', ') + '\n';
}
$('askGo').addEventListener('click', () => { if (state.job) { if (state.job !== 'starting') fetch('/api/jobs/' + state.job, { method: 'DELETE' }); } else askAI(); });
$('askText').addEventListener('keydown', ev => { if (ev.key === 'Enter' && !ev.shiftKey) { ev.preventDefault(); if (!state.job) askAI(); } });
document.querySelectorAll('.idea').forEach(b => b.addEventListener('click', () => { $('askText').value = b.textContent; $('askText').focus(); }));

$('ai').addEventListener('click', () => {
  if (!state.room) return;
  $('briefText').value = currentBrief(); $('said1').textContent = ''; $('said2').textContent = ''; $('replyLog').textContent = '';
  showDialog('aiDlg');
});
$('aiClose').addEventListener('click', () => $('aiDlg').close());
$('copyBrief').addEventListener('click', async () => {
  const s = $('said1'), done = () => { s.className = 'said good'; s.textContent = 'Copied. Paste it into any chat.'; toast('Copied the description'); };
  try { await navigator.clipboard.writeText($('briefText').value); done(); }
  catch (e) {
    $('briefText').select();
    if (document.execCommand('copy')) done();
    else { s.className = 'said bad'; s.textContent = 'The browser blocked copying. The text is selected: press ⌘C.'; }
  }
});
$('bundle').addEventListener('click', async () => {
  const s = $('said1'); s.className = 'said'; s.textContent = 'Writing files…';
  try {
    const r = await (await fetch('/api/scans/' + state.scan.id + '/bundle', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ brief: $('briefText').value, planPng: await planPng(), photos: core.pickPhotos(state.room, 8).map(p => p.file), reveal: !window.ROOMPRINT_QUIET }) })).json();
    s.className = 'said good'; s.textContent = r.files.length + ' files in ' + r.dir + ' (opened in Finder). Drag them into the chat.';
  } catch (e) { s.className = 'said bad'; s.textContent = 'Could not write the files: ' + e.message; }
});
$('applyReply').addEventListener('click', () => {
  const s = $('said2'), parsed = core.parseEdits($('replyText').value), logEl = $('replyLog'); logEl.textContent = '';
  if (!parsed) { s.className = 'said bad'; s.textContent = 'No list of changes found. The answer needs the JSON block with "edits".'; return; }
  const before = isOn($('replace')) ? 0 : state.edits.length;
  state.edits = (before ? state.edits : []).concat(parsed.edits);
  if (parsed.name && !$('dname').value.trim()) $('dname').value = String(parsed.name).slice(0, 80);
  recompute();
  const mine = state.log.slice(before), failed = mine.filter(l => !l.ok).length;
  s.className = 'said ' + (failed ? 'bad' : 'good');
  s.textContent = (mine.length - failed) + ' of ' + mine.length + ' changes made' + (state.warnings.length ? ', ' + state.warnings.length + ' warning' + (state.warnings.length > 1 ? 's' : '') : '') + '.';
  mine.forEach(l => logEl.append(el('li', { className: l.ok ? '' : 'bad' }, told(l))));
  state.warnings.forEach(w => logEl.append(el('li', { className: 'warn' }, told(w))));
  if (parsed.notes) logEl.append(el('li', { className: 'quiet' }, 'Its notes: ' + parsed.notes));
  $('briefText').value = currentBrief();
});

// ---------- every frame ----------

const v = new THREE.Vector3(), sig = new Float64Array(35);
// True when the camera, the page or what is drawn over the room changed since the last look.
function changed(cam) {
  const a = cam.matrixWorld.elements, b = cam.projectionMatrix.elements, w = stage.clientWidth, h = stage.clientHeight; let diff = false;
  for (let i = 0; i < 16; i++) { if (sig[i] !== a[i]) { sig[i] = a[i]; diff = true; } if (sig[16 + i] !== b[i]) { sig[16 + i] = b[i]; diff = true; } }
  if (sig[32] !== ver || sig[33] !== w || sig[34] !== h) { sig[32] = ver; sig[33] = w; sig[34] = h; diff = true; }
  return diff;
}
// Draws everything that is not on the page yet as it is at this moment. `seconds` have passed since the last time.
let empty = false, stirring = false;          // stirring: a wall is still fading, or coming back
function picture(seconds) {
  const cam = camera(), flat = flatLook(), points = gCloud.visible;
  cam.updateMatrixWorld();
  const moved = changed(cam); stirring = model.see(flat ? null : cam.position, state.view === 'walk', seconds);
  if (!moved && !stirring) return;
  if (!flat || points) {
    if (points) {
      model.walls.forEach(w => { const p = cloudWalls.get(w.userData.id); if (p) p.visible = flat || !w.userData.hidden; });
      cloudMaterial.uniforms.uOrtho.value = cam === ortho;
      cloudMaterial.uniforms.uScale.value = cv.height / (2 * Math.tan(persp.fov * RAD / 2));
      cloudMaterial.uniforms.uPx.value = cv.height * ortho.zoom / (ortho.top - ortho.bottom);
    }
    model.group.visible = gGhosts.visible = gPhotos.visible = !flat;          // on the plan only the measured points come from here: the rest is drawn
    // On the plan the room is hidden, so its shadows wait for the next look at it in 3D.
    const later = flat && renderer.shadowMap.needsUpdate; if (later) renderer.shadowMap.needsUpdate = false;
    renderer.render(scene, cam); empty = false;
    if (later) renderer.shadowMap.needsUpdate = true;
  } else if (!empty) { renderer.clear(); empty = true; }
  if (!moved) return;
  drawOver();
  if (state.view === 'walk') drawMini();
  const w = stage.clientWidth, h = stage.clientHeight, named = !flat && state.view !== 'walk';
  labels.forEach(l => {
    v.copy(l.at).project(cam);
    const vis = named && v.z < 1 && v.z > -1;
    l.el.style.display = vis ? '' : 'none';
    if (vis) l.el.style.transform = 'translate(' + n1((v.x + 1) / 2 * w) + 'px,' + n1((1 - v.y) / 2 * h) + 'px) translate(-50%,-100%)';
  });
}
let then = performance.now();
function frame() {
  requestAnimationFrame(frame);
  const now = performance.now(), dt = Math.min(0.1, (now - then) / 1000); then = now;
  stepGlide(now);
  if (state.view === 'walk') {
    const k = c => walk.keys.has(c), f = (k('KeyW') || k('ArrowUp') ? 1 : 0) - (k('KeyS') || k('ArrowDown') ? 1 : 0), r = (k('KeyD') ? 1 : 0) - (k('KeyA') ? 1 : 0), on = f || r;
    walk.yaw += ((k('ArrowLeft') || k('KeyQ') ? 1 : 0) - (k('ArrowRight') || k('KeyE') ? 1 : 0)) * dt * 1.6;
    // Setting off and stopping take a moment, as they do for a person; walls and furniture are in the way.
    const go = walk.go = walk.go || [0, 0], c = Math.cos(walk.yaw), n = Math.sin(walk.yaw), l = Math.hypot(f, r) || 1, want = [(-n * f + c * r) / l * 1.7, (-c * f - n * r) / l * 1.7], soon = 1 - Math.exp(-dt * 12);
    go[0] += (want[0] - go[0]) * soon; go[1] += (want[1] - go[1]) * soon;
    if (on && glideNow) finishGlide();
    if (Math.hypot(go[0], go[1]) > 0.01) {
      const p = ground().go.step([persp.position.x, persp.position.z], [go[0] * dt, go[1] * dt]); persp.position.x = p[0]; persp.position.z = p[1];
      if (on) persp.position.y += (ground().look.eyes - persp.position.y) * soon;          // from where a photo was taken back to one's own height
    }
    turnHead();
  } else if (!morph && !glideNow) controls().update();
  picture(dt);
}

// For tests and for the curious: window.roomprint.state, .select(id), .pushEdit(edit) ...
// `live` is the thing being dragged: where it is, what it caught on, its gaps to the walls. `names` are the
// boxes of the names on the plan, in pixels of the stage: left, top, right, bottom.
window.roomprint = {
  state, core, select, pushEdit, recompute, setView, loadScan, buildCloud, scene, camera, renderer, model, settled, focusOn, fitView, setUnits, setLayer, standAt,
  gapsOf(id) { const o = state.room && core.find(state.room, id); return o && o.size ? wallGaps(core, state.room, boxOf(core.footprint(o))) : null; },
  get live() { return live; }, get names() { return written; }
};

(async function start() {
  decorate(); tips(); switches(); pills(); dialogs(); themeLook();
  ['left', 'right'].forEach(side => setPanel(side, store.get('panel.' + side, true) !== false));
  Object.keys(LAYERS).forEach(k => setOn($(LAYERS[k]), !!state.layers[layerKey(k)]));
  setUnits(state.units);
  loadEngines();
  try { state.scans = await (await fetch('/api/scans')).json(); } catch (e) { state.scans = []; }
  fillScans();
  frame();
  const want = decodeURIComponent(location.hash.slice(1));
  const first = state.scans.find(s => s.id === want) || state.scans.find(s => s.kind === 'scan' && !s.error) || state.scans[0];
  await loadScan(first && first.id);
})();
