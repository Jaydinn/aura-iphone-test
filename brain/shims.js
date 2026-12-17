// What Aura's engine expects from Node, provided by the iPhone app (App/Brain.swift) instead.
const g = globalThis;
g.global = g;
g.process = { env: { AURA_COUNTRY: g.__country || '' }, platform: 'ios' };
const show = (a) => a.map(x => x instanceof Error ? x.stack || x.message : typeof x === 'string' ? x : JSON.stringify(x)).join(' ');
g.console = { log: (...a) => __log(show(a)), warn: (...a) => __log('warn ' + show(a)), error: (...a) => __log('error ' + show(a)) };

const timers = new Map();
let timerSeq = 0;
g.setTimeout = (f, ms = 0, ...a) => { const id = ++timerSeq; timers.set(id, () => { timers.delete(id); f(...a); }); __timer(id, ms); return id; };
g.setInterval = (f, ms = 0, ...a) => { const id = ++timerSeq; timers.set(id, () => { __timer(id, ms); f(...a); }); __timer(id, ms); return id; };
g.clearTimeout = g.clearInterval = (id) => { timers.delete(id); };
g.__fire = (id) => timers.get(id)?.();

g.performance ??= { now: () => Date.now() };
g.AbortSignal ??= { timeout: (ms) => ({ ms }) };
g.URLSearchParams ??= class URLSearchParams {
  constructor(init = '') {
    const dec = (s) => { try { return decodeURIComponent(s.replace(/\+/g, ' ')); } catch { return s; } };
    this.list = typeof init === 'string' ? init.replace(/^\?/, '').split('&').filter(Boolean).map(p => { const i = p.indexOf('='); return i < 0 ? [dec(p), ''] : [dec(p.slice(0, i)), dec(p.slice(i + 1))]; })
      : (init[Symbol.iterator] ? [...init] : Object.entries(init)).map(([k, v]) => [String(k), String(v)]);
  }
  get(k) { const e = this.list.find(([n]) => n === k); return e ? e[1] : null; }
  set(k, v) { this.list = this.list.filter(([n]) => n !== k); this.list.push([k, String(v)]); }
  has(k) { return this.list.some(([n]) => n === k); }
  [Symbol.iterator]() { return this.list[Symbol.iterator](); }
  toString() { return this.list.map(([k, v]) => encodeURIComponent(k) + '=' + encodeURIComponent(v)).join('&'); }
};

const calls = new Map();
let callSeq = 0;
g.fetch = (url, { method = 'GET', headers = {}, body = null, signal } = {}) => new Promise((resolve, reject) => {
  const id = ++callSeq;
  calls.set(id, { resolve, reject });
  __fetch(id, String(url), JSON.stringify({ method, headers, body, timeout: (signal?.ms || 15000) / 1000 }));
});
g.__fetched = (id, status, text, error) => {
  const c = calls.get(id);
  calls.delete(id);
  if (!c) return;
  if (error) c.reject(new Error(error));
  else c.resolve({ ok: status >= 200 && status < 300, status, text: async () => text, json: async () => JSON.parse(text) });
};
