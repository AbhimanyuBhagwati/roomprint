// The floor as somebody who stands on it knows it (the phone's Ground.swift): where the walls and
// the furniture are, how far one can see from a place, and where there is room to stand.

const RAD = Math.PI / 180, dot = (a, b) => a[0] * b[0] + a[1] * b[1];

export class Ground {
  // `shape` is what roomprint-shapes.js makes of a room. `doors`: whether one can walk through a closed door.
  constructor(shape, doors) {
    this.outline = shape.floor.outline; this.bounds = shape.bounds;
    this.eyes = Math.max(0.8, Math.min(1.6, shape.top - 0.4));          // how high the eyes of somebody in this room are
    this.sides = [];          // walls and closed doors, and what else nobody can look over: [a, b]
    this.blocks = [];
    this.rim = this.outline.map((p, i) => [p, this.outline[(i + 1) % this.outline.length]]);          // where the floor ends
    shape.walls.filter(w => w.y0 < 1).forEach(w => {
      const a = w.yaw * RAD, on = x => [w.at[0] + Math.cos(a) * x, w.at[1] - Math.sin(a) * x]; let from = w.x0;
      // An open doorway is a gap in it.
      w.holes.filter(h => (!h.fill || (doors && h.fill === 'leaf')) && h.y0 < 0.1 && h.y1 > 1.7).sort((m, n) => m.x0 - n.x0).forEach(h => { if (h.x0 > from) this.sides.push([on(from), on(h.x0)]); from = Math.max(from, h.x1); });
      if (from < w.x1) this.sides.push([on(from), on(w.x1)]);
    });
    shape.things.filter(t => t.at[1] < 1).forEach(t => {
      const a = t.yaw * RAD, b = { at: [t.at[0], t.at[2]], x: [Math.cos(a), -Math.sin(a)], z: [Math.sin(a), Math.cos(a)], half: [t.size[0] / 2, t.size[2] / 2], tall: t.at[1] + t.size[1] };
      this.blocks.push(b); if (b.tall <= this.eyes - 0.1) return;
      const at = (i, j) => [0, 1].map(k => b.at[k] + b.x[k] * b.half[0] * i + b.z[k] * b.half[1] * j), c = [at(-1, -1), at(1, -1), at(1, 1), at(-1, 1)];
      c.forEach((p, i) => this.sides.push([p, c[(i + 1) % 4]]));
    });
  }
  // Whether a place is on this floor.
  has(p) {
    let inside = false;
    for (let i = 0, o = this.outline, j = o.length - 1; i < o.length; j = i++) { const a = o[i], b = o[j]; if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) inside = !inside; }
    return inside;
  }
  // How far it is from here to the nearest wall or piece of furniture.
  room(p) {
    let best = Infinity;
    for (const [a, b] of this.sides) { const dx = b[0] - a[0], dz = b[1] - a[1], t = Math.min(1, Math.max(0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / Math.max(1e-6, dx * dx + dz * dz))); best = Math.min(best, Math.hypot(p[0] - a[0] - dx * t, p[1] - a[1] - dz * t)); }
    for (const b of this.blocks) { const d = [p[0] - b.at[0], p[1] - b.at[1]]; best = Math.min(best, Math.hypot(Math.max(0, Math.abs(dot(d, b.x)) - b.half[0]), Math.max(0, Math.abs(dot(d, b.z)) - b.half[1]))); }
    return best;
  }
  // How far one can see from here, at the height of the eyes. Through a doorway that leads out of the scan there is nothing to see.
  sight(p, d, most) {
    let best = most;
    for (const list of [this.sides, this.rim]) for (const [a, b] of list) {
      const ex = b[0] - a[0], ez = b[1] - a[1], wx = a[0] - p[0], wz = a[1] - p[1], cross = d[0] * ez - d[1] * ex; if (Math.abs(cross) <= 1e-6) continue;
      const t = (wx * ez - wz * ex) / cross, u = (wx * d[1] - wz * d[0]) / cross; if (t > 0 && u >= 0 && u <= 1 && t < best) best = t;
    }
    return best;
  }
  // How far one can go from here before something stands in the way, high or low.
  way(p, d, most) {
    let best = most;
    for (const b of this.blocks) {
      const w = [p[0] - b.at[0], p[1] - b.at[1]], o = [dot(w, b.x), dot(w, b.z)], v = [dot(d, b.x), dot(d, b.z)]; let near = 0, far = best, met = true;
      for (let a = 0; a < 2 && met; a++) {
        if (Math.abs(v[a]) < 1e-6) { if (Math.abs(o[a]) > b.half[a]) met = false; continue; }
        const s = (-b.half[a] - o[a]) / v[a], t = (b.half[a] - o[a]) / v[a]; near = Math.max(near, Math.min(s, t)); far = Math.min(far, Math.max(s, t)); if (near > far) met = false;
      }
      if (met) best = Math.min(best, near);
    }
    return best;
  }
  // Where to stand first, and which way to look, to see the most of the place: `wide` is how much one sees at
  // once, in radians. There is floor in front of one there, and not the back of a cupboard. Of two places
  // that are as good, the one that looks the way `turn` does.
  best(wide, turn) {
    const steps = 48, each = 2 * Math.PI / steps, reach = Math.max(1, Math.round(wide / 2 / each)), ways = Array.from({ length: steps }, (_, i) => [-Math.sin(i * each), -Math.cos(i * each)]), b = this.bounds; let best = null;
    for (const grid of [0.35, 0.15]) {
      if (best) break;
      for (let x = b[0] + grid / 2; x < b[2]; x += grid) for (let z = b[1] + grid / 2; z < b[3]; z += grid) {
        const p = [x, z]; if (!this.has(p) || this.room(p) < Ground.reach) continue;
        const far = ways.map(d => this.sight(p, d, 7)), open = ways.map(d => this.way(p, d, 1.8)), seen = new Array(steps).fill(0);
        for (const q of this.blocks) {                       // what stands where it can be seen
          const dx = q.at[0] - x, dz = q.at[1] - z, l = Math.hypot(dx, dz); if (l <= 0.9 || l >= 7) continue;
          const way = (Math.round(Math.atan2(-dx, -dz) / each) + steps) % steps; if (far[way] > l - Math.max(q.half[0], q.half[1]) - 0.1) seen[way]++;
        }
        for (let way = 0; way < steps; way++) {
          let score = 0, front = 1.8;
          for (let i = -reach; i <= reach; i++) { const k = (way + i + steps) % steps; score += far[k] * far[k] * each / 2 + seen[k] * 1.4; front = Math.min(front, open[k]); }
          score *= 0.25 + 0.75 * front / 1.8;
          let off = Math.abs(way * each - turn) % (2 * Math.PI); if (off > Math.PI) off = 2 * Math.PI - off;
          score *= 1 - 0.18 * off / Math.PI;
          if (!best || score > best.score) best = { score, at: p, turn: way * each };
        }
      }
    }
    return best || { at: [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2], turn };
  }
  // The place nearest to `p` where one can stand.
  free(p) {
    if (this.has(p) && this.room(p) >= Ground.reach) return p;
    for (let r = 0.1; r <= 1.6; r += 0.1) {
      const n = Math.max(8, Math.floor(r * 40)); let best = null;
      for (let i = 0; i < n; i++) { const a = i / n * 2 * Math.PI, q = [p[0] + Math.cos(a) * r, p[1] + Math.sin(a) * r]; if (!this.has(q)) continue; const s = this.room(q); if (s >= Ground.reach && (!best || s > best.s)) best = { q, s }; }
      if (best) return best.q;
    }
    return null;
  }
  // A step from `p` by `d`: as far as walls and furniture allow, along them where they are in the way.
  step(p, d) {
    const now = this.room(p), on = q => this.has(q) && (this.room(q) >= 0.22 || this.room(q) > now);
    return [[p[0] + d[0], p[1] + d[1]], [p[0] + d[0], p[1]], [p[0], p[1] + d[1]]].find(on) || p;
  }
}
Ground.reach = 0.35;          // nobody is set down closer to a wall or a cupboard than this
