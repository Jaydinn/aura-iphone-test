// Runs the packed iPhone app on the computer for checking: the real brain.js and web/, with stand-ins for what the
// phone provides. Apple Music is pretend and silent, with the late and repeated reports a real iPhone sends.
// node harness.mjs <folder with aura.db> [port] [seconds per song]
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { DatabaseSync } from 'node:sqlite';
const here = import.meta.dirname, [dir, port = 5230, len = 0] = process.argv.slice(2);
let db, web = [], asks = new Map(), seq = 0;
const log = [], wrap = (f) => { try { return JSON.stringify({ rows: f() || [] }); } catch (e) { return JSON.stringify({ error: e.message }); } };
const toWeb = (s) => web.forEach(r => r.write('data: ' + s + '\n\n'));

const A = { ids: [], at: 0, pos: 0, t: Date.now(), playing: false, dur: () => +len || 200 };
const here_ = () => A.pos + (A.playing ? (Date.now() - A.t) / 1000 : 0);
const tell = (pos = here_()) => brain.__player(JSON.stringify({ id: A.ids[A.at] || '', pos, dur: A.dur(), state: A.playing ? 'playing' : 'paused' }));
const jump = (to) => { const old = here_(); A.at = to; A.pos = 0; A.t = Date.now(); tell(old); for (let i = 0; i < 4; i++) tell(); };
const music = { log, skip: () => A.at + 1 < A.ids.length && jump(A.at + 1), back: () => A.at && jump(A.at - 1), state: () => ({ ids: A.ids, at: A.at, pos: here_(), playing: A.playing }) };
setInterval(() => { if (!A.playing) return; if (here_() >= A.dur()) { if (A.at + 1 < A.ids.length) jump(A.at + 1); else { A.pos = A.dur(); A.playing = false; tell(); } } else tell(); }, 1000);
function play(json) {
  const c = JSON.parse(json); log.push(c);
  if (c.cmd === 'set') setTimeout(() => { A.ids = c.ids; A.at = 0; A.pos = 0; A.t = Date.now(); A.playing = false; tell(); A.playing = true; tell(); }, 400);
  if (c.cmd === 'next') { if (A.ids[A.at + 1] === c.ids[0]) { A.playing = true; jump(A.at + 1); } else play(JSON.stringify({ ...c, cmd: 'set' })); }
  if (c.cmd === 'upcoming') setTimeout(() => { A.ids = [...A.ids.slice(0, A.at + 1), ...c.ids]; }, 150);
  if (c.cmd === 'play') { A.t = Date.now(); A.playing = true; tell(); }
  if (c.cmd === 'pause') { A.pos = here_(); A.playing = false; tell(); }
  if (c.cmd === 'seek') { A.pos = c.to; A.t = Date.now(); tell(); }
}
const brain = vm.createContext({
  __dbFile: path.join(dir, 'aura.db'), __country: 'CA', __config: { computer: process.env.AURA_PC ? [process.env.AURA_PC] : [] },
  __log: (s) => console.log('[brain]', s.slice(0, 300)), __timer: (id, ms) => setTimeout(() => brain.__fire(id), ms),
  __dbOpen: (f) => wrap(() => { db = new DatabaseSync(f); }), __dbExec: (s) => wrap(() => db.exec(s)), __dbQuery: (s, a) => wrap(() => db.prepare(s).all(...JSON.parse(a))),
  __fetch: async (id, url, o) => { const { method, headers, body, timeout } = JSON.parse(o); try { const r = await fetch(url, { method, headers, body, signal: AbortSignal.timeout(timeout * 1000) }); brain.__fetched(id, r.status, await r.text(), null); } catch (e) { brain.__fetched(id, 0, '', e.message); } },
  __reply: (id, code, body) => { asks.get(id)?.(code, body); asks.delete(id); }, __ui: toWeb, __play: play,
});
vm.runInContext(fs.readFileSync(path.join(here, 'brain.js'), 'utf8'), brain);
brain.__active(true);
const ask = (m, p, b) => new Promise(r => { const id = ++seq; asks.set(id, (code, body) => r({ status: code, body })); brain.__call(id, m, p, b); });

const bridge = `<script>window.webkit={messageHandlers:{aura:{postMessage:async m=>(await fetch('/@ask',{method:'POST',body:JSON.stringify(m)})).json()}}};
new EventSource('/@events').onmessage=e=>window.auraEvent&&window.auraEvent(JSON.parse(e.data));</script>`;
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png' };
http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://x');
  const relay = async (url) => { if (!url) return res.writeHead(404).end(); const r = await fetch(url); res.writeHead(r.status, { 'content-type': r.headers.get('content-type') }).end(Buffer.from(await r.arrayBuffer())); };
  try {
    if (u.pathname === '/@events') { res.writeHead(200, { 'content-type': 'text/event-stream' }); web.push(res); req.on('close', () => { web = web.filter(x => x !== res); }); return; }
    if (u.pathname === '/@ask') { let s = ''; for await (const c of req) s += c; const m = JSON.parse(s); res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(m.path === '/native/log' ? { status: 200, body: '{"text":"log"}' } : await ask(m.method, m.path, m.body))); return; }
    if (u.pathname.startsWith('/@music/')) { const f = music[u.pathname.slice(8)]; res.writeHead(200).end(JSON.stringify((typeof f === 'function' ? f() : f) ?? null)); return; }
    if (u.pathname === '/@sql') { res.writeHead(200).end(JSON.stringify(db.prepare(u.searchParams.get('q')).all())); return; }
    if (u.pathname.startsWith('/api/preview/')) return relay(JSON.parse((await ask('GET', '/native/preview?id=' + u.pathname.split('/').pop(), null)).body).url);
    if (u.pathname === '/api/img') return relay(u.searchParams.get('u'));
    const f = path.join(here, 'web', u.pathname === '/' ? 'index.html' : u.pathname);
    let b = fs.readFileSync(f); if (f.endsWith('index.html')) b = b.toString().replace('<head>', '<head>' + bridge);
    res.writeHead(200, { 'content-type': TYPES[path.extname(f)] || 'application/octet-stream', 'cache-control': 'no-store' }).end(b);
  } catch (e) { if (!res.headersSent) res.writeHead(500); res.end(e.message); }
}).listen(+port, '127.0.0.1', () => console.log('Aura iPhone harness: http://localhost:' + port));
