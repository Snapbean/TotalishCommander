'use strict';

const REDUCE = matchMedia('(prefers-reduced-motion: reduce)').matches;
const sleep = ms => new Promise(r => setTimeout(r, ms));

function h(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

// ByteCountFormatter-style sizes, as the app shows them.
function fmt(b) {
  if (!b) return 'Zero KB';
  if (b < 1000) return b + ' bytes';
  if (b < 1e6) return Math.round(b / 1e3) + ' KB';
  if (b < 1e9) return (b / 1e6).toFixed(1) + ' MB';
  return (b / 1e9).toFixed(2) + ' GB';
}
function clock(s) { s = Math.max(0, Math.ceil(s)); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); }
function today() {
  const d = new Date(), p = n => String(n).padStart(2, '0');
  return `${p(d.getDate())}.${p(d.getMonth() + 1)}.${d.getFullYear()} ${p(d.getHours())}:${p(d.getMinutes())}`;
}

const F = (name, size, date) => ({ name, size, date });
const D = (name, date) => ({ name, dir: true, date });
const UP = { name: '..', dir: true, up: true };

function splitName(item) {
  if (item.dir) return [item.name, ''];
  const i = item.name.lastIndexOf('.');
  return i > 0 ? [item.name.slice(0, i), item.name.slice(i + 1)] : [item.name, ''];
}
const byName = (a, b) => a.name.localeCompare(b.name, 'en', { sensitivity: 'base', numeric: true });
function sortItems(list, sort) {
  const dirs = list.filter(i => i.dir).sort(byName);
  const files = list.filter(i => !i.dir).sort((a, b) => {
    let r = 0;
    if (sort.key === 'size') r = a.size - b.size;
    else if (sort.key === 'ext') r = splitName(a)[1].localeCompare(splitName(b)[1]);
    return (r || byName(a, b)) * (sort.asc ? 1 : -1);
  });
  return dirs.concat(files);
}
const parentOf = p => p.slice(0, p.lastIndexOf('/'));
const baseOf = p => p.slice(p.lastIndexOf('/') + 1) || p;

// ---------- Panel: tab strip, path header, columns, rows, status line ----------

class Panel {
  constructor({ rows = 8, tabs = false } = {}) {
    this.el = h('div', 'pw');
    if (tabs) {
      this.tabsEl = h('div', 'tabs');
      this.el.append(this.tabsEl);
      this.tabList = [{ t: '' }];
      this.tabSel = 0;
    }
    const card = h('div', 'panel');
    this.ph = h('div', 'ph');
    this.phs = h('span');
    this.ph.append(this.phs);
    this.colsEl = h('div', 'cols');
    this.rowsEl = h('div', 'rows');
    this.rowsEl.style.setProperty('--n', rows);
    this.n = rows;
    card.append(this.ph, this.colsEl, this.rowsEl);
    this.st = h('div', 'status');
    this.el.append(card, this.st);
    this.items = [];
    this.cursor = 0;
    this.marked = new Set();
    this.fresh = new Set();
    this.sort = { key: 'name', asc: true };
    this.path = '';
    this.note = null;
    this.render();
  }

  get active() { return this.el.classList.contains('active'); }
  set active(v) { this.el.classList.toggle('active', v); }
  get cur() { return this.items[this.cursor]; }

  show(path, items, { cursorName = null, parent = true, keepMarks = false, fresh = [] } = {}) {
    this.path = path;
    this.items = (parent ? [UP] : []).concat(sortItems(items, this.sort));
    if (!keepMarks) this.marked.clear();
    for (const m of [...this.marked]) if (!this.items.some(i => i.name === m)) this.marked.delete(m);
    const at = cursorName == null ? -1 : this.items.findIndex(i => i.name === cursorName);
    this.cursor = at >= 0 ? at : keepMarks ? Math.min(this.cursor, this.items.length - 1) : 0;
    this.fresh = new Set(fresh);
    this.note = null;
    if (this.tabsEl) this.tabList[this.tabSel].t = baseOf(path);
    this.render();
    this.fresh.clear();
  }

  loading(path) {
    this.path = path;
    this.items = [];
    this.note = `Loading ${path} …`;
    this.render();
  }

  move(d) { this.to(this.cursor + d); }
  to(i) {
    this.cursor = Math.max(0, Math.min(this.items.length - 1, i));
    this.render();
  }
  toggleMark() {
    const it = this.cur;
    if (!it || it.up) return;
    this.marked.has(it.name) ? this.marked.delete(it.name) : this.marked.add(it.name);
  }
  selection() {
    const m = this.items.filter(i => this.marked.has(i.name));
    if (m.length) return m;
    return this.cur && !this.cur.up ? [this.cur] : [];
  }

  renderTabs() {
    if (!this.tabsEl) return;
    this.tabsEl.replaceChildren();
    this.tabList.forEach((tab, i) => {
      const el = h('div', 'tab' + (i === this.tabSel ? ' sel' : '') + (tab.isNew ? ' new' : ''));
      if (tab.locked) el.append(h('span', 'lock'));
      el.append(h('span', 'tn', tab.t));
      if (this.tabList.length > 1) el.append(h('span', 'x', '×'));
      tab.isNew = false;
      this.tabsEl.append(el);
    });
    this.tabsEl.append(h('span', 'plus', '+'));
  }

  render() {
    this.renderTabs();
    this.phs.textContent = '\u200E' + this.path + '\u200E'; // left-to-right inside an rtl box: long paths lose their head
    this.colsEl.replaceChildren();
    [['NAME', 'name'], ['EXT', 'ext'], ['SIZE', 'size'], ['DATE', 'date']].forEach(([label, key]) => {
      const on = this.sort.key === key;
      this.colsEl.append(h('span', on ? 'on' : null, label + (on ? (this.sort.asc ? ' ▲' : ' ▼') : '')));
    });
    this.rowsEl.replaceChildren();
    this.items.forEach((it, i) => {
      const r = h('div', 'row');
      r.dataset.i = i;
      if (it.dir) r.classList.add('dir');
      if (this.marked.has(it.name)) r.classList.add('mk');
      if (i === this.cursor) r.classList.add('cur');
      if (this.fresh.has(it.name)) r.classList.add('in');
      const [base, ext] = it.up ? ['..', ''] : splitName(it);
      const size = it.up ? '<DIR>' : it.dir ? (it.size != null ? fmt(it.size) : '<DIR>') : fmt(it.size);
      r.append(h('span', 'nm', (it.shown || '') + base), h('span', null, ext), h('span', null, size), h('span', 'dt', it.date || ''));
      this.rowsEl.append(r);
    });
    // Keep the cursor row in view.
    const rowH = 21, top = this.cursor * rowH, view = this.n * rowH;
    const st = this.rowsEl.scrollTop;
    if (top < st) this.rowsEl.scrollTop = top;
    else if (top + rowH > st + view) this.rowsEl.scrollTop = top + rowH - view;
    this.st.textContent = this.note ?? this.statusLine();
  }

  statusLine() {
    const list = this.items.filter(i => !i.up);
    const files = list.filter(i => !i.dir), dirs = list.filter(i => i.dir);
    const mf = files.filter(i => this.marked.has(i.name)), md = dirs.filter(i => this.marked.has(i.name));
    const bytes = l => l.reduce((s, i) => s + (i.size || 0), 0);
    return `${fmt(bytes(mf.concat(md)))} / ${fmt(bytes(list))} in ${mf.length} / ${files.length} file(s), ${md.length} / ${dirs.length} dir(s)`;
  }
}

// ---------- Small building blocks ----------

const FKEYS = [['F3', 'View', 1], ['F4', 'Edit', 1], ['F5', 'Copy'], ['F6', 'Move'], ['F7', 'New Folder'], ['F8', 'Delete'], ['F9', 'Terminal', 1]];
function fkeyBar(onKey) {
  const bar = h('div', 'fkeys');
  for (const [k, t, minor] of FKEYS) {
    const b = h('button', 'fk' + (minor ? ' minor' : ''));
    b.type = 'button';
    b.dataset.k = k;
    b.tabIndex = -1;
    b.append(h('b', null, k), h('span', null, t));
    if (onKey) b.addEventListener('click', e => { e.stopPropagation(); onKey(k); });
    bar.append(b);
  }
  return bar;
}
function flashKey(bar, k) {
  const b = bar && bar.querySelector(`[data-k="${k}"]`);
  if (!b) return;
  b.classList.add('down');
  setTimeout(() => b.classList.remove('down'), 220);
}

function makeJob(parent, title, { queued = false } = {}) {
  const el = h('div', 'job');
  const t = h('div', 'jt', title), barEl = h('div', 'bar'), fill = h('b'), d = h('div', 'jd', queued ? 'Queued' : 'Preparing …');
  barEl.append(fill);
  const btns = h('div', 'btns'), b1 = h('button', 'btn', 'Pause'), b2 = h('button', 'btn', 'Cancel');
  b1.type = b2.type = 'button';
  b1.tabIndex = b2.tabIndex = -1;
  btns.append(b1, b2);
  el.append(t, btns, barEl, d);
  parent.append(el);
  return {
    el, d, b1, b2,
    set(frac, detail) { fill.style.width = (frac * 100).toFixed(1) + '%'; if (detail != null) d.textContent = detail; },
    held(v) { el.classList.toggle('held', v); b1.textContent = v ? 'Resume' : 'Pause'; },
    async finish(wait) { el.classList.add('done'); await (wait ? wait(350) : sleep(350)); el.remove(); },
  };
}
const running = (done, total, secsLeft, name) =>
  `${fmt(done)} of ${fmt(total)} · ${fmt(total / 12)}/s · ${clock(secsLeft)} left${name ? ' · ' + name : ''}`;

// zoxide-style match: the words occur in order, the last one in the folder's own name.
function zmatch(path, query) {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const low = path.toLowerCase(), seg = low.lastIndexOf('/') + 1, ranges = [];
  let from = 0;
  for (const [n, w] of words.entries()) {
    const i = low.indexOf(w, n === words.length - 1 ? Math.max(from, seg) : from);
    if (i < 0) return null;
    ranges.push([i, i + w.length]);
    from = i + w.length;
  }
  return ranges;
}
// Command palette: letters in order; matches at the start of a word rank first.
function fuzzy(name, query) {
  const low = name.toLowerCase(), q = query.toLowerCase().replace(/\s+/g, '');
  const at = [];
  let from = 0, score = 0;
  for (const ch of q) {
    let i = -1;
    for (let j = from; j < low.length; j++) {
      if (low[j] === ch && (j === 0 || /[\s›.]/.test(low[j - 1]))) { i = j; break; }
    }
    if (i < 0) i = low.indexOf(ch, from); else score++;
    if (i < 0) return null;
    at.push(i);
    from = i + 1;
  }
  return { at, score };
}
function highlighted(text, positions) {
  const frag = document.createDocumentFragment();
  const set = new Set(positions);
  let buf = '';
  const flush = () => { if (buf) frag.append(buf); buf = ''; };
  [...text].forEach((ch, i) => {
    if (set.has(i)) { flush(); frag.append(h('mark', null, ch)); } else buf += ch;
  });
  flush();
  return frag;
}
const rangePositions = ranges => ranges.flatMap(([a, b]) => Array.from({ length: b - a }, (_, k) => a + k));

// ---------- Scene runner: plays a script while the window is on screen, then loops ----------

function makeCtx(win) {
  const ctx = { win, wb: win.querySelector('.wb'), capEl: win.querySelector('.cap'), visible: false };
  new IntersectionObserver(es => { ctx.visible = es[0].isIntersecting; }, { threshold: 0.3 }).observe(win);
  ctx.wait = async ms => {
    if (REDUCE) return;
    await sleep(ms);
    while (!ctx.visible || document.hidden) await sleep(200);
  };
  let capTimer;
  ctx.press = label => {
    if (REDUCE || !ctx.capEl) return;
    ctx.capEl.textContent = label;
    ctx.capEl.classList.add('on');
    clearTimeout(capTimer);
    capTimer = setTimeout(() => ctx.capEl.classList.remove('on'), 750);
  };
  ctx.type = async (el, text, onChange, speed = 95) => {
    el.classList.add('focus');
    for (const ch of text) {
      el.textContent += ch;
      onChange && onChange(el.textContent);
      await ctx.wait(speed + Math.random() * 60);
    }
  };
  ctx.progress = async (ms, step) => {
    const n = Math.max(1, Math.round(ms / 50));
    if (REDUCE) return step(1);
    for (let i = 1; i <= n; i++) { step(i / n); await ctx.wait(50); }
  };
  return ctx;
}
function scene(name, fn) {
  const win = document.querySelector(`[data-scene="${name}"]`);
  if (!win) return;
  const ctx = makeCtx(win);
  (async () => {
    for (;;) {
      ctx.wb.replaceChildren();
      win.classList.remove('theme-dark', 'theme-light');
      await fn(ctx);
      if (REDUCE) return;
      await ctx.wait(3200);
    }
  })();
}
function sheet(parent, title, value, ok) {
  const s = h('div', 'sheet');
  s.append(h('h4', null, title));
  let field = null;
  if (value != null) { field = h('div', 'field focus', value); s.append(field); }
  const acts = h('div', 'acts'), okBtn = h('button', 'btn def', ok);
  acts.append(h('button', 'btn', 'Cancel'), okBtn);
  s.append(acts);
  parent.append(s);
  return { el: s, field, okBtn };
}

// ---------- Shared sample folders ----------

const WEBSITE = [
  D('assets', '09.12.2026 16:40'), D('drafts', '28.11.2026 10:02'), D('photos', '14.05.2026 19:22'),
  F('index.html', 14212, '11.12.2026 09:31'), F('style.css', 8730, '11.12.2026 09:28'),
  F('app.js', 23604, '10.12.2026 22:15'), F('README.md', 2480, '02.12.2026 11:47'),
  F('invoice-0412.pdf', 812400, '04.12.2026 08:12'), F('logo.svg', 3920, '21.10.2026 14:05'),
  F('site-v1.zip', 4210000, '17.06.2026 18:30'),
];

const FS0 = {
  '~': [D('Backup', '10.12.2026 23:00'), D('Desktop', '11.12.2026 08:55'), D('Documents', '09.12.2026 17:12'),
        D('Downloads', '11.12.2026 09:02'), D('Pictures', '06.12.2026 20:41'), D('Projects', '11.12.2026 09:31')],
  '~/Projects': [D('website', '11.12.2026 09:31'), D('totalish', '10.12.2026 21:03'), D('webshop-old', '03.02.2025 12:00'),
                 F('ideas.md', 1904, '08.12.2026 07:44')],
  '~/Projects/website': WEBSITE,
  '~/Projects/website/assets': [D('fonts', '09.12.2026 16:40'), D('icons', '02.11.2026 10:11'),
                                F('hero.jpg', 2140000, '09.12.2026 16:38'), F('og-image.png', 184300, '01.12.2026 12:20')],
  '~/Projects/website/assets/icons': [F('arrow.svg', 612, '02.11.2026 10:11'), F('menu.svg', 540, '02.11.2026 10:11')],
  '~/Projects/website/drafts': [F('about.md', 3410, '28.11.2026 10:02'), F('pricing.md', 1980, '27.11.2026 16:30')],
  '~/Projects/website/photos': [F('IMG_4021.JPG', 3120000, '14.05.2026 19:22'), F('IMG_4022.JPG', 2980000, '14.05.2026 19:24')],
  '~/Projects/website/site-v1.zip': [D('css', '17.06.2026 18:20'), F('index.html', 11020, '17.06.2026 18:20'), F('about.html', 6400, '17.06.2026 18:20')],
  '~/Projects/website/site-v1.zip/css': [F('site.css', 7310, '17.06.2026 18:20')],
  '~/Backup': [D('2025', '31.12.2025 23:10'), D('2026', '10.12.2026 23:00'), F('backup-log.txt', 18200, '10.12.2026 23:00'),
               F('index.html', 13004, '02.12.2026 22:10')],
  '~/Backup/2025': [F('photos-2025.tar.xz', 1840000000, '31.12.2025 23:10')],
  '~/Backup/2026': [F('notes-2026.zip', 22900000, '10.12.2026 23:00')],
};
const ARCHIVE = /\.(zip|tar|tgz|7z|tar\.gz|tar\.xz|tar\.bz2)$/i;

// ---------- The hero: a working model ----------

class Commander {
  constructor(win) {
    this.win = win;
    this.ctx = makeCtx(win);
    this.wb = this.ctx.wb;
    this.P = [new Panel({ rows: 11, tabs: true }), new Panel({ rows: 11, tabs: true })];
    const pair = h('div', 'pair');
    pair.append(this.P[0].el, this.P[1].el);
    this.jobs = h('div', 'jobs');
    this.bar = fkeyBar(k => { this.takeOver(); this.key(k); });
    this.wb.append(pair, this.jobs, this.bar);
    this.chain = Promise.resolve();
    this.replay = h('button', 'replay', 'Play the demo again');
    this.replay.type = 'button';
    this.replay.hidden = true;
    this.replay.addEventListener('click', e => { e.stopPropagation(); this.startAuto(); });
    win.append(this.replay);
    this.reset();
    this.bindInput();
    this.startAuto();
  }

  reset() {
    this.fs = structuredClone(FS0);
    this.jobs.replaceChildren();
    this.gen = (this.gen || 0) + 1; // invalidates transfers still running from before
    this.chain = Promise.resolve();
    this.closeSheet(null);
    this.P[0].show('~/Projects/website', this.fs['~/Projects/website']);
    this.P[1].show('~/Backup', this.fs['~/Backup']);
    this.setActive(0);
  }

  setActive(i) {
    this.act = i;
    this.P.forEach((p, j) => { p.active = j === i; p.render(); });
  }
  get A() { return this.P[this.act]; }
  get B() { return this.P[1 - this.act]; }
  isArchive(path) { return path.split('/').some(seg => ARCHIVE.test(seg)); }

  bindInput() {
    this.win.addEventListener('keydown', e => {
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      if (e.target.tagName === 'INPUT' && !['Enter', 'Escape'].includes(e.key)) return;
      const handled = ['ArrowUp', 'ArrowDown', 'Home', 'End', 'PageUp', 'PageDown', ' ', 'Insert', 'Tab', 'Enter',
                       'Backspace', 'Escape', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9'];
      if (!handled.includes(e.key) && !(e.key.length === 1 && /\w/.test(e.key))) return;
      if (e.key === 'Escape' && !this.sheetDone) { this.win.blur(); return; }
      e.preventDefault();
      this.takeOver();
      this.key(e.key);
    });
    this.win.addEventListener('pointerdown', e => {
      if (e.target.closest('.replay')) return;
      this.takeOver();
      const row = e.target.closest('.row'), pw = e.target.closest('.pw');
      if (pw && !this.sheetDone) {
        const i = this.P.findIndex(p => p.el === pw);
        if (i !== this.act) this.setActive(i);
        if (row) this.A.to(+row.dataset.i);
      }
      if (!e.target.closest('.sheet')) setTimeout(() => this.win.focus({ preventScroll: true }));
    });
    this.win.addEventListener('dblclick', e => { if (e.target.closest('.row')) this.key('Enter', true); });
    this.win.addEventListener('blur', () => this.win.classList.remove('driving'));
  }

  takeOver() {
    this.auto = false;
    this.win.classList.add('driving');
    this.replay.hidden = false;
  }

  async startAuto() {
    this.replay.hidden = true;
    this.win.classList.remove('driving');
    const run = (this.runId = (this.runId || 0) + 1);
    this.auto = true;
    this.reset();
    if (REDUCE) return;
    const stop = new Error('stop');
    const live = () => { if (!this.auto || run !== this.runId) throw stop; };
    const k = async (key, ms = 520) => { await this.ctx.wait(ms); live(); this.key(key); };
    try {
      for (;;) {
        await this.ctx.wait(900); live();
        for (let i = 0; i < 4; i++) await k('ArrowDown', i ? 300 : 600);
        await k(' ', 650); await k(' ', 650);
        await k('F5', 800);
        await k('Enter', 1300);
        await this.ctx.wait(3400); live();
        await k('Tab', 400);
        await k('ArrowDown'); await k('ArrowDown');
        await k('Enter', 600);
        await k('Backspace', 1300);
        await k('Tab', 900);
        await k('ArrowDown', 600); await k('ArrowDown', 300);
        await k('Enter', 600);
        await k('ArrowDown', 1300);
        await k('Enter', 500);
        await k('Backspace', 1400);
        await k('Backspace', 900);
        await this.ctx.wait(3500); live();
        this.reset();
      }
    } catch (e) { if (e !== stop) throw e; }
  }

  label(key) {
    return { ArrowDown: '↓', ArrowUp: '↑', ' ': 'Space', Enter: 'Return', Escape: 'Esc', PageUp: 'PgUp', PageDown: 'PgDn' }[key] || key;
  }

  toast(text) {
    this.wb.querySelector('.toast')?.remove();
    const t = h('div', 'toast', text);
    this.wb.append(t);
    setTimeout(() => t.remove(), 2600);
  }

  key(key) {
    this.ctx.press(this.label(key));
    flashKey(this.bar, key);
    if (this.sheetDone) {
      if (key === 'Enter') this.sheetDone(this.sheetInput ? this.sheetInput.value : true);
      else if (key === 'Escape') this.sheetDone(null);
      return;
    }
    const A = this.A;
    switch (key) {
      case 'ArrowDown': A.move(1); break;
      case 'ArrowUp': A.move(-1); break;
      case 'Home': A.to(0); break;
      case 'End': A.to(A.items.length - 1); break;
      case 'PageUp': A.move(-(A.n - 1)); break;
      case 'PageDown': A.move(A.n - 1); break;
      case ' ': case 'Insert': A.toggleMark(); A.move(1); break;
      case 'Tab': this.setActive(1 - this.act); break;
      case 'Enter': this.open(); break;
      case 'Backspace': this.up(); break;
      case 'F5': this.transfer('copy'); break;
      case 'F6': this.transfer('move'); break;
      case 'F7': this.mkdir(); break;
      case 'F8': this.remove(); break;
      case 'F3': this.toast('F3 shows the file in Quick Look. This model has no previews.'); break;
      case 'F4': this.toast('F4 opens the file in your text editor. Not in this model.'); break;
      case 'F9': this.toast('F9 opens a terminal in this folder. Not in this model.'); break;
      default: this.jump(key);
    }
  }

  jump(ch) {
    const now = Date.now();
    this.typed = (now - (this.typedAt || 0) < 900 ? this.typed : '') + ch.toLowerCase();
    this.typedAt = now;
    const i = this.A.items.findIndex(it => !it.up && it.name.toLowerCase().startsWith(this.typed));
    if (i >= 0) this.A.to(i);
  }

  go(panel, path, cursorName) {
    this.fs[path] ||= [];
    panel.show(path, this.fs[path], { cursorName });
  }

  open() {
    const A = this.A, it = A.cur;
    if (!it) return;
    if (it.up) return this.up();
    const path = A.path + '/' + it.name;
    if (it.dir || this.fs[path]) return this.go(A, path);
    this.toast(`Return opens ${it.name} in its default app.`);
  }

  up() {
    const A = this.A;
    if (A.path === '~') return;
    this.go(A, parentOf(A.path), baseOf(A.path));
  }

  closeSheet(v) { if (this.sheetDone) this.sheetDone(v); }

  ask(title, value, ok) {
    return new Promise(res => {
      const s = h('div', 'sheet');
      s.append(h('h4', null, title));
      let input = null;
      if (value != null) {
        input = h('input', 'field');
        input.value = value;
        input.spellcheck = false;
        input.autocomplete = 'off';
        s.append(input);
      }
      const acts = h('div', 'acts'), c = h('button', 'btn', 'Cancel'), o = h('button', 'btn def', ok);
      c.type = o.type = 'button';
      acts.append(c, o);
      s.append(acts);
      this.wb.append(s);
      const done = v => {
        s.remove();
        this.sheetDone = this.sheetInput = null;
        res(v);
        if (!this.auto) this.win.focus({ preventScroll: true });
      };
      this.sheetDone = done;
      this.sheetInput = input;
      c.addEventListener('click', () => done(null));
      o.addEventListener('click', () => done(input ? input.value : true));
      if (input && !this.auto) setTimeout(() => { input.focus({ preventScroll: true }); input.setSelectionRange(input.value.length, input.value.length); });
    });
  }

  what(items) { return items.length === 1 ? `"${items[0].name}"` : `${items.length} files`; }
  treeSize(path, item) {
    if (!item.dir) return item.size;
    const p = path + '/' + item.name;
    return (this.fs[p] || []).reduce((s, i) => s + this.treeSize(p, i), 0);
  }

  async transfer(kind) {
    const A = this.A, B = this.B, items = A.selection();
    if (!items.length) return;
    if (this.isArchive(B.path)) return this.toast('Archives are read-only: nothing is copied into one.');
    if (kind === 'move' && this.isArchive(A.path)) return this.toast('Nothing is moved out of an archive. F5 copies.');
    const verb = kind === 'copy' ? 'Copy' : 'Move';
    const answer = await this.ask(`${verb} ${this.what(items)} to:`, B.path + '/', verb);
    if (answer == null) return;
    let dest = answer.trim().replace(/\/+$/, ''), rename = null;
    if (!this.fs[dest]) {
      if (items.length === 1 && this.fs[parentOf(dest)]) { rename = baseOf(dest); dest = parentOf(dest); }
      else return this.toast(`There is no folder ${dest}.`);
    }
    if (dest === A.path && !rename) return this.toast('Source and target are the same folder.');
    const src = A.path, gen = this.gen, panel = A;
    const job = makeJob(this.jobs, `${kind === 'copy' ? 'Copying' : 'Moving'} ${this.what(items)} to ${dest} …`, { queued: true });
    const ctl = { paused: false, cancelled: false };
    job.b1.addEventListener('click', () => { ctl.paused = !ctl.paused; job.held(ctl.paused); });
    job.b2.addEventListener('click', () => { ctl.cancelled = true; });
    this.chain = this.chain.then(async () => {
      if (gen !== this.gen) return;
      const total = items.reduce((s, i) => s + this.treeSize(src, i), 0) || 1;
      const ms = 2200;
      let t = 0;
      while (t < ms) {
        if (gen !== this.gen) return;
        if (ctl.cancelled) { await job.finish(); return; }
        if (ctl.paused) { job.d.textContent = `Paused · ${fmt(total * t / ms)} of ${fmt(total)}`; await sleep(100); continue; }
        await sleep(50);
        t += 50;
        const f = Math.min(1, t / ms), name = items[Math.min(items.length - 1, Math.floor(f * items.length))].name;
        job.set(f, running(total * f, total, (ms - t) / 1000, name));
      }
      if (gen !== this.gen) return;
      for (const it of items) this.copyTree(src, it, dest, rename || it.name);
      if (kind === 'move') for (const it of items) this.deleteTree(src, it);
      for (const it of items) panel.marked.delete(it.name);
      this.refreshAll(dest, items.map(i => rename || i.name));
      await job.finish();
    });
  }

  copyTree(srcDir, item, destDir, newName) {
    const list = this.fs[destDir];
    const copy = { ...item, name: newName };
    const at = list.findIndex(i => i.name === newName);
    at >= 0 ? list.splice(at, 1, copy) : list.push(copy);
    const from = srcDir + '/' + item.name, to = destDir + '/' + newName;
    for (const key of Object.keys(this.fs)) {
      if (key === from || key.startsWith(from + '/')) this.fs[to + key.slice(from.length)] = structuredClone(this.fs[key]);
    }
  }

  deleteTree(dir, item) {
    const list = this.fs[dir];
    const at = list.indexOf(list.find(i => i.name === item.name));
    if (at >= 0) list.splice(at, 1);
    const p = dir + '/' + item.name;
    for (const key of Object.keys(this.fs)) if (key === p || key.startsWith(p + '/')) delete this.fs[key];
  }

  refreshAll(freshDir, freshNames = []) {
    for (const p of this.P) {
      if (!this.fs[p.path]) continue;
      p.show(p.path, this.fs[p.path], { cursorName: p.cur && p.cur.name, keepMarks: true, fresh: p.path === freshDir ? freshNames : [] });
    }
  }

  async mkdir() {
    const A = this.A;
    if (this.isArchive(A.path)) return this.toast('Archives are read-only.');
    const name = await this.ask('New folder:', '', 'Create');
    const first = name && name.trim().split('/')[0];
    if (!first) return;
    if (this.fs[A.path].some(i => i.name.toLowerCase() === first.toLowerCase())) return this.toast(`${first} already exists.`);
    this.fs[A.path].push(D(first, today()));
    A.show(A.path, this.fs[A.path], { cursorName: first, keepMarks: true, fresh: [first] });
    if (this.B.path === A.path) this.refreshAll();
  }

  async remove() {
    const A = this.A, items = A.selection();
    if (!items.length) return;
    if (this.isArchive(A.path)) return this.toast('Archives are read-only.');
    const ok = await this.ask(`Move ${this.what(items)} to the Trash?`, null, 'Move to Trash');
    if (!ok) return;
    const after = A.items.slice(A.cursor).find(i => !items.includes(i)) || A.items[A.items.length - 1];
    for (const it of items) this.deleteTree(A.path, it);
    A.show(A.path, this.fs[A.path], { cursorName: after && after.name });
    this.refreshAll();
  }
}

const heroWin = document.getElementById('hero');
if (heroWin) new Commander(heroWin);

// ---------- Feature scenes ----------

scene('queue', async c => {
  const L = new Panel({ rows: 5 }), R = new Panel({ rows: 5 });
  const pair = h('div', 'pair');
  pair.append(L.el, R.el);
  const jobs = h('div', 'jobs');
  c.wb.append(pair, jobs);
  const pics = Array.from({ length: 9 }, (_, i) => F(`IMG_${4402 + i}.HEIC`, 2900000 + i * 37000, '14.05.2026 19:' + (20 + i)));
  L.active = true;
  L.show('~/Pictures/Lisbon', pics);
  pics.forEach(p => L.marked.add(p.name));
  L.to(4);
  R.show('nas:/volume1/photos', [D('2024', '02.01.2025 10:00'), D('2025', '03.01.2026 09:12'), F('index.db', 8400000, '10.12.2026 03:00')]);

  const A = makeJob(jobs, 'Copying 412 files to nas:/volume1/photos …');
  const B = makeJob(jobs, 'Moving 3 files to ~/Archive …', { queued: true });
  const C = makeJob(jobs, 'Copying "site-v1.zip" to build-server:/srv/www …', { queued: true });
  const TA = 1.9e9, TB = 84e6, TC = 240e6;
  if (REDUCE) {
    A.set(0.38, `Paused · ${fmt(TA * 0.38)} of ${fmt(TA)}`); A.held(true);
    B.set(0.6, running(TB * 0.6, TB, 3, 'scan-03.pdf'));
    return;
  }
  await c.wait(700);
  await c.progress(2600, f => A.set(f * 0.38, running(TA * f * 0.38, TA, 40 - f * 12, `IMG_${4402 + Math.floor(f * 8)}.HEIC`)));
  c.press('⌘P');
  A.held(true);
  A.d.textContent = `Paused · ${fmt(TA * 0.38)} of ${fmt(TA)}`;
  await c.wait(600);
  await c.progress(1800, f => B.set(f, running(TB * f, TB, 7 * (1 - f), ['scan-01.pdf', 'scan-02.pdf', 'scan-03.pdf'][Math.min(2, Math.floor(f * 3))])));
  await B.finish(c.wait);
  await c.progress(1500, f => C.set(f * 0.45, running(TC * f * 0.45, TC, 20 - f * 9, 'site-v1.zip')));
  C.held(true);
  C.d.textContent = `Interrupted, Resume continues: Connection closed · ${fmt(TC * 0.45)} of ${fmt(TC)}`;
  await c.wait(2200);
  C.b1.classList.add('press');
  await c.wait(220);
  C.b1.classList.remove('press');
  C.held(false);
  await c.progress(1500, f => C.set(0.45 + f * 0.55, running(TC * (0.45 + f * 0.55), TC, 11 * (1 - f), 'site-v1.zip')));
  await C.finish(c.wait);
  await c.wait(500);
  c.press('⌘P');
  A.held(false);
  await c.progress(2400, f => A.set(0.38 + f * 0.3, running(TA * (0.38 + f * 0.3), TA, 28 - f * 9, `IMG_${4402 + Math.floor(f * 8)}.HEIC`)));
});

const VISITED = ['~/Projects/website', '~/Downloads', '~/Documents/Taxes/2026', 'nas:/volume1/photos', '~/Projects/totalish',
  '~/Projects/webshop-old', '/Volumes/Samsung T7/Footage', '~/Projects/website/assets', '~/Desktop', '~/Projects/old/web-archive',
  '~/Library/Application Support/TotalishCommander'];

scene('goto', async c => {
  const P = new Panel({ rows: 9 });
  P.active = true;
  P.show('~', FS0['~'], { parent: false });
  c.wb.append(P.el);
  await c.wait(1000);
  c.press('⌘⇧G');
  P.el.classList.add('dimmed');
  const pk = h('div', 'picker'), field = h('div', 'field focus'), list = h('div');
  pk.append(field, list);
  c.wb.append(pk);
  let sel = 0;
  const draw = q => {
    list.replaceChildren();
    const hits = VISITED.map(p => [p, q.trim() ? zmatch(p, q) : []]).filter(([, r]) => r).slice(0, 7);
    sel = Math.min(sel, hits.length - 1);
    hits.forEach(([p, r], i) => {
      const row = h('div', 'pick' + (i === sel ? ' cur' : ''));
      const s = h('span');
      s.append(highlighted(p, rangePositions(r)));
      row.append(s);
      list.append(row);
    });
    return hits;
  };
  let hits = draw('');
  await c.wait(900);
  await c.type(field, 'proj web', q => { sel = 0; hits = draw(q); }, 130);
  await c.wait(900);
  c.press('↓'); sel = 1; draw(field.textContent);
  await c.wait(800);
  c.press('↑'); sel = 0; draw(field.textContent);
  await c.wait(700);
  c.press('Return');
  pk.remove();
  P.el.classList.remove('dimmed');
  P.show(hits[0][0], WEBSITE);
});

scene('remote', async c => {
  const L = new Panel({ rows: 7 }), R = new Panel({ rows: 7 });
  const pair = h('div', 'pair'), jobs = h('div', 'jobs'), bar = fkeyBar();
  pair.append(L.el, R.el);
  c.wb.append(pair, jobs, bar);
  L.show('~/Downloads', [D('Screenshots', '10.12.2026 18:03'), F('invoice-0412.pdf', 812400, '04.12.2026 08:12'), F('setup-2.4.dmg', 98200000, '30.11.2026 12:40')]);
  R.show('~/Projects/website', WEBSITE);
  L.active = true; L.render();
  await c.wait(1000);
  c.press('⌥F1');
  const pk = h('div', 'picker');
  pk.style.top = '34px';
  const rows = [
    ['head', 'This Mac'], ['Macintosh HD', '/'], ['Samsung T7', '/Volumes/Samsung T7'],
    ['head', 'Tailscale'], ['nas', 'linux', 1], ['build-server', 'linux', 1], ['studio-mini', 'macOS', 1], ['gaming-pc', 'offline', 0],
  ];
  let sel = 1;
  const draw = () => {
    pk.replaceChildren();
    rows.forEach(([a, b, on], i) => {
      if (a === 'head') return pk.append(h('div', 'pick head', b));
      const r = h('div', 'pick' + (i === sel ? ' cur' : '') + (on === 0 ? ' grey' : ''));
      const s = h('span');
      if (on != null) s.append(h('span', 'dot' + (on ? '' : ' off')));
      s.append(a);
      r.append(s, h('em', null, b));
      pk.append(r);
    });
  };
  draw();
  L.el.classList.add('dimmed');
  c.wb.append(pk);
  for (const i of [2, 4]) { await c.wait(650); c.press('↓'); sel = i; draw(); }
  await c.wait(700);
  c.press('Return');
  pk.remove();
  L.el.classList.remove('dimmed');
  L.loading('nas:/home/backup');
  await c.wait(1100);
  const home = [D('photos', '10.12.2026 03:00'), D('website', '01.12.2026 22:10'), F('backup.log', 412000, '11.12.2026 03:00'), F('docker-compose.yml', 1840, '20.09.2026 15:11')];
  L.show('nas:/home/backup', home);
  await c.wait(900);
  c.press('Tab');
  L.active = false; R.active = true; L.render(); R.render();
  for (let i = 0; i < 6; i++) { await c.wait(i ? 220 : 600); c.press('↓'); R.move(1); }
  for (let i = 0; i < 2; i++) { await c.wait(550); c.press('Space'); R.toggleMark(); R.move(1); }
  await c.wait(700);
  c.press('F5'); flashKey(bar, 'F5');
  const sh = sheet(c.wb, 'Copy 2 files to:', 'nas:/home/backup/', 'Copy');
  await c.wait(1300);
  c.press('Return');
  sh.el.remove();
  const picked = R.selection(), total = picked.reduce((s, i) => s + i.size, 0);
  const job = makeJob(jobs, 'Copying 2 files to nas:/home/backup …');
  await c.progress(2000, f => job.set(f, running(total * f, total, 2 * (1 - f), picked[f < 0.5 ? 0 : 1].name)));
  await job.finish(c.wait);
  R.marked.clear(); R.render();
  L.show('nas:/home/backup', home.concat(picked), { fresh: picked.map(i => i.name) });
});

scene('archive', async c => {
  const L = new Panel({ rows: 7 }), R = new Panel({ rows: 7 });
  const pair = h('div', 'pair'), jobs = h('div', 'jobs'), bar = fkeyBar();
  pair.append(L.el, R.el);
  c.wb.append(pair, jobs, bar);
  const dl = [D('Screenshots', '10.12.2026 18:03'), F('fonts-2026.tar.gz', 18400000, '08.12.2026 11:20'),
              F('invoice-0412.pdf', 812400, '04.12.2026 08:12'), F('setup-2.4.dmg', 98200000, '30.11.2026 12:40')];
  const fonts = [D('Field Sans', '07.12.2026 21:00')];
  L.active = true;
  L.show('~/Downloads', dl);
  R.show('~/Projects/website/assets/fonts', fonts);
  for (let i = 0; i < 2; i++) { await c.wait(i ? 350 : 1000); c.press('↓'); L.move(1); }
  await c.wait(700);
  c.press('Return');
  const arc = '~/Downloads/fonts-2026.tar.gz';
  L.loading(arc);
  await c.wait(700);
  L.show(arc, [D('otf', '08.12.2026 11:18'), D('woff2', '08.12.2026 11:18'), F('LICENSE.txt', 4420, '08.12.2026 11:18'), F('README.md', 2210, '08.12.2026 11:18')]);
  await c.wait(800);
  for (let i = 0; i < 2; i++) { c.press('↓'); L.move(1); await c.wait(350); }
  c.press('Return');
  const woff = [F('Field-Regular.woff2', 61200, '08.12.2026 11:18'), F('Field-Italic.woff2', 64100, '08.12.2026 11:18'),
                F('Field-Bold.woff2', 62900, '08.12.2026 11:18'), F('Field-BoldItalic.woff2', 66300, '08.12.2026 11:18')];
  L.show(arc + '/woff2', woff);
  await c.wait(700);
  c.press('↓'); L.move(1);
  for (let i = 0; i < 2; i++) { await c.wait(600); c.press('Space'); L.toggleMark(); L.move(1); }
  await c.wait(700);
  c.press('F5'); flashKey(bar, 'F5');
  const sh = sheet(c.wb, 'Copy 2 files to:', '~/Projects/website/assets/fonts/', 'Copy');
  await c.wait(1200);
  c.press('Return');
  sh.el.remove();
  const picked = woff.filter(i => L.marked.has(i.name)), total = picked.reduce((s, i) => s + i.size, 0);
  const job = makeJob(jobs, `Copying 2 files to ~/Projects/website/assets/fonts …`);
  await c.progress(1300, f => job.set(f, running(total * f, total, 1 - f, picked[f < 0.5 ? 0 : 1].name)));
  await job.finish(c.wait);
  L.marked.clear(); L.render();
  R.show(R.path, fonts.concat(picked), { fresh: picked.map(i => i.name) });
  await c.wait(1100);
  c.press('Backspace');
  L.show(arc, [D('otf', '08.12.2026 11:18'), D('woff2', '08.12.2026 11:18'), F('LICENSE.txt', 4420, '08.12.2026 11:18'), F('README.md', 2210, '08.12.2026 11:18')], { cursorName: 'woff2' });
  await c.wait(700);
  c.press('Backspace');
  L.show('~/Downloads', dl, { cursorName: 'fonts-2026.tar.gz' });
});

scene('rename', async c => {
  const files = Array.from({ length: 6 }, (_, i) => ({ name: `IMG_${4021 + i}.JPG`, date: '2026-05-14' }));
  const existing = ['lisbon-001.jpg', 'notes.txt'];
  const box = h('div', 'mr'), grid = h('div', 'grid');
  const pattern = h('div', 'field', '[N].[E]');
  const start = h('div', 'field', '1'), step = h('div', 'field', '1'), digits = h('div', 'field', '3');
  const search = h('div', 'field'), replace = h('div', 'field');
  const caseSel = h('span', 'dd', 'Unchanged');
  const counter = h('div', 'inl');
  counter.append(h('span', 'lbl', 'Start'), start, h('span', 'lbl', 'Step'), step, h('span', 'lbl', 'Digits'), digits);
  const sr = h('div', 'inl');
  sr.append(search, h('span', 'lbl', 'with'), replace);
  search.style.flex = replace.style.flex = '1';
  grid.append(h('span', 'lbl', 'Name pattern'), pattern, h('span', 'lbl', 'Counter'), counter,
              h('span', 'lbl', 'Replace'), sr, h('span', 'lbl', 'Case'), h('div'));
  grid.lastChild.append(caseSel);
  const prev = h('div', 'preview');
  const foot = h('div', 'foot2'), msg = h('span', 'msg'), acts = h('div', 'inl'), go = h('button', 'btn def', 'Rename');
  go.type = 'button'; go.tabIndex = -1;
  acts.append(h('button', 'btn', 'Cancel'), go);
  foot.append(msg, acts);
  box.append(grid, prev, foot);
  c.wb.append(box);
  let lower = false;
  const compute = () => {
    const pat = pattern.textContent, s0 = +start.textContent || 1, dg = +digits.textContent || 1;
    const names = files.map((f, i) => {
      const dot = f.name.lastIndexOf('.');
      let n = pat.replaceAll('[N]', f.name.slice(0, dot)).replaceAll('[E]', f.name.slice(dot + 1))
        .replaceAll('[C]', String(s0 + i).padStart(dg, '0')).replaceAll('[D]', f.date);
      return lower ? n.toLowerCase() : n;
    });
    const taken = new Set(existing.map(n => n.toLowerCase()));
    prev.replaceChildren();
    const hd = h('div', 'pr hd');
    hd.append(h('span', null, 'Old name'), h('span'), h('span', null, 'New name'));
    prev.append(hd);
    let bad = 0;
    names.forEach((n, i) => {
      const clash = taken.has(n.toLowerCase()) || names.findIndex(m => m.toLowerCase() === n.toLowerCase()) !== i;
      if (clash) bad++;
      const r = h('div', 'pr');
      r.append(h('span', null, files[i].name), h('span', 'ar', '→'), h('span', clash ? 'bad' : null, n));
      prev.append(r);
    });
    msg.textContent = bad ? `${bad} new name${bad > 1 ? 's' : ''} already exist${bad > 1 ? '' : 's'}` : '';
    go.classList.toggle('off', bad > 0);
  };
  compute();
  await c.wait(1200);
  c.press('⌘A');
  pattern.classList.add('focus');
  await c.wait(400);
  pattern.textContent = '';
  compute();
  await c.type(pattern, 'lisbon-[C].[E]', compute, 110);
  await c.wait(1800);
  pattern.classList.remove('focus');
  start.classList.add('focus');
  c.press('2');
  start.textContent = '2';
  compute();
  await c.wait(1200);
  start.classList.remove('focus');
  caseSel.classList.add('flash');
  await c.wait(500);
  caseSel.textContent = 'lowercase';
  lower = true;
  compute();
  await c.wait(500);
  caseSel.classList.remove('flash');
  await c.wait(1000);
  go.classList.add('press');
  c.press('Return');
  await c.wait(200);
  go.classList.remove('press');
});

scene('sync', async c => {
  const box = h('div', 'sync'), top = h('div', 'top2');
  top.append(h('span', null, '~/Projects/website'), h('span', null, '⇄'), h('span', null, 'nas:/home/backup/website'));
  const seg = h('div', 'seg');
  seg.append(h('span', 'on', 'Both ways'), h('span', null, 'Left → Right'), h('span', null, 'Right → Left'));
  const rowsEl = h('div', 'srows'), hd = h('div', 'sr hd');
  hd.append(h('span', null, 'Left'), h('span'), h('span', 'r', 'Right'));
  rowsEl.append(hd);
  const foot = h('div', 'foot2'), st = h('span', 'st', 'Comparing …'), acts = h('div', 'inl'), go = h('button', 'btn def', 'Synchronize');
  go.type = 'button'; go.tabIndex = -1;
  acts.style.display = 'flex'; acts.style.gap = '8px';
  acts.append(h('button', 'btn', 'Cancel'), go);
  foot.append(st, acts);
  box.append(top, seg, rowsEl, foot);
  c.wb.append(box);
  const diffs = [
    ['index.html', '14 KB', '11.12. 09:31', '→', 'index.html', '13 KB', '02.12. 22:10'],
    ['style.css', '9 KB', '11.12. 09:28', '→', 'style.css', '8 KB', '02.12. 22:10'],
    ['assets/hero.jpg', '2.1 MB', '09.12. 16:38', '→', '', '', ''],
    ['', '', '', '←', 'drafts/notes.md', '2 KB', '05.12. 07:12'],
    ['photos/IMG_4410.HEIC', '3.1 MB', '14.05. 19:22', 'skip', 'photos/IMG_4410.HEIC', '3.0 MB', '14.05. 19:22'],
  ];
  const els = [];
  const cell = (name, size, date, cls) => {
    const s = h('span', cls);
    if (name) { s.append(name); s.append(h('small', null, size + ' ' + date)); }
    return s;
  };
  const setA = (i, a) => {
    const el = els[i].querySelector('.a');
    el.textContent = a;
    el.classList.toggle('skip', a === 'skip');
    diffs[i][3] = a;
  };
  const count = () => diffs.filter(d => d[3] !== 'skip').length;
  await c.progress(1300, f => { st.textContent = `Comparing … ${Math.round(f * 1240)} files`; });
  for (const [i, d] of diffs.entries()) {
    await c.wait(220);
    const r = h('div', 'sr in');
    r.append(cell(d[0], d[1], d[2]), h('span', 'a' + (d[3] === 'skip' ? ' skip' : ''), d[3]), cell(d[4], d[5], d[6], 'r'));
    rowsEl.append(r);
    els.push(r);
  }
  st.textContent = `5 differences · ${count()} to copy`;
  await c.wait(1300);
  for (let i = 0; i < 5; i++) {
    if (i) els[i - 1].classList.remove('cur');
    els[i].classList.add('cur');
    c.press('↓');
    await c.wait(i ? 260 : 500);
  }
  await c.wait(500);
  c.press('→');
  setA(4, '→');
  st.textContent = `5 differences · ${count()} to copy`;
  await c.wait(1100);
  els[4].classList.remove('cur');
  go.classList.add('press');
  c.press('Return');
  await c.wait(220);
  go.classList.remove('press');
  for (const [i] of diffs.entries()) {
    await c.progress(450, f => { st.textContent = `Synchronizing … ${i + 1} of 5`; });
    els[i].classList.add('ok');
    els[i].querySelector('.a').textContent = '✓';
  }
  st.textContent = 'Done. 5 files copied.';
});

scene('find', async c => {
  const box = h('div', 'find'), grid = h('div', 'grid');
  const name = h('div', 'field'), text = h('div', 'field'), go = h('button', 'btn def', 'Search');
  go.type = 'button'; go.tabIndex = -1;
  grid.append(h('span', 'lbl', 'Search in'), h('span', null, '~/Projects'), h('span'),
              h('span', 'lbl', 'Name'), name, h('span'),
              h('span', 'lbl', 'Containing'), text, go);
  grid.children[1].style.font = '12px var(--mono)';
  const res = h('div', 'results'), st = h('div', 'st', ' ');
  box.append(grid, res, st);
  c.wb.append(box);
  const found = [
    ['website/', 'README.md', 2480], ['website/drafts/', 'about.md', 3410], ['website/drafts/', 'pricing.md', 1980],
    ['totalish/', 'CHANGELOG.md', 9120], ['totalish/docs/', 'archives.md', 5530], ['webshop-old/', 'NOTES.md', 1210], ['ideas.md', '', 1904],
  ];
  await c.wait(900);
  await c.type(name, '*.md', null, 140);
  name.classList.remove('focus');
  await c.wait(300);
  await c.type(text, 'TODO', null, 140);
  await c.wait(500);
  c.press('Return');
  go.textContent = 'Stop';
  for (const [i, [p, n]] of found.entries()) {
    await c.wait(260 + Math.random() * 300);
    const r = h('div', 'res');
    if (n) r.append(h('span', 'p', p), n); else r.append(p);
    res.append(r);
    st.textContent = `Found ${i + 1} · searching ${['website', 'website/photos', 'totalish', 'totalish/Sources', 'webshop-old', 'old', '.'][i]} …`;
  }
  go.textContent = 'Search';
  text.classList.remove('focus');
  st.textContent = 'Found 7';
  await c.wait(1500);
  c.press('⌘⇧F');
  const P = new Panel({ rows: 8 });
  P.active = true;
  P.show('Found in ~/Projects', found.map(([p, n, size]) => ({ ...F(n || p, size, '11.12.2026 09:00'), shown: n ? p : '' })));
  c.wb.replaceChildren(P.el);
  for (let i = 0; i < 2; i++) { await c.wait(i ? 250 : 900); c.press('↓'); P.move(1); }
  for (let i = 0; i < 2; i++) { await c.wait(600); c.press('Space'); P.toggleMark(); P.move(1); }
});

scene('tabs', async c => {
  const P = new Panel({ rows: 8, tabs: true });
  P.active = true;
  const tabs = [{ t: 'website', path: '~/Projects/website', cursor: 0 }, { t: 'Downloads', path: '~/Downloads', cursor: 0 }];
  P.tabList = tabs;
  P.tabSel = 0;
  P.show('~/Projects/website', WEBSITE);
  c.wb.append(P.el);
  const assets = FS0['~/Projects/website/assets'];
  await c.wait(1000);
  c.press('⌘T');
  tabs.splice(1, 0, { t: 'website', isNew: true });
  P.tabSel = 1;
  P.render();
  await c.wait(1100);
  c.press('⌘L');
  tabs[1].locked = true;
  P.render();
  await c.wait(1000);
  c.press('↓'); P.move(1);
  await c.wait(700);
  c.press('Return');
  tabs.splice(2, 0, { t: 'assets', isNew: true });
  P.tabSel = 2;
  P.show('~/Projects/website/assets', assets);
  await c.wait(1500);
  c.press('⌃⇧Tab');
  P.tabSel = 1;
  P.show('~/Projects/website', WEBSITE, { cursorName: 'assets' });
});

const COMMANDS = [
  ['Sort by Name', 'View', '⌘1'], ['Sort by Extension', 'View', '⌘2'], ['Sort by Size', 'View', '⌘3'], ['Sort by Date', 'View', '⌘4'],
  ['Copy…', 'Files', 'F5'], ['Move…', 'Files', 'F6'], ['Rename…', 'Files', '⇧F6'], ['Multi-Rename…', 'Files', '⌃M'],
  ['New Folder…', 'Files', 'F7'], ['Move to Trash…', 'Files', 'F8'], ['Pack…', 'Files', '⌥F5'],
  ['Find Files…', 'Commands', '⌥F7'], ['Compare Folders', 'Commands', '⇧F2'], ['Synchronize Folders…', 'Commands', '⌃S'],
  ['Open Terminal', 'Commands', 'F9'], ['Go to Folder…', 'Go', '⌘⇧G'], ['Favorites', 'Go', '⌘D'],
  ['New Tab', 'Tabs', '⌘T'], ['Close Tab', 'Tabs', '⌘W', 1], ['Lock Tab', 'Tabs', '⌘L'], ['Show Hidden Files', 'View', '⌘⇧.'],
  ['Calculate Folder Sizes', 'View', '⌥⇧↩'], ['Cancel Transfer', 'Commands', '⌘.', 1],
  ['Appearance › System', 'View', ''], ['Appearance › Light', 'View', ''], ['Appearance › Dark', 'View', ''],
];

scene('palette', async c => {
  const P = new Panel({ rows: 9 });
  P.active = true;
  P.show('~/Projects/website', WEBSITE);
  c.wb.append(P.el);
  const open = async query => {
    c.press('⌘K');
    P.el.classList.add('dimmed');
    const pk = h('div', 'picker'), field = h('div', 'field focus'), list = h('div');
    pk.append(field, list);
    c.wb.append(pk);
    const draw = q => {
      list.replaceChildren();
      let hits = COMMANDS.map((cmd, i) => ({ cmd, i, m: q ? fuzzy(cmd[0], q) : { at: [], score: 0 } })).filter(x => x.m);
      if (q) hits.sort((a, b) => (!!a.cmd[3] - !!b.cmd[3]) || (b.m.score - a.m.score) || a.i - b.i);
      hits.slice(0, 7).forEach((x, i) => {
        const r = h('div', 'pick' + (i === 0 ? ' cur' : '') + (x.cmd[3] ? ' grey' : ''));
        const s = h('span');
        s.append(highlighted(x.cmd[0], x.m.at));
        r.append(s, h('em', null, `${x.cmd[1]}  ${x.cmd[2]}`.trim()));
        list.append(r);
      });
    };
    draw('');
    await c.wait(700);
    await c.type(field, query, draw, 170);
    await c.wait(1100);
    c.press('Return');
    pk.remove();
    P.el.classList.remove('dimmed');
  };
  await c.wait(1000);
  await open('sbs');
  P.sort = { key: 'size', asc: true };
  P.show(P.path, WEBSITE, { cursorName: P.cur.name });
  await c.wait(1600);
  const dark = matchMedia('(prefers-color-scheme: dark)').matches;
  await open(dark ? 'light' : 'dark');
  c.win.classList.add(dark ? 'theme-light' : 'theme-dark');
});
