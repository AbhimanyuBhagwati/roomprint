// The pictures of a room's real surfaces, for the viewer: the floor with the rug on it, the walls,
// what was seen in the windows, the cabinet fronts (surfaces.json in FORMAT.md says more).
//
// The phone makes them for its own scans, and they come over with a scan. For one that has none, or
// whose plan has changed since, the phone's own code makes them here. It is built the first time it is
// needed, which takes about twenty seconds, so all of this goes on beside the server, one room after
// the other, and nothing waits for it. A Mac without Xcode shows what the phone made, or plain colours.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const RESOURCES = path.join(ROOT, 'ios/Roomprint/Resources');
const SOURCES = ['ios/Roomprint/Scan/Whole.swift', 'ios/Roomprint/Scan/Surfaces.swift', 'ios/Roomprint/Model/RoomShape.swift', 'tools/surfaces.swift'].map(f => path.join(ROOT, f));
const XCODE = '/Applications/Xcode.app/Contents/Developer';
const NO_XCODE = 'Putting the photos on the room needs Xcode, Apple’s free developer app, on this Mac.';

// Runs a program without holding anything up. `say` gets each line it prints.
function run(program, args, opts) {
  return new Promise(resolve => {
    const child = spawn(program, args, { env: opts.env || process.env, stdio: ['pipe', 'pipe', 'pipe'] });
    let rest = '', wrong = '';
    child.stdout.on('data', d => { const lines = (rest + d).split('\n'); rest = lines.pop(); if (opts.say) lines.forEach(opts.say); });
    child.stderr.on('data', d => { wrong = (wrong + d).slice(-4000); });
    child.on('error', e => resolve({ ok: false, why: e.message }));
    child.on('close', code => resolve({ ok: code === 0, why: wrong.trim() }));
    child.stdin.on('error', () => {});          // it may have ended before it read everything
    child.stdin.end(opts.input || '');
  });
}

// The program, kept with this Mac's other throw-away files under the sum of what it is built from.
// Null when this Mac cannot build it.
let tool = null;
function built(first) {
  if (!tool) {
    const sum = require('crypto').createHash('sha256');
    SOURCES.forEach(f => sum.update(fs.readFileSync(f)));
    const dir = process.env.ROOMPRINT_CACHE || path.join(os.homedir(), 'Library/Caches/Roomprint'), at = path.join(dir, 'surfaces-' + sum.digest('hex').slice(0, 16));
    tool = (async () => {
      if (fs.existsSync(at)) return at;
      first();
      const part = at + '.' + process.pid;
      fs.mkdirSync(dir, { recursive: true });
      const made = await run('xcrun', ['--sdk', 'macosx', 'swiftc', '-O', '-wmo', '-parse-as-library', ...SOURCES, '-o', part], { env: fs.existsSync(XCODE) ? Object.assign({}, process.env, { DEVELOPER_DIR: XCODE }) : process.env });
      if (!made.ok) { fs.rmSync(part, { force: true }); return null; }
      fs.readdirSync(dir).filter(f => /^surfaces-[0-9a-f]{16}$/.test(f)).forEach(f => fs.rmSync(path.join(dir, f), { force: true }));
      fs.renameSync(part, at);
      return at;
    })().catch(() => null);
  }
  return tool;
}

const jobs = new Map();          // where the pictures go → what is known about them
let line = Promise.resolve();

const time = file => { try { return fs.statSync(file).mtimeMs; } catch (e) { return 0; } };
function there(into) {
  try {
    const made = JSON.parse(fs.readFileSync(path.join(into, 'surfaces.json'), 'utf8'));
    return made.format === 'roomprint-surfaces' && made.photos !== 0 && [made.floor, made.fronts].concat(made.walls || []).every(s => !s || !s.file || time(path.join(into, s.file)));
  } catch (e) { return false; }
}

// How it stands with the pictures of a scan, and the work begun when there is any:
//   { state: 'ready' }                      they are there
//   { state: 'making', part, first }         0 to 1; `first`: the program itself is being built
//   { state: 'none', why }                   there are none, and there will be none
// `plan()` gives the room.json they have to fit.
function look(from, into, plan) {
  const key = () => ['raw', 'alignment', 'lidar', 'edges'].map(k => time(path.join(from, k + '.json'))).concat(time(path.join(into, 'surfaces.json'))).join(' ');
  const have = jobs.get(into);
  if (have && (have.state === 'making' || have.key === key())) return tell(have);
  const job = { state: 'making', part: 0, first: false, why: null, key: null };
  jobs.set(into, job);
  line = line.then(async () => {
    const program = await built(() => { job.first = true; });
    job.first = false;
    if (!program) { job.state = there(into) ? 'ready' : 'none'; job.why = NO_XCODE; return; }
    const got = await run(program, [RESOURCES, 'make', from, into, '--room', '-', '--if-wanted', '--steps'], { input: plan(), say: s => { if (/^[01]\.\d\d$/.test(s)) job.part = Number(s); } });
    job.state = got.ok && there(into) ? 'ready' : 'none'; job.why = got.why || 'No photo shows a surface of the room.';
  }).catch(e => { job.state = 'none'; job.why = String(e.message || e); }).then(() => { job.key = key(); });
  return tell(job);
}
function tell(job) { return job.state === 'making' ? { state: job.state, part: job.part, first: job.first } : job.state === 'none' ? { state: job.state, why: job.why } : { state: job.state }; }

module.exports = { look };
