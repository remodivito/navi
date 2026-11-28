// Navi's sketch engine. Plain JavaScript, shared by every shell.
//
// A reply's sketch is a short program Claude wrote against a small drawing API. The engine
// runs it in a sandbox (a Worker with nothing but the API), records what it draws as marks,
// keeps the layout tidy as marks arrive, draws each mark on in Navi's hand, and paces the
// drawing of each say's marks across the time its words take to read. Nothing in here needs
// the page except the painter, which is given an <svg> to draw into; the host (the Mac note
// card's page, a check runner) calls `Sketch.session(host)` and feeds it pieces.
(function (global) {
  'use strict';
  const W = 360;                       // the sheet's width; it grows downward
  const SIZE = { small: 15, normal: 17, sub: 16, title: 24 };
  // the pen's full width, in sheet units: shapes heavier than the lines that join them
  const PEN = { shape: 3.0, line: 2.4, arrow: 2.0 }, PEN_SIZE = PEN.shape;
  // Navi's tones on paper: inks for lines and words, fills for the inside of things. A program
  // names them ({tone: 'coral'}, {fill: 'mint'}); never a colour of its own.
  // Each tone is a pair: its ink (lines, words, solid dots and pills) and its fill (the inside
  // of a box, a region, a highlight), tuned to sit on the cream paper together.
  const TONE = {
    ink: ['#2A2622', '#E4DCCD'], grey: ['#6F675C', '#E2DACC'], sand: ['#A88A5E', '#EADBBE'], brown: ['#94603A', '#DDBE9C'],
    butter: ['#C79A00', '#FAD66A'], sun: ['#E39B00', '#FFDD7A'], orange: ['#E07B1F', '#FFC48C'], peach: ['#E5794F', '#FFB894'],
    coral: ['#E2553F', '#FFA89A'], red: ['#D23A3A', '#F7A3A0'], pink: ['#D9558A', '#F9B8D0'], lilac: ['#8A6FE0', '#C2B2F3'],
    violet: ['#6A4FD0', '#C2B3F2'], blue: ['#2F6FE4', '#98BFF6'], sky: ['#3E98E8', '#A8D2F8'], teal: ['#178F8A', '#8DD5CC'],
    mint: ['#2C9A63', '#8FD6AB'], green: ['#3A8A3E', '#A6D78C'],
  };
  const TONE_ALIAS = { yellow: 'sun', gold: 'sun', purple: 'violet', lavender: 'lilac', cyan: 'teal', aqua: 'teal', rose: 'pink', salmon: 'coral', navy: 'blue', black: 'ink', gray: 'grey', beige: 'sand', tan: 'sand' };
  const toneName = t => typeof t !== 'string' ? null : TONE[t] ? t : TONE_ALIAS[t] || null;
  const INK = Object.fromEntries(Object.entries(TONE).map(([k, v]) => [k, v[0]])), FILL = Object.fromEntries(Object.entries(TONE).map(([k, v]) => [k, v[1]]));


  // A few small molecules known without a lookup (the common ones in a first lesson): atoms as
  // [element, x, y, z] in ångströms, bonds as [i, j, order]; `flat` is the textbook 2D drawing when
  // the 3D shape would read badly flattened. Everything else Navi looks up by name.
  const ring = (r, rh) => { const a = [], b = []; for (let i = 0; i < 6; i++) { const t = Math.PI / 2 + i * Math.PI / 3; a.push(['C', +(r * Math.cos(t)).toFixed(3), +(r * Math.sin(t)).toFixed(3), 0]); }
    for (let i = 0; i < 6; i++) { const t = Math.PI / 2 + i * Math.PI / 3; a.push(['H', +(rh * Math.cos(t)).toFixed(3), +(rh * Math.sin(t)).toFixed(3), 0]); b.push([i, (i + 1) % 6, i % 2 ? 1 : 2], [i, i + 6, 1]); } return { a, b }; };
  const MOLECULES = {
    water: { a: [['O', 0, 0, 0], ['H', 0.757, -0.586, 0], ['H', -0.757, -0.586, 0]], b: [[0, 1, 1], [0, 2, 1]] },
    'carbon dioxide': { a: [['O', -1.16, 0, 0], ['C', 0, 0, 0], ['O', 1.16, 0, 0]], b: [[0, 1, 2], [1, 2, 2]] },
    methane: { a: [['C', 0, 0, 0], ['H', 0.629, 0.629, 0.629], ['H', -0.629, -0.629, 0.629], ['H', -0.629, 0.629, -0.629], ['H', 0.629, -0.629, -0.629]], b: [[0, 1, 1], [0, 2, 1], [0, 3, 1], [0, 4, 1]],
      flat: [['C', 0, 0], ['H', 1, 0], ['H', -1, 0], ['H', 0, 1], ['H', 0, -1]] },
    ammonia: { a: [['N', 0, 0, 0], ['H', 0.94, -0.38, 0], ['H', -0.47, -0.38, 0.814], ['H', -0.47, -0.38, -0.814]], b: [[0, 1, 1], [0, 2, 1], [0, 3, 1]],
      flat: [['N', 0, 0], ['H', -0.9, -0.5], ['H', 0.9, -0.5], ['H', 0, 1]] },
    oxygen: { a: [['O', -0.6, 0, 0], ['O', 0.6, 0, 0]], b: [[0, 1, 2]] },
    nitrogen: { a: [['N', -0.55, 0, 0], ['N', 0.55, 0, 0]], b: [[0, 1, 3]] },
    hydrogen: { a: [['H', -0.37, 0, 0], ['H', 0.37, 0, 0]], b: [[0, 1, 1]] },
    ethanol: { a: [['C', -1.17, -0.4, 0], ['C', 0, 0.55, 0], ['O', 1.2, -0.2, 0], ['H', 1.95, 0.4, 0], ['H', -2.1, 0.15, 0], ['H', -1.15, -1.05, 0.88], ['H', -1.15, -1.05, -0.88], ['H', 0, 1.2, 0.88], ['H', 0, 1.2, -0.88]],
      b: [[0, 1, 1], [1, 2, 1], [2, 3, 1], [0, 4, 1], [0, 5, 1], [0, 6, 1], [1, 7, 1], [1, 8, 1]],
      flat: [['C', 0, 0], ['C', 1, 0], ['O', 2, 0], ['H', 3, 0], ['H', -1, 0], ['H', 0, 1], ['H', 0, -1], ['H', 1, 1], ['H', 1, -1]] },
    benzene: ring(1.39, 2.48),
  };
  const MOLECULE_ALIAS = { h2o: 'water', co2: 'carbon dioxide', ch4: 'methane', nh3: 'ammonia', o2: 'oxygen', n2: 'nitrogen', h2: 'hydrogen', c6h6: 'benzene', alcohol: 'ethanol', c2h5oh: 'ethanol', 'dioxygen': 'oxygen' };
  // "2d:water" → {atoms, bonds}, or null when it isn't one of the few known here
  function builtinMolecule(key) {
    const [view, ...rest] = String(key).split(':'), name = rest.join(':').trim().toLowerCase(), mol = MOLECULES[name] || MOLECULES[MOLECULE_ALIAS[name.replace(/\s+/g, '')]];
    if (!mol) return null;
    const atoms = view === '2d' && mol.flat ? mol.flat.map(a => [a[0], a[1], a[2], 0]) : mol.a;
    return { atoms, bonds: mol.b };
  }

  // ================================================================ the API, run inside the sandbox
  // Written as one plain function so its source can be sent to the Worker. `record` takes a
  // mark; `seed` makes the program's Math.random repeatable. It estimates text widths itself
  // (the painter measures the same way), so a part's box is known the moment it is made.
  function makeApi(record, seed, width) {
    // Self-contained: this runs in the sandbox, where nothing else of the engine exists.
    const W = +width || 360, SIZE = { small: 15, normal: 17, sub: 16, title: 24 };
    // Patrick Hand's advance for each printable ASCII character, in ems (measured), so a part's
    // box is its words' real width; anything else is taken as a typical letter.
    const ADV = [0.23,0.247,0.303,0.457,0.507,0.643,0.53,0.164,0.334,0.364,0.404,0.48,0.202,0.404,0.214,0.423,0.448,0.363,0.468,0.448,0.375,0.423,0.399,0.495,0.433,0.367,0.232,0.232,0.396,0.572,0.4,0.368,0.55,0.488,0.507,0.548,0.475,0.442,0.375,0.48,0.468,0.235,0.37,0.523,0.372,0.595,0.532,0.556,0.481,0.655,0.454,0.459,0.468,0.55,0.562,0.616,0.601,0.442,0.507,0.303,0.42,0.296,0.37,0.571,0.22,0.392,0.412,0.388,0.39,0.398,0.359,0.445,0.42,0.224,0.235,0.415,0.266,0.68,0.452,0.403,0.428,0.463,0.385,0.385,0.344,0.4,0.4,0.463,0.448,0.423,0.428,0.339,0.176,0.328,0.529];
    const parts = [], named = {};
    const SOLID_KINDS = ['box', 'photo', 'molecule', 'solid'];
    let nextId = 0, rnd = (seed >>> 0) || 1;
    const random = () => ((rnd = (rnd * 1664525 + 1013904223) >>> 0) / 4294967296);
    const measure = (s, size) => { let em = 0; for (const ch of String(s)) { const c = ch.charCodeAt(0); em += c >= 32 && c < 127 ? ADV[c - 32] : 0.45; } return Math.max(8, em * size * (size >= 24 ? 1.06 : 1)); };
    const isPt = v => Array.isArray(v) && v.length === 2 && isFinite(v[0]) && isFinite(v[1]);
    const P = v => { if (isPt(v)) return [+v[0], +v[1]]; if (v && isFinite(v.x) && isFinite(v.y)) return [+v.x, +v.y]; if (v && v.centre) return v.centre; throw new Error('not a point: ' + JSON.stringify(v)); };
    const opt = o => (o && typeof o === 'object' && !Array.isArray(o)) ? o : {};
    // a list's items: one word or sentence given on its own is a list of one
    const items = v => Array.isArray(v) ? v : v == null || typeof v === 'object' ? [] : [v];
    let current = null;
    const push = (m, o) => { m.o = opt(o); m.part = current; record(m); return m; };
    function sides(b) {
      const [x, y, w, h] = b;
      return { left: [x, y + h / 2], right: [x + w, y + h / 2], top: [x + w / 2, y], bottom: [x + w / 2, y + h], centre: [x + w / 2, y + h / 2],
        below: [x, y + h + 10], above: [x, y - 10 - SIZE.normal], beside: [x + w + 12, y] };
    }
    // `reuse`: a part drawn again in place (relabel) keeps its id, so the drawing knows it
    let reuse = null;
    function part(kind, box, text) {
      const p = Object.assign({ id: reuse || 'p' + (++nextId), kind, box: box.slice(), text: text == null ? null : String(text) }, sides(box));
      reuse = null;
      parts.push(p);
      return p;
    }
    function spaced(x, y, w, h, kind) {
      kind = kind || 'box';
      for (const q of parts) {
        if (!SOLID_KINDS.includes(q.kind)) continue;
        const [qx, qy, qw, qh] = q.box;
        const bandY = y < qy + qh - 4 && y + h > qy + 4, bandX = x < qx + qw - 4 && x + w > qx + 4;
        // a box half past another moves on; a photo, molecule or solid anywhere on one does too
        if (bandY && x >= (kind === 'box' && q.kind === 'box' ? qx + qw * 0.5 : qx - 4) && x - (qx + qw) < 26) {
          if (qx + qw + 30 + w <= W - 6) x = qx + qw + 30;
          else if (qx + qw + 14 + w <= W - 6) x = W - 6 - w;   // what room there is, short of the next line
          else y = qy + qh + 28;                         // no room beside it: the next line down
        } else if (bandX && y >= qy + qh * 0.5 && y - (qy + qh) < 22) y = qy + qh + 28;
      }
      return [x, y];
    }
    // which side of which box a point is, if it is one
    function sideAt(pt) {
      for (const q of parts) { if (q.kind !== 'box') continue; for (const k of ['left', 'right', 'top', 'bottom']) if (Math.abs(q[k][0] - pt[0]) < 0.5 && Math.abs(q[k][1] - pt[1]) < 0.5) return [k, q.box]; }
      return [null, null];
    }
    // An arrow between two boxes' sides that don't line up turns square corners rather than
    // cutting across the sheet; {straight: true} keeps it a straight line.
    function route(f, t, o) {
      if (o.straight) return [f, t];
      const [a, A] = sideAt(f), [b, B] = sideAt(t), dx = t[0] - f[0], dy = t[1] - f[1];
      if (!a || !b) return [f, t];
      // nearly in line: straight across (or down) the span the two boxes share, no little jog
      const shareX = [Math.max(A[0], B[0]), Math.min(A[0] + A[2], B[0] + B[2])], shareY = [Math.max(A[1], B[1]), Math.min(A[1] + A[3], B[1] + B[3])];
      if ((a === 'bottom' && b === 'top' || a === 'top' && b === 'bottom') && shareX[1] - shareX[0] >= 24 && Math.abs(dx) < 40) { const x = (shareX[0] + shareX[1]) / 2; return [[x, f[1]], [x, t[1]]]; }
      if ((a === 'right' && b === 'left' || a === 'left' && b === 'right') && shareY[1] - shareY[0] >= 16 && Math.abs(dy) < 30) { const y = (shareY[0] + shareY[1]) / 2; return [[f[0], y], [t[0], y]]; }
      const across = k => k === 'left' || k === 'right', down = k => k === 'top' || k === 'bottom';
      const fwdX = (a === 'right' && dx > 16) || (a === 'left' && dx < -16), fwdY = (a === 'bottom' && dy > 16) || (a === 'top' && dy < -16);
      if (across(a) && across(b) && fwdX && Math.abs(dy) > 8) { const mx = f[0] + dx / 2; return [f, [mx, f[1]], [mx, t[1]], t]; }
      if (down(a) && down(b) && fwdY && Math.abs(dx) > 8) { const my = f[1] + dy / 2; return [f, [f[0], my], [t[0], my], t]; }
      if (across(a) && down(b) && fwdX && ((b === 'top' && dy > 16) || (b === 'bottom' && dy < -16))) return [f, [t[0], f[1]], t];
      if (down(a) && across(b) && fwdY && ((b === 'left' && dx > 16) || (b === 'right' && dx < -16))) return [f, [f[0], t[1]], t];
      return [f, t];
    }
    const within = (p, f) => { const was = current; current = p.id; try { return f(); } finally { current = was; } };
    const pts = args => { const o = args.length && typeof args[args.length - 1] === 'object' && !Array.isArray(args[args.length - 1]) ? args.pop() : {};
      const list = args.length === 1 && Array.isArray(args[0]) && args[0].every(isPt) ? args[0] : args; return [list.map(P), o]; };
    // the words a line may break between: a number keeps a short unit after it ("4 dB", "10 %")
    const words = text => String(text).split(/\s+/).reduce((out, w) => { const last = out[out.length - 1];
      if (last && /\d$/.test(last) && /^[A-Za-z%°£$€]{1,3}[.,;:)]?$/.test(w)) out[out.length - 1] = last + '\u00a0' + w; else out.push(w); return out; }, []);
    function wrap(text, width, size) {
      const out = []; let line = '';
      for (const word of words(text)) { const t = line ? line + ' ' + word : word; if (measure(t, size) > width && line) { out.push(line); line = word; } else line = t; }
      if (line) out.push(line); return out;
    }
    const errors = [];
    // the part an edit means: the piece itself, or its name, id or words
    function found(t, verb) {
      let ps = [];
      if (t && typeof t === 'object' && !Array.isArray(t) && t.id) ps = [t];
      else if (Array.isArray(t) && t.length && t.every(x => x && x.id)) ps = t;
      else if (typeof t === 'string') { const k = t.trim(), low = k.toLowerCase();
        const hit = named[k] || parts.find(p => p.id === k) || parts.find(p => p.text && p.text.toLowerCase() === low) || parts.find(p => p.text && p.text.toLowerCase().includes(low));
        if (hit) ps = [hit]; }
      if (!ps.length) throw new Error(verb + ': no part ' + JSON.stringify(t && t.id || t));
      return ps;
    }
    // a row or a column is its boxes too, a list its items
    const family = ps => ps.flatMap(p => [p].concat(p.boxes || p.items || []));
    function gone(p) { const i = parts.indexOf(p); if (i >= 0) parts.splice(i, 1); p.gone = true; }
    let screenN = 0;
    function screenMark(kind, box, s, o) {
      o = opt(o);
      const m = { do: 'screen', kind, box: box.map(Number), text: s == null ? null : String(s), screen: +o.screen || 1 };
      m.o = o; m.part = 's' + (++screenN); record(m); return m;
    }
    // a list or the steps: rows, each a part (found by its words) with a box to tick or a number
    function list(kind, x, y, items, o) {
      o = opt(o); x = +x; y = +y; const size = SIZE.normal, cs = 15, width = +o.width || W - 8 - x - cs - 10, rows = [];
      const group = part(kind === 'step' ? 'steps' : 'list', [x, y, 0, 0], null);
      let cy = y;
      (items || []).forEach((it, i) => {
        const text = String(it), lines = wrap(text, width, size), h = Math.max(cs, lines.length * size * 1.3);
        const r = part(kind, [x, cy, cs + 10 + Math.max(...lines.map(l => measure(l, size))), h], text);
        r.check = [x, cy + 2, cs]; r.wordsW = measure(lines[0], size); r.index = i + 1;
        within(r, () => {
          if (o.numbered) { push({ do: 'circle', at: [x + cs / 2, cy + cs / 2 + 2], r: cs / 2 + 1 }, { tone: o.tone || 'grey' });
            push({ do: 'text', at: [x + cs / 2, cy + cs / 2 + 2], text: String(i + 1), align: 'middle', middle: true }, { size: 'small', muted: true, boxLabel: true }); }
          else if (o.bullets) push({ do: 'circle', at: [x + cs / 2, cy + cs / 2 + 2], r: 3.5 }, { solid: true, tone: o.tone || 'ink' });
          else push({ do: 'rect', at: [x, cy + 2], w: cs, h: cs }, { tone: o.tone || 'grey' });
          push({ do: 'text', at: [x + cs + 10, cy - 1], text }, { wrap: width });
        });
        rows.push(r); cy += h + 9;
      });
      group.items = rows; group.box = [x, y, Math.max(0, ...rows.map(r => r.box[2])), Math.max(0, cy - 9 - y)]; Object.assign(group, sides(group.box));
      return group;
    }
    const api = {
      W, random, Math: Object.assign(Object.create(Math), { random }),
      min: Math.min, max: Math.max, abs: Math.abs, round: Math.round, floor: Math.floor, ceil: Math.ceil, sqrt: Math.sqrt, PI: Math.PI, sin: Math.sin, cos: Math.cos,
      range: n => Array.from({ length: Math.max(0, n | 0) }, (_, i) => i),
      say: s => push({ do: 'say', text: String(s == null ? '' : s) }),
      // ---- marks
      line: (...a) => { const [p, o] = pts(a); return push({ do: 'line', pts: p }, o); },
      arrow: (from, to, o) => push({ do: 'arrow', pts: route(P(from), P(to), opt(o)) }, o),
      rect: (x, y, w, h, o) => push({ do: 'rect', at: [+x, +y], w: +w, h: +h }, o),
      circle: (x, y, r, o) => push({ do: 'circle', at: [+x, +y], r: +r }, o),
      ellipse: (x, y, rx, ry, o) => push({ do: 'ellipse', at: [+x, +y], rx: +rx, ry: +ry }, o),
      text: (x, y, s, o) => push({ do: 'text', at: [+x, +y], text: String(s == null ? '' : s) }, o),
      path: (d, o) => push({ do: 'path', d: String(d) }, o),
      wash: (x, y, w, h, o) => push({ do: 'wash', at: [+x, +y], w: +w, h: +h }, o),
      // ---- composing the sheet
      // heading(text, subtitle): the sketch's title in the hand, bold, with a quieter line under it. At the top unless placed.
      heading: (s, sub, o) => {
        o = opt(o); const x = o.x != null ? +o.x : 14, y = o.y != null ? +o.y : 10, text = String(s == null ? '' : s);
        const h = SIZE.title * 1.25 + (sub ? SIZE.sub * 1.3 : 0);
        const p = part('heading', [x, y, Math.max(measure(text, SIZE.title), sub ? measure(sub, SIZE.sub) : 0), h], text);
        within(p, () => { push({ do: 'text', at: [x, y], text }, { size: 'title' });
          if (sub) push({ do: 'text', at: [x, y + SIZE.title * 1.25], text: String(sub) }, { size: 'sub', muted: true }); });
        p.below = [x, y + h + 14]; return p;
      },
      // grid('dots' | 'lines' | false): a faint board behind everything, like squared paper.
      grid: kind => push({ do: 'grid', kind: kind === false ? 'none' : String(kind || 'dots') }),
      // legend(x, y, [["accent", "trained"], ["muted", "a guess"]]): colour keys in a row.
      legend: (x, y, items, o) => {
        o = opt(o); const size = SIZE.small; let cx = +x; const group = part('legend', [+x, +y, 0, size * 1.3], null);
        within(group, () => { for (const it of items || []) { const [tone, words] = Array.isArray(it) ? it : ['ink', it]; if (!words) continue;
          push({ do: 'circle', at: [cx + 5, +y + size * 0.55], r: 4.5 }, { fill: true, accent: tone === 'accent', muted: tone === 'muted', tone, solid: true });
          push({ do: 'text', at: [cx + 15, +y], text: String(words) }, { size: 'small', muted: true });
          cx += 15 + measure(words, size) + 18; } });
        group.box[2] = cx - 18 - x; Object.assign(group, sides(group.box)); return group;
      },
      // ---- pieces: each returns a part with its box and sides
      box: (x, y, label, o) => {
        o = opt(o); label = String(label == null ? '' : label);
        const small = o.size === 'small', size = SIZE[o.size] || SIZE.normal, w = Math.max(small ? 44 : 56, +o.width || 0, measure(label, size) + (small ? 24 : 36)), h = size + (small ? 18 : 24);
        // Room to join: a box set hard against one already drawn beside it (or under it) steps
        // away first, here, so the arrows written after it still meet its sides.
        if (!o.packed) [x, y] = spaced(+x, +y, w, h);
        // a box begun inside a region is kept inside it: drawn in from its right edge
        for (const q of parts) { if (q.kind !== 'region') continue; const [rx, ry, rw, rh] = q.box;
          if (x >= rx && x < rx + rw && y >= ry && y < ry + rh && x + w > rx + rw - 8) x = Math.max(rx + 8, rx + rw - 8 - w); }
        // kept on the sheet here, not later by the layout, so the arrows written to its sides meet it
        if (x + w > W - 6) x = Math.max(4, W - 6 - w);
        const p = part('box', [+x, +y, w, h], label);
        p.remake = (s, b) => api.box(b[0], b[1], s, Object.assign({}, o, { packed: true, width: o.width }));
        within(p, () => { push({ do: 'rect', at: [+x, +y], w, h }, { accent: o.accent, muted: o.muted, fill: o.fill, tone: o.tone });
          push({ do: 'text', at: [+x + w / 2, +y + h / 2], text: label, align: 'middle', middle: true }, { accent: o.accent && !o.fill, muted: o.muted, size: o.size, boxLabel: true }); });
        return p;
      },
      // pill(at, "words"): a solid pill in the accent with white words, for the one thing to name loudly.
      pill: (at, s, o) => {
        o = opt(o); const [x, y] = P(at), text = String(s == null ? '' : s), size = SIZE.small, w = measure(text, size) + 20, h = size + 10;
        const p = part('pill', [x, y, w, h], text);
        p.remake = (s, b) => api.pill([b[0], b[1]], s, o);
        within(p, () => { push({ do: 'rect', at: [x, y], w, h, r: h / 2 }, { pill: true, accent: !o.muted, muted: o.muted, tone: o.tone });
          push({ do: 'text', at: [x + w / 2, y + h / 2], text, align: 'middle', middle: true }, { size: 'small', onPill: true }); });
        return p;
      },
      label: (at, s, o) => {
        o = opt(o); const [x, y] = P(at), size = SIZE[o.size] || SIZE.small, text = String(s == null ? '' : s);
        const p = part('label', [x, y, measure(text, size), size * 1.3], text);
        p.remake = (s, b) => api.label([b[0], b[1]], s, o);
        within(p, () => push({ do: 'text', at: [x, y], text }, Object.assign({ size: o.size || 'small', muted: o.muted !== false && !o.accent }, o)));
        return p;
      },
      // note(x, y, "a sentence or two", {width}): body words, wrapped.
      note: (x, y, s, o) => {
        o = opt(o); const text = String(s == null ? '' : s), size = SIZE.normal, width = o.width || Math.min(W - 14 - x, 260), lines = wrap(text, width, size);
        const p = part('note', [+x, +y, Math.max(...lines.map(l => measure(l, size))), lines.length * size * 1.3], text);
        p.lines = lines.map((l, i) => [+x, +y + i * size * 1.3, measure(l, size), size * 1.3]);
        p.remake = (s, b) => api.note(b[0], b[1], s, Object.assign({}, o, { width }));
        within(p, () => push({ do: 'text', at: [+x, +y], text }, { wrap: width, muted: o.muted, accent: o.accent }));
        return p;
      },
      row: (x, y, labels, o) => {
        o = opt(o); labels = items(labels); const boxes = []; let cx = +x;
        // A row that wouldn't fit the sheet at the normal size takes the small one, closer together.
        const fits = (size, gap) => (labels || []).reduce((w, l) => w + (size === 'small' ? Math.max(44, measure(l, SIZE.small) + 24) : Math.max(56, measure(l, SIZE.normal) + 36)) + gap, -gap) <= W - 8 - x;
        const size = o.size || (fits('normal', o.gap || (o.arrows ? 30 : 16)) ? 'normal' : 'small'), gap = o.gap || (o.arrows ? (size === 'small' ? 18 : 30) : size === 'small' ? 10 : 16);
        const group = part('row', [+x, +y, 0, 0], null);
        for (const l of labels || []) { const b = api.box(cx, +y, l, { accent: o.accent, muted: o.muted, size, fill: o.fill, tone: o.tone, packed: true }); boxes.push(b); cx = b.box[0] + b.box[2] + gap; }
        for (let i = 1; o.arrows && i < boxes.length; i++) within(group, () => push({ do: 'arrow', pts: [boxes[i - 1].right, boxes[i].left] }, {}));
        if (boxes.length) { const last = boxes[boxes.length - 1]; group.box = [+x, +y, last.box[0] + last.box[2] - x, last.box[3]]; }
        group.boxes = boxes; Object.assign(group, sides(group.box)); return group;
      },
      column: (x, y, labels, o) => {
        o = opt(o); labels = items(labels); const gap = o.gap || (o.arrows ? 28 : 14), boxes = []; let cy = +y;
        const group = part('column', [+x, +y, 0, 0], null);
        // one width for the column, so the boxes line up and the arrows run straight
        const width = Math.max(56, ...(labels || []).map(l => measure(l, SIZE.normal) + 36));
        for (const l of labels || []) { const b = api.box(+x, cy, l, { accent: o.accent, muted: o.muted, fill: o.fill, tone: o.tone, width, packed: true }); boxes.push(b); cy = b.box[1] + b.box[3] + gap; }
        for (let i = 1; o.arrows && i < boxes.length; i++) within(group, () => push({ do: 'arrow', pts: [boxes[i - 1].bottom, boxes[i].top] }, {}));
        if (boxes.length) { const last = boxes[boxes.length - 1], w = Math.max(...boxes.map(b => b.box[2])); group.box = [+x, +y, w, last.box[1] + last.box[3] - y]; }
        group.boxes = boxes; Object.assign(group, sides(group.box)); return group;
      },
      callout: (target, s, o) => {
        o = opt(o); if (!target) throw new Error('callout needs a part or a point');
        const text = String(s == null ? '' : s), size = SIZE.small, tw = Math.min(measure(text, size), 220);
        const [bx, by, bw, bh] = target.box || [P(target)[0], P(target)[1], 0, 0];
        // To the right with room (a level leader from the part's edge), else centred under it
        // (a short leader straight down).
        // Beside a box in a column (another box straight above or below it), under one in a row or
        // on its own: the space to a row's right is where the row goes on.
        const inColumn = parts.some(q => q.kind === 'box' && q.box !== target.box && Math.abs(q.box[0] - bx) < 24 && Math.abs(q.box[1] - by) < 120 && Math.abs(q.box[1] - by) > 8);
        const right = (inColumn || !target.box) && bx + bw + 30 + tw <= W - 8;
        const x = right ? bx + bw + 30 : Math.max(8, Math.min(W - 8 - tw, bx + bw / 2 - tw / 2)), y = right ? by + bh / 2 - size * 0.45 : by + bh + 26;
        // words longer than the room wrap (at most 220 across), under the leader's end
        const room = Math.max(60, right ? W - 8 - x : W - 16), lines = wrap(text, Math.min(room, 220), size);
        const p = part('callout', [x, y, Math.max(...lines.map(l => measure(l, size))), lines.length * size * 1.3], text);
        p.remake = s2 => api.callout(target, s2, o);
        within(p, () => { push({ do: 'line', pts: right ? [[bx + bw + 4, by + bh / 2], [x - 6, y + size * 0.5]] : [[bx + bw / 2, by + bh + 4], [bx + bw / 2, y - 4]] }, { muted: true, leader: true });
          push({ do: 'text', at: [x, y], text }, { size: 'small', accent: o.accent, muted: !o.accent, wrap: Math.min(room, 220) }); });
        return p;
      },
      // highlight(part or [x, y, w, h], "butter"): a highlighter stroke over words, in a tone
      highlight: (target, tone, o) => {
        o = opt(typeof tone === 'object' ? tone : o); const t = typeof tone === 'string' ? tone : o.tone || 'butter';
        const b = target && target.box ? target.box : Array.isArray(target) && target.length === 4 ? target.map(Number) : null; if (!b) throw new Error('highlight needs a part or [x, y, w, h]');
        // a rectangle laid over a note means the note: the lines it covers
        if (!target.box && b) { const n = parts.find(q => q.lines && q.box[0] < b[0] + b[2] && b[0] < q.box[0] + q.box[2] && q.box[1] < b[1] + b[3] && b[1] < q.box[1] + q.box[3]);
          if (n) { const ls = n.lines.filter(l => l[1] + l[3] * 0.5 > b[1] && l[1] + l[3] * 0.5 < b[1] + b[3]); target = { lines: ls.length ? ls : n.lines, id: n.id }; } }
        // a note: one stroke along each of its lines, the way a highlighter is used
        if (target && target.lines) { let last = null; within(target.id ? target : { id: null }, () => { for (const l of target.lines) last = push({ do: 'rect', at: [l[0] - 2, l[1] + l[3] * 0.2], w: l[2] + 4, h: l[3] * 0.66 }, { marker: true, fill: t }); }); return last; }
        // a box glows from behind instead: a marker over its fill would muddy both colours
        if (target && target.kind === 'box') return push({ do: 'rect', at: [b[0] - 6, b[1] - 6], w: b[2] + 12, h: b[3] + 12 }, { marker: true, glow: true, fill: t });
        return push({ do: 'rect', at: [b[0] - 2, b[1] + b[3] * 0.18], w: b[2] + 4, h: b[3] * 0.7 }, { marker: true, fill: t });
      },
      // num(at, 1, {tone}): a numbered badge, for the order of steps
      num: (at, n, o) => {
        o = opt(o); const [x, y] = P(at), r = 11;
        const p = part('badge', [x - r, y - r, r * 2, r * 2], String(n));
        within(p, () => { push({ do: 'circle', at: [x, y], r }, { solid: true, badge: true, tone: o.tone });
          push({ do: 'text', at: [x, y], text: String(n), align: 'middle', middle: true }, { size: 'small', onPill: true }); });
        return p;
      },
      // region(x, y, w, h, "label", {tone}): a tinted area round a group of things, its name in small caps inside the top
      region: (x, y, w, h, label, o) => {
        o = opt(o); const t = o.tone || 'sky';
        const p = part('region', [+x, +y, +w, +h], label == null ? null : String(label));
        within(p, () => { push({ do: 'rect', at: [+x, +y], w: +w, h: +h }, { region: true, fill: t, tone: t });
          // a region too shallow for its name and its contents wears the name just above it
          // (or just below it when something already sits above)
          const tight = +h < 80, lh = SIZE.small * 1.35, above = [+x, +y - lh - 2, measure(String(label || ''), SIZE.small) * 1.25, lh];
          const taken = parts.some(q => q !== p && q.kind !== 'region' && q.box[0] < above[0] + above[2] && above[0] < q.box[0] + q.box[2] && q.box[1] < above[1] + above[3] && above[1] < q.box[1] + q.box[3]);
          if (label) push({ do: 'text', at: [+x + (tight ? 2 : 8), !tight ? +y + 5 : taken ? +y + +h + 3 : +y - lh], text: String(label).toUpperCase() }, { size: 'small', tone: t, caps: true }); });
        p.inside = [+x + 12, +y + (+h < 80 ? 8 : 26)]; return p;
      },
      // dot(x, y, r, {tone}): a solid dot
      dot: (x, y, r, o) => { o = opt(o); return push({ do: 'circle', at: [+x, +y], r: +r || 4 }, Object.assign({}, o, { solid: true, tone: o.tone || 'ink' })); },
      sticky: (x, y, s, o) => {
        // wider for more words, so a long note isn't a tall thin strip
        o = opt(o); const text = String(s == null ? '' : s), size = SIZE.normal, w = o.width || Math.round(Math.min(230, Math.max(140, Math.sqrt(text.length) * 22)));
        const lines = wrap(text, w - 24, size), h = Math.max(70, lines.length * size * 1.3 + 30);
        const p = part('sticky', [+x, +y, w, h], text);
        p.remake = (s2, b) => api.sticky(b[0], b[1], s2, Object.assign({}, o, { width: w }));
        within(p, () => { push({ do: 'rect', at: [+x, +y], w, h }, { fill: 'sticky', tone: o.tone, tilt: -1.6, plain: true });
          push({ do: 'rect', at: [+x + w / 2 - 22, +y - 7], w: 44, h: 14 }, { fill: 'tape', tilt: -1.6, plain: true });
          push({ do: 'text', at: [+x + 12, +y + 16], text }, { wrap: w - 24, tilt: -1.6, boxLabel: true }); });
        return p;
      },

      // compare(x, y, "left title", ["…"], "right title", ["…"], {tones}): two columns side by side,
      // each under its title, a faint line between; `.a` and `.b` are each side's boxes
      compare: (x, y, ta, la, tb, lb, o) => {
        o = opt(o); x = +x; y = +y; const gap = 26, cw = Math.max(80, Math.floor((W - 8 - x - gap) / 2)), tones = Array.isArray(o.tones) ? o.tones : ['sky', 'peach'];
        const group = part('compare', [x, y, cw * 2 + gap, 0], null);
        la = items(la); lb = items(lb); const all = la.concat(lb), size = all.some(l => measure(l, SIZE.normal) + 36 > cw) ? 'small' : 'normal';
        let bottom = y;
        const side = (cx, title, items, tone) => { let cy = y;
          if (title) { within(group, () => push({ do: 'text', at: [cx + cw / 2, cy], text: String(title), align: 'middle' }, { size: 'sub', tone })); cy += SIZE.sub * 1.3 + 10; }
          const boxes = [];
          for (const l of items || []) { const b = api.box(cx, cy, l, { fill: tone, width: cw, size, packed: true }); boxes.push(b); cy = b.box[1] + b.box[3] + 10; }
          bottom = Math.max(bottom, cy - 10); return boxes; };
        group.a = side(x, ta, la, tones[0]); group.b = side(x + cw + gap, tb, lb, tones[1] || tones[0]);
        within(group, () => push({ do: 'line', pts: [[x + cw + gap / 2, y + 4], [x + cw + gap / 2, bottom]] }, { muted: true, dash: true, faint: true }));
        group.box = [x, y, cw * 2 + gap, bottom - y]; group.boxes = group.a.concat(group.b); Object.assign(group, sides(group.box)); return group;
      },
      // list(x, y, ["…"], {width, bullets}): short rows, each with a box to tick (tick(item) marks one
      // done); `.items` are the rows, each a part with its words
      list: (x, y, its, o) => list('item', x, y, items(its), o),
      // steps(x, y, ["…"]): numbered steps of a process
      steps: (x, y, its, o) => list('step', x, y, items(its), Object.assign({ numbered: true }, opt(o))),
      // tick(item): an item of a list (or steps) done, with a tick in its box and its words greyed
      tick: (t, n) => {
        let ps = found(t, 'tick'); if (ps[0].items && n != null) ps = [ps[0].items[(+n | 0) - 1]].filter(Boolean); else if (ps[0].items) ps = ps[0].items.filter(q => !q.done).slice(0, 1);
        const p = ps[0]; if (!p) throw new Error('tick: every item is done already'); if (!p.check) throw new Error('tick: not an item of a list');
        p.done = true; const [cx, cy, cs] = p.check;
        // a step's number becomes a mint disc with a pale tick; a list's box gets a tick and its words a line through
        if (p.kind === 'step') within(p, () => { push({ do: 'circle', at: [cx + cs / 2, cy + cs / 2], r: cs / 2 + 1.5 }, { solid: true, tone: 'mint' });
          push({ do: 'line', pts: [[cx + cs * 0.24, cy + cs * 0.52], [cx + cs * 0.44, cy + cs * 0.74], [cx + cs * 0.8, cy + cs * 0.28]] }, { onPill: true, thin: true }); });
        else within(p, () => { push({ do: 'line', pts: [[cx + cs * 0.18, cy + cs * 0.55], [cx + cs * 0.42, cy + cs * 0.82], [cx + cs * 0.95, cy - cs * 0.12]] }, { tone: 'mint' });
          push({ do: 'line', pts: [[p.box[0] + cs + 10, cy + cs * 0.5], [p.box[0] + cs + 10 + p.wordsW, cy + cs * 0.5]] }, { muted: true, faint: true, thin: true }); });
        return p;
      },
      // graph(x, y, w, h, {x: [min, max], y: [min, max], labels: ["x", "y"], curve: [[x, y], …], curves:
      // [{points, tone, label}], mark: [x, y] or {at, label}}): axes, a smooth curve or two, a marked
      // point; `.at(x, y)` is where a value sits on the sheet
      graph: (x, y, w, h, o) => {
        o = opt(o); x = +x; y = +y; w = Math.min(+w || 220, W - 8 - x); h = +h || 140;
        const xr = Array.isArray(o.x) ? o.x.map(Number) : [0, 10], yr = Array.isArray(o.y) ? o.y.map(Number) : [0, 10], labels = Array.isArray(o.labels) ? o.labels : [];
        const ox = x + 6, oy = y + h - (labels[0] ? 24 : 6), iw = w - 14, ih = oy - y - 6;
        const at = (u, v) => [ox + (u - xr[0]) / ((xr[1] - xr[0]) || 1) * iw, oy - (v - yr[0]) / ((yr[1] - yr[0]) || 1) * ih];
        const p = part('graph', [x, y, w, h], labels.join(' ') || null);
        p.at = (u, v) => at(+u, +v);
        within(p, () => {
          push({ do: 'arrow', pts: [[ox, oy], [ox + iw + 6, oy]] }, { muted: true });
          push({ do: 'arrow', pts: [[ox, oy], [ox, y]] }, { muted: true });
          if (labels[0]) push({ do: 'text', at: [ox + iw - measure(String(labels[0]), SIZE.small), oy + 6], text: String(labels[0]) }, { size: 'small', muted: true });
          if (labels[1]) push({ do: 'text', at: [ox + 8, y - 2], text: String(labels[1]) }, { size: 'small', muted: true });
          const curves = (Array.isArray(o.curves) ? o.curves : []).concat(Array.isArray(o.curve) ? [{ points: o.curve, tone: o.tone }] : []);
          curves.forEach((c, i) => { const raw = (c.points || []).filter(isPt).map(q => at(+q[0], +q[1])); if (raw.length < 2) return;
            const pts = [raw[0]];
            for (let j = 0; j < raw.length - 1; j++) { const a = raw[j - 1] || raw[j], b = raw[j], c2 = raw[j + 1], d = raw[j + 2] || c2;
              for (let t = 1; t <= 8; t++) { const u = t / 8, u2 = u * u, u3 = u2 * u;
                pts.push([0, 1].map(k => 0.5 * (2 * b[k] + (c2[k] - a[k]) * u + (2 * a[k] - 5 * b[k] + 4 * c2[k] - d[k]) * u2 + (3 * b[k] - a[k] - 3 * c2[k] + d[k]) * u3))); } }
            push({ do: 'line', pts }, { tone: c.tone || ['accent', 'coral', 'mint'][i] || 'ink', accent: !c.tone && i === 0, smooth: true });
            if (c.label) { const e = pts[pts.length - 1]; push({ do: 'text', at: [Math.min(e[0] + 6, W - 8 - measure(c.label, SIZE.small)), e[1] - SIZE.small], text: String(c.label) }, { size: 'small', tone: c.tone }); } });
          const marks = o.mark ? (Array.isArray(o.mark) && !isPt(o.mark) ? o.mark : [o.mark]) : [];
          for (const mk of marks) { const q = isPt(mk) ? mk : mk && mk.at, lab = mk && mk.label; if (!isPt(q)) continue; const [mx, my] = at(+q[0], +q[1]);
            push({ do: 'line', pts: [[mx, oy], [mx, my], [ox, my]] }, { muted: true, dash: true, faint: true, thin: true });
            push({ do: 'circle', at: [mx, my], r: 4.5 }, { solid: true, tone: (mk && mk.tone) || 'coral' });
            if (lab) push({ do: 'text', at: [mx + 8, my - SIZE.small - 2], text: String(lab) }, { size: 'small', tone: (mk && mk.tone) || 'coral' }); }
        });
        return p;
      },
      // timeline(x, y, w, ["1903", ["1969", "Moon"], …], {tone}): a line with its moments in order,
      // labels above and below by turns when they would crowd; `.events` are where each sits
      timeline: (x, y, w, events, o) => {
        o = opt(o); x = +x; y = +y; w = Math.min(+w || W - 16 - x, W - 8 - x);
        const ev = items(events).map(e => Array.isArray(e) ? e.map(String) : [String(e)]), n = ev.length, step = n > 1 ? (w - 30) / (n - 1) : 0;   // the last moment short of the arrowhead
        const crowd = ev.some(e => measure(e.join(' '), SIZE.small) > step - 8);
        const p = part('timeline', [x, y - (crowd ? 42 : 4), w, crowd ? 92 : 50], ev.map(e => e[0]).join(' '));
        p.events = [];
        within(p, () => {
          push({ do: 'arrow', pts: [[x, y], [x + w, y]] }, { tone: o.tone || 'ink' });
          ev.forEach((e, i) => { const ex = x + 8 + step * i, up = crowd && i % 2 === 1; p.events.push([ex, y]);
            push({ do: 'circle', at: [ex, y], r: 4.5 }, { solid: true, tone: (o.tones && o.tones[i]) || o.tone || 'accent', accent: !o.tone && !(o.tones && o.tones[i]) });
            const words = e.join(' · '), tw = measure(words, SIZE.small), tx = Math.max(x, Math.min(x + w - tw, ex - tw / 2));
            push({ do: 'text', at: [tx, up ? y - 12 - SIZE.small * 1.3 : y + 10], text: e[0] }, { size: 'small' });
            if (e[1]) push({ do: 'text', at: [tx + measure(e[0] + ' ', SIZE.small), up ? y - 12 - SIZE.small * 1.3 : y + 10], text: e.slice(1).join(' ') }, { size: 'small', muted: true }); });
        });
        return p;
      },
      // bracket(a, b, "…"): a brace spanning two parts (or one), under them when they sit side by
      // side, beside them when one is above the other, with its words
      bracket: (a, b, s, o) => {
        o = opt(o); const A = found(a, 'bracket')[0], B = b ? found(b, 'bracket')[0] : A, text = String(s == null ? '' : s);
        const x0 = Math.min(A.box[0], B.box[0]), y0 = Math.min(A.box[1], B.box[1]), x1 = Math.max(A.box[0] + A.box[2], B.box[0] + B.box[2]), y1 = Math.max(A.box[1] + A.box[3], B.box[1] + B.box[3]);
        const stacked = A !== B && Math.abs(A.box[0] - B.box[0]) < Math.abs(A.box[1] - B.box[1]), tw = measure(text, SIZE.small), f = v => v.toFixed(1);
        const besideRoom = x1 + 34 + Math.min(tw, 120) <= W - 4, down = !(stacked && besideRoom) && !o.side;
        const p = part('bracket', down ? [x0, y1 + 4, x1 - x0, 40] : [x1 + 4, y0, 34 + Math.min(tw, W - x1 - 40), y1 - y0], text);
        within(p, () => {
          if (down) { const yb = y1 + 6, d = 9, mx = (x0 + x1) / 2;
            push({ do: 'path', d: `M${f(x0)} ${f(yb)} Q${f(x0)} ${f(yb + d)} ${f(x0 + d)} ${f(yb + d)} L${f(mx - d)} ${f(yb + d)} Q${f(mx)} ${f(yb + d)} ${f(mx)} ${f(yb + d * 2)} Q${f(mx)} ${f(yb + d)} ${f(mx + d)} ${f(yb + d)} L${f(x1 - d)} ${f(yb + d)} Q${f(x1)} ${f(yb + d)} ${f(x1)} ${f(yb)}` }, { tone: o.tone || 'grey' });
            push({ do: 'text', at: [Math.max(4, Math.min(W - 4 - tw, mx - tw / 2)), yb + d * 2 + 6], text }, { size: 'small', tone: o.tone, muted: !o.tone }); }
          else { const xb = x1 + 6, d = 9, my = (y0 + y1) / 2;
            push({ do: 'path', d: `M${f(xb)} ${f(y0)} Q${f(xb + d)} ${f(y0)} ${f(xb + d)} ${f(y0 + d)} L${f(xb + d)} ${f(my - d)} Q${f(xb + d)} ${f(my)} ${f(xb + d * 2)} ${f(my)} Q${f(xb + d)} ${f(my)} ${f(xb + d)} ${f(my + d)} L${f(xb + d)} ${f(y1 - d)} Q${f(xb + d)} ${f(y1)} ${f(xb)} ${f(y1)}` }, { tone: o.tone || 'grey' });
            push({ do: 'text', at: [xb + d * 2 + 6, my - SIZE.small * 0.65], text }, { size: 'small', tone: o.tone, muted: !o.tone, wrap: W - 8 - (xb + d * 2 + 6) }); }
        });
        return p;
      },
      // before_after(x, y, [sx, sy, sw, sh], {screen, labels, width}): that part of the real screen
      // (screenshot pixels) as it is now, and beside it the same part once they've taken their step
      before_after: (x, y, crop, o) => {
        o = opt(o); x = +x; y = +y; if (!Array.isArray(crop) || crop.length !== 4) throw new Error('before_after needs [x, y, w, h] on the screenshot');
        const c = crop.map(v => Math.round(+v)), gap = 30, fw = Math.floor(Math.min(+o.width || W - 8 - x, W - 8 - x) - gap) / 2, fh = Math.round(Math.min(fw * c[3] / Math.max(1, c[2]), 150));
        const labels = Array.isArray(o.labels) ? o.labels.map(String) : ['before', 'after'], scr = +o.screen || 1, key = scr + ':' + c.join(',');
        const p = part('crops', [x, y, fw * 2 + gap, fh + 26], labels.join(' '));
        within(p, () => {
          push({ do: 'text', at: [x, y], text: labels[0].toUpperCase() }, { size: 'small', muted: true, caps: true });
          push({ do: 'text', at: [x + fw + gap, y], text: labels[1].toUpperCase() }, { size: 'small', tone: 'mint', caps: true });
          push({ do: 'crop', at: [x, y + 22], w: fw, h: fh, key: 'before:' + key });
          push({ do: 'arrow', pts: [[x + fw + 6, y + 22 + fh / 2], [x + fw + gap - 6, y + 22 + fh / 2]] }, { tone: 'mint' });
          push({ do: 'crop', at: [x + fw + gap, y + 22], w: fw, h: fh, key: 'after:' + key, after: true });
        });
        return p;
      },

      // ---- before drawing, and around it
      // plan("…"): the picture meant, said once before the first say, so the layout is decided
      // whole rather than piece by piece. Draws nothing.
      plan: s => { push({ do: 'plan', text: String(s == null ? '' : s) }); },
      // pause("…"): after this say's words, the note waits for "go on" before the next one
      pause: s => { push({ do: 'pause', text: String(s == null ? '' : s) }); },
      // source("…"): where a fact or a picture came from, in a quiet line at the foot of the sheet
      source: s => { push({ do: 'source', text: String(s == null ? '' : s) }); },
      // ---- edits to what is already on the note (a follow-up changes the drawing instead of starting over)
      // A part is the value a piece returned, its name ("pump"), its id ("p3") or its words.
      erase: t => { const ps = family(found(t, 'erase')); ps.forEach(gone); return push({ do: 'edit', op: 'erase', ids: ps.map(p => p.id) }); },
      move: (t, dx, dy) => { const ps = family(found(t, 'move')); dx = +dx || 0; dy = +dy || 0;
        for (const p of ps) { p.box = [p.box[0] + dx, p.box[1] + dy, p.box[2], p.box[3]]; Object.assign(p, sides(p.box)); if (p.lines) p.lines = p.lines.map(l => [l[0] + dx, l[1] + dy, l[2], l[3]]); if (p.inside) p.inside = [p.inside[0] + dx, p.inside[1] + dy]; }
        return push({ do: 'edit', op: 'move', ids: ps.map(p => p.id), dx, dy }); },
      recolor: (t, tone) => { const ps = family(found(t, 'recolor')); ps.forEach(p => { p.tone = String(tone); }); return push({ do: 'edit', op: 'recolor', ids: ps.map(p => p.id), tone: String(tone) }); },
      accent: t => { const ps = family(found(t, 'accent')); return push({ do: 'edit', op: 'recolor', ids: ps.map(p => p.id), tone: 'accent' }); },
      mute: t => { const ps = family(found(t, 'mute')); return push({ do: 'edit', op: 'mute', ids: ps.map(p => p.id) }); },
      // relabel(part, "new words"): the same piece, drawn again in place with new words
      relabel: (t, s) => {
        const p = found(t, 'relabel')[0];
        if (!p.remake) throw new Error('relabel: a ' + p.kind + ' has no words to change');
        const id = p.id, i = parts.indexOf(p); if (i >= 0) parts.splice(i, 1);
        push({ do: 'edit', op: 'erase', ids: [id], swap: true });
        reuse = id; const q = p.remake(String(s == null ? '' : s), p.box); reuse = null;
        const name = p.name; Object.assign(p, q); if (name) p.name = name;
        const j = parts.indexOf(q); if (j >= 0) parts[j] = p;
        return p;
      },
      // ---- pictures and things with a real shape
      // photo(x, y, w, h, "search words", {caption}): a real photograph, looked up by Navi and taped on
      photo: (x, y, w, h, query, o) => {
        o = opt(o); w = Math.min(W - 16, +w || 160); h = +h || Math.round(w * 0.72); const q = String(query == null ? '' : query), cap = o.caption ? String(o.caption) : '';
        if (!o.packed) [x, y] = spaced(+x, +y, w, h, 'photo');
        const p = part('photo', [+x, +y, w, h + (cap ? 24 : 0)], cap || q);
        within(p, () => { push({ do: 'photo', at: [+x, +y], w, h, query: q }, o);
          if (cap) push({ do: 'text', at: [+x + w / 2, +y + h + 6], text: cap, align: 'middle' }, { size: 'small', muted: true }); });
        return p;
      },
      // molecule(x, y, "caffeine", {width, height, view: "3d", caption}): its structure, drawn by hand
      // (2D, the default) or as balls and sticks that turn (3D); looked up by name
      molecule: (x, y, name, o) => {
        o = opt(o); const w = Math.min(W - 16, +o.width || 160), h = +o.height || 130, n = String(name == null ? '' : name), cap = o.caption ? String(o.caption) : '';
        if (!o.packed) [x, y] = spaced(+x, +y, w, h, 'molecule');
        const p = part('molecule', [+x, +y, w, h + (cap ? 24 : 0)], cap || n);
        within(p, () => { push({ do: 'molecule', at: [+x, +y], w, h, name: n, view: /3/.test(String(o.view || '')) ? '3d' : '2d' }, o);
          if (cap) push({ do: 'text', at: [+x + w / 2, +y + h + 6], text: cap, align: 'middle' }, { size: 'small', muted: true }); });
        return p;
      },
      // solid("cube" | "cylinder" | "cone" | "sphere" | "pyramid", x, y, size, {tone, label}): a 3D shape,
      // its hidden edges dashed
      solid: (kind, x, y, size, o) => {
        o = opt(o); const k = String(kind || 'cube').toLowerCase(), s = Math.max(30, +size || 80), t = o.tone || o.fill || 'sky', d = Math.round(s * 0.36);
        x = +x; y = +y; const f = n => n.toFixed(1);
        if (!o.packed) [x, y] = spaced(x, y, s + d, s + d, 'solid');
        const face = (pts, shade) => push({ do: 'path', d: 'M' + pts.map(q => f(q[0]) + ' ' + f(q[1])).join(' L') + ' Z' }, { fill: t, tone: t, shade });
        const curve = (dd, shade) => push({ do: 'path', d: dd }, { fill: t, tone: t, shade });
        const hidden = (...q) => push({ do: 'line', pts: q }, { tone: t, dash: true, faint: true });
        const arc = (dd, hid) => push({ do: 'path', d: dd }, { tone: t, dash: hid, faint: hid, thin: true });
        let box = [x, y, s, s];
        const p = part('solid', box, o.label ? String(o.label) : k);
        within(p, () => {
          if (/cube|box|cuboid/.test(k)) {
            face([[x, y + d], [x + s, y + d], [x + s, y + d + s], [x, y + d + s]], 0.92);
            face([[x, y + d], [x + d, y], [x + s + d, y], [x + s, y + d]], 0.5);
            face([[x + s, y + d], [x + s + d, y], [x + s + d, y + s], [x + s, y + d + s]], 0.72);
            hidden([x + d, y], [x + d, y + s]); hidden([x + d, y + s], [x, y + d + s]); hidden([x + d, y + s], [x + s + d, y + s]);
            box = [x, y, s + d, s + d];
          } else if (/cyl/.test(k)) {
            const rx = s / 2, ry = s * 0.16, H = s * 1.1;
            curve(`M${f(x)} ${f(y + ry)} L${f(x)} ${f(y + ry + H)} A${f(rx)} ${f(ry)} 0 0 0 ${f(x + s)} ${f(y + ry + H)} L${f(x + s)} ${f(y + ry)} Z`, 0.85);
            curve(`M${f(x)} ${f(y + ry)} A${f(rx)} ${f(ry)} 0 1 1 ${f(x + s)} ${f(y + ry)} A${f(rx)} ${f(ry)} 0 1 1 ${f(x)} ${f(y + ry)} Z`, 0.5);
            arc(`M${f(x)} ${f(y + ry + H)} A${f(rx)} ${f(ry)} 0 0 1 ${f(x + s)} ${f(y + ry + H)}`, true);
            box = [x, y, s, H + ry * 2];
          } else if (/cone/.test(k)) {
            const rx = s / 2, ry = s * 0.16, H = s * 1.05;
            curve(`M${f(x + rx)} ${f(y)} L${f(x)} ${f(y + H)} A${f(rx)} ${f(ry)} 0 0 0 ${f(x + s)} ${f(y + H)} Z`, 0.85);
            arc(`M${f(x)} ${f(y + H)} A${f(rx)} ${f(ry)} 0 0 1 ${f(x + s)} ${f(y + H)}`, true);
            box = [x, y, s, H + ry];
          } else if (/sphere|ball/.test(k)) {
            const r = s / 2;
            push({ do: 'circle', at: [x + r, y + r], r }, { fill: t, tone: t });
            arc(`M${f(x)} ${f(y + r)} A${f(r)} ${f(r * 0.3)} 0 0 0 ${f(x + s)} ${f(y + r)}`, false);
            arc(`M${f(x)} ${f(y + r)} A${f(r)} ${f(r * 0.3)} 0 0 1 ${f(x + s)} ${f(y + r)}`, true);
          } else {   // a pyramid on a square base
            const A = [x, y + s], B = [x + s, y + s], C = [x + s + d, y + s - d], D = [x + d, y + s - d], E = [x + (s + d) / 2, y];
            face([A, B, E], 0.92); face([B, C, E], 0.62);
            hidden(A, D); hidden(D, C); hidden(D, E);
            box = [x, y, s + d, s];
          }
          if (o.label) push({ do: 'text', at: [box[0] + box[2] / 2, box[1] + box[3] + 8], text: String(o.label), align: 'middle' }, { size: 'small', muted: true });
        });
        p.box = [box[0], box[1], box[2], box[3] + (o.label ? 26 : 0)]; Object.assign(p, sides(p.box));
        return p;
      },
      // ---- on the screen itself, in the screenshot's pixels (screen 1 unless {screen: n}): pointing
      // at the real thing while the note explains it. Drawn over the app, gone at the next question.
      screen: {
        ring: (x, y, w, h, o) => screenMark('ring', [x, y, w, h], null, o),
        frame: (x, y, w, h, o) => screenMark('frame', [x, y, w, h], null, o),
        highlight: (x, y, w, h, o) => screenMark('highlight', [x, y, w, h], null, typeof o === 'string' ? { tone: o } : o),
        underline: (x, y, w, o) => screenMark('underline', [x, y, w, 0], null, o),
        label: (x, y, s, o) => screenMark('label', [x, y, 0, 0], s, o),
        sticky: (x, y, s, o) => screenMark('sticky', [x, y, 0, 0], s, o),
        arrow: (from, to, o) => { const a = P(from), b = P(to); return screenMark('arrow', [a[0], a[1], b[0] - a[0], b[1] - a[1]], null, o); },
      },
      // a name given again moves to the new part: the old one goes back to its id
      __name: (n, v) => { if (v && typeof v === 'object' && v.id && v.box) { const was = named[n]; if (was && was !== v && was.name === n) was.name = null; if (!v.name) v.name = n; named[n] = v; } },
      __err: e => { errors.push(String(e && e.message || e)); },
      __errors: () => errors,
      __measure: measure, __words: words,
      __parts: () => parts.filter(p => p.box.every(v => typeof v === 'number' && isFinite(v))).map(p => ({ id: p.id, kind: p.kind, box: p.box, text: p.text, name: p.name || null, tone: p.tone || null, done: !!p.done })),
    };
    return api;
  }

  // ================================================================ preparing a program
  // Cut into statements (a newline ends one when no bracket, string or template is open and the
  // line doesn't run on), each wrapped so that one which fails is reported and the rest still
  // draw. A const becomes a var, so a later piece (a follow-up) may give a name again, and each
  // name is handed to its part, so the parts list can say "pump" rather than "p3".
  function statements(code) {
    const out = [], lines = String(code).split('\n');
    let cur = '', depth = 0, q = null, esc = false;
    for (let li = 0; li < lines.length; li++) {
      const line = lines[li]; let bare = '';
      for (let i = 0; i < line.length; i++) {
        const c = line[i];
        if (q) { if (esc) esc = false; else if (c === '\\') esc = true; else if (c === q) q = null; continue; }
        if (c === '/' && line[i + 1] === '/') break;
        bare += c;
        if (c === '"' || c === "'" || c === '`') q = c;
        else if ('([{'.includes(c)) depth++;
        else if (')]}'.includes(c)) depth--;
      }
      if (q && q !== '`') q = null;   // a quote left open ends with its line
      cur = cur ? cur + '\n' + line : line;
      const runsOn = /[,+\-*/=(\[{&|?:.]\s*$/.test(bare) || /^\s*(?:[.?:]|else\b|catch\b|finally\b)/.test(lines[li + 1] || '');
      if (depth <= 0 && !q && !runsOn) { if (cur.trim()) out.push(cur); cur = ''; depth = 0; }
    }
    if (cur.trim()) out.push(cur);
    return out;
  }
  let apiNames = null;
  function prepare(code) {
    apiNames = apiNames || new Set(Object.keys(makeApi(() => {}, 1)));
    return statements(code).map(st => {
      const m = st.match(/^\s*(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=/);
      let body = st;
      if (m && !apiNames.has(m[1])) body = st.replace(/^(\s*)(?:const|let)\b/, '$1var') + '\n;__name(' + JSON.stringify(m[1]) + ', ' + m[1] + ')';
      else if (/^\s*(?:const|let)\s*[\[{]/.test(st)) body = st.replace(/^(\s*)(?:const|let)\b/, '$1var');
      return 'try {\n' + body + '\n} catch (__e) { __err(__e) }';
    }).join('\n');
  }
  function compiles(code) { try { new Function('api', 'with (api) {\n' + code + '\n}'); return true; } catch (e) { return false; } }

  // ================================================================ running a program
  // The whole program so far is run each time a statement completes (programs are short and
  // the API is seeded, so the marks already drawn come out the same); the marks past those
  // already seen are the new ones. In a Worker when there is one, with a time budget; else
  // in this context, which a check runner may prefer.
  const WORKER_SOURCE = `
    self.onmessage = e => {
      const { code, seed, api, width } = e.data, marks = [];
      const a = (new Function('return ' + api))()(m => marks.push(m), seed, width);
      let error = null;
      try { new Function('api', 'with (api) {\\n' + code + '\\n}')(a); } catch (err) { error = String(err && err.message || err); }
      self.postMessage({ marks, parts: a.__parts(), error, errors: a.__errors() });
    };`;
  function Runner(o) {
    o = o || {};
    const budget = o.budget || 600;   // ms a run may take before it is stopped
    let worker = null, blobURL = null;
    function spawn() {
      if (typeof Worker === 'undefined' || typeof Blob === 'undefined') return null;
      try { blobURL = URL.createObjectURL(new Blob([WORKER_SOURCE], { type: 'text/javascript' })); return new Worker(blobURL); } catch (e) { return null; }
    }
    function runHere(code, seed) {
      const marks = [], a = makeApi(m => marks.push(m), seed, o.width); let error = null;
      try { new Function('api', 'with (api) {\n' + code + '\n}')(a); } catch (err) { error = String(err && err.message || err); }
      return Promise.resolve({ marks, parts: a.__parts(), error, errors: a.__errors() });
    }
    return {
      run(code, seed) {
        if (o.inline) return runHere(code, seed);
        if (!worker) worker = spawn();
        if (!worker) return runHere(code, seed);
        return new Promise(resolve => {
          const w = worker;
          const timer = setTimeout(() => { try { w.terminate(); } catch (e) {} worker = null; resolve({ marks: [], parts: [], error: 'the program ran too long', timeout: true }); }, budget);
          w.onmessage = e => { clearTimeout(timer); resolve(e.data); };
          w.onerror = e => { clearTimeout(timer); worker = null; resolve({ marks: [], parts: [], error: String(e && e.message || 'the program failed') }); };
          w.postMessage({ code, seed, api: makeApi.toString(), width: o.width });
        });
      },
      stop() { if (worker) { try { worker.terminate(); } catch (e) {} worker = null; } },
    };
  }

  // ================================================================ boxes of marks, as the layout and the pen see them
  const api0 = makeApi(() => {}, 1), measure = (s, size) => api0.__measure(s, size);
  function wrapText(text, width, size) {
    const out = []; let line = '';
    for (const word of api0.__words(text)) { const t = line ? line + ' ' + word : word; if (width && measure(t, size) > width && line) { out.push(line); line = word; } else line = t; }
    if (line) out.push(line); return out;
  }
  function textSize(m) { return SIZE[m.o && m.o.size] || SIZE.normal; }
  function boxOf(m) {
    const o = m.o || {};
    switch (m.do) {
      case 'line': case 'arrow': { const xs = m.pts.map(p => p[0]), ys = m.pts.map(p => p[1]); return [Math.min(...xs), Math.min(...ys), Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys)]; }
      case 'rect': case 'wash': case 'photo': case 'molecule': case 'crop': return [m.at[0], m.at[1], m.w, m.h];
      case 'circle': return [m.at[0] - m.r, m.at[1] - m.r, m.r * 2, m.r * 2];
      case 'ellipse': return [m.at[0] - m.rx, m.at[1] - m.ry, m.rx * 2, m.ry * 2];
      case 'text': {
        const size = textSize(m), lines = wrapText(m.text, o.wrap, size), w = Math.max(...lines.map(l => measure(l, size))), h = lines.length * size * 1.3;
        const x = m.align === 'middle' ? m.at[0] - w / 2 : m.at[0], y = m.middle ? m.at[1] - h / 2 : m.at[1];
        return [x, y, w, h];
      }
      case 'path': { const pts = samplePath(m.d), xs = pts.map(p => p[0]), ys = pts.map(p => p[1]);
        if (!xs.length) return null; return [Math.min(...xs), Math.min(...ys), Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys)]; }
      default: return null;
    }
  }
  function shift(m, dx, dy) {
    if (m.pts) m.pts = m.pts.map(p => [p[0] + dx, p[1] + dy]);
    if (m.at) m.at = [m.at[0] + dx, m.at[1] + dy];
    if (m.d) m.d = m.d.replace(/(-?\d*\.?\d+)\s*[, ]\s*(-?\d*\.?\d+)/g, (_, a, b) => (+a + dx) + ' ' + (+b + dy));
  }
  // a path's d sampled into points (M L H V C S Q T Z, either case), for the layout; arcs are taken as lines
  function samplePath(d) {
    const tok = String(d).match(/[a-zA-Z]|-?\d*\.?\d+(?:e-?\d+)?/g) || [], out = [];
    let i = 0, cmd = 'M', x = 0, y = 0, sx = 0, sy = 0, cx = 0, cy = 0;
    const num = () => +tok[i++], more = () => i < tok.length && !/[a-zA-Z]/.test(tok[i]);
    const bez = (p0, p1, p2, p3) => { for (let k = 1; k <= 12; k++) { const t = k / 12, u = 1 - t; out.push([u*u*u*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t*t*t*p3[0], u*u*u*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t*t*t*p3[1]]); } };
    while (i < tok.length) {
      if (/[a-zA-Z]/.test(tok[i])) cmd = tok[i++];
      const rel = cmd === cmd.toLowerCase(), C = cmd.toUpperCase(), ox = rel ? x : 0, oy = rel ? y : 0;
      if (C === 'Z') { out.push([sx, sy]); x = sx; y = sy; continue; }
      if (!more()) { i++; continue; }
      if (C === 'M') { x = ox + num(); y = oy + num(); sx = x; sy = y; out.push([x, y]); cmd = rel ? 'l' : 'L'; }
      else if (C === 'L' || C === 'T') { x = ox + num(); y = oy + num(); out.push([x, y]); }
      else if (C === 'H') { x = ox + num(); out.push([x, y]); }
      else if (C === 'V') { y = (rel ? y : 0) + num(); out.push([x, y]); }
      else if (C === 'C') { const p1 = [ox + num(), oy + num()], p2 = [ox + num(), oy + num()], p3 = [ox + num(), oy + num()]; bez([x, y], p1, p2, p3); [cx, cy] = p2; [x, y] = p3; }
      else if (C === 'S') { const p2 = [ox + num(), oy + num()], p3 = [ox + num(), oy + num()]; bez([x, y], [2 * x - cx, 2 * y - cy], p2, p3); [cx, cy] = p2; [x, y] = p3; }
      else if (C === 'Q') { const q = [ox + num(), oy + num()], p3 = [ox + num(), oy + num()]; bez([x, y], [x + 2 / 3 * (q[0] - x), y + 2 / 3 * (q[1] - y)], [p3[0] + 2 / 3 * (q[0] - p3[0]), p3[1] + 2 / 3 * (q[1] - p3[1])], p3); [x, y] = p3; }
      else if (C === 'A') { num(); num(); num(); num(); num(); x = ox + num(); y = oy + num(); out.push([x, y]); }
      else i++;
    }
    return out;
  }
  const inter = (a, b) => { const x = Math.max(a[0], b[0]), y = Math.max(a[1], b[1]), r = Math.min(a[0] + a[2], b[0] + b[2]), t = Math.min(a[1] + a[3], b[1] + b[3]); return r > x && t > y ? (r - x) * (t - y) : 0; };
  const contains = (a, b) => b[0] >= a[0] - 1 && b[1] >= a[1] - 1 && b[0] + b[2] <= a[0] + a[2] + 1 && b[1] + b[3] <= a[1] + a[3] + 1;

  // ================================================================ layout: causal, gentle
  // Decided as each part's marks arrive. A labelled box that partly covers another labelled box
  // moves, with its contents, to the nearest free spot; one box inside another, edge contacts
  // and small badges are intentional and kept. A text on a text is nudged down until clear.
  // Everything stays on the sheet. The report is what the checks assert on.
  function Layout(width) {
    const W = +width || 360;
    const boxes = [], texts = [], ink = [], strokes = [];
    const own = {};   // part id → the records it added, so an edit can take them away or move them
    const movedBy = {};   // part id → how far the layout has moved it, so its later marks follow
    const report = { overlaps: 0, moved: 0, clamped: 0, notes: [] };
    function labelledBox(group) { const pm = group.find(m => m.do === 'photo' || m.do === 'molecule'); if (pm) return boxOf(pm); const r = group.find(m => m.do === 'rect' && !(m.o && ((m.o.plain && m.o.fill !== 'sticky') || m.o.pill || m.o.region || m.o.marker))); const t = group.find(m => m.do === 'text'); return r && t ? boxOf(r) : null; }
    function clash(a, b) {
      const i = inter(a, b); if (!i) return false;
      if (contains(a, b) || contains(b, a)) return false;              // one inside the other: meant
      const small = Math.min(a[2] * a[3], b[2] * b[3]);
      return i > small * 0.12;                                          // more than an edge touch
    }
    // a box is in the way of another labelled box, or sits on words that aren't its own
    function free(b, except) { return !boxes.some(o => o !== except && clash(b, o)) && !texts.some(t => inter(b, t) > t[2] * t[3] * 0.3); }
    function add(group) {
      // marks that join a part the layout already moved (a note's highlight, say) go with it
      for (const m of group) { const d = m.part && movedBy[m.part]; if (d) shift(m, d[0], d[1]); }
      const before = group.map(m => { const b = boxOf(m); return b ? [b[0], b[1]] : null; });
      // on the sheet first, so a box brought in from the edge is then kept off its neighbours
      const bs = group.filter(m => m.do !== 'grid').map(boxOf).filter(Boolean);
      if (bs.length) {
        const minX = Math.min(...bs.map(b => b[0])), maxX = Math.max(...bs.map(b => b[0] + b[2])), minY = Math.min(...bs.map(b => b[1]));
        let dx = 0, dy = 0;
        if (maxX > W - 8) dx = W - 8 - maxX; if (minX + dx < 8) dx = 8 - minX; if (minY < 6) dy = 6 - minY;
        if (dx || dy) { group.forEach(m => shift(m, dx, dy)); report.clamped++; }
      }
      const lb = labelledBox(group);
      if (lb && !free(lb)) {
        const tries = [];
        for (let d = 8; d <= 96; d += 8) tries.push([0, d], [d, 0], [-d, 0], [0, -d]);
        const spot = tries.map(([dx, dy]) => [lb[0] + dx, lb[1] + dy, lb[2], lb[3]]).find(b => b[0] >= 4 && b[0] + b[2] <= W - 4 && b[1] >= 4 && free(b));
        if (spot) { const dx = spot[0] - lb[0], dy = spot[1] - lb[1]; group.forEach(m => shift(m, dx, dy)); report.moved++; report.notes.push(`moved "${(group.find(m => m.do === 'text') || {}).text}" by ${dx},${dy}`); }
        else { report.overlaps++; report.notes.push(`"${(group.find(m => m.do === 'text') || {}).text}" overlaps another box`); }
      }
      // a pill or a badge is one thing: if a line runs through it or it sits on a box, it moves whole
      const badge = group.find(m => m.o && (m.o.pill || m.o.badge));
      if (badge && !lb) {
        const gb = group.map(boxOf).filter(Boolean).reduce((u, c) => [Math.min(u[0], c[0]), Math.min(u[1], c[1]), Math.max(u[0] + u[2], c[0] + c[2]) - Math.min(u[0], c[0]), Math.max(u[1] + u[3], c[1] + c[3]) - Math.min(u[1], c[1])]);
        // a badge set on a box's words goes to that box's top-left corner, where a step number sits
        const host = !badge.o.pill && texts.some(t => inter(gb, t) > gb[2] * gb[3] * 0.2) ? boxes.find(o => inter(gb, o) > 0) : null;
        if (host) { const dx = host[0] - (gb[0] + gb[2] / 2), dy = host[1] - (gb[1] + gb[3] / 2); group.forEach(m => shift(m, dx, dy)); report.moved++; report.notes.push(`moved the "${(group.find(m => m.do === 'text') || {}).text}" badge to its box's corner`); }
        else if (crossed(gb) || (badge.o.pill && boxes.some(o => inter(gb, o) > 0 && !contains(o, gb)))) {   // a badge on a box's corner is meant
          const spot = nearest(gb);
          if (spot) { group.forEach(m => shift(m, spot[0] - gb[0], spot[1] - gb[1])); report.moved++; report.notes.push(`moved the "${(group.find(m => m.do === 'text') || {}).text}" ${badge.o.pill ? 'pill' : 'badge'} clear`); }
        }
      }
      for (const m of group) if (m.do === 'text') {
        if (badge && !lb) break;
        let b = boxOf(m), guard = 0;
        while (guard++ < 12) { const t = texts.find(o => inter(b, o) > 0); if (!t) break; const dy = t[1] + t[3] + 3 - b[1]; shift(m, 0, dy); b = boxOf(m); report.moved++; }
        // loose words (not a box's own label) step off any line drawn through them, or out of a
        // box they half cover, to the nearest clear spot
        const onBox = boxes.some(o => inter(b, o) > 0 && !contains(o, b));
        if (!lb && (crossed(b) || onBox)) {
          const spot = nearest(b);
          if (spot) { const dx = spot[0] - b[0], dy = spot[1] - b[1]; shift(m, dx, dy);
            for (const x of group) if (x !== m && x.part === m.part && x.o && x.o.marker) shift(x, dx, dy);   // its highlight goes with it
            report.moved++; report.notes.push(`moved "${m.text}" off a ${onBox ? 'box' : 'line'}`); }
        }
      }
      const counted = new Set();
      group.forEach((m, i) => { const b = boxOf(m), was = before[i]; if (!b || !was || !m.part || counted.has(m.part)) return; counted.add(m.part); const dx = b[0] - was[0], dy = b[1] - was[1];
        if (dx || dy) { const d = movedBy[m.part] || [0, 0]; movedBy[m.part] = [d[0] + dx, d[1] + dy]; } });
      const keep = (list, rec, m) => { list.push(rec); if (m && m.part) (own[m.part] = own[m.part] || []).push([list, rec]); };
      const lb2 = labelledBox(group); if (lb2) keep(boxes, lb2, group.find(m => m.part));
      for (const m of group) { const b = boxOf(m); if (!b) continue; keep(ink, b, m); if (m.do === 'text') keep(texts, b, m); const c = centreline(m); if (c && !(m.o && m.o.leader)) keep(strokes, c, m); }
      return group;
    }
    // an erased part leaves room; a moved one takes its room with it
    function forget(id) { for (const [list, rec] of own[id] || []) { const i = list.indexOf(rec); if (i >= 0) list.splice(i, 1); } delete own[id]; delete movedBy[id]; }
    function shiftPart(id, dx, dy) { for (const [, rec] of own[id] || []) { if (typeof rec[0] === 'number') { rec[0] += dx; rec[1] += dy; } else rec.forEach(p => { p[0] += dx; p[1] += dy; }); } }
    // a stroke's points, close enough together to test words against
    function centreline(m) {
      let pts = null;
      if (m.do === 'line' || m.do === 'arrow') pts = m.pts;
      else if (m.do === 'path' && !(m.o && m.o.fill)) pts = samplePath(m.d);
      if (!pts || pts.length < 2) return null;
      const out = [pts[0]];
      for (let i = 1; i < pts.length; i++) { const a = pts[i - 1], b = pts[i], k = Math.max(1, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / 4)); for (let j = 1; j <= k; j++) out.push([a[0] + (b[0] - a[0]) * j / k, a[1] + (b[1] - a[1]) * j / k]); }
      return out;
    }
    function nearest(b) {
      const tries = [];
      for (let d = 6; d <= 120; d += 6) tries.push([0, d], [-d, 0], [d, 0], [0, -d], [-d, d], [d, d], [-d, -d], [d, -d]);
      return tries.map(([dx, dy]) => [b[0] + dx, b[1] + dy, b[2], b[3]]).find(c => c[0] >= 4 && c[0] + c[2] <= W - 4 && c[1] >= 4 && !crossed(c) && !texts.some(o => inter(c, o) > 0) && !boxes.some(o => inter(c, o) > 0)) || null;
    }
    const crossed = b => strokes.some(c => c.some(p => p[0] > b[0] - 3 && p[0] < b[0] + b[2] + 3 && p[1] > b[1] - 2 && p[1] < b[1] + b[3] + 2));
    function bottom() { return ink.reduce((y, b) => Math.max(y, b[1] + b[3]), 0); }
    return { add, report, bottom, boxes, texts, forget, shiftPart };
  }

  // ================================================================ the pen: marks into SVG nodes, drawn on in Navi's hand
  // A stroke is a filled outline that swells in the middle and tapers at both ends, like a
  // felt pen, revealed along its path by a mask; shapes wander a little and overshoot their
  // corners; a fill is a wash whose edge bleeds past the line; words fade in. Seeded, so the
  // same sketch always wobbles the same way.
  const SVG = 'http://www.w3.org/2000/svg';
  function Pen(svg, seed, colours, opts) {
    opts = opts || {};
    const W = +opts.width || 360, weight = +opts.weight || 1;
    const C = Object.assign({ ink: '#2A2622', accent: '#3D85FF', muted: '#6F675C', paper: '#FFF7EA', sticky: '#FFE7A3', tape: 'rgba(255,255,255,0.55)',
      washAccent: 'rgba(61,133,255,0.16)', washWarm: 'rgba(242,193,78,0.28)', washInk: 'rgba(42,38,34,0.07)', pillWords: '#FFFBF2', grid: 'rgba(42,38,34,0.10)' }, colours || {});
    let rnd = (seed >>> 0) || 7, uid = 0;
    const random = () => ((rnd = (rnd * 1664525 + 1013904223) >>> 0) / 4294967296);
    const el = (name, attrs) => { const n = document.createElementNS(SVG, name); for (const k in attrs) if (attrs[k] != null) n.setAttribute(k, attrs[k]); return n; };
    const fillTone = toneName;
    const colour = o => o.onPill ? C.pillWords : toneName(o.tone) ? INK[toneName(o.tone)] : o.accent ? C.accent : o.muted ? C.muted : C.ink;
    // what fills a shape: a named tone, true (sky), 'warm' (butter), or the paper's own sticky, tape and ink washes
    const fillOf = o => { const f = o.fill; if (!f) return null; if (f === 'paper') return C.paper; if (f === 'sticky') return toneName(o.tone) ? FILL[toneName(o.tone)] : C.sticky; if (f === 'tape') return C.tape; if (f === 'ink') return C.washInk;
      if (f === 'warm') return FILL.butter; return FILL[fillTone(f)] || (toneName(o.tone) ? FILL[toneName(o.tone)] : FILL.sky); };
    // the sheet's defs: the wash filter and the grids
    let defs = svg.querySelector('defs');
    if (!defs) {
      defs = el('defs', {});
      defs.innerHTML = `<filter id="wash" x="-8%" y="-8%" width="116%" height="116%"><feTurbulence type="fractalNoise" baseFrequency="0.045" numOctaves="2" seed="${seed % 97}" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="5" xChannelSelector="R" yChannelSelector="G"/></filter>`
        + `<pattern id="dots" width="18" height="18" patternUnits="userSpaceOnUse"><circle cx="2" cy="2" r="0.9" fill="${C.grid}"/></pattern>`
        + `<pattern id="lines" width="22" height="22" patternUnits="userSpaceOnUse"><path d="M0 21.5H22" stroke="${C.grid}" stroke-width="0.8"/></pattern>`;
      svg.insertBefore(defs, svg.firstChild);
    }
    // a hand-drawn polyline: each segment wanders smoothly (a bow and a slower wave, not noise),
    // more on long ones, with the faintest jitter so no line is ruler-straight
    function hand(pts, closed, calm) {
      const out = [], n = pts.length, k = calm == null ? 1 : calm;
      for (let i = 0; i < n - (closed ? 0 : 1); i++) {
        const a = pts[i], b = pts[(i + 1) % n], L = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1, nx = -(b[1] - a[1]) / L, ny = (b[0] - a[0]) / L;
        const steps = Math.max(2, Math.round(L / 9));
        const A1 = Math.min(1.8, 0.3 + L * 0.011) * k * (random() < 0.5 ? -1 : 1), A2 = A1 * 0.45, ph = random() * Math.PI;
        for (let s = 0; s < steps; s++) { const t = s / steps, w = A1 * Math.sin(Math.PI * t) + A2 * Math.sin(2 * Math.PI * t + ph) + (random() - 0.5) * 0.35; out.push([a[0] + (b[0] - a[0]) * t + nx * w, a[1] + (b[1] - a[1]) * t + ny * w]); }
      }
      if (closed) { const a = pts[0], b = pts[1], L = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1; out.push(pts[0], [pts[0][0] + (b[0] - a[0]) / L * 3, pts[0][1] + (b[1] - a[1]) / L * 3]); }   // overshoot where the pen closes the shape
      else out.push(pts[n - 1]);
      return out;
    }
    const plen = pts => pts.reduce((s, p, i) => i ? s + Math.hypot(p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]) : 0, 0);
    const poly = pts => pts.map((p, i) => (i ? 'L' : 'M') + p[0].toFixed(1) + ' ' + p[1].toFixed(1)).join(' ');
    // a tapered outline round a centreline: full width in the middle, thinning into and out of the stroke
    function outline(pts, size, taper) {
      const n = pts.length; if (n < 2) return null;
      const L = [0]; for (let i = 1; i < n; i++) L.push(L[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]));
      const total = L[n - 1] || 1, ramp = Math.max(1e-6, Math.min(total * 0.3, size * 4.5) * taper);
      const left = [], right = [];
      for (let i = 0; i < n; i++) {
        const a = pts[Math.max(0, i - 1)], b = pts[Math.min(n - 1, i + 1)], dx = b[0] - a[0], dy = b[1] - a[1], d = Math.hypot(dx, dy) || 1;
        const nx = -dy / d, ny = dx / d, t = L[i] / total;
        const ease = taper ? Math.min(1, Math.pow(Math.min(L[i], total - L[i]) / ramp, 0.7)) : 1;
        const w = (size / 2) * (0.78 + 0.22 * Math.sin(Math.PI * t)) * Math.max(0.18, ease);
        left.push([pts[i][0] + nx * w, pts[i][1] + ny * w]); right.push([pts[i][0] - nx * w, pts[i][1] - ny * w]);
      }
      return poly(left) + ' ' + poly(right.reverse()).replace(/^M/, 'L') + ' Z';
    }
    // one stroke: the filled outline, revealed along its path by a mask the pen draws
    function strokeNode(centre, o, size, taper) {
      size = (size || PEN_SIZE) * weight;
      const d = outline(centre, size, taper == null ? 1 : taper); if (!d) return null;
      const id = 'pen' + (++uid), g = el('g', {});
      const mask = el('mask', { id, maskUnits: 'userSpaceOnUse', x: -20, y: -20, width: W + 40, height: 4000 });
      const mp = el('path', { d: poly(centre), fill: 'none', stroke: '#fff', 'stroke-width': (size || PEN_SIZE) * 2 + 4, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });
      mask.appendChild(mp); defs.appendChild(mask);
      const fill = el('path', { d, fill: colour(o), 'fill-opacity': o.leader ? 0.8 : o.faint ? 0.55 : 1, mask: `url(#${id})` });
      if (o.dash) { fill.setAttribute('mask', null); fill.setAttribute('fill', 'none'); fill.setAttribute('d', poly(centre)); fill.setAttribute('stroke', colour(o)); fill.setAttribute('stroke-width', size || PEN_SIZE); fill.setAttribute('stroke-dasharray', '7 6'); fill.setAttribute('stroke-linecap', 'round'); }
      g.appendChild(fill);
      return { node: g, kind: 'stroke', pen: mp, len: plen(centre), mask, maskId: id, dash: !!o.dash, paint: 'ink' };
    }
    // nodes for a mark, each with how long it takes the pen: [{node, kind, ...}]
    function nodes(m) {
      const o = m.o || {}, out = [];
      switch (m.do) {
        case 'grid': { const n = el('rect', { x: 0, y: 0, width: W, height: 4000, fill: m.kind === 'none' ? 'none' : `url(#${m.kind === 'lines' ? 'lines' : 'dots'})` }); n.setAttribute('data-grid', '1');
          out.push({ node: n, kind: 'fade', grid: true }); break; }
        case 'line': { const s = strokeNode(hand(m.pts, false, o.leader || o.smooth ? 0.3 : 1), o, o.leader ? 1.4 : o.thin || o.faint ? 1.6 : PEN.line); if (s) out.push(s); break; }
        case 'arrow': {
          // Arrows wander less than lines (they have somewhere to be), and the head follows
          // the line's own last direction, not the straight one, so it sits on the shaft.
          const centre = hand(m.pts, false, 0.45);
          const s = strokeNode(centre, o, PEN.arrow); if (s) out.push(s);
          // the head's direction: the shaft's last few points, never reaching back round a corner
          const n = centre.length, b = centre[n - 1], last = m.pts[m.pts.length - 2], reach = Math.min(12, Math.hypot(b[0] - last[0], b[1] - last[1]) * 0.9);
          let k = n - 2; while (k > 0 && Math.hypot(b[0] - centre[k][0], b[1] - centre[k][1]) < reach) k--;
          const prev = Math.hypot(b[0] - centre[k][0], b[1] - centre[k][1]) > reach * 1.5 ? last : centre[k];
          const ang = Math.atan2(b[1] - prev[1], b[0] - prev[0]), hl = 10, ha = 0.5;
          const head = strokeNode([[b[0] - hl * Math.cos(ang - ha), b[1] - hl * Math.sin(ang - ha)], b, [b[0] - hl * Math.cos(ang + ha), b[1] - hl * Math.sin(ang + ha)]], o, PEN.arrow, 0);
          if (head) { head.quick = true; out.push(head); }
          break;
        }
        case 'rect': {
          const [x, y] = m.at, w = m.w, h = m.h, cx = x + w / 2, cy = y + h / 2, tilt = o.tilt ? `rotate(${o.tilt} ${cx} ${cy})` : null;
          if (o.pill) { const f = el('rect', { x, y, width: w, height: h, rx: h / 2, fill: toneName(o.tone) ? INK[toneName(o.tone)] : o.accent ? C.accent : C.muted }); out.push({ node: f, kind: 'fade', paint: 'ink' }); break; }
          if (o.marker) {   // a highlighter stroke behind words: multiplied, so the words show through
            const j = () => (random() - 0.5) * 2.4, f = el('path', { d: poly([[x - 3 + j(), y + 2 + j()], [x + w + 3 + j(), y + j()], [x + w + 2 + j(), y + h + j()], [x - 2 + j(), y + h + 2 + j()]]) + ' Z', fill: fillOf(o), 'fill-opacity': 0.85, filter: 'url(#wash)' });
            if (o.glow) { f.setAttribute('fill-opacity', 0.9); out.push({ node: f, kind: 'fade', under: true, colourMarker: true, colourBox: [x, y, w, h], paint: 'fill' }); break; }
            f.style.mixBlendMode = 'multiply'; out.push({ node: f, kind: 'fade', under: true, colourMarker: true, colourBox: [x, y, w, h], paint: 'fill' }); break; }
          const fillColour = fillOf(o);
          if (o.region) {   // a tinted area grouping things: a soft fill and a dashed edge in its tone
            const j = () => (random() - 0.5) * 3;
            out.push({ node: el('path', { d: poly([[x + j(), y + j()], [x + w + j(), y + j()], [x + w + j(), y + h + j()], [x + j(), y + h + j()]]) + ' Z', fill: fillColour, 'fill-opacity': 0.38, filter: 'url(#wash)' }), kind: 'fade', under: true, colourBox: [x, y, w, h], paint: 'fill' });
            const s = strokeNode(hand([[x, y], [x + w, y], [x + w, y + h], [x, y + h]], true, 0.5), Object.assign({}, o, { dash: true }), 1.6); if (s) out.push(s);
            break;
          }
          if (fillColour) {
            const j = () => (random() - 0.5) * 3;
            const f = el('path', { d: poly([[x + j(), y + j()], [x + w + j(), y + j()], [x + w + j(), y + h + j()], [x + j(), y + h + j()]]) + ' Z', fill: fillColour, 'fill-opacity': o.fill === 'sticky' || o.fill === 'tape' || o.fill === 'ink' ? null : 0.92, filter: o.plain ? null : 'url(#wash)' });
            if (tilt) f.setAttribute('transform', tilt);
            if (o.fill === 'sticky') f.setAttribute('filter', null);
            out.push({ node: f, kind: 'fade', fill: o.fill !== 'sticky' && o.fill !== 'tape', colourBox: [x, y, w, h], paint: o.fill === 'tape' ? null : 'fill' });
          }
          if (!o.plain) { const s = strokeNode(hand([[x, y], [x + w, y], [x + w, y + h], [x, y + h]], true), o); if (s) { if (tilt) s.node.setAttribute('transform', tilt); out.push(s); } }
          break;
        }
        case 'wash': { const [x, y] = m.at, j = () => (random() - 0.5) * 4;
          const f = el('path', { d: poly([[x + j(), y + j()], [x + m.w + j(), y + j()], [x + m.w + j(), y + m.h + j()], [x + j(), y + m.h + j()]]) + ' Z', fill: o.ink ? C.washInk : o.tone ? FILL[fillTone(o.tone)] || C.washAccent : o.warm ? C.washWarm : C.washAccent, 'fill-opacity': o.tone && fillTone(o.tone) ? 0.45 : null, filter: 'url(#wash)' });
          out.push({ node: f, kind: 'fade', fill: true, colourBox: [x, y, m.w, m.h], paint: 'fill' }); break; }
        case 'circle': case 'ellipse': {
          const [cx, cy] = m.at, rx = m.r || m.rx, ry = m.r || m.ry, pts = [];
          const start = random() * Math.PI * 2;
          for (let i = 0; i <= 30; i++) { const a = start + i / 30 * Math.PI * 2 * 1.04, k = 1 + (random() - 0.5) * 0.04 + 0.02 * (i / 30); pts.push([cx + Math.cos(a) * rx * k, cy + Math.sin(a) * ry * k]); }
          if (o.solid) { out.push({ node: el('circle', { cx, cy, r: rx, fill: o.badge && !toneName(o.tone) ? C.accent : colour(o) }), kind: 'fade', paint: 'ink' }); break; }
          if (o.fill) out.push({ node: el('ellipse', { cx: cx + (random() - 0.5) * 2, cy: cy + (random() - 0.5) * 2, rx: rx * 0.98, ry: ry * 0.98, fill: fillOf(o), 'fill-opacity': 0.92, filter: 'url(#wash)' }), kind: 'fade', fill: true, paint: 'fill' });
          const s = strokeNode(pts, o); if (s) out.push(s); break;
        }
        case 'path': {
          const fill = fillOf(o);
          // a freehand path: sampled into points and drawn as one stroke
          const probe = el('path', { d: m.d }); svg.appendChild(probe); let pts = [];
          try { const L = probe.getTotalLength(), n = Math.max(8, Math.min(120, Math.round(L / 6))); for (let i = 0; i <= n; i++) { const p = probe.getPointAtLength(L * i / n); pts.push([p.x, p.y]); } } catch (e) {}
          svg.removeChild(probe);
          if (fill) {
            out.push({ node: el('path', { d: m.d, fill, 'fill-opacity': o.shade != null ? +o.shade : 0.9, filter: 'url(#wash)' }), kind: 'fade', fill: true, colourBox: boxOf(m), paint: 'fill' });
            // its edge in the darker ink of its own tone, so a filled shape looks drawn like the rest ({outline: false} for a bare wash)
            const t = toneName(o.tone) || toneName(o.fill) || (o.fill === 'warm' ? 'butter' : 'sky');
            if (o.outline !== false && pts.length > 1) { const s = strokeNode(pts, Object.assign({}, o, { tone: t }), PEN.line); if (s) out.push(s); }
          } else { const s = pts.length > 1 ? strokeNode(pts, o, o.thin || o.faint ? 1.6 : undefined) : null; if (s) out.push(s); }
          break;
        }
        case 'text': {
          const size = textSize(m), lines = wrapText(m.text, o.wrap, size), b = boxOf(m);
          const t = el('text', { x: m.at[0], y: b[1] + size * 0.95, 'font-size': size, fill: colour(o), 'text-anchor': m.align === 'middle' ? 'middle' : 'start' });
          if (o.size === 'title') { t.setAttribute('font-weight', '700'); t.setAttribute('letter-spacing', '0.2'); }
          if (o.caps) t.setAttribute('letter-spacing', '1.2');
          lines.forEach((l, i) => { const s = el('tspan', { x: m.at[0], dy: i ? size * 1.3 : 0 }); s.textContent = l; t.appendChild(s); });
          if (o.tilt) t.setAttribute('transform', `rotate(${o.tilt} ${b[0] + b[2] / 2} ${b[1] + b[3] / 2})`);
          const halo = !o.onPill && !o.boxLabel;
          if (halo) { t.setAttribute('stroke', C.paper); t.setAttribute('stroke-width', o.size === 'title' ? 5 : 4); t.setAttribute('stroke-linejoin', 'round'); t.setAttribute('paint-order', 'stroke'); }
          out.push({ node: t, kind: 'fade', text: true, halo, box: b, words: lines.join(' ').split(' ').length, paint: o.onPill || o.boxLabel ? null : 'ink' }); break;
        }
        case 'photo': {
          // a photograph taped on: a white border with a soft shadow, a little picture of hills
          // and a sun while Navi looks it up, then the photo itself
          const [x, y] = m.at, w = m.w, h = m.h, g = el('g', { transform: `rotate(${((random() - 0.5) * 3).toFixed(2)} ${x + w / 2} ${y + h / 2})` });
          g.appendChild(el('rect', { x: x + 2, y: y + 3, width: w, height: h, rx: 2, fill: 'rgba(42,38,34,0.16)', filter: 'url(#wash)' }));
          g.appendChild(el('rect', { x, y, width: w, height: h, rx: 2, fill: '#FFFDF8', stroke: 'rgba(42,38,34,0.14)', 'stroke-width': 1 }));
          const ix = x + 6, iy = y + 6, iw = w - 12, ih = h - 12, waiting = el('g', {});
          waiting.appendChild(el('rect', { x: ix, y: iy, width: iw, height: ih, fill: FILL.sand, 'fill-opacity': 0.45 }));
          waiting.appendChild(el('path', { d: `M${ix + iw * 0.12} ${iy + ih * 0.82} L${ix + iw * 0.38} ${iy + ih * 0.45} L${ix + iw * 0.56} ${iy + ih * 0.7} L${ix + iw * 0.68} ${iy + ih * 0.56} L${ix + iw * 0.88} ${iy + ih * 0.82} Z`, fill: 'none', stroke: C.muted, 'stroke-width': 1.6, 'stroke-linejoin': 'round', opacity: 0.55 }));
          waiting.appendChild(el('circle', { cx: ix + iw * 0.72, cy: iy + ih * 0.28, r: Math.min(iw, ih) * 0.08, fill: 'none', stroke: C.muted, 'stroke-width': 1.6, opacity: 0.55 }));
          g.appendChild(waiting);
          const img = el('image', { x: ix, y: iy, width: iw, height: ih, preserveAspectRatio: 'xMidYMid slice' }); img.style.opacity = 0;
          g.appendChild(img);
          out.push({ node: g, kind: 'fade' });
          want('photo', m.query, { img, waiting });
          out.push({ node: el('rect', { x: x + w / 2 - 24, y: y - 7, width: 48, height: 15, fill: C.tape, transform: `rotate(${((random() - 0.5) * 6).toFixed(2)} ${x + w / 2} ${y})` }), kind: 'fade' });
          break;
        }
        case 'crop': {
          // a part of the real screen in a thin frame: "before" as it was drawn, "after" an empty
          // dashed frame saying whose turn it is until Navi sees the step taken and looks again
          const [x, y] = m.at, w = m.w, h = m.h, g = el('g', {}), waiting = el('g', {});
          g.appendChild(el('rect', { x, y, width: w, height: h, rx: 3, fill: '#FFFDF8', stroke: m.after ? INK.mint : 'rgba(42,38,34,0.25)', 'stroke-width': 1.4, 'stroke-dasharray': m.after ? '5 4' : null }));
          if (m.after) { const t = el('text', { x: x + w / 2, y: y + h / 2 + 5, 'text-anchor': 'middle', 'font-size': SIZE.small, fill: C.muted }); t.textContent = 'your turn'; waiting.appendChild(t); }
          else waiting.appendChild(el('rect', { x: x + 1, y: y + 1, width: w - 2, height: h - 2, fill: FILL.sand, 'fill-opacity': 0.35 }));
          g.appendChild(waiting);
          const img = el('image', { x: x + 1, y: y + 1, width: w - 2, height: h - 2, preserveAspectRatio: 'xMidYMid meet' }); img.style.opacity = 0;
          g.appendChild(img);
          out.push({ node: g, kind: 'fade' });
          want('crop', m.key, { img, waiting });
          break;
        }
        case 'molecule': {
          // drawn when it is revealed (and its structure is known): balls and sticks, or bonds by hand
          const g = el('g', {}), item = { node: g, kind: 'molecule', m };
          want('molecule', m.view + ':' + m.name.toLowerCase(), item);
          out.push(item); break;
        }
        default: return out;
      }
      // the pen draws a shape's edge first and its colour washes in after, never a coloured
      // smudge waiting for its outline
      const washes = out.filter(it => it.fill || (it.under && !it.colourMarker));
      return washes.length && out.some(it => it.kind === 'stroke') ? out.filter(it => !washes.includes(it)).concat(washes) : out;
    }
    // ---- things looked up (a photo, a molecule's structure): asked for once, filled in when known
    const wanted = {}, known = {};
    function want(kind, key, slot) {
      const k = kind + '|' + key;
      (wanted[k] = wanted[k] || []).push(slot);
      if (k in known) return;
      if (kind === 'molecule') { const b = builtinMolecule(key); if (b) { known[k] = b; return; } }
      known[k] = undefined;
      if (opts.need) opts.need(kind, key); else known[k] = null;   // nobody to ask: what it would have been, quietly
    }
    // the host's answer: {src, credit} for a photo, {atoms, bonds} for a molecule, or null
    function supply(kind, key, data) {
      const k = kind + '|' + key; known[k] = data || null;
      for (const slot of wanted[k] || []) {
        if (kind === 'photo' || kind === 'crop') showPhoto(slot, data);
        else if (slot.revealed && !slot.drawn) drawMolecule(slot, known[k], 1.2);
      }
    }
    // to an opacity: the end state is the element's own style, animated towards, so a view that
    // isn't on screen (where animations wait) still ends up right
    function fadeTo(n, to, ms) {
      const from = getComputedStyle(n).opacity; n.style.opacity = to;
      let a = null; try { a = n.animate([{ opacity: from }, { opacity: to }], { duration: ms, easing: 'ease-out' }); } catch (e) {}
      setTimeout(() => { if (a) a.cancel(); }, ms + 40);
    }
    function showPhoto(slot, data) {
      if (!data || !data.src) return;
      slot.img.setAttribute('href', data.src);
      fadeTo(slot.img, 1, 700); fadeTo(slot.waiting, 0, 700);
    }
    // a molecule by hand: bonds as pen strokes (two or three for a double or triple bond), the
    // atoms that aren't carbon written in their colour; a small one shows every atom
    const ATOM = { C: ['ink', 0.42], H: [null, 0.27], O: ['coral', 0.42], N: ['blue', 0.43], S: ['sun', 0.55], P: ['orange', 0.5], F: ['green', 0.38],
      Cl: ['green', 0.5], Br: ['brown', 0.55], I: ['violet', 0.6], Na: ['violet', 0.6], K: ['violet', 0.65], Ca: ['grey', 0.6], Mg: ['grey', 0.58], Fe: ['orange', 0.6], Si: ['sand', 0.55], B: ['peach', 0.45] };
    const atomInk = e => e === 'C' || e === 'H' ? C.ink : INK[(ATOM[e] || ['sand'])[0]] || INK.sand;
    function drawMolecule(item, data, dur) {
      const g = item.node, m = item.m; item.drawn = true;
      while (g.firstChild) g.removeChild(g.firstChild);
      if (!data || !data.atoms || !data.atoms.length) {
        const t = el('text', { x: m.at[0] + m.w / 2, y: m.at[1] + m.h / 2, 'text-anchor': 'middle', 'font-size': SIZE.small, fill: C.muted }); t.textContent = '(' + m.name + ')';
        g.appendChild(t); g.style.opacity = 1; return;
      }
      if (m.view === '3d') return spin(item, data, dur);
      const A = data.atoms.map(a => ({ e: String(a[0]), x: +a[1], y: -(+a[2]), hs: 0 })), B = (data.bonds || []).map(b => [b[0] | 0, b[1] | 0, b[2] | 0 || 1]);
      const heavy = A.filter(a => a.e !== 'H').length, explicit = heavy <= 3;
      const nb = A.map(() => []); for (const [i, j] of B) { if (A[i] && A[j]) { nb[i].push(j); nb[j].push(i); } }
      // skeletal: carbons are corners, hydrogens on them go unsaid, the rest are counted into their atom ("OH")
      A.forEach((a, i) => { a.show = explicit || a.e !== 'H' || !nb[i].some(j => A[j].e === 'C');
        a.label = explicit || (a.e !== 'C' && a.e !== 'H') || (a.e === 'C' && !nb[i].some(j => A[j].e !== 'H')); });
      if (!explicit) A.forEach((a, i) => { if (a.e === 'H' && a.show && nb[i].length) { const h = A[nb[i][0]]; if (h.e !== 'C') { a.show = false; h.hs++; } } });
      const vis = A.filter(a => a.show); if (!vis.length) return;
      const xs = vis.map(a => a.x), ys = vis.map(a => a.y), sx = Math.max(...xs) - Math.min(...xs) || 1, sy = Math.max(...ys) - Math.min(...ys) || 1;
      const k = Math.min((m.w - 24) / sx, (m.h - 24) / sy, 40), ox = m.at[0] + m.w / 2 - (Math.min(...xs) + sx / 2) * k, oy = m.at[1] + m.h / 2 - (Math.min(...ys) + sy / 2) * k;
      const at = a => [ox + a.x * k, oy + a.y * k], parts = [];
      for (const [i, j, order] of B) {
        const a = A[i], b = A[j]; if (!a || !b || !a.show || !b.show) continue;
        let p = at(a), q = at(b); const L = Math.hypot(q[0] - p[0], q[1] - p[1]) || 1, ux = (q[0] - p[0]) / L, uy = (q[1] - p[1]) / L;
        const cut = Math.min(7.5, L * 0.26); if (a.label) p = [p[0] + ux * cut, p[1] + uy * cut]; if (b.label) q = [q[0] - ux * cut, q[1] - uy * cut];
        const offs = order >= 3 ? [-3.4, 0, 3.4] : order === 2 ? [-2.4, 2.4] : [0];
        for (const d of offs) { const s = strokeNode(hand([[p[0] - uy * d, p[1] + ux * d], [q[0] - uy * d, q[1] + ux * d]], false, 0.25), {}, 1.9); if (s) parts.push(s); }
      }
      for (const a of A) {
        if (!a.show || !a.label) continue;
        const [x, y] = at(a), t = el('text', { x, y: y + 5.5, 'text-anchor': 'middle', 'font-size': 16, fill: atomInk(a.e), stroke: C.paper, 'stroke-width': 3, 'paint-order': 'stroke' });
        t.textContent = a.e + (a.hs ? 'H' : '');
        if (a.hs > 1) { const sub = el('tspan', { 'font-size': 11, dy: 4 }); sub.textContent = String(a.hs); t.appendChild(sub); }
        parts.push({ node: t, kind: 'fade', words: 1 });
      }
      g.style.opacity = 1;
      const step = Math.max(0.03, dur * 0.85 / Math.max(1, parts.length));
      parts.forEach((it, i) => { g.appendChild(it.node); it.node.style.opacity = 0; setTimeout(() => reveal(it, Math.max(0.12, step * 1.6)), i * step * 1000); });
    }
    // balls and sticks that turn: projected each frame, the nearer drawn over the farther; one slow
    // turn, then still; a click turns it again
    function spin(item, data, dur) {
      const g = item.node, m = item.m, cx = m.at[0] + m.w / 2, cy = m.at[1] + m.h / 2;
      const A = data.atoms.map(a => [String(a[0]), +a[1], +a[2], +(a[3] || 0)]), B = (data.bonds || []).map(b => [b[0] | 0, b[1] | 0, b[2] | 0 || 1]);
      const c = [0, 1, 2].map(i => A.reduce((s, a) => s + a[i + 1], 0) / A.length);
      A.forEach(a => { a[1] -= c[0]; a[2] -= c[1]; a[3] -= c[2]; });
      // fitted so the farthest atom's ball, at its widest turn, stays inside the box
      const R = Math.max(0.5, ...A.map(a => Math.hypot(a[1], a[2], a[3]) + (ATOM[a[0]] || [0, 0.5])[1])), k = (Math.min(m.w, m.h) / 2 - 3) / (R * 1.12), D = R * 4 + 4;
      const balls = A.map(a => { const [tone, r] = ATOM[a[0]] || ['sand', 0.5], n = el('g', {}), rr = r * k * 0.95;
        n.appendChild(el('circle', { r: rr, fill: a[0] === 'H' ? '#FFFDF8' : a[0] === 'C' ? '#5B534B' : INK[tone] || INK.sand, stroke: C.ink, 'stroke-width': 1.3 }));
        n.appendChild(el('circle', { cx: -rr * 0.32, cy: -rr * 0.34, r: rr * 0.3, fill: '#fff', 'fill-opacity': a[0] === 'H' ? 0 : 0.35 }));
        return n; });
      const sticks = B.map(b => { const n = el('g', {}); for (let i = 0; i < Math.min(3, b[2]); i++) n.appendChild(el('line', { stroke: C.ink, 'stroke-width': 2.4, 'stroke-linecap': 'round' })); return n; });
      // turned round (yaw) and tipped towards you (pitch); dragging does both, by hand
      let yaw = 0.5, pitch = 0.38, raf = 0;
      function frame() {
        const cs = Math.cos(yaw), sn = Math.sin(yaw), ct = Math.cos(pitch), st = Math.sin(pitch);
        const P = A.map(a => { const x = a[1] * cs + a[3] * sn, z0 = -a[1] * sn + a[3] * cs, y = a[2] * ct - z0 * st, z = a[2] * st + z0 * ct, f = D / (D - z); return [cx + x * k * f, cy - y * k * f, z, f]; });
        const order = [];
        balls.forEach((n, i) => { n.setAttribute('transform', `translate(${P[i][0].toFixed(1)} ${P[i][1].toFixed(1)}) scale(${P[i][3].toFixed(3)})`); order.push([P[i][2], n]); });
        sticks.forEach((n, i) => { const [a, b] = B[i], p = P[a], q = P[b]; if (!p || !q) return; const L = Math.hypot(q[0] - p[0], q[1] - p[1]) || 1, nx = -(q[1] - p[1]) / L, ny = (q[0] - p[0]) / L;
          const ls = [...n.childNodes], off = ls.length === 1 ? [0] : ls.length === 2 ? [-2.6, 2.6] : [-3.6, 0, 3.6];
          ls.forEach((l, j) => { l.setAttribute('x1', (p[0] + nx * off[j]).toFixed(1)); l.setAttribute('y1', (p[1] + ny * off[j]).toFixed(1)); l.setAttribute('x2', (q[0] + nx * off[j]).toFixed(1)); l.setAttribute('y2', (q[1] + ny * off[j]).toFixed(1)); });
          order.push([Math.min(p[2], q[2]) - 0.05, n]); });   // behind both its atoms: a stick goes into its balls
        order.sort((a, b) => a[0] - b[0]).forEach(([, n]) => g.appendChild(n));
      }
      function go() {
        cancelAnimationFrame(raf); const from = yaw, start = performance.now(), T = 9000;
        const tick = now => { const u = Math.min(1, (now - start) / T), e = u < 0.5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2; yaw = from + e * Math.PI * 2; frame(); if (u < 1) raf = requestAnimationFrame(tick); };
        raf = requestAnimationFrame(tick);
      }
      // the whole box takes the pointer, not just the balls: drag to turn it, let go and it coasts
      // to a stop; a click with no drag gives the one slow turn again
      g.appendChild(el('rect', { x: m.at[0], y: m.at[1], width: m.w, height: m.h, fill: 'transparent' }));
      g.setAttribute('data-grab', '');
      g.style.cursor = 'grab';
      let held = null;
      g.addEventListener('pointerdown', e => {
        if (e.button !== 0) return;
        cancelAnimationFrame(raf); held = { x: e.clientX, y: e.clientY, moved: 0, vx: 0, vy: 0, t: performance.now() };
        try { g.setPointerCapture(e.pointerId); } catch (err) {}
        g.style.cursor = 'grabbing'; e.preventDefault();
      });
      g.addEventListener('pointermove', e => {
        if (!held) return;
        const dx = e.clientX - held.x, dy = e.clientY - held.y, now = performance.now(), dt = Math.max(8, now - held.t);
        held.x = e.clientX; held.y = e.clientY; held.t = now; held.moved += Math.abs(dx) + Math.abs(dy);
        yaw += dx * 0.012; pitch = Math.max(-1.45, Math.min(1.45, pitch + dy * 0.012));
        held.vx = dx * 0.012 / dt; held.vy = dy * 0.012 / dt;
        frame();
      });
      const release = () => {
        if (!held) return;
        const h = held; held = null; g.style.cursor = 'grab';
        if (h.moved < 4) { go(); return; }
        let vx = h.vx, vy = h.vy, last = performance.now();
        const coast = now => { const dt = now - last; last = now; yaw += vx * dt; pitch = Math.max(-1.45, Math.min(1.45, pitch + vy * dt));
          vx *= Math.pow(0.994, dt); vy *= Math.pow(0.994, dt); frame(); if (Math.abs(vx) + Math.abs(vy) > 0.00005) raf = requestAnimationFrame(coast); };
        raf = requestAnimationFrame(coast);
      };
      g.addEventListener('pointerup', release); g.addEventListener('pointercancel', release);
      frame();
      g.style.opacity = 0; fadeTo(g, 1, Math.max(200, dur * 600));
      if (typeof requestAnimationFrame !== 'undefined') setTimeout(go, 20);
    }
    // ---- edits: the pen runs backwards to erase, a part glides when moved, colours wash across
    // a style property to a new value: set, then animated towards from what it showed (as fadeTo)
    function animateTo(n, prop, to, ms) {
      const from = getComputedStyle(n)[prop]; n.style[prop] = to;
      let a = null; try { a = n.animate([{ [prop]: from }, { [prop]: to }], { duration: ms, easing: 'cubic-bezier(.4,.1,.3,1)' }); } catch (e) {}
      setTimeout(() => { if (a) a.cancel(); }, ms + 40);
    }
    // a new tone: lines and words take its ink, fills its light shade. accent inks the lines and
    // words in Navi's blue and leaves the fill, whose colour still means what it meant.
    function recolour(it, tone, ms) {
      const accent = tone === 'accent', t = accent ? null : toneName(tone), ink = t ? INK[t] : C.accent, fill = t ? FILL[t] : null;
      if (!it.paint || (accent && it.paint === 'fill')) return;
      const n = it.kind === 'stroke' ? it.node.firstChild : it.node;
      if (it.kind === 'stroke' && it.dash) animateTo(n, 'stroke', ink, ms); else animateTo(n, 'fill', it.paint === 'fill' ? fill : ink, ms);
    }
    function edit(item, dur) {
      const ms = Math.max(120, dur * 1000), m = item.m;
      for (const it of item.targets) {
        const wrap = it.wrap; if (!wrap) continue;
        if (m.op === 'erase') {
          if (it.kind === 'stroke' && !it.dash && !m.swap) {
            const f = it.node.firstChild, mp = it.pen, L = it.len + 20;
            if (f && it.maskId) f.setAttribute('mask', `url(#${it.maskId})`);
            mp.style.transition = ''; mp.style.strokeDasharray = L; mp.style.strokeDashoffset = 0;
            animateTo(mp, 'strokeDashoffset', String(L), ms);
          } else fadeTo(wrap, 0, m.swap ? Math.min(ms, 250) : ms);
          setTimeout(() => { if (wrap.parentNode) wrap.parentNode.removeChild(wrap); }, (m.swap ? Math.min(ms, 250) : ms) + 80);
        } else if (m.op === 'move') {
          it.dx = (it.dx || 0) + m.dx; it.dy = (it.dy || 0) + m.dy;
          animateTo(wrap, 'transform', `translate(${it.dx}px, ${it.dy}px)`, ms);
        } else if (m.op === 'mute') fadeTo(wrap, 0.4, ms);
        else if (m.op === 'recolor') recolour(it, m.tone, ms);
      }
    }
    // natural time for the pen, in seconds, once the node is in the document
    function natural(item) {
      if (item.kind === 'stroke') return item.quick ? 0.12 : Math.min(1.0, 0.16 + item.len / 380);
      if (item.kind === 'molecule') return 1.4;
      if (item.grid) return 0.2;
      return item.words ? Math.min(0.8, 0.2 + item.words * 0.06) : 0.3;
    }
    // draw it on: the pen along its path (the mask's stroke), fills and words fading in. The end
    // state is the element's own style, so a view that isn't on screen still ends up drawn.
    function reveal(item, dur) {
      const n = item.node, ms = Math.max(40, dur * 1000);
      if (item.kind === 'molecule') {
        item.revealed = true;
        const k = 'molecule|' + item.m.view + ':' + item.m.name.toLowerCase();
        if (known[k] !== undefined) drawMolecule(item, known[k], dur);
        else { n.style.opacity = 1; const t = el('text', { x: item.m.at[0] + item.m.w / 2, y: item.m.at[1] + item.m.h / 2, 'text-anchor': 'middle', 'font-size': SIZE.small, fill: C.muted }); t.textContent = '…'; n.appendChild(t); }
        return;
      }
      if (item.kind === 'stroke') {
        const mp = item.pen, L = item.len + 20;
        n.style.opacity = 1;
        mp.style.strokeDasharray = L; mp.style.strokeDashoffset = L;
        setTimeout(() => { mp.style.transition = `stroke-dashoffset ${ms}ms cubic-bezier(.4,.1,.3,1)`; mp.style.strokeDashoffset = 0; }, 16);
        // once drawn, the mask comes off: nothing left to reveal, and a frozen view shows it whole
        setTimeout(() => { mp.style.transition = ''; mp.style.strokeDasharray = ''; mp.style.strokeDashoffset = ''; const f = n.firstChild; if (f && f.getAttribute('mask')) f.removeAttribute('mask'); }, ms + 60);
      } else {
        n.style.opacity = 1;
        let a = null;
        try { a = n.animate([{ opacity: 0 }, { opacity: 1 }], { duration: ms, easing: 'ease-out' }); } catch (e) {}
        setTimeout(() => { if (a) a.cancel(); }, ms + 40);
      }
    }
    // grids first, then regions (under everything they group), then the drawing in order
    let under = svg.querySelector('g[data-under]');
    if (!under) { under = el('g', { 'data-under': '1' }); svg.insertBefore(under, defs.nextSibling); }
    let fills = svg.querySelector('g[data-fills]');
    if (!fills) { fills = el('g', { 'data-fills': '1' }); svg.insertBefore(fills, under.nextSibling); }
    // Words sit above every line, each with a thin halo of paper, so a line drawn later passes
    // behind them instead of through them. Where colour lies behind words (a fill, a region, a
    // highlight) the halo goes, or it would cut a pale ring out of the colour.
    let words = svg.querySelector('g[data-words]');
    if (!words) { words = el('g', { 'data-words': '1' }); svg.appendChild(words); }
    const haloed = [], coloured = [];
    // the colour a fill shows on the paper, for a halo over it (a region's light tint mixed with the paper)
    const shown = (c, a) => { if (!/^#[0-9a-f]{6}$/i.test(c || '')) return C.paper; const h = v => parseInt(v, 16), p = C.paper;
      const mix = i => Math.round(h(c.slice(i, i + 2)) * a + h(p.slice(i, i + 2)) * (1 - a)).toString(16).padStart(2, '0'); return '#' + mix(1) + mix(3) + mix(5); };
    const touches = (a, b) => a && b && a[0] < b[0] + b[2] && b[0] < a[0] + a[2] && a[1] < b[1] + b[3] && b[1] < a[1] + a[3];
    // words mostly on a colour (half their area or more); words that only brush it keep the paper
    const on = (words, c) => { if (!touches(words, c)) return false; const x = Math.max(words[0], c[0]), y = Math.max(words[1], c[1]), r = Math.min(words[0] + words[2], c[0] + c[2]), t = Math.min(words[1] + words[3], c[1] + c[3]); return (r - x) * (t - y) >= 0.5 * words[2] * words[3]; };
    function place(item) {
      item.node.style.opacity = 0;
      // each node in a group of its own, which an edit moves, fades or takes away
      const wrap = el('g', { 'data-part': item.part || '' }); wrap.appendChild(item.node); item.wrap = wrap;
      if (item.grid) svg.insertBefore(wrap, under);
      else if (item.under) under.appendChild(wrap);
      else if (item.fill) fills.appendChild(wrap);
      else if (item.text) words.appendChild(wrap);
      else svg.insertBefore(wrap, words);
      // a halo over colour takes that colour, so it hides a line without cutting a pale ring
      if (item.colourBox) { const c = { box: item.colourBox, colour: shown(item.node.getAttribute('fill'), item.under && !item.colourMarker ? 0.38 : 0.9) }; coloured.push(c);
        for (const h of haloed) if (on(h.box, c.box)) h.node.setAttribute('stroke', c.colour); }
      if (item.halo) { const under = coloured.filter(c => on(item.box, c.box)).pop(); if (under) item.node.setAttribute('stroke', under.colour); haloed.push({ node: item.node, box: item.box }); }
    }
    return { nodes, natural, reveal, place, edit, supply, colours: C };
  }

  // ================================================================ pacing to the words
  // A say's marks start as its words start being read and spread across the reading time, so
  // the last mark ends with the words. Bounds: up to 2x slower to fill a long sentence, down
  // to 0.35x faster for a short one, and a sentence with more drawing than time rushes so its
  // marks still end with its words. A part's own strokes stay together: spare time stretches
  // the gaps between parts (up to a cap) and the rest is a pause at the end.
  const PACE = { slow: 2, fast: 0.35, lead: 0.08, tail: 0.12, maxGap: 1.2 };
  function schedule(items, reading) {
    const groups = []; let g = null;
    for (const it of items) { if (!g || g.part !== it.part) { g = { part: it.part, items: [], dur: 0 }; groups.push(g); } g.items.push(it); g.dur += it.nat; }
    const avail = Math.max(0.2, reading - PACE.lead - PACE.tail), A = groups.reduce((s, x) => s + x.dur, 0) || 0.1;
    let p = avail / A; const rush = p < PACE.fast; p = Math.max(PACE.fast * 0.6, Math.min(PACE.slow, p));
    if (rush) p = Math.max(0.2, avail / A);
    const spare = Math.max(0, avail - A * p), gap = groups.length > 1 ? Math.min(PACE.maxGap, spare / (groups.length - 1)) : 0;
    let t = PACE.lead;
    for (const grp of groups) { for (const it of grp.items) { it.t = t; it.dur = it.nat * p; t += it.dur; } t += gap; }
    return items;
  }

  // ================================================================ a session: pieces in, drawing out
  function hashSeed(s) { let h = 2166136261; for (const c of String(s || 'navi')) h = Math.imul(h ^ c.charCodeAt(0), 16777619); return h >>> 0; }
  function session(host) {
    host = host || {};
    const width = +host.width || W;
    const runner = Runner({ inline: !!host.inline, budget: host.budget, width });
    let svg = host.svg || null, pen = null, layout = Layout(width), program = '', seen = 0, errorsSeen = 0, seed = hashSeed(host.title), title = host.title || '';
    let timers = [], pending = [], parts = [], last = { error: null }, byPart = {}, sources = [], plans = [], edits = 0, footer = null;
    const lookups = {};   // what the host has supplied, kept so a reset sheet needn't ask again
    function newPen() {
      if (!svg) return null;
      return Pen(svg, seed, host.colours, { width, weight: host.weight,
        need: host.onLookup ? (kind, key) => { if (lookups[kind + '|' + key] !== undefined) { const d = lookups[kind + '|' + key]; setTimeout(() => pen && pen.supply(kind, key, d), 0); } else host.onLookup(kind, key); } : null });
    }
    function clearTimers() { timers.forEach(clearTimeout); timers = []; }
    function footHeight() { return sources.length ? 10 + wrapText(sources.join(' · '), width - 28, SIZE.small).length * SIZE.small * 1.3 : 0; }
    function height() { return Math.max(60, Math.ceil(layout.bottom() + 18 + footHeight())); }
    // where things came from, in a quiet line at the foot of the sheet
    function drawFooter() {
      if (!svg || typeof document === 'undefined') return;
      if (footer && footer.parentNode) footer.parentNode.removeChild(footer);
      footer = null; if (!sources.length) return;
      const lines = wrapText(sources.join(' · '), width - 28, SIZE.small), y = layout.bottom() + 22;
      footer = document.createElementNS(SVG, 'text');
      footer.setAttribute('x', 14); footer.setAttribute('y', y + SIZE.small); footer.setAttribute('font-size', SIZE.small - 1); footer.setAttribute('fill', (pen && pen.colours.muted) || '#6F675C');
      lines.forEach((l, i) => { const t = document.createElementNS(SVG, 'tspan'); t.setAttribute('x', 14); if (i) t.setAttribute('dy', SIZE.small * 1.3); t.textContent = l; footer.appendChild(t); });
      footer.setAttribute('data-footer', '1'); svg.appendChild(footer);
    }
    function tell() { drawFooter(); if (host.onHeight) host.onHeight(height()); }
    // marks into items on the sheet, laid out and scheduled across `reading` seconds
    function draw(fresh, reading) {
      const groups = []; let g = null;
      for (const m of fresh) {
        if (m.do === 'say' || m.do === 'pause') continue;
        if (m.do === 'plan') { plans.push(m.text); continue; }
        if (m.do === 'source') { if (m.text && !sources.includes(m.text)) sources.push(m.text); continue; }
        if (!g || g.part !== m.part || !m.part || m.do === 'edit') { g = { part: m.part, marks: [] }; groups.push(g); } g.marks.push(m);
      }
      const items = [];
      for (const grp of groups) {
        const first = grp.marks[0];
        if (first.do === 'edit') {
          // an edit takes hold of what its parts drew so far; what they draw later is new
          for (const m of grp.marks) {
            const targets = (m.ids || []).flatMap(id => byPart[id] || []);
            if (m.op === 'erase') (m.ids || []).forEach(id => { delete byPart[id]; layout.forget(id); });
            if (m.op === 'move') (m.ids || []).forEach(id => layout.shiftPart(id, m.dx, m.dy));
            items.push({ kind: 'edit', m, targets, part: 'edit' + (++edits), nat: m.swap ? 0.2 : 0.6 });
          }
          continue;
        }
        if (first.do === 'screen') { items.push({ kind: 'screen', marks: grp.marks, part: grp.part, nat: 0.6 }); continue; }
        layout.add(grp.marks);
        if (!pen) pen = newPen();
        for (const m of grp.marks) for (const it of (pen ? pen.nodes(m) : [])) {
          it.part = grp.part || ('m' + items.length); pen.place(it); it.nat = pen.natural(it); items.push(it);
          (byPart[it.part] = byPart[it.part] || []).push(it);
        }
      }
      if (pen || items.some(it => it.kind === 'screen')) {
        schedule(items, reading || 1);
        for (const it of items) { const id = setTimeout(() => { pending = pending.filter(x => x !== it); play(it, it.dur); }, Math.max(0, it.t * 1000)); timers.push(id); pending.push(it); }
      }
      return items;
    }
    function play(it, dur) {
      if (it.kind === 'screen') { if (host.onScreen) host.onScreen(it.marks.map(m => ({ kind: m.kind, box: m.box, text: m.text, screen: m.screen, o: m.o })), dur); return; }
      if (!pen) return;
      if (it.kind === 'edit') pen.edit(it, dur); else pen.reveal(it, dur);
    }
    // A mark whose numbers aren't numbers, or are far off any sheet, is left out: the pen would
    // try to draw a line to infinity and hang the note, and the sandbox's budget doesn't reach the pen.
    const fin = v => typeof v === 'number' && isFinite(v) && Math.abs(v) < 20000;
    function sane(m) {
      if (m.at && !(fin(m.at[0]) && fin(m.at[1]))) return false;
      if (m.pts && !(Array.isArray(m.pts) && m.pts.every(p => Array.isArray(p) && fin(p[0]) && fin(p[1])))) return false;
      for (const k of ['w', 'h', 'r', 'rx', 'ry']) if (k in m && !(fin(m[k]) && Math.abs(m[k]) < 5000)) return false;
      if (m.box && !m.box.every(fin)) return false;
      if (m.d != null && (String(m.d).match(/-?\d*\.?\d+(?:e[-+]?\d+)?|NaN|Infinity/gi) || []).some(n => !fin(+n))) return false;
      return true;
    }
    async function piece(code, reading) {
      // a statement that doesn't parse is left out; the rest of the piece still draws
      let add = String(code || ''), dropped = 0;
      if (!compiles(prepare(program ? program + '\n' + add : add))) {
        const all = statements(add), kept = all.filter(st => compiles(prepare(st)));
        dropped = all.length - kept.length; add = kept.join('\n');
      }
      program = program ? (add ? program + '\n' + add : program) : add;
      const r = await runner.run(prepare(program), seed);
      const errs = (r.errors || []).slice(errorsSeen); errorsSeen = (r.errors || []).length;
      if (r.timeout) { last.error = r.error; host.onError && host.onError(r.error); return { marks: 0, error: r.error, report: layout.report, items: [] }; }
      const all = r.marks.slice(seen); seen = r.marks.length; parts = r.parts || parts;
      const fresh = all.filter(sane), odd = all.length - fresh.length;
      const error = r.error || (dropped ? `left out ${dropped} statement${dropped > 1 ? 's' : ''} that didn't parse` : null) || errs[0]
        || (odd ? `left out ${odd} mark${odd > 1 ? 's' : ''} with a number that isn't one, or far off the sheet` : null) || null;
      last.error = error;
      const items = draw(fresh, reading);
      tell();
      if (error) host.onError && host.onError(error);
      return { marks: fresh.filter(m => m.do !== 'say' && m.do !== 'plan' && m.do !== 'pause' && m.do !== 'source').length, error, report: layout.report, items, plan: plans.slice() };
    }
    // marks for the screen layer: what screen.ring(…) and the rest asked for, in the screenshot's
    // pixels, turned into this sheet's points (`k` points a pixel) and drawn across `reading`
    let batch = 0;
    // `avoid`: the note's own frame on this layer, [x, y, w, h]: Claude can't see the note in its
    // screenshot, so words put where it sits step off it, left of it if there's room, else below,
    // and an arrow from words that moved moves with them.
    function screen(intents, reading, k, avoid) {
      k = +k || 1; batch++;
      const marks = [], api = makeApi(m => marks.push(m), seed + batch, width), moved = [];
      const near = (b, x, y, m) => x > b[0] - m && x < b[0] + b[2] + m && y > b[1] - m && y < b[1] + b[3] + m;
      function clear(kind, x, y, text, o) {
        if (!avoid) return [x, y];
        const probe = makeApi(() => {}, 1, width), b = (kind === 'label' ? probe.box(x, y, text, o) : probe.sticky(x, y, text, o)).box;
        const [ax, ay, aw, ah] = avoid, m = 12;
        if (!(b[0] < ax + aw + m && ax - m < b[0] + b[2] && b[1] < ay + ah + m && ay - m < b[1] + b[3])) return [x, y];
        const to = ax - m - b[2] >= 8 ? [ax - m - b[2], y] : [x, ay + ah + m];
        moved.push({ b, dx: to[0] - x, dy: to[1] - y });
        return to;
      }
      for (const s of intents || []) {
        const [x, y, w, h] = (s.box || [0, 0, 0, 0]).map(v => v * k), o = s.o || {}, tone = o.tone || (s.kind === 'highlight' ? 'sun' : 'coral');
        try {
          if (s.kind === 'ring') api.ellipse(x + w / 2, y + h / 2, w / 2 + 10, h / 2 + 8, { tone });
          else if (s.kind === 'frame') api.rect(x - 4, y - 4, w + 8, h + 8, { tone });
          else if (s.kind === 'highlight') api.highlight([x, y, w, h], tone);
          else if (s.kind === 'underline') api.line([x, y + 3], [x + w, y + 3], { tone });
          else if (s.kind === 'arrow') {
            let from = [x, y];
            const went = moved.find(v => near(v.b, x, y, 30));
            if (went) from = [x + went.dx, y + went.dy];
            else if (avoid && near(avoid, x, y, 0)) from = [avoid[0] - 12, y];
            api.arrow(from, [x + w, y + h], { tone });
          }
          else if (s.kind === 'label') { const o2 = { fill: 'paper', tone, size: 'small', packed: true }; api.box(...clear('label', x, y, s.text || '', o2), s.text || '', o2); }
          else if (s.kind === 'sticky') { const o2 = { tone: o.tone }; api.sticky(...clear('sticky', x, y, s.text || '', o2), s.text || '', o2); }
        } catch (e) {}
      }
      marks.forEach(m => { m.part = 'b' + batch + '-' + (m.part || 'm'); });
      draw(marks, reading || 1);
      tell();
      return marks;   // as drawn on the layer, for checks
    }
    return {
      piece, screen,
      // the host's answer to onLookup(kind, key): {src, credit} for a photo, {atoms, bonds} for a molecule, or null
      supply(kind, key, data) {
        lookups[kind + '|' + key] = data || null;
        if (kind === 'photo' && data && data.credit && !sources.includes(data.credit)) { sources.push(data.credit); tell(); }
        if (pen) pen.supply(kind, key, data || null);
      },
      // they've moved on: everything still waiting draws quickly, in order
      finishNow() { clearTimers(); let t = 0; for (const it of pending) { const item = it; setTimeout(() => play(item, 0.15), t); t += 40; } pending = []; },
      reset(newTitle) { clearTimers(); pending = []; program = ''; seen = 0; errorsSeen = 0; parts = []; byPart = {}; sources = []; plans = []; footer = null; layout = Layout(width); title = newTitle || ''; seed = hashSeed(title); if (svg) { while (svg.firstChild) svg.removeChild(svg.firstChild); } pen = newPen(); tell(); },
      // the parts on the note, one short line each, for the next turn to refer to and edit
      state() { return parts.map(p => `${p.name ? p.name + ' (' + p.id + ')' : p.id} ${p.kind}${p.text ? ' "' + p.text.slice(0, 30) + '"' : ''} at ${Math.round(p.box[0])},${Math.round(p.box[1])} ${Math.round(p.box[2])}×${Math.round(p.box[3])}${p.tone ? ', ' + p.tone : ''}${p.done ? ', done' : ''}`); },
      get plans() { return plans.slice(); }, get sources() { return sources.slice(); },
      get report() { return layout.report; }, get error() { return last.error; }, height, stop() { runner.stop(); clearTimers(); },
    };
  }

  // ================================================================ self-tests (no page needed except for the pen)
  async function selfTest() {
    const out = [], check = (name, ok, detail) => out.push({ name, ok: !!ok, detail: detail || '' });
    const run = async code => { const s = session({ inline: true }); const r = await s.piece(code, 2); return { s, r }; };
    { const { s, r } = await run('say("Hi")\nconst a = box(20, 20, "The sky is")\nconst b = box(200, 20, "blue", {accent: true})\narrow(a.right, b.left)');
      check('two boxes and an arrow make marks and parts', r.marks === 5 && s.state().length === 2 && !r.error, JSON.stringify(s.state())); }
    { const { s, r } = await run('row(10, 10, ["one", "two", "three", "four", "five"], {arrows: true})');
      check('a row of five fits on the sheet', !r.error && r.report.overlaps === 0 && r.report.clamped === 0 && s.height() > 30, JSON.stringify(r.report)); }
    { const { r } = await run('box(20, 20, "first")\nbox(30, 24, "second")');
      check('a box on a box is nudged apart', r.report.moved >= 1 && r.report.overlaps === 0, JSON.stringify(r.report)); }
    { const { r } = await run('rect(20, 20, 200, 60)\ntext(30, 26, "inside")');
      check('words inside a plain box are not an overlap', r.report.overlaps === 0 && r.report.moved === 0, JSON.stringify(r.report)); }
    { const { r } = await run('text(20, 20, "one line here")\ntext(24, 22, "another line")');
      check('a text on a text is nudged down', r.report.moved === 1, JSON.stringify(r.report)); }
    { const { r } = await run('box(340, 20, "off the right edge")');
      check('a box past the edge is brought back onto the sheet', r.report.clamped === 1, JSON.stringify(r.report)); }
    { const { r } = await run('const a = box(20, 20, "part")\ncallout(a, "a note about it")');
      check('a callout sits clear of its part', r.report.overlaps === 0 && r.marks === 4, JSON.stringify(r.report)); }
    { const { s, r } = await run('box(20, 20, "ok")\nthis is not javascript');
      check('a syntax error keeps the statements around it', !!r.error && s.state().length === 1, r.error); }
    { const { r } = await run('box(20, 20, "a")\nlabel([999, 20], "x")\n');
      check('a label past the edge is clamped, not lost', r.report.clamped === 1 && r.marks === 3); }
    { const { s, r } = await run('heading("How a model answers", "one small task, enormous practice")\ngrid("dots")\nconst k = legend(14, 70, [["accent", "learned"], ["muted", "a guess"]])\npill([14, 100], "the answer")');
      check('a heading, a grid, a legend and a pill compose without a clash', !r.error && r.report.overlaps === 0 && s.state().length === 3, JSON.stringify(r.report) + ' ' + r.error); }
    { const items = [{ part: 'p1', nat: 0.5 }, { part: 'p1', nat: 0.5 }, { part: 'p2', nat: 0.5 }];
      schedule(items, 4); const end = items[2].t + items[2].dur;
      check('a long sentence stretches the drawing, parts kept together, within bounds', items[1].t - items[0].t === items[0].dur && end <= 4 - PACE.tail + 0.01 && items[0].dur <= 1.0, JSON.stringify(items)); }
    { const items = [{ part: 'p1', nat: 1 }, { part: 'p2', nat: 1 }, { part: 'p3', nat: 1 }];
      schedule(items, 0.8); const end = items[2].t + items[2].dur;
      check('a short sentence rushes so its marks end with its words', end <= 0.8 + 0.05, JSON.stringify(items)); }
    { const { s, r } = await run('const g = region(14, 80, 200, 140, "outside", {tone: "sky"})\nconst a = box(30, 116, "inside it", {fill: "mint"})\nnum([30, 116], 1)\nhighlight(a, "sun")');
      check('a region holds a box, a badge and a highlight without a clash', !r.error && r.report.overlaps === 0 && r.report.moved === 0 && s.state().length === 3, JSON.stringify(r.report) + ' ' + r.error); }
    { const names = Object.keys(TONE).concat(['yellow', 'purple', 'gray', 'cyan']);
      check('every tone and its common other names resolve to an ink and a fill', names.every(n => toneName(n) && INK[toneName(n)] && FILL[toneName(n)]) && toneName('#ff0000') === null); }
    { const { r } = await run('const a = box(20, 90, "one")\nconst b = box(200, 160, "two")\narrow(a.right, b.left)\narrow(a.bottom, b.top, {straight: true})');
      const rs = await (async () => { const marks = [], api = makeApi(m => marks.push(m), 1); new Function('api', 'with (api) {const a = box(20, 90, "one"); const b = box(200, 160, "two"); arrow(a.right, b.left); arrow(a.bottom, b.top, {straight: true})}')(api); return marks.filter(m => m.do === 'arrow'); })();
      check('an arrow between misaligned sides turns square corners; {straight} keeps it straight', !r.error && rs[0].pts.length === 4 && rs[0].pts[1][1] === rs[0].pts[0][1] && rs[1].pts.length === 2, JSON.stringify(rs.map(x => x.pts))); }
    { const { r } = await run('line([20, 100], [300, 100])\npill([60, 92], "balance")\nconst a = box(20, 150, "a box")\nnote(30, 160, "words dropped on the box")');
      check('a pill on a line moves whole, and loose words come off a box', !r.error && r.report.notes.some(n => /pill clear/.test(n)) && r.report.notes.some(n => /off a box/.test(n)), JSON.stringify(r.report)); }
    { const marks = [], api = makeApi(m => marks.push(m), 1);
      new Function('api', 'with (api) { note(20, 200, "one line of words here and a second line of words after it", {width: 200}); highlight([20, 200, 200, 25], "sun"); const g = region(200, 80, 150, 100, "server", {tone: "sky"}); box(260, 110, "a long label") }')(api);
      const hl = marks.filter(m => m.o && m.o.marker), bx = marks.find(m => m.do === 'rect' && !m.o.marker && !m.o.region);
      check('a rectangle highlight over a note takes its covered line; a box begun in a region stays inside it', hl.length === 1 && hl[0].h < 20 && bx.at[0] + bx.w <= 342 && bx.at[0] < 260, JSON.stringify({ hl: hl.map(m => [m.at, m.w, m.h]), bx: [bx.at, bx.w] })); }
    { const w = measure('your text', 17);
      check('words are measured at Patrick Hand\'s real width', w > 50 && w < 60, String(w)); }
    { const { s: ss, r } = await run('sticky(20, 90, "a sticky here")\nconst n = note(30, 120, "a note dropped onto the sticky", {width: 200})\nhighlight(n, "sun")');
      const nt = r.items.filter(i => i.text).pop(), hl = r.items.filter(i => i.colourMarker).pop();
      check('a note moved off a sticky takes its highlight with it', !r.error && r.report.notes.some(x => /off a box/.test(x)) && (!nt || !hl || Math.abs(nt.box[1] - (+hl.colourBox[1]) ) < 12), JSON.stringify(r.report)); }
    { const { r } = await run('const a = box(20, 90, "A102", {width: 90})\nnum(a.centre, 2)\nconst b = box(200, 90, "next")\nnum([200, 90], 1)');
      check('a badge on a box\'s words moves to its corner; one already on the corner stays', !r.error && r.report.notes.filter(n => /corner/.test(n)).length === 1, JSON.stringify(r.report)); }
    // ---- planning, follow-ups and edits
    { const { s, r } = await run('plan("one box, then an arrow")\nsay("x")\nbox(20, 90, "a")');
      check('plan() draws nothing and is kept for the trace', !r.error && r.marks === 2 && s.plans[0] === 'one box, then an arrow', JSON.stringify(r)); }
    { const s = session({ inline: true }); await s.piece('const pump = box(20, 90, "pump")', 1); const r = await s.piece('const pump = box(20, 200, "second pump")\nrecolor(pump, "coral")', 1);
      check('a name given again in a later piece is a new part, and the old one loses the name', !r.error && s.state().some(l => /^pump \(p2\) .*coral/.test(l)) && s.state().some(l => /^p1 box "pump"/.test(l)), JSON.stringify(s.state()) + r.error); }
    { const s = session({ inline: true }); const r = await s.piece('box(20, 90, "one")\nthis is not javascript\nbox(20, 160, "two")', 1); const r2 = await s.piece('box(20, 230, "three")', 1);
      check('a statement that doesn\'t parse is left out; the rest of its piece and later pieces still draw', /didn't parse/.test(r.error) && s.state().length === 3 && !r2.error, JSON.stringify(s.state())); }
    { const { s, r } = await run('box(20, 90, "one")\narrow(nothing.right, [10, 10])\nbox(20, 160, "two")');
      check('a statement that fails is reported and the ones after it still draw', /nothing/.test(r.error) && s.state().length === 2, r.error); }
    { const s = session({ inline: true });
      await s.piece('const a = box(20, 90, "tokens", {fill: "sky"})\nconst b = box(200, 90, "model")\nconst r = row(20, 200, ["x", "y"], {arrows: true})', 1);
      const r = await s.piece('move("model", 0, 40)\nrecolor("p1", "mint")\nrelabel(a, "words")\nerase(r)', 1);
      const st = s.state();
      check('edits find parts by name, id or words: move, recolor, relabel (same id and name), erase (a row with its boxes)',
        !r.error && st.length === 2 && st.some(l => /^a \(p1\) box "words" .*mint/.test(l)) && st.some(l => /^b \(p2\) box "model" at 200,130/.test(l)), JSON.stringify(st) + r.error); }
    { const { r } = await run('erase("nothing here")');
      check('an edit of a part that isn\'t there says so', /no part/.test(r.error), r.error); }
    { const paper = typeof document !== 'undefined' ? document.createElementNS(SVG, 'svg') : null;
      const asked = [], s = session({ inline: true, svg: paper, onLookup: (k, q) => asked.push(k + ':' + q) });
      await s.piece('photo(20, 90, 160, 110, "heat pump")\nphoto(200, 90, 140, 110, "heat pump")\nmolecule(20, 240, "water")\nmolecule(200, 240, "caffeine", {view: "3d"})', 1);
      s.supply('photo', 'heat pump', { src: 'data:,', credit: 'Photo: someone, CC BY 4.0' });
      check('a photo is asked for once per query, a known molecule not at all; a credit joins the sources',
        (!paper || asked.join(',') === 'photo:heat pump,molecule:3d:caffeine') && s.sources.includes('Photo: someone, CC BY 4.0'), asked.join(',') + ' ' + s.sources.join(',')); }
    check('the known molecules come flat for 2D and in 3D, by name or formula', builtinMolecule('2d:H2O').atoms.length === 3 && builtinMolecule('3d:methane').atoms[1][3] !== 0 && builtinMolecule('2d:methane').atoms[1][3] === 0 && builtinMolecule('2d:caffeine') === null);
    { const { s, r } = await run('solid("cube", 20, 90, 70)\nsolid("cylinder", 120, 90, 60)\nsolid("cone", 200, 90, 60)\nsolid("sphere", 280, 90, 60)\nsolid("pyramid", 20, 220, 60, {label: "a pyramid"})');
      check('the five solids each make one part', !r.error && s.state().filter(l => / solid /.test(l)).length === 5, JSON.stringify(s.state()) + r.error); }
    { const shown = [], s = session({ inline: true, onScreen: (m, d) => shown.push(m) });
      const r = await s.piece('say("Here.")\nscreen.ring(100, 200, 80, 30)\nscreen.label(300, 200, "this one", {screen: 2})\nbox(20, 90, "on the note")', 0.3); s.finishNow();
      await new Promise(res => setTimeout(res, 200));
      check('screen marks go to the screen, not the sheet, with their screen and pixels', !r.error && s.state().length === 1 && shown.length === 2 && shown[1][0].screen === 2 && shown[0][0].box[0] === 100, JSON.stringify(shown)); }
    { const { s, r } = await run('compare(14, 90, "Cat", ["purrs", "climbs trees"], "Dog", ["barks", "fetches the paper", "digs"])');
      const st = s.state();
      check('compare makes two columns of boxes, apart, under their titles', !r.error && r.report.overlaps === 0 && st.filter(l => / box /.test(l)).length === 5 && st.some(l => /at 14,1\d\d/.test(l) && /purrs/.test(l)), JSON.stringify(st) + JSON.stringify(r.report) + r.error); }
    { const { s, r } = await run('const todo = list(20, 90, ["Open the file", "Pick a format", "Save it"])\ntick("Pick a format")\ntick(todo)');
      const st = s.state();
      check('a list ticks by words, and a list ticks its next item', !r.error && st.filter(l => /, done$/.test(l)).length === 2 && st.some(l => /"Pick a format".*done/.test(l)) && st.some(l => /"Open the file".*done/.test(l)), JSON.stringify(st) + r.error); }
    { const { s, r } = await run('const g = graph(20, 80, 300, 160, {x: [0, 10], y: [0, 100], labels: ["price", "sold"], curve: [[1, 90], [5, 50], [9, 15]], mark: {at: [5, 50], label: "here"}})\nlabel(g.at(5, 50), "a point")');
      check('a graph is a part, with a curve, a mark, and its values on the sheet', !r.error && s.state().length === 2 && r.marks >= 7 && /at 169,151/.test(s.state()[1]), JSON.stringify(s.state()) + r.error); }
    { const { s, r } = await run('timeline(14, 140, 330, [["1903", "first flight"], ["1927", "Atlantic"], ["1969", "Moon"], ["2004", "SpaceShipOne"], ["2020", "Crew Dragon"]])');
      check('a crowded timeline puts its words above and below by turns, none on another', !r.error && r.report.overlaps === 0 && s.state().length === 1, JSON.stringify(r.report) + r.error); }
    { const { s, r } = await run('const r = row(20, 90, ["load", "train", "test"])\nbracket(r.boxes[0], r.boxes[1], "the slow part")');
      check('a bracket under a row\'s boxes is a part with its words', !r.error && s.state().some(l => /bracket "the slow part" at 20,1[3-5]\d/.test(l)), JSON.stringify(s.state()) + r.error); }
    { const paper = typeof document !== 'undefined' ? document.createElementNS(SVG, 'svg') : null;
      const asked = [], s = session({ inline: true, svg: paper, onLookup: (k, q) => asked.push(k + ':' + q) });
      const r = await s.piece('before_after(14, 90, [100, 200, 300, 120])', 0.3); s.finishNow();
      await new Promise(res => setTimeout(res, 300));
      check('before_after is one part and asks Navi for both crops of the screen', !r.error && s.state().length === 1 && (!paper || asked.join(',') === 'crop:before:1:100,200,300,120,crop:after:1:100,200,300,120'), asked.join(',') + JSON.stringify(s.state()) + r.error); }
    { const { s, r } = await run('graph(20, 80, 200, Infinity)\nbox(20, 300, "after it")');
      check('a mark with a size that isn\'t a number is left out, says so, and the rest still draws', /left out \d+ marks?/.test(r.error || '') && s.state().some(l => /"after it"/.test(l)), r.error + JSON.stringify(s.state())); }
    { const { s, r } = await run('list(20, 90, "just this one")\nrow(20, 200, "alone")');
      check('a list or a row given one string is a list of one', !r.error && s.state().some(l => /item "just this one"/.test(l)) && s.state().some(l => /box "alone"/.test(l)), JSON.stringify(s.state()) + r.error); }
    { const { s, r } = await run('const b = box(20, 90, "pump")\ncallout(b, "this is the part that does all of the squeezing, and it is the only part that needs electricity")');
      const c = s.state().find(l => / callout /.test(l)), m = c && c.match(/ (\d+)×(\d+)/);
      check('a long callout wraps within the sheet', !r.error && m && +m[1] <= 220 && +m[2] > 30, c + r.error); }
    { const { s, r } = await run('const l = list(20, 90, ["one", "two"])\ntick(l)\ntick(l)\ntick(l)');
      check('ticking a list that is all done says so', /every item is done/.test(r.error || '') && s.state().filter(l => /done$/.test(l)).length === 2, r.error); }
    { const { s, r } = await run('const l = list(20, 90, ["one", "two"])\nerase(l)\nconst c = compare(20, 200, "A", ["x"], "B", ["y"])\nrecolor(c, "mint")');
      const st = s.state();
      check('erasing a list takes its items; recolouring a compare takes its boxes', !r.error && !st.some(l => / item /.test(l)) && st.filter(l => /box .*mint/.test(l)).length === 2, JSON.stringify(st) + r.error); }
    if (typeof document !== 'undefined' && typeof PointerEvent !== 'undefined') {
      const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); document.body.appendChild(svg);
      const s = session({ inline: true, svg }); await s.piece('molecule(40, 40, "ethanol", {view: "3d", width: 200, height: 150})', 0.2); s.finishNow();
      await new Promise(res => setTimeout(res, 600));
      const g = svg.querySelector('[data-grab]'), ball = g && [...g.children].find(n => n.getAttribute('transform')), before = ball && ball.getAttribute('transform');
      if (g) { const at = (type, x) => g.dispatchEvent(new PointerEvent(type, { bubbles: true, clientX: x, clientY: 100, button: 0, pointerId: 1 }));
        at('pointerdown', 100); at('pointermove', 130); at('pointermove', 160); at('pointerup', 160); }
      const after = ball && ball.getAttribute('transform');
      check('a 3D molecule turns when dragged', !!g && !!before && before !== after, String(before) + ' → ' + String(after));
      s.stop(); svg.remove();
    }
    { const s = session({ inline: true, width: 1440 }); const r = await s.piece('box(1200, 90, "far right")', 1);
      check('a wider sheet (the screen layer) keeps a box where it was put', r.report.clamped === 0 && /at 1200,/.test(s.state()[0]), JSON.stringify(s.state())); }
    { const s = session({ inline: true, width: 1440 });
      const marks = s.screen([{ kind: 'sticky', box: [1250, 100, 0, 0], text: 'Control Centre: Wi-Fi, sound' }, { kind: 'arrow', box: [1330, 90, -40, -60] }, { kind: 'label', box: [200, 300, 0, 0], text: 'clear' }], 0.1, 1, [1100, 30, 320, 400]);
      const sticky = marks.find(m => m.do === 'rect' && m.o && m.o.fill === 'sticky'), arrow = marks.find(m => m.do === 'arrow'), label = marks.find(m => m.do === 'rect' && m.o && m.o.fill === 'paper');
      const from = arrow && (arrow.from || arrow.pts && arrow.pts[0] || arrow.at);
      check('screen words step off the note, an arrow from them goes along, words elsewhere stay',
        sticky && sticky.at[0] + sticky.w <= 1100 - 12 && sticky.at[1] === 100 && from && from[0] < 1100 && label && label.at[0] === 200, JSON.stringify(marks.map(m => [m.do, m.at, m.w, m.from, m.pts && m.pts[0]]))); }
    check('statements are cut where a line ends with nothing left open',
      statements('say("a, b")\nconst a = box(1, 2, "x",\n  {fill: "sky"})\nfor (const i of range(2)) {\n  box(i * 40, 9, "b")\n}\nif (1) {}\nelse {}').length === 4);
    if (typeof Worker !== 'undefined') {
      const s = session({ budget: 300 }); const r = await s.piece('for (;;) {}', 1);
      check('a program that never ends is stopped within its budget', !!r.error && /too long/.test(r.error), r.error); s.stop();
    }
    return out;
  }

  // A program's layout without drawing it, piece by piece ("// ---" lines between pieces): its
  // parts and what the layout had to do. A corpus of real programs keeps these as goldens,
  // so a change to the layout shows up as a diff.
  async function layoutOf(program) {
    const s = session({ inline: true }), report = { overlaps: 0, moved: 0, clamped: 0, notes: [] }, errors = [];
    for (const code of String(program).split(/\n\/\/ ---[^\n]*\n/)) {
      const r = await s.piece(code, 1);
      if (r.report) { report.overlaps += r.report.overlaps || 0; report.moved += r.report.moved || 0; report.clamped += r.report.clamped || 0; report.notes.push(...(r.report.notes || [])); }
      if (r.error) errors.push(r.error);
    }
    s.stop();
    return JSON.stringify({ parts: s.state(), report, errors }, null, 1);
  }

  global.Sketch = { session, selfTest, layoutOf, makeApi, Layout, schedule, statements, prepare, builtinMolecule, W, version: '0.7', TONE, INK, FILL };
})(typeof self !== 'undefined' ? self : this);
