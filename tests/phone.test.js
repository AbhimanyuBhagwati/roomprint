// Checks what `roomprint pull` and `roomprint phone` do with a phone that is out of reach, has
// no app, breaks off, or has only a little that is new. No phone is needed: a script stands in
// for Xcode's `xcrun`, answers the way it was seen to answer, and notes what it was asked.
const assert = require('assert'), fs = require('fs'), os = require('os'), path = require('path');
const { spawnSync } = require('child_process');
const ROOT = path.resolve(__dirname, '..'), SAMPLE = path.join(__dirname, 'room');
let passed = 0;
function test(name, fn) {
  try { fn(); passed++; console.log('  ok   ' + name); }
  catch (e) { console.log('  FAIL ' + name + '\n       ' + e.message); process.exitCode = 1; }
}
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'roomprint-phone-test-')), far = path.join(tmp, 'phone'), mac = path.join(tmp, 'mac'), asked = path.join(tmp, 'asked.txt'), work = path.join(tmp, 'work');
fs.mkdirSync(path.join(tmp, 'bin')); fs.mkdirSync(far); fs.mkdirSync(work);
fs.writeFileSync(path.join(tmp, 'bin/xcrun'), `#!${process.execPath}
const fs = require('fs'), path = require('path'), a = process.argv.slice(2), after = f => a[a.indexOf(f) + 1], mode = process.env.STUB_MODE, far = process.env.STUB_PHONE;
fs.appendFileSync(process.env.STUB_ASKED, a.join(' ') + '\\n');
const fail = s => { process.stderr.write(s); process.exit(1); };
if (a.includes('list')) fs.writeFileSync(after('--json-output'), JSON.stringify({ result: { devices: [{ identifier: 'ID-1', deviceProperties: { name: 'Test Phone' }, hardwareProperties: { platform: 'iOS', reality: 'physical', udid: 'U-1' }, connectionProperties: { tunnelState: 'disconnected' } }] } }));
else if (a.includes('files')) {
  if (mode === 'away') fail('ERROR: The device is not available. (com.apple.dt.CoreDeviceError error 4000 (0xFA0))');
  if (mode === 'no-app') fail('ERROR: The system failed to get a list of files. The operation couldn\\u2019t be completed. (ContainerLookupErrorDomain error -1.)');
  if (mode === 'no-scans') fail('ERROR: The file \\u201cscans\\u201d couldn\\u2019t be opened because there is no such file. (NSCocoaErrorDomain error 260 (0x104))');
  const files = fs.readdirSync(far, { recursive: true }).map(f => ({ f, st: fs.statSync(path.join(far, f)) })).map(({ f, st }) => ({ relativePath: f, name: f, resources: { isDirectory: st.isDirectory() }, metadata: { size: st.size, lastModDate: st.mtime.toISOString() } }));
  fs.writeFileSync(after('--json-output'), JSON.stringify({ result: { files } }));
} else if (a.includes('copy')) {
  const rel = after('--source').replace('Documents/scans/', ''), to = after('--destination');
  if (mode === 'breaks') { fs.mkdirSync(path.join(to, 'photos'), { recursive: true }); fs.writeFileSync(path.join(to, 'raw.json'), '{"half'); fail('ERROR: The connection was interrupted.'); }
  fs.cpSync(path.join(far, rel), to, { recursive: true, preserveTimestamps: true });
}
`, { mode: 0o755 });
fs.writeFileSync(path.join(tmp, 'bin/xcodebuild'), '#!/bin/sh\necho "x.xcodeproj: error: Signing for \\"Roomprint\\" requires a development team."\necho "** BUILD FAILED **"\nexit 65\n', { mode: 0o755 });
function run(cmd, mode) {
  fs.writeFileSync(asked, '');
  const env = Object.assign({}, process.env, { PATH: path.join(tmp, 'bin') + ':' + process.env.PATH, ROOMPRINT_HOME: mac, STUB_MODE: mode || '', STUB_PHONE: far, STUB_ASKED: asked, TMPDIR: work, ROOMPRINT_TEAM: 'TEAM' });
  delete env.ROOMPRINT_PULL_FROM;
  const r = spawnSync(process.execPath, [path.join(ROOT, 'tools/roomprint'), cmd, '--steps'], { env, encoding: 'utf8' });
  const steps = r.stdout.trim().split('\n').map(l => JSON.parse(l));
  return { last: steps[steps.length - 1], steps, code: r.status, copied: fs.readFileSync(asked, 'utf8').split('\n').filter(l => l.includes(' copy ')).map(l => /--source Documents\/scans\/(\S+)/.exec(l)[1]) };
}
const here = f => path.join(mac, 'scans', f);

test('a phone that does not answer: says which, and what to do', () => {
  const r = run('pull', 'away');
  assert.deepStrictEqual([r.last.step, r.code], ['failed', 1]);
  assert.strictEqual(r.last.why, 'Test Phone could not be reached. Connect it with its cable and unlock it.');
});
test('a phone without the app, and one with the app but no scans yet', () => {
  assert.strictEqual(run('pull', 'no-app').last.why, 'Roomprint is not on Test Phone yet.');
  const r = run('pull', 'no-scans');
  assert.deepStrictEqual([r.last.step, r.last.scans, r.code], ['done', [], 0]);
});
fs.cpSync(SAMPLE, path.join(far, 'room-a'), { recursive: true, filter: f => !/designs|tape\.json/.test(f) });
test('a copy that breaks off leaves nothing half-done on the Mac', () => {
  const r = run('pull', 'breaks');
  assert.ok(/was cut short/.test(r.last.why) && /nothing was changed here/.test(r.last.why), r.last.why);
  assert.ok(!fs.existsSync(here('room-a')), 'half a scan was taken in');
  assert.deepStrictEqual(fs.readdirSync(work), [], 'the half that came over was left lying about');
});
test('a new scan comes over whole, in one go, and is measured', () => {
  const r = run('pull');
  assert.deepStrictEqual([r.last.step, r.last.added, r.copied], ['done', ['room-a'], ['room-a']]);
  assert.ok(fs.existsSync(here('room-a/lidar.json')) && fs.existsSync(here('room-a/photos/01.png')));
  assert.ok(r.steps.some(s => s.step === 'copying' && s.of > 20) && r.steps.some(s => s.step === 'measuring'));
});
test('what an older app made of a scan does not stay beside what is worked out here', () => {
  const old = path.join(tmp, 'room-old'), at = f => here('room-old/' + f);
  fs.cpSync(SAMPLE, old, { recursive: true, filter: f => !/designs|tape\.json/.test(f) });
  ['summary.json', 'drawing.json', 'share.json', 'built.json', 'floorplan.png', 'room.json', 'ROOM.md'].forEach(f => fs.writeFileSync(path.join(old, f), 'from an older app'));
  const env = Object.assign({}, process.env, { ROOMPRINT_HOME: mac });
  assert.strictEqual(spawnSync(process.execPath, [path.join(ROOT, 'tools/roomprint'), 'import', old], { env, encoding: 'utf8' }).status, 0);
  const summary = JSON.parse(fs.readFileSync(at('summary.json'), 'utf8')), room = JSON.parse(fs.readFileSync(at('room.json'), 'utf8'));
  assert.deepStrictEqual([summary.title, summary.photos], [room.name, 12]);
  ['drawing.json', 'share.json'].forEach(f => JSON.parse(fs.readFileSync(at(f), 'utf8')));
  assert.strictEqual(fs.readFileSync(at('floorplan.png')).subarray(1, 4).toString(), 'PNG');
  assert.ok(!fs.existsSync(at('built.json')), 'the note about the phone\'s version was left');
  fs.rmSync(here('room-old'), { recursive: true });
});
test('with nothing new, nothing is copied and nothing is measured', () => {
  const r = run('pull');
  assert.deepStrictEqual([r.last.scans, r.last.added, r.copied], [['room-a'], [], []]);
  assert.ok(!r.steps.some(s => s.step === 'copying' || s.step === 'measuring'));
});
test("the phone's own notes and its pictures of the floor and walls are not copied again and again", () => {
  const a = path.join(far, 'room-a');
  fs.mkdirSync(path.join(a, 'surfaces')); fs.writeFileSync(path.join(a, 'surfaces/floor.jpg'), 'x'); fs.writeFileSync(path.join(a, 'surfaces.json'), '{}');
  ['arranging', 'unfinished', 'tape-unreadable'].forEach(n => fs.writeFileSync(path.join(a, n + '.json'), '{}'));
  const r = run('pull');
  assert.deepStrictEqual(r.copied, [], 'copied: ' + r.copied);
  fs.cpSync(a, path.join(far, 'room-b'), { recursive: true });
  assert.deepStrictEqual(run('pull').last.added, ['room-b']);
  assert.ok(!fs.existsSync(here('room-b/arranging.json')) && !fs.existsSync(here('room-b/unfinished.json')), 'the notes came along with a new scan');
  fs.rmSync(path.join(far, 'room-b'), { recursive: true }); fs.rmSync(here('room-b'), { recursive: true });
});
test('renamed on the phone, or a photo lost here: only those files are copied, and work on the Mac stays', () => {
  fs.mkdirSync(here('room-a/designs'), { recursive: true }); fs.writeFileSync(here('room-a/designs/Mine.json'), '{"edits":[]}');
  const f = path.join(far, 'room-a/raw.json'), raw = JSON.parse(fs.readFileSync(f, 'utf8')); raw.name = 'New name'; fs.writeFileSync(f, JSON.stringify(raw));
  let r = run('pull');
  assert.deepStrictEqual(r.copied, ['room-a/raw.json']);
  assert.strictEqual(JSON.parse(fs.readFileSync(here('room-a/room.json'), 'utf8')).name, 'New name');
  fs.rmSync(here('room-a/photos/03.png'));
  r = run('pull');
  assert.deepStrictEqual(r.copied, ['room-a/raw.json', 'room-a/photos/03.png']);
  assert.ok(fs.existsSync(here('room-a/photos/03.png')) && fs.existsSync(here('room-a/designs/Mine.json')));
});
test('sizes measured by tape on both sides are joined', () => {
  const at = n => new Date(Date.UTC(2026, 11, 25, n)).toISOString();
  fs.writeFileSync(here('room-a/tape.json'), JSON.stringify({ version: 1, tape: { 'sofa-1': { width: { m: 2.05, at: at(9) }, height: { m: 0.8, at: at(9) } } } }));
  fs.writeFileSync(path.join(far, 'room-a/tape.json'), JSON.stringify({ version: 1, tape: { 'sofa-1': { width: { m: 2.08, at: at(10) }, depth: { m: 0.93, at: at(8) } } } }));
  assert.deepStrictEqual(run('pull').copied, ['room-a/raw.json', 'room-a/tape.json']);
  const t = JSON.parse(fs.readFileSync(here('room-a/tape.json'), 'utf8')).tape['sofa-1'];
  assert.deepStrictEqual([t.width.m, t.height.m, t.depth.m], [2.08, 0.8, 0.93]);
});
test('an app that cannot be built: says where to pick the team, and remembers nothing', () => {
  const r = run('phone');
  assert.deepStrictEqual(r.steps.map(s => s.step), ['looking', 'building', 'failed']);
  assert.ok(/Signing & Capabilities/.test(r.last.why) && /requires a development team/.test(r.last.detail), JSON.stringify(r.last));
  assert.ok(!fs.existsSync(path.join(mac, 'settings.json')));
});
fs.rmSync(tmp, { recursive: true, force: true });
console.log(process.exitCode ? '\nSome checks FAILED' : passed + ' checks passed');
