#!/usr/bin/env node
// How a phone's depth maps lie on its photos.
//
//   node tools/depth-offset.js SCAN-FOLDER [SCAN-FOLDER ...]
//
// A depth map has 256 by 192 pixels, its photo 1920 by 1440, and the two do not lie exactly on
// each other. For every sharp jump in depth (something near in front of something far) that
// runs straight over at least 12 rows, this looks for the strongest line across it in the photo
// and notes how far that is from the middle of the jump. A jump met from the left and one met
// from the right tell a shift of the whole map apart from near things looking a little thick.
// What it prints goes into DEPTH_OFFSET in roomprint-core.js, under the phone's model name.
// The photos are opened with macOS's own `sips`; a scan of 160 photos takes about 20 seconds.
const fs = require('fs'), os = require('os'), path = require('path'), { execFileSync } = require('child_process');

const dirs = process.argv.slice(2);
if (!dirs.length) { console.error('usage: node tools/depth-offset.js SCAN-FOLDER ...'); process.exit(2); }
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'roomprint-offset-'));
const median = (a, q) => { a = a.slice().sort((x, y) => x - y); return a[Math.min(a.length - 1, Math.floor((q || 0.5) * a.length))]; };

// The photo as brightness, one byte a pixel.
function brightness(file) {
  const out = path.join(tmp, 'photo.bmp');
  execFileSync('/usr/bin/sips', ['-s', 'format', 'bmp', file, '--out', out], { stdio: 'ignore' });
  const b = fs.readFileSync(out), at = b.readUInt32LE(10), w = b.readInt32LE(18), h = b.readInt32LE(22), n = b.readUInt16LE(28) >> 3, row = (w * n + 3) & ~3, up = h > 0, H = Math.abs(h), g = new Uint8Array(w * H);
  for (let y = 0; y < H; y++) for (let x = 0; x < w; x++) { const i = at + (up ? H - 1 - y : y) * row + x * n; g[y * w + x] = (b[i] * 29 + b[i + 1] * 150 + b[i + 2] * 77) >> 8; }
  return { g, w, h: H };
}

const found = { '+u': [], '-u': [], '+v': [], '-v': [] };
let device = null, photos = 0;
for (const dir of dirs) {
  const raw = JSON.parse(fs.readFileSync(path.join(dir, 'raw.json'), 'utf8')); device = raw.device || device;
  for (const p of raw.photos || []) {
    if (!p.depth || p.rotation !== 90) continue;
    const [w, h] = p.depth.size, b = fs.readFileSync(path.join(dir, p.depth.file)), D = new Float32Array(b.buffer.slice(b.byteOffset, b.byteOffset + w * h * 4));
    const pic = brightness(path.join(dir, p.file)), step = p.imageSize[0] / w, S = pic.h / p.imageSize[0]; photos++;
    // a place on the depth map, in the photo that was turned upright
    const look = (u, v) => {
      const x = (p.imageSize[1] - (v + 0.5) * step) * S - 0.5, y = (u + 0.5) * step * S - 0.5, x0 = Math.floor(x), y0 = Math.floor(y), a = x - x0, c = y - y0, g = pic.g, W = pic.w;
      return x0 < 0 || y0 < 0 || x0 >= W - 1 || y0 >= pic.h - 1 ? NaN : (g[y0 * W + x0] * (1 - a) + g[y0 * W + x0 + 1] * a) * (1 - c) + (g[(y0 + 1) * W + x0] * (1 - a) + g[(y0 + 1) * W + x0 + 1] * a) * c;
    };
    for (const [di, dj, name] of [[1, 0, '+u'], [-1, 0, '-u'], [0, 1, '+v'], [0, -1, '-v']]) {
      const lines = di ? h : w, len = di ? w : h, U = (l, k) => di ? (di > 0 ? k : w - 1 - k) : l, V = (l, k) => dj ? (dj > 0 ? k : h - 1 - k) : l, jumps = [];
      for (let l = 3; l < lines - 3; l++) {
        const f = k => D[V(l, k) * w + U(l, k)], here = jumps[l] = [];
        for (let k = 6; k < len - 10; k++) {
          const s = f(k + 1) - f(k); if (!(f(k) > 0.3 && f(k) < 4 && s > 0.08) || f(k) - f(k - 1) > s || f(k + 2) - f(k + 1) > s) continue;
          const near = f(k - 4), far = f(k + 5);                                      // level on both sides of the jump
          if (!(far - near > 0.3 && far < 4.8 && Math.abs(f(k - 5) - near) < 0.03 && Math.abs(f(k - 3) - near) < 0.05 && Math.abs(f(k + 6) - far) < 0.06 && Math.abs(f(k + 4) - far) < 0.08)) continue;
          for (let q = k - 4, half = (near + far) / 2; q < k + 5; q++) if (f(q) < half && f(q + 1) >= half) { here.push({ at: q + (half - f(q)) / (f(q + 1) - f(q)), near }); break; }
          k += 5;
        }
      }
      const used = new Set();
      for (let l = 3; l < lines - 3; l++) for (const first of jumps[l]) {
        if (used.has(first)) continue;
        const chain = [[l, first]];
        for (let m = l + 1, cur = first; ; m++) { const next = (jumps[m] || []).find(q => !used.has(q) && Math.abs(q.at - cur.at) < 1.2 && Math.abs(q.near - cur.near) < 0.05); if (!next) break; used.add(next); chain.push([m, next]); cur = next; }
        if (chain.length < 12 || Math.abs(chain[chain.length - 1][1].at - first.at) / chain.length > 0.7) continue;
        const N = 61, change = new Float64Array(N); let rows = 0;
        for (const [m, e] of chain) {
          const v = []; for (let i = 0; i < N; i++) { const k = e.at + (i - 30) / step; v.push(look(di ? (di > 0 ? k : w - 1 - k) : m, dj ? (dj > 0 ? k : h - 1 - k) : m)); }
          if (v.some(isNaN)) continue; rows++;
          for (let i = 2; i < N - 2; i++) change[i] += Math.abs(v[i + 2] + v[i + 1] - v[i - 1] - v[i - 2]);
        }
        let best = 2, sum = 0; for (let i = 2; i < N - 2; i++) { sum += change[i]; if (change[i] > change[best]) best = i; }
        if (rows >= 12 && change[best] / rows >= 25 && change[best] / (sum / (N - 4)) >= 2.2 && Math.abs(best - 30) < 23) found[name].push((best - 30) / step);
      }
    }
  }
}
fs.rmSync(tmp, { recursive: true, force: true });
const count = Object.values(found).reduce((n, a) => n + a.length, 0);
if (Object.values(found).some(a => a.length < 20)) { console.log('Only ' + count + ' clear edges in ' + photos + ' photos: too few to say. Scan more furniture against a plain background.'); process.exit(1); }
const m = Object.fromEntries(Object.entries(found).map(([k, a]) => [k, median(a)])), r = v => (Math.round(v * 100) / 100).toFixed(2);
console.log((device || 'this phone') + ': ' + count + ' edges in ' + photos + ' photos');
console.log('  offset, long side   ' + r((m['+u'] - m['-u']) / 2) + ' depth pixels    (near things look ' + r(-(m['+u'] + m['-u']) / 2) + ' thicker on each side)');
console.log('  offset, short side  ' + r((m['+v'] - m['-v']) / 2) + ' depth pixels    (near things look ' + r(-(m['+v'] + m['-v']) / 2) + ' thicker on each side)');
