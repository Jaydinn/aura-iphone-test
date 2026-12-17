// Packs Aura's screens (web/) and engine (brain.js) for the iPhone app. Comments are dropped and no personal data goes in.
import { build } from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';
const here = import.meta.dirname, pub = path.join(here, '../public'), out = path.join(here, 'web');
const opts = { bundle: true, minify: true, legalComments: 'none', target: 'safari16', logLevel: 'warning', charset: 'utf8' };
fs.rmSync(out, { recursive: true, force: true }); fs.mkdirSync(out);

await build({ ...opts, entryPoints: [path.join(here, 'brain/main.js')], outfile: path.join(here, 'brain.js'), format: 'iife',
  alias: { 'node:sqlite': path.join(here, 'brain/sqlite.js'), 'node:fs': path.join(here, 'brain/empty.js'), 'node:path': path.join(here, 'brain/empty.js') } });
await build({ ...opts, entryPoints: [path.join(pub, 'app.js')], outfile: path.join(out, 'app.js'), format: 'esm' });
await build({ ...opts, entryPoints: [path.join(pub, 'features-worker.js')], outfile: path.join(out, 'features-worker.js') });
let html = fs.readFileSync(path.join(pub, 'index.html'), 'utf8');
const yt = /\s*<script src="https:\/\/www\.youtube\.com\/iframe_api" async><\/script>/;
if (!yt.test(html)) throw new Error("index.html changed: YouTube's script isn't where it was");
html = html.replace(yt, '').replace(/<!--[\s\S]*?-->/g, '').replace(/\s*<link rel="manifest"[^>]*>/, '');
fs.writeFileSync(path.join(out, 'index.html'), html);
for (const f of fs.readdirSync(pub)) {
  if (f.endsWith('.css')) await build({ ...opts, bundle: false, entryPoints: [path.join(pub, f)], outfile: path.join(out, f) });
  else if (/\.(svg|png)$/.test(f)) fs.copyFileSync(path.join(pub, f), path.join(out, f));
}
for (const f of [path.join(here, 'brain.js'), ...fs.readdirSync(out).map(f => path.join(out, f))]) {
  if (/\.(js|css|html|svg)$/.test(f) && /jaydin|gmail|100\.\d+\.\d+\.\d+/i.test(fs.readFileSync(f, 'utf8'))) throw new Error('Personal detail in ' + f);
  console.log(path.relative(here, f), Math.ceil(fs.statSync(f).size / 1024) + ' KB');
}
