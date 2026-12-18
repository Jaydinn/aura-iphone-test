// Aura's engine, running inside the iPhone app. The app calls __call() for the screens and __player() for Apple Music.
import './shims.js';
import { openDb, Store } from '../../lib/db.js';
import { Engine } from '../../lib/engine.js';
import { deezer } from '../../lib/deezer.js';
import { createApi } from '../../lib/api.js';
import { createSync } from '../../lib/sync.js';
import { findApple } from '../../lib/apple.js';
import { createConductor, matchedId, saveMatch } from '../../lib/conductor.js';

const store = new Store(openDb(__dbFile));
const engine = new Engine({ store, source: deezer, log: (...a) => console.log(...a) });
engine.ensureDefaults();

// Explicit only: if Apple Music just has the clean edit, it doesn't count. Songs you're waiting on go out sooner.
const find = async (t, urgent = false) => { const h = await findApple(t, { gap: urgent ? 1200 : 3000 }); return h && !h.clean ? h.id : null; };

const api = createApi({ store, engine, onChange: (op) => sync.log(op),
  playable: async (t) => {
    let id = matchedId(store, t.id);
    if (id === undefined) {
      try { id = await find(t, true); saveMatch(store, t.id, id); }
      catch (e) { store.issue('Apple Music', e.message); return { ids: [], error: e.message }; }
    }
    return { ids: id ? [String(id)] : [] };
  } });
const sync = createSync({ store, engine, api });

// The lock screen's moving cover: tell the player about each song as it comes on (the phone draws the video itself).
// Off unless you turn it on: it costs a few seconds of processor work per song, and iOS may not show it with Apple Music playing.
const lockArt = () => store.setting('lockart') === 'on';
// The next few go too, so their videos are ready by the time they come on (made while Aura is open if possible).
const artSent = [];
function art(st) {
  if (!lockArt()) return;
  for (const it of [st.item, ...(st.queue || []).slice(0, 3)]) {
    if (!it || artSent.includes(it.id)) continue;
    const sid = matchedId(store, it.id);
    if (!sid) continue;
    artSent.push(it.id);
    if (artSent.length > 12) artSent.shift();
    const audio = store.track(it.id)?.audio || {};
    __play(JSON.stringify({ cmd: 'art', ids: [String(sid)], title: it.title, artist: it.artist, cover: it.cover_xl || it.cover,
      bpm: audio.bpm || 0, energy: audio.energy ?? 0.5 }));
  }
}
__play(JSON.stringify({ cmd: 'lockart', on: lockArt() }));
const emit = (x) => { if (x?.type === 'state') art(x); __ui(JSON.stringify(x)); };
const conductor = createConductor({ api: { call: (m, p, q, b) => route(m, p, q, b) }, store, find, send: (c) => __play(JSON.stringify(c)), show: emit });

// The queue, minus songs Apple Music doesn't have. The first few are ones it can play right away, so Next never waits;
// songs still to be looked up come just after, and the conductor looks them up in the meantime.
async function queue(path, q) {
  const n = +q.get('n') || 12;
  q.set('n', n + 12);
  const r = await api.call('GET', path, q);
  if (r.code !== 200) return r;
  let items = r.body.items.filter(t => matchedId(store, t.id) !== null);
  const soon = items.filter(t => matchedId(store, t.id)).slice(0, 3);
  items = [...soon, ...items.filter(t => !soon.includes(t))];
  return { code: 200, body: { ...r.body, items: items.slice(0, n) } };
}

// ---- sync with the computer ----
const pcs = () => { let c = []; try { c = JSON.parse(store.setting('sync:address') || '[]'); } catch {} return c.length ? c : (g.__config?.computer || []); };
const g = globalThis;
let syncing = null, syncError = null;
const post = async (body) => {
  let last;
  for (const host of pcs()) {
    try {
      const r = await fetch(`http://${host}/api/sync`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body), signal: AbortSignal.timeout(6000) });
      const j = await r.json().catch(() => ({}));
      if (r.status === 404) throw new Error('Aura on your computer is an older version. Close it there and start it again.');
      if (!r.ok) throw new Error(j.error || `Your computer answered ${r.status}`);
      return j;
    } catch (e) { last = e; }
  }
  throw last || new Error('No computer set up to sync with');
};
const syncNow = () => syncing ||= sync.run(post).then(r => { syncError = null; if (r.received) { engine.models.clear(); emit({ type: 'synced' }); } return r; })
  .catch(e => { syncError = e.message; throw e; }).finally(() => { syncing = null; });
const syncState = () => ({ at: +store.setting('sync:at') || 0, waiting: sync.pending(), error: syncError, busy: !!syncing, computers: pcs() });

// ---- everything the screens can ask for ----
async function route(method, path, query = new URLSearchParams(), body = {}) {
  if (method === 'GET' && /^\/api\/modes\/[^/]+\/queue$/.test(path)) return queue(path, query);
  if (path === '/api/phone') return { code: 403, body: { error: 'Change this at the computer' } };
  if (!path.startsWith('/native/')) return api.call(method, path, query, body);
  const ok = (b = { ok: true }) => ({ code: 200, body: b });
  switch (path) {
    case '/native/ui': conductor.ui(body); return ok();
    case '/native/load': conductor.load(body.id, body.item); return ok();
    case '/native/command': conductor.command(body.cmd, body.arg); return ok();
    case '/native/state': return ok(conductor.state());
    case '/native/preview': return ok({ url: await api.freshPreview(+query.get('id')) });
    case '/native/lockart':
      if (method === 'POST') { store.setSetting('lockart', body.on ? 'on' : 'off'); __play(JSON.stringify({ cmd: 'lockart', on: !!body.on })); }
      return ok({ on: lockArt() });
    case '/native/sync':
      if (method === 'POST') { if (Array.isArray(body.computers)) store.setSetting('sync:address', JSON.stringify(body.computers)); try { await syncNow(); } catch {} }
      return ok(syncState());
  }
  return { code: 404, body: { error: 'Not found' } };
}
g.__call = (id, method, path, body) => {
  const [p, q] = path.split('?');
  route(method, decodeURIComponent(p), new URLSearchParams(q || ''), body ? JSON.parse(body) : {})
    .catch(e => { console.error(method, p, e); return { code: e.code && e.code < 600 ? e.code : 500, body: { error: e.message } }; })
    .then(r => __reply(id, r.code, JSON.stringify(r.body)));
};
g.__player = (json) => conductor.player(JSON.parse(json));

// ---- quiet work while Aura is open ----
let open = true, busy = false, lastWarm = 0;
g.__active = (on) => { open = on; if (on) syncNow().catch(() => {}); };
setInterval(async () => {
  if (!open || busy) return;
  busy = true;
  try { await engine.backgroundTick(); } catch (e) { console.warn('background', e.message); }
  busy = false;
}, 2000);
// Know where the likely next songs are before you tap a mode.
async function warm() {
  for (const m of store.modes()) {
    for (const t of engine.queue(m.id, { n: 10 })) {
      if (!open) return;
      while (conductor.hungry()) await new Promise(r => setTimeout(r, 1000));
      if (matchedId(store, t.id) === undefined) saveMatch(store, t.id, await find(t));
    }
  }
}
setInterval(() => { if (open && Date.now() - lastWarm > 10 * 60e3) { lastWarm = Date.now(); warm().catch(e => store.issue('Apple Music', e.message)); } }, 5000);
setInterval(() => { if (sync.pending()) syncNow().catch(() => {}); }, 5 * 60e3);
(async () => { for (const m of store.modes()) await engine.refill(m.id); })().catch(e => console.warn('refill', e.message));
