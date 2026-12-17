// The phone's starting point: a copy of this computer's taste, ready to sync. node seed.mjs <aura.db> <out.db>
import { pathToFileURL } from 'node:url';
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
const [from, to] = process.argv.slice(2);
fs.rmSync(to, { force: true });
new DatabaseSync(from, { readOnly: true }).exec(`VACUUM INTO '${to.replaceAll("'", "''")}'`);
const { openDb, Store } = await import(pathToFileURL(path.join(import.meta.dirname, '../lib/db.js')));
const db = openDb(to), store = new Store(db);
// The computer's own id becomes "the other side"; the phone picks its own the first time it logs something.
const pc = store.setting('sync:device');
db.exec("DELETE FROM settings WHERE key LIKE 'sync:%' OR key LIKE 'playlist:%' OR key='phone'; DELETE FROM issues; UPDATE tracks SET yt=NULL, yt_bad=NULL, preview=NULL;");
if (pc) store.setSetting('sync:peer', pc);
const file = path.join(import.meta.dirname, 'apple-matches.local.json');
const put = db.prepare('INSERT OR REPLACE INTO apple(track_id,store_id,at) VALUES(?,?,?)');
const found = fs.existsSync(file) ? Object.entries(JSON.parse(fs.readFileSync(file, 'utf8'))) : [];
db.exec('BEGIN'); for (const [id, m] of found) put.run(+id, m.id || 0, Date.now()); db.exec('COMMIT');
db.exec('PRAGMA wal_checkpoint(TRUNCATE); PRAGMA journal_mode=DELETE; VACUUM;'); db.close();
console.log(`${to}: ${Math.round(fs.statSync(to).size / 1024)} KB, ${found.filter(([, m]) => m.id).length} songs already found in Apple Music, computer ${pc ? 'known' : 'not known yet'}`);
