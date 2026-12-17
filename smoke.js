// Run inside the simulator's page: can the real app fill a mode, start it, and follow the player?
const W = (ms) => new Promise(r => setTimeout(r, ms)), $ = (s) => document.querySelector(s), T = () => $('#p-title').textContent;
const j = async (p) => (await fetch(p)).json();
const out = { classes: document.documentElement.className, safeTop: getComputedStyle(document.documentElement).getPropertyValue('--safe-t') };
for (let i = 0; i < 40; i++) { await W(1000); const s = await j('/api/state'); out.pool = s.modes.map(m => m.id + ' ' + m.poolSize).join(', '); if (s.modes.find(m => m.id === 'workout').poolSize > 40) break; }
$('#modes [data-mode=workout]').click();
for (let i = 0; i < 40; i++) { await W(1000); if (!document.body.classList.contains('is-loading')) break; }
out.first = T(); out.notice = $('#p-notice').textContent; out.time = $('#t-now').textContent;
await W(14000); out.second = T();
$('#c-next').click(); await W(9000); out.third = T();
const c = await fetch('/api/preview/' + (await j('/native/state')).item.id); out.preview = c.status + ' ' + (await c.arrayBuffer()).byteLength;
out.colors = getComputedStyle(document.documentElement).getPropertyValue('--c1');
localStorage.setItem('t', '1'); out.stored = localStorage.getItem('t');
out.taught = (await j('/api/state')).modes.find(m => m.id === 'workout').learned;
out.measured = (await j('/api/analyze/next?n=1&priority=' + (await j('/native/state')).item.id)).ids;
return JSON.stringify(out);
