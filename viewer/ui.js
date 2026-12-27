// The small pieces the viewer's interface is built from: icons put into the page, tooltips
// that show the shortcut, toasts, menus (the pickers and the right-click menu), switches,
// popovers, the theme, and the settings the browser remembers. Nothing here knows about rooms.

import { icon } from './icons.js';

export const $ = id => document.getElementById(id);

export function el(tag, attrs, text) {
  const e = document.createElement(tag);
  Object.entries(attrs || {}).forEach(([k, v]) => {
    if (v == null || v === false) return;
    if (/^(data-|aria-)|^(role|for|tabindex)$/.test(k)) e.setAttribute(k, v === true ? 'true' : v); else e[k] = v;
  });
  if (text != null) e.textContent = text;
  return e;
}
export function ic(name, size) { const t = document.createElement('template'); t.innerHTML = icon(name, size); return t.content.firstChild; }

// Every element with data-ic="name" gets that icon as its first child.
export function decorate(root) { (root || document).querySelectorAll('[data-ic]').forEach(e => { if (!e.querySelector(':scope > svg.ic')) e.prepend(ic(e.dataset.ic)); }); }

export const store = {
  get(key, fallback) { try { const v = localStorage.getItem('roomprint.' + key); return v == null ? fallback : JSON.parse(v); } catch (e) { return fallback; } },
  set(key, value) { try { localStorage.setItem('roomprint.' + key, JSON.stringify(value)); } catch (e) { /* a private window may refuse */ } }
};

// ---------- what Esc closes, newest first ----------

const stack = [];
function opened(close) { const item = { close }; stack.push(item); return () => { const i = stack.indexOf(item); if (i >= 0) stack.splice(i, 1); }; }
export function closeTop() { const t = stack[stack.length - 1]; if (!t) return false; t.close(true); return true; }

// ---------- tooltips: data-tip="words" data-key="M" data-tip-at="right" ----------

let tip = null, tipTimer = 0, tipFor = null, tipSeen = 0;
function showTip(t) {
  const text = t.getAttribute('data-tip'); if (!text || !t.isConnected) return;
  if (!tip) { tip = el('div', { className: 'tip', role: 'tooltip' }); document.body.append(tip); }
  tip.textContent = ''; tip.append(el('span', null, text));
  (t.getAttribute('data-key') || '').split(' ').filter(Boolean).forEach(k => tip.append(el('kbd', null, k)));
  tip.hidden = false; tip.style.left = tip.style.top = '0px';
  const r = t.getBoundingClientRect(), b = tip.getBoundingClientRect(), side = t.getAttribute('data-tip-at') || 'bottom', gap = 8;
  let x = r.left + r.width / 2 - b.width / 2, y = r.bottom + gap;
  if (side === 'right') { x = r.right + gap; y = r.top + r.height / 2 - b.height / 2; }
  else if (side === 'left') { x = r.left - gap - b.width; y = r.top + r.height / 2 - b.height / 2; }
  else if (side === 'top' || y + b.height > innerHeight - 6) y = r.top - gap - b.height;
  tip.style.left = Math.round(Math.max(6, Math.min(innerWidth - b.width - 6, x))) + 'px';
  tip.style.top = Math.round(Math.max(6, Math.min(innerHeight - b.height - 6, y))) + 'px';
}
function hideTip() {
  clearTimeout(tipTimer); tipFor = null;
  if (tip && !tip.hidden) { tip.hidden = true; tipSeen = performance.now(); }
}
function wantTip(t) {
  if (t === tipFor) return;
  hideTip(); if (!t) return;
  tipFor = t;
  // moving along a row of buttons: the next one answers at once
  tipTimer = setTimeout(() => { if (tipFor === t) showTip(t); }, performance.now() - tipSeen < 500 ? 80 : 480);
}
export function tips() {
  document.addEventListener('pointerover', ev => { if (ev.pointerType !== 'touch') wantTip(ev.target.closest ? ev.target.closest('[data-tip]') : null); });
  document.addEventListener('pointerdown', hideTip, true);
  document.addEventListener('keydown', hideTip, true);
  document.addEventListener('wheel', hideTip, { capture: true, passive: true });
  document.documentElement.addEventListener('pointerleave', hideTip);
  document.addEventListener('focusin', ev => { if (ev.target.matches && ev.target.matches('[data-tip]:focus-visible')) wantTip(ev.target); });
  document.addEventListener('focusout', hideTip);
}

// ---------- toasts ----------

export function toast(text, o) {
  o = o || {};
  const host = $('toasts'), t = el('div', { className: 'toast' + (o.kind ? ' ' + o.kind : '') });
  let gone = false;
  const drop = () => { if (gone) return; gone = true; t.classList.add('out'); setTimeout(() => t.remove(), 200); };
  t.append(ic(o.kind === 'bad' || o.kind === 'warn' ? 'alert' : 'check', 16), el('span', null, text));
  if (o.action) {
    const b = el('button', { className: 'toast-act', type: 'button' }, o.action.label);
    b.addEventListener('click', () => { drop(); o.action.run(); });
    t.append(b);
  }
  host.append(t);
  const old = [...host.children].filter(c => !c.classList.contains('busy'));
  while (old.length > 3) old.shift().remove();
  setTimeout(drop, o.ms || (o.action ? 6000 : 2600));
  return drop;
}

// A note that stays while something goes on, and says how far it has got.
export function busy(text) {
  const t = el('div', { className: 'toast busy', role: 'status' }), words = el('span', null, text);
  t.append(el('i', { className: 'spin' }), words); $('toasts').append(t);
  return { say(s) { if (words.textContent !== s) words.textContent = s; }, done() { t.classList.add('out'); setTimeout(() => t.remove(), 200); } };
}

// ---------- menus ----------

// items: { label, hint, tag, key, icon, checked, value, danger, disabled, run } or { sep: true } or { head: 'words' }
// opts: { anchor: element, align: 'right', at: [x, y], role: 'listbox', label, width }
let menu = null;
export function closeMenu() { if (menu) menu.close(false); }
export function menuFor(anchor) { return !!menu && menu.anchor === anchor; }
export function openMenu(items, opts) {
  closeMenu(); opts = opts || {};
  const list = opts.role === 'listbox', anchor = opts.anchor || null;
  const box = el('div', { className: 'menu', role: list ? 'listbox' : 'menu', tabindex: '-1' });
  if (opts.label) box.setAttribute('aria-label', opts.label);
  const rows = [];
  let active = -1;
  const setActive = (i, scroll) => {
    if (rows[active]) rows[active].classList.remove('active');
    active = i;
    if (rows[i]) { rows[i].classList.add('active'); if (scroll) rows[i].scrollIntoView({ block: 'nearest' }); }
  };
  items.forEach(it => {
    if (it.sep) { box.append(el('div', { className: 'menu-sep' })); return; }
    if (it.head) { box.append(el('div', { className: 'menu-head' }, it.head)); return; }
    const b = el('button', { className: 'menu-item' + (it.danger ? ' danger' : ''), type: 'button', role: list ? 'option' : 'menuitem', disabled: !!it.disabled, tabindex: '-1' });
    if (it.value !== undefined) b.dataset.value = it.value;
    if (list) b.setAttribute('aria-selected', it.checked ? 'true' : 'false');
    const lead = el('span', { className: 'menu-lead' });
    if (it.checked) lead.append(ic('check', 16)); else if (it.icon) lead.append(ic(it.icon, 16));
    const body = el('span', { className: 'menu-body' });
    body.append(el('span', { className: 'menu-label' }, it.label));
    if (it.hint) body.append(el('span', { className: 'menu-hint' }, it.hint));
    b.append(lead, body);
    if (it.tag) b.append(el('span', { className: 'menu-tag' }, it.tag));
    if (it.key) it.key.split(' ').forEach(k => b.append(el('kbd', null, k)));
    b.addEventListener('click', () => { close(true); if (it.run) it.run(); });
    b.addEventListener('pointermove', () => { if (rows[active] !== b) setActive(rows.indexOf(b), false); });
    b.dataset.search = String(it.label).toLowerCase();
    rows.push(b); box.append(b);
  });
  document.body.append(box);
  // where it goes: under its button, or at the pointer; kept on the screen either way
  let x, y;
  if (anchor) {
    const r = anchor.getBoundingClientRect();
    box.style.minWidth = Math.max(r.width, opts.width || 0) + 'px';
    const b = box.getBoundingClientRect();
    x = opts.align === 'right' ? r.right - b.width : r.left; y = r.bottom + 4;
    if (y + b.height > innerHeight - 8 && r.top - 4 - b.height > 8) y = r.top - 4 - b.height;
    anchor.setAttribute('aria-expanded', 'true');
  } else {
    if (opts.width) box.style.minWidth = opts.width + 'px';
    const b = box.getBoundingClientRect();
    x = opts.at[0]; y = opts.at[1];
    if (y + b.height > innerHeight - 8) y = Math.max(8, y - b.height);
  }
  const w = box.getBoundingClientRect().width;
  box.style.left = Math.round(Math.max(8, Math.min(innerWidth - w - 8, x))) + 'px';
  box.style.top = Math.round(Math.max(8, y)) + 'px';
  box.style.maxHeight = Math.max(120, innerHeight - Math.max(8, y) - 8) + 'px';

  const able = i => rows[i] && !rows[i].disabled;
  const move = (from, step) => { const n = rows.length; for (let k = 1; k <= n; k++) { const i = ((from + step * k) % n + n) % n; if (able(i)) return i; } return from; };
  box.addEventListener('keydown', ev => {
    ev.stopPropagation();
    if (ev.key === 'ArrowDown') setActive(move(active, 1), true);
    else if (ev.key === 'ArrowUp') setActive(move(active < 0 ? 0 : active, -1), true);
    else if (ev.key === 'Home') setActive(move(-1, 1), true);
    else if (ev.key === 'End') setActive(move(0, -1), true);
    else if (ev.key === 'Enter' || ev.key === ' ') { if (rows[active]) rows[active].click(); }
    else if (ev.key === 'Escape' || ev.key === 'Tab') close(true);
    else if (ev.key.length === 1 && !ev.metaKey && !ev.ctrlKey) {
      const k = ev.key.toLowerCase(), n = rows.length;
      for (let j = 1; j <= n; j++) { const i = (Math.max(active, -1) + j) % n; if (able(i) && rows[i].dataset.search.startsWith(k)) { setActive(i, true); break; } }
      return;
    } else return;
    ev.preventDefault();
  });
  const away = ev => {
    if (box.contains(ev.target) || (anchor && anchor.contains(ev.target))) return;
    // a press on the room only puts the menu away; it does not also pick something up
    if (ev.target.closest && ev.target.closest('canvas')) ev.stopPropagation();
    close(false);
  };
  const shut = () => close(false);
  const forget = opened(back => close(back));
  const me = { anchor, close };
  function close(back) {
    if (menu !== me) return;
    menu = null; forget(); box.remove();
    document.removeEventListener('pointerdown', away, true); window.removeEventListener('blur', shut); window.removeEventListener('resize', shut);
    if (anchor) { anchor.setAttribute('aria-expanded', 'false'); if (back) anchor.focus({ preventScroll: true }); }
    if (opts.onClose) opts.onClose();
  }
  document.addEventListener('pointerdown', away, true); window.addEventListener('blur', shut); window.addEventListener('resize', shut);
  menu = me;
  const first = rows.findIndex(r => r.getAttribute('aria-selected') === 'true');
  if (first >= 0) setActive(first, true);
  box.focus({ preventScroll: true });
  return me;
}

// A button that works like a select: it shows the chosen option and opens a list.
// The choice is the button's own `value`, so code and tests can read it as before.
export function picker(btn, opts) {
  let options = [];
  const text = btn.querySelector('.pk-tx');
  const api = {
    options(list) { options = list; api.show(); },
    set(v) { btn.value = v == null ? '' : v; api.show(); },
    show() { const o = options.find(q => q.value === btn.value); text.textContent = o ? o.short || o.label : opts.placeholder || ''; btn.classList.toggle('unset', !o); }
  };
  btn.setAttribute('aria-haspopup', 'listbox'); btn.setAttribute('aria-expanded', 'false');
  btn.append(ic('chev', 14));
  btn.addEventListener('click', () => {
    if (menuFor(btn)) { closeMenu(); return; }
    const more = opts.more ? opts.more() : [];             // things to do, under the things to choose
    if (!options.length && !more.length) return;
    openMenu(options.map(o => ({
      label: o.label, hint: o.hint, tag: o.tag, value: o.value, checked: o.value === btn.value,
      run() { if (o.value === btn.value) return; btn.value = o.value; api.show(); opts.onPick(o.value); }
    })).concat(options.length && more.length ? [{ sep: true }] : [], more), { anchor: btn, role: 'listbox', label: opts.label, align: opts.align });
  });
  return api;
}

// A panel that opens beside its button and stays open while it is being used.
export function popover(btn, panel, opts) {
  opts = opts || {};
  let forget = null;
  const away = ev => { if (!panel.contains(ev.target) && !btn.contains(ev.target)) close(); };
  function close() {
    if (panel.hidden) return;
    panel.hidden = true; btn.setAttribute('aria-expanded', 'false');
    document.removeEventListener('pointerdown', away, true); if (forget) forget(); forget = null;
  }
  function show() {
    if (!panel.hidden) return;
    panel.hidden = false; btn.setAttribute('aria-expanded', 'true');
    document.addEventListener('pointerdown', away, true); forget = opened(close);
    if (opts.onOpen) opts.onOpen();
  }
  btn.setAttribute('aria-expanded', 'false');
  btn.addEventListener('click', () => (panel.hidden ? show() : close()));
  return { show, close, toggle: () => (panel.hidden ? show() : close()), get open() { return !panel.hidden; } };
}

// A side sheet or anything else with its own way of closing joins the Esc order with this.
export function escCloses(close) { return opened(close); }

// ---------- switches: <button class="sw" role="switch" aria-checked="false"> ----------

export const isOn = e => e.getAttribute('aria-checked') === 'true';
export function setOn(e, on) { e.setAttribute('aria-checked', on ? 'true' : 'false'); }
export function switches() {
  document.addEventListener('click', ev => {
    const s = ev.target.closest ? ev.target.closest('.sw') : null;
    if (!s || s.disabled) return;
    setOn(s, !isOn(s));
    s.dispatchEvent(new Event('change', { bubbles: true }));
  });
}
export function press(id, on) { $(id).setAttribute('aria-pressed', on ? 'true' : 'false'); }

// The chosen part of a choice pill (class "seg") is marked by a capsule that slides from one part to the next.
export function pills() {
  document.querySelectorAll('.seg').forEach(seg => {
    const thumb = el('i', { className: 'thumb', 'aria-hidden': 'true' }); seg.prepend(thumb);
    const lay = () => { const b = seg.querySelector('[aria-pressed=true]'); if (b) { thumb.style.width = b.offsetWidth + 'px'; thumb.style.transform = 'translateX(' + b.offsetLeft + 'px)'; } };
    new MutationObserver(lay).observe(seg, { subtree: true, attributes: true, attributeFilter: ['aria-pressed'] });
    new ResizeObserver(lay).observe(seg);
    lay(); requestAnimationFrame(() => requestAnimationFrame(() => seg.classList.add('ready')));      // it slides only once it has a place
  });
}

// ---------- dialogs: a press on the dimmed page behind one closes it ----------

// The dialog itself gets the keys when it opens, not its Close button, which would have a ring round it that nobody asked for.
export function showDialog(id) { const d = $(id); d.tabIndex = -1; d.showModal(); d.focus({ preventScroll: true }); }

export function dialogs() {
  document.querySelectorAll('dialog').forEach(d => {
    let outside = false;
    d.addEventListener('pointerdown', ev => { outside = ev.target === d; });
    d.addEventListener('click', ev => { if (ev.target === d && outside) d.close(); });
  });
}

// ---------- theme: follows the system until the person chooses otherwise ----------

export function themeInit(onChange) {
  const mq = matchMedia('(prefers-color-scheme: dark)'), root = document.documentElement;
  const system = () => (mq.matches ? 'dark' : 'light');
  const apply = () => {
    const pinned = store.get('theme', null), t = pinned === 'dark' || pinned === 'light' ? pinned : system();
    if (root.dataset.theme === t) return;
    // The whole page changes over in one go: nothing fades from its old colour by itself.
    root.classList.add('at-once'); root.dataset.theme = t; onChange(t); root.getBoundingClientRect(); root.classList.remove('at-once');
  };
  mq.addEventListener('change', apply);
  apply();
  return {
    get: () => root.dataset.theme,
    // choosing the theme the system already has hands the choice back to the system
    toggle() { const next = root.dataset.theme === 'dark' ? 'light' : 'dark'; store.set('theme', next === system() ? null : next); apply(); return next; }
  };
}
