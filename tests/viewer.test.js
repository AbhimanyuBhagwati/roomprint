// Drives the viewer in a real (headless) Chrome with real mouse and key events.
// Needs, once: cd tests && npm install puppeteer-core
// Run with: node tests/viewer.test.js        (PART=work, looks, panels, room, moves, states or
// phone runs one part)
//
// It starts a viewer server of its own on another port, with an empty folder for scans and for
// what is made of them, so a viewer that is open, and the scans in it, are left alone.
// Seven browsers run at the same time, each with its own pages. One does the work a person
// does with a room: move things, ask an AI, save a design, add furniture, walk, measure, type in
// tape sizes. Two look at the interface itself: outlines, units, dimension lines, snapping, menus,
// typing sizes; and the measurements panel, the dark theme, narrow windows. Two look at the room:
// the photographed floor and walls, the drawing of the plan, the measured points; and how the views
// fit, and walking about inside. One looks at the states in between: no rooms, a room that is slow
// to open, one that cannot be, pictures that are not made yet. One copies scans "from the phone": it
// has a server of its own too, and a second folder standing in for the phone.
// Only the first writes into the sample's folder (a design and tape sizes). Whatever was
// there under those names is set aside first and put back at the end.

const puppeteer = require('puppeteer-core');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { spawn } = require('child_process');
const wait = ms => new Promise(r => setTimeout(r, ms));
const PORT = 4790, URL = 'http://127.0.0.1:' + PORT;
const SAMPLE = path.resolve(__dirname, '..', 'samples/living-room');
// What the test writes into the sample's folder. A file already there is set aside under
// another name and put back at the end; one left set aside by a run that was cut short is
// still the original, and is put back too.
const MINE = ['tape.json', 'designs/Desk by the window.json'].map(f => path.join(SAMPLE, f)), aside = f => f + '.before-test';
function setAside() { for (const f of MINE) { if (fs.existsSync(f) && !fs.existsSync(aside(f))) fs.renameSync(f, aside(f)); fs.rmSync(f, { force: true }); } }
function putBack() {
  for (const f of MINE) { fs.rmSync(f, { force: true }); if (fs.existsSync(aside(f))) fs.renameSync(aside(f), f); }
  const d = path.join(SAMPLE, 'designs'); if (fs.existsSync(d) && !fs.readdirSync(d).length) fs.rmdirSync(d);
}
const scheme = (dark, calm) => [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }, { name: 'prefers-reduced-motion', value: calm ? 'reduce' : 'no-preference' }];
const LIGHT = scheme(false, false);

// A viewer server with a folder of its own.
const serve = (port, home, more) => spawn(process.execPath, [path.resolve(__dirname, '..', 'tools/roomprint'), 'serve'], { stdio: 'ignore', env: Object.assign({}, process.env, { ROOMPRINT_HOME: home, ROOMPRINT_PORT: String(port) }, more) });
async function answers(at) { for (let i = 0; i < 100; i++) { if (await fetch(at + '/api/scans').then(r => r.ok, () => false)) return; await wait(50); } throw new Error('the server on ' + at + ' did not start'); }
let real = false;          // whether the photos could be laid on the sample room: that takes Xcode

const launch = (width, height) => puppeteer.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: 'new', args: ['--use-angle=metal', '--ignore-gpu-blocklist', '--window-size=' + width + ',' + height] });
async function open(width, height) {
  const b = await launch(width, height);
  await b.defaultBrowserContext().overridePermissions(URL, ['clipboard-read', 'clipboard-write']);
  const p = await b.newPage(); await p.setViewport({ width, height });
  await p.emulateMediaFeatures(LIGHT);          // whatever this Mac is set to, the test starts in the light theme
  const errs = []; p.on('console', m => { if (m.type() === 'error') errs.push(m.text()); }); p.on('pageerror', e => errs.push('PAGEERROR ' + e.message));
  await p.evaluateOnNewDocument(() => { window.ROOMPRINT_QUIET = true; });
  await p.goto(URL + '/#sample-living-room', { waitUntil: 'networkidle0' });
  await p.waitForFunction(real => window.roomprint && window.roomprint.state.room && (!real || window.roomprint.state.real), { timeout: 15000 }, real);
  const out = [];
  const t = {
    b, p, errs, out,
    check: (name, ok, extra) => out.push((ok ? 'ok   ' : 'FAIL ') + name + (extra ? '  ' + extra : '')),
    // the camera has come to rest and the picture has changed over
    settle: () => p.evaluate(() => window.roomprint.settled()),
    // two frames on, so what is drawn over the room is up to date
    drawn: () => p.evaluate(() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))),
    // where a thing is on the screen (the middle of its top), and where a place on the floor is
    at: id => p.evaluate(id => { const r = window.roomprint, o = r.core.find(r.state.room, id), v = r.camera().position.clone(); v.set(o.center[0], o.center[1] + (o.size ? o.size[1] / 2 : 0), o.center[2]).project(r.camera()); const c = r.renderer.domElement.getBoundingClientRect(); return [c.left + (v.x + 1) / 2 * c.width, c.top + (1 - v.y) / 2 * c.height]; }, id),
    floor: (x, z) => p.evaluate((x, z) => { const r = window.roomprint, v = r.camera().position.clone().set(x, 0, z).project(r.camera()), c = r.renderer.domElement.getBoundingClientRect(); return [c.left + (v.x + 1) / 2 * c.width, c.top + (1 - v.y) / 2 * c.height]; }, x, z),
    S: () => p.evaluate(() => { const s = window.roomprint.state, find = id => window.roomprint.core.find(s.room, id); return { sel: s.selected, hover: s.hover, view: s.view, edits: s.edits, warns: s.warnings.map(w => w.message), sofa: find('sofa-1') && find('sofa-1').center, objects: s.room.objects.length }; }),
    text: sel => p.$eval(sel, e => e.textContent.replace(/\s+/g, ' ').trim()),
    pressed: sel => p.$eval(sel, e => e.getAttribute('aria-pressed') === 'true'),
    toasts: () => p.$$eval('#toasts .toast', a => a.map(e => e.textContent)),
    // how far the room's outline on the plan is from what it must stay clear of: the tools, the right and top edges, the status line
    roomFit: () => p.evaluate(() => {
      const r = window.roomprint, cam = r.camera(), box = r.renderer.domElement.getBoundingClientRect(), rect = q => document.querySelector(q).getBoundingClientRect();
      const pts = r.state.room.floor.outline.map(q => { const v = cam.position.clone().set(q[0], 0, q[1]).project(cam); return [box.left + (v.x + 1) / 2 * box.width, box.top + (1 - v.y) / 2 * box.height]; });
      const xs = pts.map(q => q[0]), ys = pts.map(q => q[1]);
      return { left: Math.round(Math.min(...xs) - rect('#tools').right), right: Math.round(box.right - Math.max(...xs)), top: Math.round(Math.min(...ys) - box.top), bottom: Math.round((rect('#status').height ? rect('#status').top : box.bottom) - Math.max(...ys)) };      // the status line is not there when it has nothing to say
    }),
    clear: f => f.left > 4 && f.right > 24 && f.top > 24 && f.bottom > 4,
    // a switch in the Layers popover, pressed the way a person does: open, press, close
    layer: async id => { await p.click('#layers'); await p.click('#' + id); await p.keyboard.press('Escape'); },
    // where the camera is, where it looks, and what it is shown of the room
    inside: () => p.evaluate(() => { const r = window.roomprint, c = r.camera(), m = r.model; return { view: r.state.view, at: c.position.toArray(), look: c.getWorldDirection(c.position.clone()).toArray(), hidden: m.walls.filter(w => w.userData.hidden).length, faint: m.walls.filter(w => w.userData.shown < 0.99).length, lid: m.lid.visible && m.lid.material.opacity > 0.99, small: !document.getElementById('mini').hidden }; }),
    // a choice in one of the top bar's menus
    pick: async (id, value) => { await p.click('#' + id); await p.click('.menu [data-value="' + value + '"]'); },
    // a real click on the first thing that matches and carries these words
    clickWords: async (sel, words) => {
      const at = await p.evaluate((sel, words) => { const e = [...document.querySelectorAll(sel)].find(q => q.textContent.includes(words)); if (!e) return null; const r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; }, sel, words);
      if (!at) throw new Error('nothing matching ' + sel + ' says "' + words + '"');
      await p.mouse.click(at[0], at[1]);
    }
  };
  await t.settle();
  return t;
}

// ---------------------------------------------------------------------------------------
// The work: everything a person does with a room, start to finish.
// ---------------------------------------------------------------------------------------
async function work() {
  const t = await open(1500, 900), { p, check, settle, at, S, text, pressed, toasts, layer, pick } = t;
  try {
    // plan view: drag the sofa with the real mouse
    await p.click('#vplan'); await settle();
    let [x, y] = await at('sofa-1');
    await p.mouse.move(x, y); await p.mouse.down(); await p.mouse.move(x + 30, y - 20, { steps: 5 }); await p.mouse.move(x + 120, y - 60, { steps: 8 }); await p.mouse.up(); await wait(200);
    let s = await S();
    check('dragging the sofa in plan view moves and selects it', s.sel === 'sofa-1' && s.edits.length === 1 && s.edits[0].op === 'move' && s.sofa[0] > 2.6 && s.sofa[2] < 3.2, JSON.stringify(s.edits));
    await p.keyboard.press('r'); await p.keyboard.press('r'); await wait(150); s = await S();
    // The sofa stands at 180 degrees, and 210 is the same as -150.
    check('R twice turns it 30 degrees as one change', s.edits.length === 2 && s.edits[1].yaw === -150, JSON.stringify(s.edits[1]));
    const before = s.sofa[0];
    await p.keyboard.press('ArrowLeft'); await wait(100); s = await S();
    check('arrow key nudges 5 cm', s.edits.length === 3 && s.edits[2].op === 'move' && Math.abs(before - s.edits[2].to[0] - 0.05) < 1e-6 && Math.abs(s.sofa[0] - s.edits[2].to[0]) < 1e-9, JSON.stringify(s.edits[2]));
    await p.keyboard.down('Meta'); await p.keyboard.press('z'); await p.keyboard.up('Meta'); await wait(100); s = await S();
    check('cmd-Z undoes one change and says so', s.edits.length === 2 && (await toasts()).some(q => /Undone/.test(q)), (await toasts()).join(' | '));
    // 3D: click a different thing, drag it into the sofa -> warning
    await p.click('#reset'); await p.click('#v3d'); await settle();
    [x, y] = await at('table-2');
    await p.mouse.click(x, y); await wait(150); s = await S();
    check('clicking the coffee table in 3D selects it', s.sel === 'table-2', s.sel);
    const [sx, sy] = await at('sofa-1');
    await p.mouse.move(x, y); await p.mouse.down(); await p.mouse.move((x + sx) / 2, (y + sy) / 2, { steps: 6 }); await p.mouse.move(sx, sy + 10, { steps: 6 }); await p.mouse.up(); await wait(250); s = await S();
    check('dragging it onto the sofa in 3D raises an overlap warning', s.warns.some(w => /table-2 overlaps sofa-1/.test(w)) && /overlaps/.test(await text('#warns')), s.warns.join('; '));
    // the AI exchange
    await p.click('#ai'); await wait(200);
    const brief = await p.$eval('#briefText', e => e.value);
    check('the description is shown and says it is a design', brief.includes('| sofa-1 |') && brief.includes('not the room as scanned'));
    await p.bringToFront(); await p.focus('#copyBrief'); await p.click('#copyBrief'); await wait(300);
    const clip = await p.evaluate(() => navigator.clipboard.readText().catch(e => 'READ FAILED ' + e.message));
    check('Copy puts the description on the clipboard', clip === brief, await text('#said1'));
    await p.click('#bundle'); await p.waitForFunction(() => /files in/.test(document.getElementById('said1').textContent) || /Could not/.test(document.getElementById('said1').textContent), { timeout: 15000 });
    const said = await text('#said1'); const dir = (said.match(/in (\/.*?for-ai)/) || [])[1];
    const files = dir && fs.existsSync(dir) ? fs.readdirSync(dir) : [];
    check('the folder for an AI has the description, the plan picture and 8 photos', files.includes('ROOM.md') && files.includes('floorplan.png') && files.filter(f => /^\d+\.jpg$/.test(f)).length === 8 && fs.statSync(dir + '/floorplan.png').size > 20000, files.join(' '));
    await p.click('#replace');
    await p.$eval('#replyText', e => { e.value = 'Here you go!\n```json\n{"roomprintEdits":"0.1","name":"Desk by the window","notes":"Work spot with daylight","edits":[{"op":"remove","id":"armchair-1"},{"op":"add","kind":"desk","size":[1.4,0.75,0.7],"at":[1.0,0.45],"color":"#c8a06a"},{"op":"move","id":"sofa-9","to":[1,1]},{"op":"set","id":"wall-1","color":"#dfe7dc"}]}\n```'; });
    await p.click('#applyReply'); await wait(300); s = await S();
    const said2 = await text('#said2');
    check('a pasted reply is applied from the scan; the bad id is reported', s.edits.length === 4 && s.objects === 11 && /3 of 4 changes made/.test(said2), said2);
    await p.click('#aiClose'); await wait(200);
    check('the design name came from the reply', await p.$eval('#dname', e => e.value) === 'Desk by the window');
    await p.click('#save'); await wait(400);
    check('Save writes the design, lists it and says so', await p.$eval('#design', e => e.value) === 'Desk by the window' && fs.existsSync(path.join(SAMPLE, 'designs/Desk by the window.json')) && /^Saved design "Desk by the window"/.test(await text('#status')) && (await toasts()).some(q => /Saved/.test(q)), await text('#status'));
    await pick('design', ''); await wait(300); s = await S();
    check('"As scanned" clears the changes', s.edits.length === 0 && s.objects === 11 && await text('#design') === 'As scanned', await text('#design'));
    await pick('design', 'Desk by the window'); await wait(300); s = await S();
    check('choosing the design brings its changes back', s.edits.length === 4 && await text('#design') === 'Desk by the window', await text('#design'));
    // photo spots
    await pick('design', ''); await layer('tPhotos'); await wait(300);
    const [px, py] = await p.evaluate(() => { const r = window.roomprint, ph = r.state.base.photos[3], v = r.camera().position.clone().set(ph.position[0], ph.position[1], ph.position[2]).project(r.camera()), c = r.renderer.domElement.getBoundingClientRect(); return [c.left + (v.x + 1) / 2 * c.width, c.top + (1 - v.y) / 2 * c.height]; });
    await p.mouse.click(px, py); await wait(500);
    check('clicking a photo spot shows that photo', await p.$eval('#photo', e => e.style.display === 'block' && e.querySelector('img').naturalWidth > 0 && /photo-04/.test(e.textContent)));
    // furniture, walking, and scanned surfaces that move with their things
    await p.click('#photoClose'); await layer('tPhotos');
    await p.click('#add'); await p.waitForFunction(() => document.querySelectorAll('#shop .item').length > 25, { timeout: 8000 }).catch(() => {});
    const shop = await p.$$eval('#shop .item', a => a.length);
    await t.clickWords('#shop .item', 'Round table'); await wait(300);
    const added = await p.evaluate(() => { const s = window.roomprint.state, o = s.room.objects[s.room.objects.length - 1]; return { id: o.id, added: o.added, sel: s.selected, warns: s.warnings.length, open: document.getElementById('addDlg').open }; });
    check('one click adds furniture in a free spot', shop > 25 && added.added && added.sel === added.id && added.warns === 0 && !added.open, shop + ' to choose from, ' + JSON.stringify(added));
    await p.click('#reset'); await layer('tCloud'); await p.waitForFunction(() => window.roomprint.state.cloud, { timeout: 20000 }); await wait(100);
    const mid = () => p.evaluate(() => { const r = window.roomprint; let hit = null; r.scene.traverse(o => { if (o.isPoints && o.userData.count) { const w = r.core.find(r.state.room, 'sofa-1'); if (Math.abs(o.position.x - w.center[0]) < 0.01 && Math.abs(o.position.z - w.center[2]) < 0.01) hit = { n: o.userData.count, x: o.position.x, z: o.position.z }; } }); return hit; });
    const m0 = await mid(); await p.evaluate(() => window.roomprint.pushEdit({ op: 'move', id: 'sofa-1', by: [0.5, -0.4] })); await wait(200); const m1 = await mid();
    check('the scanned surface of the sofa moves with it', m0 && m1 && m0.n > 400 && m0.n === m1.n && Math.abs(m1.x - m0.x - 0.5) < 0.01 && Math.abs(m1.z - m0.z + 0.4) < 0.01, JSON.stringify([m0, m1]));
    await p.click('#reset'); await layer('tCloud'); await p.click('#vwalk'); await wait(300);
    const cam = () => p.evaluate(() => window.roomprint.camera().position.toArray()); const w0 = await cam();
    await p.keyboard.down('w'); await wait(500); await p.keyboard.up('w'); const w1 = await cam();
    check('W walks forward at eye height', Math.hypot(w1[0] - w0[0], w1[2] - w0[2]) > 0.3 && Math.abs(w1[1] - 1.6) < 0.01);
    await p.keyboard.press('Escape'); await settle();
    check('Esc leaves the walk', await pressed('#v3d'));
    // measurements, and sizes typed in from a tape: centimetres, then feet and inches, the way the phone takes them
    const tapeFile = path.join(SAMPLE, 'tape.json');
    const taped = () => (fs.existsSync(tapeFile) ? JSON.parse(fs.readFileSync(tapeFile)).tape['sofa-1'] || {} : {});
    await p.click('#sizes'); await wait(200);
    const cell = key => text('#sizesList [data-id="sofa-1"] [data-key="' + key + '"] .v');
    const metres = [await cell('width'), await cell('depth'), await cell('height')].join(' ');
    await p.click('#uFt'); const inFeet = await cell('width'); await p.click('#uM');
    check('Measurements lists the sofa in metres and feet', metres === '≈2.10 m ≈0.95 m ≈0.85 m' && inFeet === '≈6\'11"', metres + ' / ' + inFeet);
    const box = key => '#sizesList [data-id="sofa-1"] input[data-tape-key="' + key + '"]', boxText = key => p.$eval(box(key), e => e.value);
    const asks = () => p.$$eval('#sizesList [data-id="sofa-1"] .sz-ask', a => a.map(e => (e.classList.contains('bad') ? 'wrong: ' : 'ask: ') + e.querySelector('span').textContent.replace(/\u00a0/g, ' ')));
    await p.click('#sizesList [data-id="sofa-1"] button');           // opens the sofa's boxes, the first one ready to type in
    const says = await p.$$eval('#sizesList [data-id="sofa-1"] .sz-edit small', a => a.map(e => e.textContent.replace(/\u00a0/g, ' ')).join(' | '));
    // a slip, 2.08 where 208 was meant: it is asked about, not saved
    await p.keyboard.type('2.08'); await p.keyboard.press('Enter'); await wait(300);
    const held = { saved: taped().width, q: await asks(), focus: await p.evaluate(() => document.activeElement.dataset.tapeKey || ''), marked: await p.$eval(box('width'), e => e.classList.contains('ask')), text: await boxText('width') };
    check('a typed size far from the app\'s own figure is asked about, not saved', !held.saved && held.q.length === 1 && /^ask: The app says the width is ≈ 210 cm, and 2\.08 cm is far from that/.test(held.q[0]) && held.focus === 'width' && held.marked && held.text === '2.08' && says === 'The app says ≈ 210 cm | The app says ≈ 95 cm | The app says ≈ 85 cm', JSON.stringify(held) + ' ' + says);
    await p.keyboard.press('Enter'); await wait(400);
    check('the same number once more is taken as meant, and saved', Math.abs((taped().width || {}).m - 0.0208) < 1e-9 && !(await asks()).length, JSON.stringify(taped()));
    await p.click(box('width')); await p.keyboard.type('208'); await p.keyboard.press('Tab'); await wait(400);      // a box selects its figure when it is clicked
    const sofaRow = await text('#sizesList [data-id="sofa-1"]'), note = await text('#sizesNote');
    check('a tape size is saved and compared', /Width by tape 208 cm: the app was 2 cm too big/.test(sofaRow) && /One size checked.*2 cm off/.test(note) && Math.abs(taped().width.m - 2.08) < 1e-9 && await boxText('width') === '208', note + ' / ' + sofaRow.slice(-80));
    check('the taped size carries the tape chip and is counted', await text('#sizesList [data-id="sofa-1"] [data-key="width"] .chip') === 'tape' && await cell('width') === '2.08 m' && await text('#sizesTally [data-n="tape"] b') === '1' && (await toasts()).some(q => /Tape size saved/.test(q)), await text('#sizesTally'));
    // feet and inches: the boxes show a saved size the way a tape reads, and take inches, or feet and inches
    await p.click('#uFt'); await wait(150);
    const shownFt = await boxText('width');
    await p.click(box('depth')); await p.keyboard.type('6 9'); await p.keyboard.press('Enter'); await wait(250);
    const slip = { q: await asks(), wrong: await p.$eval(box('depth'), e => e.classList.contains('wrong')), saved: taped().depth };
    await p.keyboard.press('Escape'); await wait(100);
    check('in feet the box shows the size as a tape reads it; a slip is not a size, and Esc puts the box back', shownFt === '6\' 9⅞' && slip.q.length === 1 && /^wrong: The depth is not a size/.test(slip.q[0]) && slip.wrong && !slip.saved && await boxText('depth') === '' && !(await asks()).length, shownFt + ' ' + JSON.stringify(slip));
    await p.click(box('depth')); await p.keyboard.type('37 1/2'); await p.keyboard.press('Tab'); await wait(400);
    check('a tape size typed in inches is saved in metres', Math.abs((taped().depth || {}).m - 37.5 * 0.0254) < 1e-9 && await boxText('depth') === '3\' 1½', JSON.stringify(taped()));
    // a size in doubt follows the units switch, and the question's own button saves it
    await p.click('#uM'); await wait(150);
    await p.click(box('height')); await p.keyboard.type('30'); await p.keyboard.press('Tab'); await wait(250);     // 30 cm where the app says 85
    const cm = { q: await asks(), text: await boxText('height') };
    await p.click('#uFt'); await wait(200);
    const inch = { q: await asks(), text: await boxText('height'), saved: taped().height };
    check('what is typed but not yet saved is the same size after the units switch', cm.q.length === 1 && /is ≈ 85 cm, and 30 cm is far/.test(cm.q[0]) && inch.text === '11 13/16' && inch.q.length === 1 && /and 11 13\/16 in is far/.test(inch.q[0]) && !inch.saved, JSON.stringify([cm, inch]));
    await t.clickWords('#sizesList [data-id="sofa-1"] .sz-ask button', 'Save it anyway'); await wait(400);
    check('the question\'s own button saves it', Math.abs((taped().height || {}).m - 0.3) < 0.0011 && !(await asks()).length && await text('#sizesTally [data-n="tape"] b') === '3', JSON.stringify(taped()));
    await p.click(box('depth'), { count: 3 }); await p.keyboard.press('Backspace'); await p.keyboard.press('Tab'); await wait(400);          // three clicks pick the whole figure
    await p.click(box('height'), { count: 3 }); await p.keyboard.press('Backspace'); await p.keyboard.press('Enter'); await wait(400);
    await p.click('#uM'); await wait(150);
    check('emptying a box takes the tape size back', (taped().depth || {}).m == null && (taped().height || {}).m == null && taped().width.m === 2.08 && await text('#sizesSaid') === 'Taken back.' && await cell('depth') === '≈0.95 m' && !(await p.$('#sizesList [data-id="sofa-1"] [data-key="depth"] .chip')) && await text('#sizesTally [data-n="tape"] b') === '1', JSON.stringify(taped()) + ' ' + await text('#sizesSaid'));
    await p.bringToFront(); await p.click('#sizesCopy'); await wait(300);
    const list = await p.evaluate(() => navigator.clipboard.readText().catch(e => 'READ FAILED ' + e.message));
    const wanted = await p.evaluate(() => window.roomprint.core.measuresText(window.roomprint.state.room, window.roomprint.state.tape));
    check('Copy the list puts every size on the clipboard', list === wanted && /Sofa/.test(list) && list.length > 400 && (await toasts()).some(q => /Copied/.test(q)), list.slice(0, 60).replace(/\n/g, ' ') + ' / ' + await text('#sizesSaid'));
    await p.click('#sizesClose'); await p.click('#ruler'); await settle();
    const corners = await p.evaluate(() => { const r = window.roomprint, c = r.renderer.domElement.getBoundingClientRect(), o = r.state.room.floor.outline; return [o[0], o[1]].map(q => { const v = r.camera().position.clone().set(q[0], 0, q[1]).project(r.camera()); return [c.left + (v.x + 1) / 2 * c.width, c.top + (1 - v.y) / 2 * c.height]; }); });
    await p.mouse.click(corners[0][0] + 5, corners[0][1] + 4); await p.mouse.click(corners[1][0] - 4, corners[1][1] + 5); await wait(200);
    const ruled = await text('#status'), sel = (await S()).edits.length;
    check('the ruler catches corners and gives the wall length', /^(5\.20|3\.80) m/.test(ruled) && sel === 0, ruled);
    await p.keyboard.press('Escape'); await wait(100);
    check('Esc puts the ruler away', !(await pressed('#ruler')) && await pressed('#select') && await text('#status') === '');
    const cut = [];
    await p.evaluate(() => window.roomprint.pushEdit({ op: 'move', id: 'sofa-1', by: [0.1, 0] }));   // shows every button
    for (const width of [1280, 1500]) { await p.setViewport({ width, height: 900 }); await wait(150);
      cut.push(...await p.evaluate(w => [...document.querySelectorAll('header button, header label, header select')].filter(e => { const r = e.getBoundingClientRect(), s = (e.closest('.seg') || e).getBoundingClientRect(); return !r.width || r.right > w || r.right > s.right + 1 || document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)?.closest('button, label, select') !== e; }).map(e => w + ': ' + (e.id || e.textContent)), width)); }
    await p.click('#reset');
    check('every control in the header can be reached at 1280 and 1500 wide', !cut.length, cut.join(', '));
    check('no errors in the browser console', t.errs.length === 0, t.errs.join(' | '));
  } catch (e) { t.out.push('FAIL the work stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await t.b.close();
  return t.out;
}

// ---------------------------------------------------------------------------------------
// The looks: what is drawn over the room, dragging, menus, and typing exact sizes. Nothing here
// or in the parts below is saved to the sample's folder.
// ---------------------------------------------------------------------------------------
async function looks() {
  const t = await open(1500, 900), { p, check, settle, drawn, at, floor, S, text, pressed, toasts, layer } = t;
  const near = (a, b, by) => Math.abs(a - b) <= (by || 1e-6);
  try {
    // ---- hover and selection, in 3D and on the plan ----
    let [x, y] = await at('sofa-1');
    await p.mouse.move(x - 40, y - 30); await p.mouse.move(x, y, { steps: 4 }); await drawn();
    // how brightly a thing glows by itself in 3D
    const glow = id => p.evaluate(id => { const m = window.roomprint.model.things.get(id).userData.body.material, one = [].concat(m).find(q => q.emissive); return one ? one.emissive.g : null; }, id);
    let look = await p.evaluate(() => ({ hover: window.roomprint.state.hover, lit: window.roomprint.model.hovered, cursor: window.roomprint.renderer.domElement.style.cursor, row: !!document.querySelector('#things .thing.hov[data-id="sofa-1"]') }));
    const half = await glow('sofa-1');
    check('pointing at a thing in 3D lights it up, marks it in the list and shows a hand', look.hover === 'sofa-1' && look.lit === 'sofa-1' && half > 0 && look.cursor === 'grab' && look.row, JSON.stringify(look) + ' ' + half);
    await p.mouse.click(x, y); await drawn();
    look = await p.evaluate(() => { const m = window.roomprint.model, t = m.things.get('sofa-1'); return { sel: window.roomprint.state.selected, ring: !!t.getObjectByName('ring'), row: !!document.querySelector('#things .thing.on[data-id="sofa-1"]'), name: document.querySelector('#inspector .ins-name').textContent }; });
    const bright = await glow('sofa-1');
    check('a click selects it: brighter, with a ring round its place on the floor, its row in the list, its sizes in the inspector', look.sel === 'sofa-1' && look.ring && bright > half && look.row && look.name === 'Sofa', JSON.stringify(look) + ' ' + bright);
    await p.keyboard.press('Escape'); await p.mouse.move(x - 400, y - 260); await drawn();
    check('Esc lets go of it', (await S()).sel === null && await glow('sofa-1') === 0 && !(await p.evaluate(() => !!window.roomprint.model.group.getObjectByName('ring'))));

    // ---- the change between 3D and the plan is animated, unless the system asks for less motion ----
    let t0 = Date.now(); await p.click('#vplan');
    const mid = await p.evaluate(() => ({ view: window.roomprint.state.view, flat: !!window.roomprint.camera().isOrthographicCamera }));
    await settle(); const took = Date.now() - t0;
    const end = await p.evaluate(() => ({ flat: !!window.roomprint.camera().isOrthographicCamera, scale: !document.getElementById('scale').hidden }));
    await p.emulateMediaFeatures(scheme(false, true));
    t0 = Date.now(); await p.click('#v3d'); await settle(); await p.click('#vplan'); await settle(); const calm = Date.now() - t0;
    await p.emulateMediaFeatures(LIGHT);
    check('3D turns into the plan with a camera move, and at once when motion is reduced', mid.view === 'plan' && !mid.flat && end.flat && end.scale && took > 500 && calm < 450, 'took ' + took + ' ms, with reduced motion both ways ' + calm + ' ms');
    [x, y] = await at('armchair-1');
    await p.mouse.move(x, y, { steps: 3 }); await drawn();
    look = await p.evaluate(() => ({ hover: window.roomprint.state.hover, hov: document.querySelectorAll('#overlay .hov').length, cursor: window.roomprint.renderer.domElement.style.cursor }));
    check('pointing at a thing on the plan outlines it too', look.hover === 'armchair-1' && look.hov === 1 && look.cursor === 'grab', JSON.stringify(look));
    await p.mouse.move(x + 400, y - 330); await drawn();     // off the room

    // ---- the Dimensions layer ----
    const dims = () => p.$$eval('#overlay .dim', a => a.map(g => ({ of: g.dataset.of, key: g.dataset.key, ok: g.classList.contains('ok'), out: g.classList.contains('out'), text: g.querySelector('text').textContent, ticks: (g.querySelector('path:not(.ext)').getAttribute('d').match(/l8 -8/g) || []).length, ext: g.querySelectorAll('.ext').length })));
    let d = await dims();
    const long = d.find(q => q.key === 'length'), wide = d.find(q => q.key === 'width');
    check('the plan carries dimension lines for the room, with ticks at both ends', d.length === 2 && long && wide && long.text === '5.20 m ±1 cm' && long.ticks === 2 && wide.ticks === 2 && long.ext === 2 && long.of === 'space-1', JSON.stringify(d));
    // The same room as if the LiDAR had said nothing about its walls.
    const without = off => p.evaluate(off => { const r = window.roomprint, st = r.state; st.room = Object.assign({}, st.room, { lidar: off ? null : st.base.lidar }); r.select(null); }, off);
    await without(true); await drawn(); const guess = await dims();
    await without(false); await drawn();
    check('a size the LiDAR points back is drawn as confirmed, with its ±; a rough one is not', wide && wide.ok && wide.text === '3.80 m ±1 cm' && guess.length === 2 && guess.every(q => !q.ok && /^≈ /.test(q.text) && !/±/.test(q.text)), JSON.stringify([d, guess]));
    await layer('tDims'); await drawn();
    const off = (await dims()).length;
    await layer('tDims'); await drawn();
    check('the Dimensions switch takes them away and brings them back', off === 0 && (await dims()).length === 2 && await p.$eval('#tDims', e => e.getAttribute('aria-checked')) === 'true');

    // ---- units ----
    await p.click('#uFt'); await drawn();
    d = await dims();
    const ft = { row: await text('#things .thing[data-id="table-1"] .dm'), area: await text('#fArea'), size: await text('#fSize'), dims: d.map(q => q.text).sort().join(' | '), scale: await text('#scale'), pressed: await pressed('#uFt') };
    check('feet and inches: the list, the headline numbers and the dimension lines all change', ft.row === '4\'7½" × 2\'7½"' && /213\s*sq ft/.test(ft.area) && ft.size.includes('17\'1" × 12\'6"') && ft.dims === '12\'5½" ±½" | 17\'0½" ±½"' && /^\d+ ft$/.test(ft.scale) && ft.pressed, JSON.stringify(ft));
    await p.emulateMediaFeatures(scheme(true, false)); await wait(150);
    const follows = await p.evaluate(() => document.documentElement.dataset.theme);
    await p.emulateMediaFeatures(LIGHT); await wait(150);
    const followsBack = await p.evaluate(() => document.documentElement.dataset.theme);
    await p.click('#theme'); await wait(150);
    check('the theme follows the system until the button chooses one', follows === 'dark' && followsBack === 'light' && await p.evaluate(() => document.documentElement.dataset.theme) === 'dark', follows + ' ' + followsBack);
    const p2 = await t.b.newPage(); await p2.setViewport({ width: 1500, height: 900 }); await p2.emulateMediaFeatures(LIGHT);
    await p2.evaluateOnNewDocument(() => { window.ROOMPRINT_QUIET = true; });
    await p2.goto(URL + '/#sample-living-room', { waitUntil: 'networkidle0' }); await p2.waitForFunction(() => window.roomprint && window.roomprint.state.room, { timeout: 15000 });
    const kept = await p2.evaluate(() => ({ ft: document.getElementById('uFt').getAttribute('aria-pressed'), row: document.querySelector('#things .thing[data-id="table-1"] .dm').textContent, theme: document.documentElement.dataset.theme }));
    await p2.close(); await p.bringToFront();
    check('the units and the theme are remembered by the next window', kept.ft === 'true' && kept.row === '4\'7½" × 2\'7½"' && kept.theme === 'dark', JSON.stringify(kept));
    await p.click('#theme'); await p.keyboard.press('u'); await drawn();
    check('U goes back to metres', await text('#things .thing[data-id="table-1"] .dm') === '1.41 × 0.80 m' && await pressed('#uM') && (await dims()).some(q => q.text === '5.20 m ±1 cm'));

    // ---- dragging: live gaps to the walls, snapping, guide lines ----
    // The sample room is 5.20 × 3.80 m with its walls on x = 0 and 5.20, z = 0 and 3.80; the sofa is 2.10 × 0.95 m.
    const over = () => p.evaluate(() => ({
      live: window.roomprint.live && JSON.parse(JSON.stringify(window.roomprint.live)),
      gaps: Object.fromEntries([...document.querySelectorAll('#overlay .gap')].map(g => [g.dataset.side, g.querySelector('text').textContent])),
      flush: [...document.querySelectorAll('#overlay .flush')].map(e => e.dataset.side).sort().join(','),
      guides: [...document.querySelectorAll('#overlay .guide')].map(e => e.dataset.with),
      status: document.getElementById('status').textContent,
      sel: window.roomprint.state.selected, x: (document.querySelector('#inspector input[data-f="x"]') || {}).value, z: (document.querySelector('#inspector input[data-f="z"]') || {}).value,
      boxes: [...document.querySelectorAll('#inspector .gaps b')].map(e => e.textContent).join(' | ')
    }));
    const dragTo = async (id, px, py) => { const [ax, ay] = await at(id); await p.mouse.move(ax, ay); await p.mouse.down(); await p.mouse.move((ax + px) / 2 + 9, (ay + py) / 2 - 7, { steps: 5 }); await p.mouse.move(px, py, { steps: 6 }); await drawn(); };
    let [cx, cy] = await floor(1.05 - 0.012, 3.325 - 0.015);      // the sofa's middle, were it 1.2 cm into the left wall and 1.5 cm short of the bottom one
    await dragTo('sofa-1', cx, cy);
    let o = await over();
    check('a dragged thing settles flush against the walls it comes near', o.live && o.live.id === 'sofa-1' && near(o.live.x, 1.05) && near(o.live.z, 3.325) && o.live.caught[0] && o.live.caught[1] && o.flush === 'bottom,left' && o.live.guides.some(g => g.type === 'wall' && g.with === 'wall-4' && g.side === 'left') && o.live.guides.some(g => g.with === 'wall-3' && g.side === 'bottom'), JSON.stringify(o));
    check('while it is dragged, lines show its gaps to the walls on the other sides', o.gaps.right === '3.10 m' && o.gaps.top === '2.85 m' && !('left' in o.gaps) && !('bottom' in o.gaps) && /^Sofa at 1\.05 m, 3\.325 m · caught$/.test(o.status), JSON.stringify(o.gaps) + ' ' + o.status);
    check('what is picked up is selected at once, and the inspector follows it as it moves', o.sel === 'sofa-1' && o.x === '1.05 m' && o.z === '3.325 m' && o.boxes === 'flush | 3.10 m | 2.85 m | flush', JSON.stringify([o.sel, o.x, o.z, o.boxes]));
    await p.mouse.up(); await drawn();
    let s = await S();
    const boxes = () => p.$$eval('#inspector .gaps b', a => a.map(e => e.textContent).join(' | '));
    check('letting go keeps the place, to the millimetre, and the inspector shows the same gaps', s.edits.length === 1 && s.edits[0].op === 'move' && near(s.edits[0].to[0], 1.05) && near(s.edits[0].to[1], 3.325) && await boxes() === 'flush | 3.10 m | 2.85 m | flush' && (await over()).flush === 'bottom,left', JSON.stringify(s.edits) + ' ' + await boxes());
    await p.keyboard.press('u'); await drawn(); o = await over();
    check('the gaps follow the units', o.gaps.right === '10\'2"' && o.gaps.top === '9\'4"' && await boxes() === 'flush | 10\'2" | 9\'4" | flush', JSON.stringify(o.gaps));
    await p.keyboard.press('u');
    // 3 cm up the plan: within reach of the bottom wall, so it goes back to it, unless Alt is held
    [cx, cy] = await floor(1.05, 3.325 - 0.03);
    await dragTo('sofa-1', cx, cy); o = await over(); await p.mouse.up();
    const back = o.live && near(o.live.x, 1.05) && near(o.live.z, 3.325);
    await p.keyboard.down('Alt'); await dragTo('sofa-1', cx, cy); o = await over(); await p.mouse.up(); await p.keyboard.up('Alt'); await drawn();
    s = await S();
    const free = o.live || { caught: [] }, bottom = parseFloat(o.gaps.bottom);
    check('Alt turns snapping off: the thing stays where it is put, and a line shows the small gap', back && free.free && !free.caught[0] && !free.caught[1] && near(free.x, 1.05, 0.011) && free.z > 3.27 && free.z < 3.32 && near(bottom, 3.8 - 0.475 - free.z, 0.006) && !/bottom/.test(o.flush) && near(s.sofa[2], free.z) && /moving freely/.test(o.status), JSON.stringify(o));
    await p.click('#reset'); await drawn();
    // the coffee table, 2.5 cm off the sofa's middle line: it lines up with the sofa, and a dashed line says so
    const start = await p.evaluate(() => window.roomprint.core.find(window.roomprint.state.room, 'table-2').center), sofaX = await p.evaluate(() => window.roomprint.core.find(window.roomprint.state.room, 'sofa-1').center[0]);
    [cx, cy] = await floor(start[0] + 0.025, start[2] + 0.2);
    await dragTo('table-2', cx, cy); o = await over();
    const lined = await p.evaluate(() => {
      const r = window.roomprint, l = r.live, room = r.state.room, t2 = r.core.find(room, 'table-2');
      const box = c => { const xs = c.map(q => q[0]), zs = c.map(q => q[1]); return [[Math.min(...xs), (Math.min(...xs) + Math.max(...xs)) / 2, Math.max(...xs)], [Math.min(...zs), (Math.min(...zs) + Math.max(...zs)) / 2, Math.max(...zs)]]; };
      const mine = box(r.core.rectCorners(l.x, l.z, t2.size[0], t2.size[2], t2.yaw));
      return l.guides.filter(g => g.type === 'thing').map(g => { const theirs = box(r.core.footprint(r.core.find(room, g.with))); return { with: g.with, x: mine[0].some(a => theirs[0].some(b => Math.abs(a - b) < 0.00051)), z: mine[1].some(a => theirs[1].some(b => Math.abs(a - b) < 0.00051)) }; });      // places are kept to the millimetre
    });
    await p.mouse.up(); await drawn();
    check('it lines up with the edges and middles of other things, and a guide line shows which', lined.length > 0 && lined.every(g => g.x || g.z) && lined.some(g => g.with === 'sofa-1' && g.x) && lined.every(g => o.guides.includes(g.with)) && near(o.live.x, sofaX), JSON.stringify(lined) + ' ' + JSON.stringify(o.live));
    await p.click('#reset'); await drawn();

    // ---- going to a thing, fitting the room, the right-click menu, duplicate ----
    const planCam = () => p.evaluate(() => { const c = window.roomprint.camera(); return { x: c.position.x, z: c.position.z, zoom: c.zoom }; });
    [x, y] = await at('armchair-1');
    await p.mouse.click(x, y, { count: 2 }); await settle();
    let c = await planCam();
    check('a double-click goes to the thing: the plan closes in on it', (await S()).sel === 'armchair-1' && c.zoom > 1.5 && near(c.x, 0.95, 0.02) && near(c.z, 2.15, 0.02), JSON.stringify(c));
    await p.keyboard.press('f'); await settle(); c = await planCam();
    let fit = await t.roomFit();
    check('F fits the whole room again: as large as it can be, clear of the tools, the status line and the edges', near(c.zoom, 1, 1e-3) && t.clear(fit) && ((fit.left < 60 && fit.right < 90) || (fit.top < 90 && fit.bottom < 60)), JSON.stringify(fit) + ' ' + JSON.stringify(c));
    [x, y] = await at('table-1');
    await p.mouse.click(x, y, { button: 'right' }); await wait(150);
    const menu = await p.$$eval('.menu .menu-item', a => a.map(e => e.querySelector('.menu-label').textContent));
    await t.clickWords('.menu .menu-item', 'Duplicate'); await wait(200); s = await S();
    const copy = await p.evaluate(() => { const st = window.roomprint.state, n = st.room.objects[st.room.objects.length - 1], a = window.roomprint.core.find(st.room, 'table-1'); return { id: n.id, sel: st.selected, same: n.size.join() === a.size.join() && n.yaw === a.yaw, moved: n.center[0] !== a.center[0] || n.center[2] !== a.center[2], warns: st.warnings.length }; });
    check('right-click opens a menu for the thing; Duplicate makes a second one in a free spot', menu.join(',') === 'Go to it,Turn 15° to the left,Turn 15° to the right,Duplicate,Show its sizes,Remove' && s.objects === 12 && copy.sel === copy.id && copy.same && copy.moved && copy.warns === 0 && (await toasts()).some(q => /Duplicated/.test(q)), menu.join(',') + ' ' + JSON.stringify(copy));
    await p.keyboard.press('d'); await wait(150);
    const three = (await S()).objects;
    await p.keyboard.press('Backspace'); await wait(150);
    const two = (await S()).objects;
    await t.clickWords('#toasts .toast-act', 'Undo'); await wait(200);
    check('D duplicates, ⌫ removes, and the toast\'s Undo brings it back', three === 13 && two === 12 && (await S()).objects === 13);
    await p.click('#reset'); await drawn();

    // ---- the gap numbers of a small thing pushed into a corner ----
    await p.evaluate(() => { const r = window.roomprint; r.pushEdit({ op: 'move', id: 'chair-1', to: [0.30, 0.325] }); r.select('chair-1'); }); await drawn();
    const tight = await p.evaluate(() => {
      const kids = [...document.querySelector('#overlay').children], isNum = k => k.classList.contains('gap');
      const nums = kids.filter(isNum).map(g => { const r = g.querySelector('rect').getBoundingClientRect(); return { side: g.dataset.side, text: g.querySelector('text').textContent, box: [r.left, r.top, r.right, r.bottom] }; });
      const over = [];
      nums.forEach((a, i) => nums.slice(i + 1).forEach(b => { if (a.box[0] < b.box[2] && b.box[0] < a.box[2] && a.box[1] < b.box[3] && b.box[1] < a.box[3]) over.push(a.side + ' on ' + b.side); }));
      return { nums: nums.map(n => n.side + ' ' + n.text).join(', '), over, lines: document.querySelectorAll('#overlay .gapline').length, onTop: kids.findIndex(isNum) > kids.map(isNum).lastIndexOf(false) };
    });
    check('in a tight corner all four gap numbers show, none lands on another, and no line is drawn through one', tight.nums === 'left 0.06 m, right 4.66 m, top 0.10 m, bottom 3.25 m' && tight.lines === 4 && !tight.over.length && tight.onTop, JSON.stringify(tight));
    await p.click('#reset'); await drawn();

    // ---- typing exact sizes and places in the inspector ----
    await p.click('#things .thing[data-id="sofa-1"]');
    const box = f => '#inspector input[data-f="' + f + '"]', val = f => p.$eval(box(f), e => e.value);
    const sofa = () => p.evaluate(() => { const q = window.roomprint.core.find(window.roomprint.state.room, 'sofa-1'); return { x: q.center[0], z: q.center[2], w: q.size[0], yaw: q.yaw }; });
    await p.click(box('x')); await p.keyboard.type('1.5'); await p.keyboard.press('Enter'); await wait(100);
    let q = await sofa();
    check('typing a place in the inspector moves the thing exactly there', near(q.x, 1.5) && await val('x') === '1.50 m' && (await S()).edits.length === 1, JSON.stringify(q) + ' ' + await val('x'));
    await p.click(box('yaw')); await p.keyboard.type('45'); await p.keyboard.press('Enter'); await p.keyboard.press('ArrowUp'); await wait(100); q = await sofa();
    check('typing a turn works, and the arrow keys step a box', q.yaw === 46 && await val('yaw') === '46°', JSON.stringify(q));
    await p.click(box('z')); await p.keyboard.type('sofa'); await p.keyboard.press('Enter'); await wait(100);
    const wrong = await p.$eval(box('z'), e => e.classList.contains('wrong')), n = (await S()).edits.length;
    await p.keyboard.press('Escape'); await wait(50);
    check('something that is not a length is marked and changes nothing; Esc puts the old figure back', wrong && n === 2 && await val('z') === '3.30 m' && near((await sofa()).z, 3.3), await val('z'));
    await p.click('#uFt'); await p.click(box('size:0')); await p.keyboard.type('6\'6"'); await p.keyboard.press('Tab'); await wait(100); q = await sofa();
    check('a size can be typed in feet and inches', near(q.w, 78 * 0.0254, 0.00051) && await val('size:0') === '6\'6"' && /resized in this design/.test(await text('#inspector .ins-sub')), JSON.stringify(q) + ' ' + await val('size:0'));
    await p.click('#uM'); await p.click('#reset'); await p.keyboard.press('Escape');

    check('no errors in the browser console', t.errs.length === 0, t.errs.join(' | '));
  } catch (e) { t.out.push('FAIL the looks stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await t.b.close();
  return t.out;
}

// ---------------------------------------------------------------------------------------
// The panels: Measurements, how the views make room for it, the dark theme, tooltips and
// shortcuts, and narrow windows.
// ---------------------------------------------------------------------------------------
async function panels() {
  const t = await open(1500, 900), { p, check, settle, drawn, S, text, pressed, layer } = t;
  let look;
  try {
    await p.click('#vplan'); await settle();
    // ---- the measurements panel: counts, chips, filters, search, and choosing from it ----
    await p.keyboard.press('s'); await wait(200);
    const sheet = () => p.evaluate(() => {
      const r = window.roomprint, a = r.core.measures(r.state.room, r.state.tape).accuracy, n = k => { const e = document.querySelector('#sizesTally [data-n="' + k + '"] b'); return e ? +e.textContent : null; };
      const cells = [...document.querySelectorAll('#sizesList .sz-dim')].map(c => ({ sure: c.dataset.sure, chip: (c.querySelector('.chip') || {}).textContent || '', cls: (c.querySelector('.chip') || {}).className || '', rough: !!c.querySelector('.approx'), tip: ((c.querySelector('.chip') || {}).dataset || {}).tip || '' }));
      return { open: !document.getElementById('sizesDlg').hidden, a, tape: n('tape'), good: n('good'), rough: n('rough'), cells, rows: [...document.querySelectorAll('#sizesList .sz')].map(e => e.dataset.id), counts: Object.fromEntries([...document.querySelectorAll('#sizesFilter .fchip')].map(b => [b.dataset.f, b.querySelector('.n') ? +b.querySelector('.n').textContent : null])), offered: Object.fromEntries([...document.querySelectorAll('#sizesFilter .fchip')].map(b => [b.dataset.f, !b.hidden])), chips: [...document.querySelectorAll('#sizesFilter .fchip')].filter(b => !b.hidden).map(b => b.textContent.replace(/\s+/g, ' ').trim()), note: document.getElementById('sizesNote').textContent, heads: [...document.querySelectorAll('#sizesList .sz-head h3')].map(e => e.textContent) };
    });
    let m = await sheet();
    check('S opens Measurements: how many sizes are by tape, backed by LiDAR and estimates, with the message under them', m.open && m.tape === m.a.checked && m.good === m.a.lidar + m.a.agrees && m.rough === m.a.rough && m.good > 0 && m.rough > 0 && m.note === m.a.message && m.note.length > 40 && await pressed('#sizes'), JSON.stringify([m.tape, m.good, m.rough, m.a]));
    const backed = m.cells.filter(c => c.sure === 'lidar' || c.sure === 'agrees'), rough = m.cells.filter(c => c.sure === 'scan');
    check('every size backed by LiDAR has a green ± chip that says why; every rough one has "≈" and no chip', backed.length >= m.good && backed.every(c => /^±/.test(c.chip) && /good/.test(c.cls) && !c.rough && c.tip.length > 10) && rough.length >= m.rough && rough.every(c => c.rough && !c.chip) && !m.cells.some(c => /±/.test(c.chip) && c.sure === 'scan'), backed.length + ' backed, ' + rough.length + ' rough of ' + m.cells.length);
    const all = m.rows.length, seen = {};
    for (const f of ['backed', 'rough', 'all']) {
      await p.click('#sizesFilter [data-f="' + f + '"]'); await wait(60);
      seen[f] = await p.evaluate(() => [...document.querySelectorAll('#sizesList .sz')].map(r => ({ id: r.dataset.id, sure: [...r.querySelectorAll('.sz-dim')].map(c => c.dataset.sure), unsure: !!r.querySelector('.sz-sub.un') })));
    }
    // The same kinds, names and counts as on the phone: sizes, as the tally counts them, and no chip for a kind the room has none of.
    check('the filter chips show only that kind, count sizes as the tally does, and offer only the kinds this room has',
      m.counts.backed === m.a.lidar + m.a.agrees && m.counts.rough === m.a.rough && m.counts.all === null && seen.backed.length > 0 && seen.backed.every(r => r.sure.some(k => k === 'lidar' || k === 'agrees')) &&
      seen.rough.length > 0 && seen.rough.every(r => r.sure.includes('scan')) && seen.all.length === all && seen.backed.length < all &&
      m.offered.all && m.offered.backed && m.offered.rough && m.offered.check === m.a.differs > 0 && m.offered.tape === m.a.checked > 0 &&
      m.chips.join(' | ').startsWith('All | Measured ' + m.counts.backed) && m.chips[m.chips.length - 1] === 'Estimates ' + m.counts.rough, JSON.stringify([m.counts, m.offered, m.chips]));
    await p.click('#sizesFind'); await p.keyboard.type('chair'); await wait(80);
    const found = await p.$$eval('#sizesList .sz', a => a.map(e => e.dataset.id));
    await p.keyboard.press('Escape'); await wait(80);
    check('the search narrows the list by name; Esc clears it', found.length === 5 && found.every(id => /chair/.test(id)) && await p.$$eval('#sizesList .sz', a => a.length) === all && await p.$eval('#sizesFind', e => e.value) === '', found.join(','));
    const middle = id => p.evaluate(id => { const r = window.roomprint, o = r.core.find(r.state.room, id), v = r.camera().position.clone().set(o.center[0], o.center[1], o.center[2]).project(r.camera()), c = r.renderer.domElement.getBoundingClientRect(); return [(v.x * c.width / 2), (-v.y * c.height / 2)]; }, id);
    await p.click('#sizesList [data-id="armchair-1"] .sz-name'); await settle(); await drawn();
    let off2 = await middle('armchair-1');
    look = await p.evaluate(() => ({ sel: window.roomprint.state.selected, row: !!document.querySelector('#sizesList .sz.on[data-id="armchair-1"]'), list: !!document.querySelector('#things .thing.on[data-id="armchair-1"]'), lines: document.querySelectorAll('#overlay .sel').length, zoom: window.roomprint.camera().zoom }));
    check('choosing a row in Measurements selects the thing and brings the plan to it', look.sel === 'armchair-1' && look.row && look.list && look.lines > 0 && Math.hypot(off2[0], off2[1]) < 3 && look.zoom > 1.2, JSON.stringify(look) + ' ' + off2.map(Math.round));
    await p.keyboard.press('2'); await settle();
    await p.click('#sizesList [data-id="table-1"] .sz-name'); await settle(); await drawn(); off2 = await middle('table-1');
    check('and in 3D the camera turns to it', (await S()).sel === 'table-1' && Math.hypot(off2[0], off2[1]) < 40, off2.map(Math.round).join(','));
    await p.keyboard.press('f'); await settle();
    // How far out the corners of the room lie: 1 is the edge of the picture.
    const reach = () => p.evaluate(() => { const r = window.roomprint, b = r.core.bounds(r.state.base), c = r.camera(), v = c.position.clone(), out = [];
      for (const x of [b.minX, b.maxX]) for (const y of [0, 2.6]) for (const z of [b.minZ, b.maxZ]) { v.set(x, y, z).project(c); out.push(Math.abs(v.x), Math.abs(v.y)); } return Math.max(...out); });
    const seat = () => p.evaluate(() => window.roomprint.camera().position.toArray()), apart = (a, b) => Math.hypot(...a.map((n, i) => n - b[i]));
    const reaches = [await reach()];
    await p.keyboard.press('s'); await wait(400); await settle(); reaches.push(await reach());
    await p.keyboard.press('s'); await wait(400); await settle(); reaches.push(await reach());
    check('in 3D the whole room stays in the picture when a panel opens or closes', reaches.every(r => r > 0.8 && r < 0.97), reaches.map(r => r.toFixed(2)).join(', '));
    const stage = await p.evaluate(() => { const c = window.roomprint.renderer.domElement.getBoundingClientRect(); return [c.left + c.width / 2, c.top + 24]; });
    await p.mouse.move(...stage); await p.mouse.down(); await p.mouse.move(stage[0] + 60, stage[1] + 10, { steps: 4 }); await p.mouse.up(); await wait(600); await settle();
    const mine = await seat();
    await p.keyboard.press('s'); await wait(400); await settle(); const open3d = await seat(); await p.keyboard.press('s'); await wait(400); await settle(); const shut3d = await seat();
    await p.keyboard.press('f'); await settle(); const whole3d = await seat();
    // (It glides on by a hair after the hand has let go.)
    check('and a view that somebody has turned stays theirs', apart(open3d, mine) < 0.05 && apart(shut3d, mine) < 0.05 && apart(whole3d, mine) > 0.5, [open3d, shut3d, whole3d].map(q => apart(q, mine).toFixed(3)).join(', '));

    // ---- the dark theme: every word on the page can be read ----
    const faint = () => p.evaluate(() => {
      const cx = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
      const rgba = c => { cx.clearRect(0, 0, 1, 1); cx.fillStyle = '#000'; cx.fillStyle = c; cx.fillRect(0, 0, 1, 1); const d = cx.getImageData(0, 0, 1, 1).data; return [d[0], d[1], d[2], d[3] / 255]; };
      const on = (top, under) => [0, 1, 2].map(i => top[i] * top[3] + under[i] * (1 - top[3])).concat(1);
      const lum = c => { const f = v => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }; return 0.2126 * f(c[0]) + 0.7152 * f(c[1]) + 0.0722 * f(c[2]); };
      const ratio = (a, b) => { const la = lum(a), lb = lum(b); return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05); };
      const ground = e => {                 // what is behind an element: its own background and those of what it sits in
        const stack = [];
        for (let n = e; n; n = n.parentElement) { const c = rgba(getComputedStyle(n).backgroundColor); if (c[3] > 0) { stack.push(c); if (c[3] > 0.999) break; } }
        let base = [255, 255, 255, 1];
        for (let i = stack.length - 1; i >= 0; i--) base = on(stack[i], base);
        return base;
      };
      const bad = []; let seen = 0;
      const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      for (let n = walk.nextNode(); n; n = walk.nextNode()) {
        const words = n.textContent.trim(), e = n.parentElement;
        if (!words || !e || e.closest('script, style, svg, [hidden], dialog:not([open]), :disabled')) continue;
        const r = e.getBoundingClientRect(), st = getComputedStyle(e);
        if (!r.width || !r.height || st.visibility === 'hidden' || +st.opacity === 0) continue;
        seen++;
        const bg = ground(e), k = ratio(on(rgba(st.color), bg), bg);
        if (k < 3) bad.push(words.slice(0, 24) + ' ' + k.toFixed(2));
      }
      document.querySelectorAll('#overlay text').forEach(e => {      // the words drawn over the room: on their patch, or on their halo
        const st = getComputedStyle(e), patch = e.parentElement.querySelector('rect'), bg = rgba(patch ? getComputedStyle(patch).fill : st.stroke);
        seen++;
        const k = ratio(rgba(st.fill), bg);
        if (bg[3] < 0.99 || k < 3) bad.push('over the room: ' + e.textContent + ' ' + k.toFixed(2));
      });
      return { bad, seen, theme: document.documentElement.dataset.theme, page: getComputedStyle(document.body).backgroundColor };
    });
    await p.keyboard.press('1'); await settle(); await drawn();
    await p.click('#sizesList [data-id="sofa-1"] button'); await p.keyboard.type('2'); await p.keyboard.press('Enter'); await drawn();     // a tape box with its question showing; nothing is saved
    const asking = await p.$$eval('#sizesList .sz-ask', a => a.length);
    const lightSheet = await faint();
    await p.click('#theme'); await wait(250); await drawn();
    const darkSheet = await faint();
    await p.click('#sizesList input[data-tape-key="width"]'); await p.keyboard.press('Escape');      // the box goes back to empty
    await p.keyboard.press('s'); await wait(250); await p.click('#layers'); await drawn();       // the inspector with a thing selected, and the Layers popover
    const darkMain = await faint();
    await p.click('#help'); await wait(250);
    const darkKeys = await faint();
    await p.keyboard.press('Escape'); await p.keyboard.press('Escape'); await wait(150);
    await p.keyboard.press('2'); await settle(); await layer('tNames'); await drawn();             // the names of the things, in 3D
    const named = await p.$$eval('#labels .lab', a => a.filter(e => e.getBoundingClientRect().width > 0).length), dark3d = await faint();
    await p.click('#theme'); await wait(250); await drawn();
    const light3d = await faint();
    await layer('tNames'); await p.keyboard.press('1'); await settle();
    check('the dark theme has no text that cannot be read (3:1 or better), in the panels, the sheet, a tape question, the popover and over the room', asking === 1 && darkSheet.theme === 'dark' && darkSheet.page === 'rgb(14, 17, 19)' && darkSheet.seen > 150 && darkMain.seen > 80 && darkKeys.seen > 60 && named === 11 && !darkSheet.bad.length && !darkMain.bad.length && !darkKeys.bad.length && !dark3d.bad.length, [darkSheet.seen, darkMain.seen, darkKeys.seen, dark3d.seen].join('/') + ' pieces of text; ' + darkSheet.bad.concat(darkMain.bad, darkKeys.bad, dark3d.bad).join(' | '));
    check('nor has the light theme', lightSheet.theme === 'light' && light3d.theme === 'light' && lightSheet.seen > 150 && !lightSheet.bad.length && !light3d.bad.length, lightSheet.seen + '/' + light3d.seen + ' pieces of text; ' + lightSheet.bad.concat(light3d.bad).join(' | '));

    // ---- tooltips, the shortcuts sheet, Esc ----
    const rb = await p.$eval('#ruler', e => { const r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; });
    await p.mouse.move(rb[0], rb[1], { steps: 3 }); await wait(700);
    const tip = await p.$eval('.tip', e => ({ words: e.textContent, key: (e.querySelector('kbd') || {}).textContent })).catch(() => null);
    await p.mouse.move(rb[0] + 300, rb[1] + 200);
    check('a tool\'s tooltip names it and its shortcut', tip && /^Ruler/.test(tip.words) && tip.key === 'M', JSON.stringify(tip));
    await p.keyboard.press('m'); await settle();
    const ruling = await pressed('#ruler') && (await S()).view === 'plan' && /Click two points/.test(await text('#status'));
    await p.keyboard.press('Escape'); await wait(80);
    const put = !(await pressed('#ruler')) && await pressed('#select');
    await p.keyboard.type('?'); await wait(200);
    const keys = await p.$eval('#keysDlg', e => ({ open: e.open, rows: e.querySelectorAll('.keys div').length, ring: !!e.querySelector(':focus-visible') }));
    await p.keyboard.press('Tab'); const tabbed = await p.evaluate(() => document.activeElement.id + (document.activeElement.matches(':focus-visible') ? ' ringed' : ''));
    await p.keyboard.press('Escape'); await wait(150);
    check('M takes up the ruler and Esc puts it away; ? opens the shortcuts and Esc closes them', ruling && put && keys.open && keys.rows > 20 && !(await p.$eval('#keysDlg', e => e.open)), JSON.stringify(keys));
    check('no ring stands round the Close button of a sheet that has just opened; Tab brings one', !keys.ring && tabbed === 'keysClose ringed', tabbed);

    // ---- narrow windows: nothing overlaps, nothing is cut off, panels fold away ----
    const layout = () => p.evaluate(() => {
      const rect = s => { const e = typeof s === 'string' ? document.querySelector(s) : s; if (!e) return null; const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 ? r : null; };
      const hit = (a, b) => !!a && !!b && a.left < b.right - 1 && b.left < a.right - 1 && a.top < b.bottom - 1 && b.top < a.bottom - 1;
      const bad = [], frame = ['header', '#left', '#stage', '#right'];
      frame.forEach((a, i) => frame.slice(i + 1).forEach(b => { if (hit(rect(a), rect(b))) bad.push(a + ' over ' + b); }));
      const st = rect('#stage'), floating = ['#tools', '#status', '#scale', '#toasts .toast'];
      floating.forEach((a, i) => { const r = rect(a); if (!r) return; if (r.left < st.left || r.right > st.right + 0.5 || r.top < st.top || r.bottom > st.bottom + 0.5) bad.push(a + ' outside the room'); floating.slice(i + 1).forEach(b => { if (hit(r, rect(b))) bad.push(a + ' over ' + b); }); });
      if (st.width < 300) bad.push('the room is only ' + Math.round(st.width) + ' px wide');
      ['#left', '#right'].forEach(s => { const pr = rect(s); if (!pr) return; document.querySelectorAll(s + ' *').forEach(e => { const r = rect(e); if (r && !e.closest('[hidden]') && getComputedStyle(e).visibility !== 'hidden' && (r.right > pr.right + 1 || r.left < pr.left - 1)) bad.push((e.id || e.className || e.tagName) + ' sticks out of ' + s); }); });
      document.querySelectorAll('header button').forEach(e => { const r = e.getBoundingClientRect(), g = (e.closest('.seg') || e).getBoundingClientRect(); if (!r.width || r.right > innerWidth || r.right > g.right + 1 || document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)?.closest('button') !== e) bad.push('header: ' + (e.id || e.textContent)); });
      return { bad: [...new Set(bad)].slice(0, 12), stage: Math.round(st.width), left: Math.round((rect('#left') || { width: 0 }).width), right: Math.round((rect('#right') || { width: 0 }).width) };
    });
    await p.click('#things .thing[data-id="sofa-1"]');
    await p.evaluate(() => window.roomprint.pushEdit({ op: 'move', id: 'sofa-1', by: [0.4, -0.3] }));     // a design in progress: every button shows, and a long status line
    await p.keyboard.press('f'); await settle();                 // the whole room, as it is when a room is opened
    await p.keyboard.press('m');                                 // the ruler's instructions: the longest status line there is
    await p.setViewport({ width: 1100, height: 720 }); await wait(250); await settle();
    const narrow = await layout(), narrowFit = await t.roomFit();
    await p.keyboard.press('Escape');
    check('at 1100 px wide nothing overlaps or is cut off, and the room is fitted again', !narrow.bad.length && narrow.stage >= 400 && t.clear(narrowFit), JSON.stringify(narrow) + JSON.stringify(narrowFit));
    await p.keyboard.press('s'); await wait(350); await settle();
    const narrowSheet = await layout(), sheetFit = await t.roomFit();
    await p.keyboard.press('u'); await wait(100);
    const narrowFeet = await layout();
    await p.keyboard.press('u'); await p.keyboard.press('s'); await wait(350);
    check('nor with Measurements open, in metres or in feet', !narrowSheet.bad.length && !narrowFeet.bad.length && narrowSheet.right > narrow.right && narrowSheet.stage >= 300 && t.clear(sheetFit), JSON.stringify(narrowSheet) + JSON.stringify(narrowFeet.bad) + JSON.stringify(sheetFit));
    await p.click('#tLeft'); await p.keyboard.press(']'); await wait(350); await settle();
    const folded = await layout();
    await p.keyboard.press('['); await p.click('#tRight'); await wait(350); await settle();
    const unfolded = await layout();
    check('the list and the inspector fold away and come back, and the room takes the space', folded.left === 0 && folded.right === 0 && folded.stage === 1100 && !folded.bad.length && unfolded.left === narrow.left && unfolded.right === narrow.right && unfolded.stage === narrow.stage, JSON.stringify(folded) + JSON.stringify(unfolded));
    check('no errors in the browser console', t.errs.length === 0, t.errs.join(' | '));
  } catch (e) { t.out.push('FAIL the panels stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await t.b.close();
  return t.out;
}

// ---------------------------------------------------------------------------------------
// The room: its real floor and walls, the drawing of the plan, where photos were taken, and the
// measured points.
// ---------------------------------------------------------------------------------------
async function room() {
  const t = await open(1440, 860), { p, check, settle, drawn, S, layer } = t;
  const near = (a, b, by) => Math.abs(a - b) <= by, apart = (a, b) => Math.hypot(...a.map((n, i) => n - b[i]));
  // The colour of the picture round a place on the floor, on the plan or in 3D.
  const colourAt = (x, z) => p.evaluate((x, z) => {
    const r = window.roomprint, plan = document.getElementById('plan'), v = r.camera().position.clone().set(x, 0, z).project(r.camera()), c = document.createElement('canvas'), q = c.getContext('2d');
    c.width = c.height = 13; [r.renderer.domElement].concat(plan.hidden ? [] : plan).forEach(from => q.drawImage(from, (v.x + 1) / 2 * from.width - 6.5, (1 - v.y) / 2 * from.height - 6.5, 13, 13, 0, 0, 13, 13));
    const d = q.getImageData(0, 0, 13, 13).data, sum = [0, 0, 0]; for (let i = 0; i < d.length; i++) if (i % 4 < 3) sum[i % 4] += d[i];
    return sum.map(n => Math.round(n / 169));
  }, x, z);
  const wood = c => c[0] > c[1] + 12 && c[1] > c[2] + 12 && c[0] < 235;
  const free = [4.55, 3.35];                          // bare floor, in the corner beside the dining table
  try {
    // ---- the photographed floor and walls ----
    const parts = await p.evaluate(() => { const r = window.roomprint.state.real; return r && { walls: r.walls.size, floor: !!r.floor.image, fronts: !!r.fronts }; });
    if (real) check('the photos were laid on all four walls, on the floor and on the furniture\'s fronts', parts && parts.walls === 4 && parts.floor && parts.fronts, JSON.stringify(parts));
    const in3d = await colourAt(...free);
    await p.click('#vplan'); await settle();
    const seen = await colourAt(...free);
    await layer('tReal'); await wait(300); const plain = await colourAt(...free);
    await p.click('#v3d'); await settle(); const plain3d = await colourAt(...free);
    await layer('tReal'); await wait(300); const back3d = await colourAt(...free);
    await p.click('#vplan'); await settle();
    if (real) check('the plan and 3D show the floor as it is in the photos, and a switch in Layers takes it away', wood(seen) && wood(in3d) && plain.join() === '255,255,255' && apart(plain3d, in3d) > 12 && apart(back3d, in3d) < 4 && await p.$eval('#tReal', e => !e.disabled && e.getAttribute('aria-checked') === 'true'), JSON.stringify({ seen, in3d, plain, plain3d, back3d }));
    await p.evaluate(() => window.roomprint.pushEdit({ op: 'set', id: 'floor', color: '#3355aa' })); await drawn(); const painted = await colourAt(...free);
    await p.click('#reset'); await drawn(); const again = await colourAt(...free);
    check('a design with another floor shows that floor, and the real one comes back with the scan', apart(painted, [0x33, 0x55, 0xaa]) < 6 && apart(again, seen) < 4, JSON.stringify([painted, again]));

    // ---- names and lines on the plan ----
    // The lines that run through a name, the names that lie on each other or under a figure, and the lines that were broken for one.
    const lettering = () => p.evaluate(() => {
      const names = window.roomprint.names, o = document.getElementById('stage').getBoundingClientRect(), bad = []; let broken = 0;
      document.querySelectorAll('#overlay .gapline, #overlay .dim > path:not(.ext):not(.under)').forEach(e => {
        const runs = [...e.getAttribute('d').matchAll(/M(-?[\d.]+) (-?[\d.]+)L(-?[\d.]+) (-?[\d.]+)/g)].map(m => m.slice(1).map(Number));
        if (e.matches('.gapline') && runs.length > 3) broken++;                                  // one line and its two ends, or more pieces
        runs.forEach(([a, b, c, d]) => names.forEach(n => { for (let k = 0; k <= 80; k++) { const x = a + (c - a) * k / 80, y = b + (d - b) * k / 80; if (x > n[0] + 1 && x < n[2] - 1 && y > n[1] + 1 && y < n[3] - 1) { bad.push('a line through a name'); break; } } }));
      });
      const on = (a, b) => a[0] < b[2] - 1 && a[2] > b[0] + 1 && a[1] < b[3] - 1 && a[3] > b[1] + 1;
      names.forEach((n, i) => { if (names.slice(i + 1).some(m => on(n, m))) bad.push('a name on a name'); });
      document.querySelectorAll('#overlay .gap rect, #overlay .dim rect').forEach(e => { const r = e.getBoundingClientRect(), q = [r.left - o.left, r.top - o.top, r.right - o.left, r.bottom - o.top]; if (names.some(n => on(n, q))) bad.push('a figure on a name'); });
      return { names: names.length, broken, bad };
    });
    const quiet = await lettering();
    await p.evaluate(() => window.roomprint.select('sofa-1')); await drawn(); const picked = await lettering();
    await p.evaluate(() => window.roomprint.focusOn('table-1')); await settle(); await drawn(); const close = await lettering();
    await p.keyboard.press('Escape'); await p.keyboard.press('f'); await settle();
    check('names stand on the things of the plan, more of them when it is closer', quiet.names >= 4 && close.names >= 4 && await p.evaluate(() => window.roomprint.names.length) === quiet.names, JSON.stringify([quiet, close]));
    check('no line runs through a name, and no name lies on another or under a figure', picked.broken > 0 && ![quiet, picked, close].some(q => q.bad.length), JSON.stringify(picked) + JSON.stringify(quiet.bad) + JSON.stringify(close.bad));
    await layer('tNames'); await drawn(); const none = (await lettering()).names;
    await layer('tNames'); await drawn();
    check('the Names switch takes them off the plan and brings them back', none === 0 && (await lettering()).names === quiet.names);

    // ---- photo spots on the plan ----
    await layer('tPhotos'); await drawn();
    const spot = await p.evaluate(() => { const r = window.roomprint, q = r.state.base.photos[0], c = r.renderer.domElement.getBoundingClientRect(), v = r.camera().position.clone().set(q.position[0], 0, q.position[2]).project(r.camera()); return { id: q.id, x: c.left + (v.x + 1) / 2 * c.width, y: c.top + (1 - v.y) / 2 * c.height, at: q.cameraToRoom.slice(12, 15), look: q.cameraToRoom.slice(8, 11).map(n => -n) }; });
    await p.mouse.click(spot.x, spot.y); await wait(300);
    const card = await p.$eval('#photo', e => ({ open: getComputedStyle(e).display !== 'none', words: e.textContent, wide: e.querySelector('img').naturalWidth }));
    check('a photo spot on the plan opens its photo', card.open && card.words.includes(spot.id) && card.wide > 0, JSON.stringify(card));
    await p.click('#photoStand'); await settle();
    let me = await t.inside();
    check('"Stand here" stands where that photo was taken, and looks the same way', me.view === 'walk' && apart(me.at, spot.at) < 0.02 && me.look.reduce((s, n, i) => s + n * spot.look[i], 0) > 0.9995, JSON.stringify([me, spot]));
    await p.keyboard.press('Escape'); await settle(); await p.click('#photoClose'); await layer('tPhotos');

    // ---- 3D: the walls and the points that are in the way ----
    const thumb = () => p.evaluate(() => { const c = document.createElement('canvas'); c.width = 120; c.height = 90; const q = c.getContext('2d'); q.drawImage(window.roomprint.renderer.domElement, 0, 0, 120, 90); return [...q.getImageData(0, 0, 120, 90).data]; });
    const unlike = (a, b) => a.reduce((s, n, i) => s + Math.abs(n - b[i]), 0) / a.length;
    const walls = () => p.evaluate(() => window.roomprint.model.walls.filter(w => w.userData.hidden).map(w => w.userData.id).sort());
    const points = () => p.evaluate(() => { let hidden = 0, all = 0; window.roomprint.scene.traverse(o => { if (o.isPoints) { all++; if (!o.visible) hidden++; } }); return { hidden, all }; });
    await p.keyboard.press('f'); await settle(); await drawn();
    const first = await thumb(), facing = await walls();
    await p.keyboard.press('1'); await settle(); await layer('tCloud'); await p.waitForFunction(() => window.roomprint.state.cloud, { timeout: 20000 }); await settle(); await drawn();
    const flat = await points(), dotted = await colourAt(...free);
    await layer('tCloud'); await p.keyboard.press('2'); await settle(); await drawn();
    const second = await thumb();
    check('the measured points show on the plan; after that 3D looks as it did, shadows and all', flat.all > 11 && flat.hidden === 0 && wood(dotted) && unlike(first, second) < 1, JSON.stringify(flat) + ' ' + dotted + ' ' + unlike(first, second).toFixed(2));
    await layer('tCloud'); await settle(); await drawn();
    const one = { walls: await walls(), points: await points() };
    const spin = await p.evaluate(() => { const c = window.roomprint.renderer.domElement.getBoundingClientRect(); return [c.left + 110, c.bottom - 90, c.height / 2]; });
    await p.mouse.move(spin[0], spin[1]); await p.mouse.down(); await p.mouse.move(spin[0] + spin[2], spin[1], { steps: 12 }); await p.mouse.up(); await wait(500); await settle(); await drawn();
    const two = { walls: await walls(), points: await points() };
    check('the walls between the eye and the room step aside, and so do the points on them', facing.length === 2 && one.walls.join() === facing.join() && one.points.hidden === 2 && two.walls.length === 2 && two.points.hidden === 2 && !two.walls.some(w => one.walls.includes(w)), JSON.stringify([one, two]));
    await layer('tCloud'); await p.keyboard.press('f'); await settle();

    check('no errors in the browser console', t.errs.length === 0, t.errs.join(' | '));
  } catch (e) { t.out.push('FAIL the room stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await t.b.close();
  return t.out;
}

// ---------------------------------------------------------------------------------------
// Moving about: how the views fit when the stage changes size, walking inside, and the pill that
// marks the chosen view.
// ---------------------------------------------------------------------------------------
async function moves() {
  const t = await open(1440, 860), { p, check, settle, drawn } = t;
  const near = (a, b, by) => Math.abs(a - b) <= by, apart = (a, b) => Math.hypot(...a.map((n, i) => n - b[i]));
  try {
    // ---- both views fit, also when the stage changes size while the camera is on its way ----
    const margins = () => p.evaluate(() => {
      const r = window.roomprint, c = r.camera(), box = r.renderer.domElement, w = box.clientWidth, h = box.clientHeight, b = r.core.bounds(r.state.base), top = r.state.view === 'plan' ? 0 : r.core.summary(r.state.base).ceilingHeight, xs = [], ys = [];
      for (const x of [b.minX, b.maxX]) for (const y of [0, top]) for (const z of [b.minZ, b.maxZ]) { const v = c.position.clone().set(x, y, z).project(c); xs.push((v.x + 1) / 2 * w); ys.push((1 - v.y) / 2 * h); }
      return { w, left: Math.round(Math.min(...xs)), right: Math.round(w - Math.max(...xs)), top: Math.round(Math.min(...ys)), under: Math.round(h - Math.max(...ys)) };
    });
    // free of the tools, the edges and the status line, and as large as that allows in one direction
    const fits = m => m.left >= 80 && m.right >= 26 && m.top >= 12 && m.under >= 60 && ((m.left < 100 && m.right < 75) || (m.top < 75 && m.under < 75));
    const seenAs = [];
    for (const [view, during] of [['1', 0], ['2', 180], ['1', 180], ['2', 420], ['1', 420], ['2', 0]]) { await p.keyboard.press(view); if (during) await wait(during); else await settle(); await p.keyboard.press('s'); await wait(420); await settle(); seenAs.push(await margins()); }
    check('the room fits in both views, also when Measurements opens or closes while the camera is turning', seenAs.every(fits) && new Set(seenAs.map(m => m.w)).size === 2, seenAs.map(m => [m.w, m.left, m.right, m.top, m.under].join('/')).join(' '));

    // ---- walking about inside ----
    const before = await p.evaluate(() => window.roomprint.camera().position.toArray());
    await p.keyboard.press('3'); await settle(); me = await t.inside();
    check('the walk begins at eye height with every wall there, a ceiling overhead and a small plan', me.view === 'walk' && near(me.at[1], 1.6, 0.001) && me.at[0] > 0.3 && me.at[0] < 4.9 && me.at[2] > 0.3 && me.at[2] < 3.5 && !me.hidden && !me.faint && me.lid && me.small, JSON.stringify(me));
    // bare floor ahead, in view, with nothing before it
    const goal = await p.evaluate(() => {
      const r = window.roomprint, c = r.camera(), box = r.renderer.domElement.getBoundingClientRect(), eye = c.position.toArray(), things = r.state.room.objects.map(o => ({ c: o.center, h: o.size.map(n => n / 2), a: o.yaw * Math.PI / 180 }));
      const local = (t, q) => { const d = q.map((n, i) => n - t.c[i]); return [Math.cos(t.a) * d[0] - Math.sin(t.a) * d[2], d[1], Math.sin(t.a) * d[0] + Math.cos(t.a) * d[2]]; };
      const list = [];
      for (let x = 0.6; x < 4.7; x += 0.1) for (let z = 0.6; z < 3.3; z += 0.1) {
        const far = Math.hypot(x - eye[0], z - eye[2]), v = c.position.clone().set(x, 0, z).project(c); if (far < 1 || v.z > 1 || Math.abs(v.x) > 0.55 || v.y < -0.75 || v.y > 0.6) continue;
        const seen = things.every(t => { for (let k = 0; k <= 1; k += 0.01) { const q = local(t, eye.map((n, i) => n + ([x, 0, z][i] - n) * k)); if (q.every((n, i) => Math.abs(n) < t.h[i] + 0.05)) return false; } return true; });
        const room = things.every(t => { const q = local(t, [x, t.c[1], z]); return Math.hypot(Math.max(0, Math.abs(q[0]) - t.h[0]), Math.max(0, Math.abs(q[2]) - t.h[2])) > 0.45; });
        if (seen && room) list.push({ x, z, far, px: box.left + (v.x + 1) / 2 * box.width, py: box.top + (1 - v.y) / 2 * box.height });
      }
      return list.sort((a, b) => a.far - b.far)[0] || null;
    });
    if (goal) await p.mouse.click(goal.px, goal.py); await settle(); me = await t.inside();
    check('a click on the floor goes to that place', goal && near(me.at[0], goal.x, 0.03) && near(me.at[2], goal.z, 0.03) && near(me.at[1], 1.6, 0.001), JSON.stringify([goal, me.at]));
    const mini = await p.$eval('#mini canvas', e => { const r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; });
    await p.mouse.click(...mini); await settle(); const mid = await t.inside();
    check('a click on the small plan goes there, or to the nearest place with room to stand', mid.view === 'walk' && Math.hypot(mid.at[0] - 2.6, mid.at[2] - 1.9) < 1 && apart(mid.at, me.at) > 0.1, JSON.stringify(mid.at));
    const stood = [];
    for (const key of ['w', 'd', 'w']) { await p.keyboard.down(key); await wait(1300); await p.keyboard.up(key); await wait(150); stood.push((await t.inside()).at); }
    const blocked = await p.evaluate(stood => { const r = window.roomprint, things = r.state.room.objects.map(o => r.core.footprint(o)); return stood.filter(q => q[0] < 0.2 || q[0] > 5 || q[2] < 0.2 || q[2] > 3.6 || things.some(f => r.core.math.inPoly([q[0], q[2]], f))).length; }, stood);
    check('walls and furniture are in the way of somebody who walks', blocked === 0 && apart(stood[2], mid.at) > 0.3, JSON.stringify(stood.map(q => q.map(n => +n.toFixed(2)))));
    await p.keyboard.press('Escape'); await settle(); await drawn();
    const after = await p.evaluate(() => window.roomprint.camera().position.toArray()), left = await t.inside();
    check('leaving the walk goes back to the view that was there, with the ceiling gone and the near walls aside', left.view === '3d' && apart(after, before) < 0.01 && !left.lid && !left.small && left.hidden === 2, JSON.stringify([before, after, left.hidden]));

    // ---- the pill that marks the chosen view slides to the one that is chosen ----
    const pill = sel => p.evaluate(sel => { const s = document.querySelector(sel), a = s.querySelector('[aria-pressed="true"]').getBoundingClientRect(), b = s.querySelector('.thumb').getBoundingClientRect(); return Math.max(Math.abs(a.left - b.left), Math.abs(a.right - b.right), Math.abs(a.top - b.top), Math.abs(a.bottom - b.bottom)); }, sel);
    const offs = [];
    for (const b of ['#vplan', '#vwalk', '#v3d']) { await p.click(b); await settle(); await wait(450); offs.push(await pill('#views')); }
    for (const b of ['#uFt', '#uM']) { await p.click(b); await wait(450); offs.push(await pill('.seg[aria-label="Units"]')); }
    await p.setViewport({ width: 1120, height: 760 }); await wait(500); offs.push(await pill('#views'), await pill('.seg[aria-label="Units"]'));
    check('the pill behind the chosen view, and behind the chosen unit, stands exactly behind it', offs.every(n => n < 1), offs.map(n => n.toFixed(2)).join(', '));
    check('no errors in the browser console', t.errs.length === 0, t.errs.join(' | '));
  } catch (e) { t.out.push('FAIL moving about stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await t.b.close();
  return t.out;
}

// ---------------------------------------------------------------------------------------
// The states in between: no rooms at all, a room that is slow to open, one that cannot be, pictures
// of the real floor and walls that are still being made, or that cannot be made on this Mac.
// The server's answers are replaced inside the browser; nothing on disk is touched.
// ---------------------------------------------------------------------------------------
async function states() {
  const b = await launch(1280, 800), out = [];
  const check = (name, ok, extra) => out.push((ok ? 'ok   ' : 'FAIL ') + name + (extra ? '  ' + extra : ''));
  // a page where `answer(url)` may stand in for the server: an answer, a wait, or nothing
  const page = async answer => {
    const p = await b.newPage(); await p.setViewport({ width: 1280, height: 800 }); await p.emulateMediaFeatures(LIGHT);
    const errs = []; p.on('pageerror', e => errs.push(e.message));
    await p.evaluateOnNewDocument(() => { window.ROOMPRINT_QUIET = true; });
    await p.setRequestInterception(true);
    p.on('request', r => { const a = answer(r.url()); if (!a) r.continue(); else if (a.then) a.then(() => r.continue()); else r.respond(a); });
    await p.goto(URL + '/#sample-living-room', { waitUntil: 'domcontentloaded' });
    return { p, errs };
  };
  const see = p => p.evaluate(() => {
    const shown = id => getComputedStyle(document.getElementById(id)).display !== 'none', vis = sel => getComputedStyle(document.querySelector(sel)).visibility, scan = document.getElementById('scan');
    return { empty: shown('empty'), loading: shown('loading'), title: document.querySelector('#empty h2').textContent, words: document.querySelector('#empty p').textContent, blank: document.getElementById('app').classList.contains('blank'),
      scan: scan.textContent.trim(), button: [...document.querySelectorAll('#empty button')].filter(q => q.offsetParent).map(q => q.textContent).join(), viewsOff: [...document.querySelectorAll('#views button')].every(q => q.disabled), tools: vis('#tools'), list: vis('#left .pane'),
      room: !!(window.roomprint && window.roomprint.state.room), sheet: !document.getElementById('sizesDlg').hidden };
  });
  const emptyShown = p => p.waitForFunction(() => getComputedStyle(document.getElementById('empty')).display !== 'none', { timeout: 8000 });
  try {
    let { p, errs } = await page(u => (u.endsWith('/api/scans') ? { contentType: 'application/json', body: '[]' } : null));
    await emptyShown(p);
    await p.keyboard.press('s'); await p.keyboard.press('m'); await p.keyboard.press('1'); await wait(150);
    let s = await see(p);
    check('with no rooms the window says so, says how to get one, and offers nothing that needs a room', s.empty && !s.loading && s.title === 'No rooms yet' && /cable/.test(s.words) && s.button === 'Copy scans from the iPhone' && s.blank && s.scan === 'No rooms' && s.viewsOff && s.tools === 'hidden' && s.list === 'hidden' && !s.sheet && !errs.length, JSON.stringify(s) + ' ' + errs.join(' | '));
    await p.close();

    ({ p, errs } = await page(u => (/raw\.json$/.test(u) ? wait(1500) : null)));
    const waiting = await p.waitForFunction(() => window.roomprint && !window.roomprint.state.room && getComputedStyle(document.getElementById('loading')).display !== 'none', { timeout: 1200 }).then(() => true, () => false);
    const words = await p.$eval('#loading', e => e.textContent.trim());
    await p.waitForFunction(() => window.roomprint.state.room, { timeout: 15000 }); await wait(100);
    s = await see(p);
    check('a room that is slow to open says it is being opened, and then shows', waiting && /Opening the room/.test(words) && s.room && !s.loading && !s.empty && !s.blank && !s.viewsOff && s.tools === 'visible' && !errs.length, JSON.stringify(s) + ' ' + words + ' ' + errs.join(' | '));
    await p.close();

    let broken = true;
    ({ p, errs } = await page(u => (broken && /raw\.json$/.test(u) ? { status: 404, contentType: 'text/plain', body: 'Not found' } : null)));
    await emptyShown(p);
    s = await see(p);
    broken = false;
    await p.evaluate(() => window.roomprint.loadScan('sample-living-room')); await p.waitForFunction(() => window.roomprint.state.room, { timeout: 15000 }); await wait(100);
    const again = await see(p);
    check('a room that cannot be opened says so in plain words, and the next one opens as usual', s.empty && !s.loading && s.title === 'This room could not be opened' && /raw\.json/.test(s.words) && !/Unexpected|JSON\.parse|SyntaxError/.test(s.words) && s.blank && !s.scanOff && again.room && !again.empty && !again.blank && !again.viewsOff && !errs.length, JSON.stringify(s) + ' ' + errs.join(' | '));
    await p.close();

    // The room does not wait for the pictures of its real floor and walls: it is there in plain colours, and then they are laid on it.
    const dress = p => p.evaluate(() => { const r = window.roomprint, b = document.getElementById('tReal'), g = document.getElementById('progress'); return { room: !!r.state.room, real: !!r.state.real, says: document.getElementById('status').textContent, bar: !g.hidden && g.firstElementChild.style.width, off: b.disabled, on: b.getAttribute('aria-checked') === 'true', why: b.dataset.tip, colours: Object.keys(r.state.colors).length, cloud: r.state.layers.cloud }; });
    const answer = body => ({ contentType: 'application/json', body: JSON.stringify(body) });
    if (real) {
      const t0 = Date.now(); let asked = 0;
      ({ p, errs } = await page(u => (/\/surfaces$/.test(u) && (++asked, Date.now() - t0 < 2600) ? answer({ state: 'making', part: 0.4, first: false }) : null)));
      await p.waitForFunction(() => window.roomprint && window.roomprint.state.room, { timeout: 15000 }); await wait(500);
      const bare = await dress(p);
      await p.waitForFunction(() => window.roomprint.state.real, { timeout: 15000 }); await wait(300);
      const dressed = await dress(p);
      check('a room whose pictures are not made yet is there at once, says what is going on, and gets its real floor and walls when they are', bare.room && !bare.real && bare.off && bare.bar === '40%' && /^Laying the photos on the floor and the walls/.test(bare.says) && asked > 2 && dressed.real && !dressed.off && dressed.on && !dressed.bar && /^19 photos/.test(dressed.says) && !errs.length, JSON.stringify([bare, dressed]) + ' ' + errs.join(' | '));
      await p.close();
    }
    const why = 'Putting the photos on the room needs Xcode, Apple’s free developer app, on this Mac.';
    ({ p, errs } = await page(u => (/\/surfaces$/.test(u) ? answer({ state: 'none', why }) : null)));
    await p.waitForFunction(() => window.roomprint && window.roomprint.state.room && Object.keys(window.roomprint.state.colors).length > 5, { timeout: 20000 }).catch(() => {}); await wait(200);
    const without = await dress(p);
    check('where they cannot be made the room has plain colours, taken from the photos, and the switch says why', without.room && !without.real && without.off && !without.on && without.why === why && without.colours > 5 && !without.cloud && !without.bar && !errs.length, JSON.stringify(without) + ' ' + errs.join(' | '));
    await p.close();
  } catch (e) { out.push('FAIL the states stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await b.close();
  return out;
}

// ---------------------------------------------------------------------------------------
// Copying scans from the iPhone with the button. A folder stands in for the phone, so what
// is tested is everything but the cable itself.
// ---------------------------------------------------------------------------------------
async function phone() {
  const out = [], check = (name, ok, extra) => out.push((ok ? 'ok   ' : 'FAIL ') + name + (extra ? '  ' + extra : ''));
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'roomprint-test-')), home = path.join(tmp, 'mac'), far = path.join(tmp, 'phone'), at = 'http://127.0.0.1:4791';
  const scan = (id, name) => {
    fs.cpSync(SAMPLE, path.join(far, id), { recursive: true, filter: f => !/designs|tape\.json|room\.json|ROOM\.md|lidar\.json/.test(path.basename(f)) });
    const f = path.join(far, id, 'raw.json'), raw = JSON.parse(fs.readFileSync(f, 'utf8')); raw.name = name; raw.id = id; fs.writeFileSync(f, JSON.stringify(raw));
  };
  const server = serve(4791, home, { ROOMPRINT_PULL_FROM: far });
  const b = await launch(1280, 800);
  try {
    await answers(at);
    const p = await b.newPage(); await p.setViewport({ width: 1280, height: 800 }); await p.emulateMediaFeatures(LIGHT);
    const errs = []; p.on('pageerror', e => errs.push(e.message));
    await p.evaluateOnNewDocument(() => { window.ROOMPRINT_QUIET = true; });
    // every note the page puts up, also the ones that are gone again before anyone could ask
    await p.evaluateOnNewDocument(() => { window.notes = []; new MutationObserver(() => { const n = document.querySelector('#toasts .toast.busy'); if (n && window.notes[window.notes.length - 1] !== n.textContent) window.notes.push(n.textContent); }).observe(document, { subtree: true, childList: true, characterData: true }); });
    await p.goto(at + '/', { waitUntil: 'networkidle0' });
    await p.waitForFunction(() => window.roomprint && window.roomprint.state.room, { timeout: 15000 });
    const choose = async words => { await p.click('#scan'); const y = await p.evaluate(words => { const e = [...document.querySelectorAll('.menu .menu-item')].find(q => q.textContent.includes(words)), r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; }, words); await p.mouse.click(y[0], y[1]); };
    const copy = () => choose('Copy scans from the iPhone');
    const said = () => p.waitForFunction(() => { const t = document.querySelector('#toasts .toast:not(.busy):not(.out):last-child'); return t && !document.querySelector('#toasts .toast.busy:not(.out)') && t.textContent; }, { timeout: 40000 }).then(h => h.jsonValue());
    const quiet = () => p.evaluate(() => document.querySelectorAll('#toasts .toast').forEach(t => t.remove()));
    const now = () => p.evaluate(() => ({ id: window.roomprint.state.scan.id, rooms: window.roomprint.state.scans.length, name: document.querySelector('#scan').textContent.trim(), edits: window.roomprint.state.edits.length, notes: window.notes }));

    await copy();
    let s = await said();
    check('with no phone on the cable it says what to do, and offers to try again', /No iPhone was found\. Connect it with its cable, unlock it/.test(s) && /Try again/.test(s), s);

    scan('room-a', 'Kitchen');
    await p.click('#toasts .toast-act');
    s = await said(); let q = await now();
    check('trying again copies the scan, tells how far it is, and opens the new room', /“Kitchen” is here/.test(s) && q.id === 'room-a' && q.rooms === 2 && q.name === 'Kitchen' && q.notes.some(n => /Copying from the test phone/.test(n)), JSON.stringify(q));
    check('the copied scan is measured from its depth maps on the way in', fs.existsSync(path.join(home, 'scans/room-a/lidar.json')) && fs.existsSync(path.join(home, 'scans/room-a/ROOM.md')));
    await quiet();

    await copy();
    s = await said();
    check('copying again with nothing new says so', /Nothing new on the test phone/.test(s) && (await now()).id === 'room-a', s);
    await quiet();

    // a change that is not saved must survive another room arriving, and tape sizes from the phone come in
    await p.evaluate(() => { const r = window.roomprint; r.state.selected = null; });
    await p.click('#things [data-id="sofa-1"], .things [data-id="sofa-1"]').catch(() => null);
    await p.keyboard.press('r'); await wait(150);
    const before = (await now()).edits;
    scan('room-b', 'Bedroom');
    fs.writeFileSync(path.join(far, 'room-a', 'tape.json'), JSON.stringify({ version: 1, tape: { 'sofa-1': { width: { m: 2.08, at: new Date().toISOString() } } } }));
    await copy();
    s = await said(); q = await now();
    check('a room with unsaved changes stays open when another arrives, which is offered instead', before > 0 && /“Bedroom” is here/.test(s) && /Open/.test(s) && q.id === 'room-a' && q.edits === before && q.rooms === 3, JSON.stringify(q) + ' ' + before);
    await p.waitForFunction(() => { const t = window.roomprint.state.tape; return t['sofa-1'] && t['sofa-1'].width.m === 2.08; }, { timeout: 4000 }).then(() => true, () => false).then(ok => check('a size typed on the phone reaches the open room', ok));
    await p.click('#toasts .toast-act'); await p.waitForFunction(() => window.roomprint.state.scan.id === 'room-b' && window.roomprint.state.room, { timeout: 15000 });
    check('"Open" on the note goes to it', (await now()).name === 'Bedroom');
    await quiet();

    await choose('Put the app on the iPhone');
    s = await said(); q = await now();
    await p.click('#scan'); const hint = await p.$eval('.menu .menu-item:last-child .menu-hint', e => e.textContent); await p.keyboard.press('Escape');
    check('the app can be put on the phone from the same menu, which then says until when it opens', /^Roomprint is on the test phone\. It opens until /.test(s) && q.notes.includes('Building the app…') && q.notes.includes('Putting it on the test phone…') && /^The one on it opens until /.test(hint), s + ' | ' + hint);
    check('nothing went wrong in the page meanwhile', !errs.length, errs.join(' '));
  } catch (e) { out.push('FAIL copying from the phone stopped early  ' + (e.stack || e.message).split('\n').slice(0, 3).join(' ')); }
  await b.close(); server.kill(); fs.rmSync(tmp, { recursive: true, force: true });
  return out;
}

(async () => {
  const only = process.env.PART, took = [], run = async (name, part) => { if (only && only !== name) return []; const t0 = Date.now(), out = await part(); took.push(name + ' ' + ((Date.now() - t0) / 1000).toFixed(1) + ' s'); return out; };
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'roomprint-viewer-')), server = serve(PORT, tmp), end = () => { server.kill(); putBack(); fs.rmSync(tmp, { recursive: true, force: true }); };
  setAside();
  process.on('SIGINT', () => { end(); process.exit(130); });
  let out;
  try {
    await answers(URL);
    // The photos are laid on the sample room once, before anybody looks at it.
    for (let s = { state: 'making' }; s.state === 'making'; await wait(100)) { s = await (await fetch(URL + '/api/scans/sample-living-room/surfaces')).json(); real = s.state === 'ready'; if (s.state === 'none') console.log('note: ' + s.why); }
    out = [].concat(...await Promise.all([run('work', work), run('looks', looks), run('panels', panels), run('room', room), run('moves', moves), run('states', states), run('phone', phone)]));
  } finally { end(); }
  console.log(out.join('\n') + '\n\n' + took.join(', '));
  console.log(out.some(l => l.startsWith('FAIL')) ? '\nSome checks FAILED' : '\nAll ' + out.length + ' checks passed');
  // Ends here: the updater that Chrome starts after a while would hold this up for another half minute.
  process.stdout.write('', () => process.exit(out.some(l => l.startsWith('FAIL')) ? 1 : 0));
})().catch(e => { console.error(e); process.exit(1); });
