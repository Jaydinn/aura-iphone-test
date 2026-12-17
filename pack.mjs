// Turns GitHub's build into the one for this phone: newest screens and engine, your taste, your computer's address.
// node pack.mjs <Aura-unsigned.ipa> <out.ipa>       The result is personal. It stays on this computer and the phone.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { tailscaleAddress } from '../lib/phone.js';
const here = import.meta.dirname, [ipa, out] = process.argv.slice(2).map(p => path.resolve(p));
const seed = path.join(here, 'seed.local.db'), config = path.join(here, 'config.local.json');
execFileSync(process.execPath, ['--no-warnings', path.join(here, 'seed.mjs'), path.join(here, '../data/aura.db'), seed], { stdio: 'inherit' });
const ip = tailscaleAddress();
fs.writeFileSync(config, JSON.stringify({ computer: ip ? [`${ip}:4747`] : [] }));
const py = `
import sys, zipfile, pathlib
src, out, here = sys.argv[1:4]; here = pathlib.Path(here); root = "Payload/Aura.app/"
new = {root + "brain.js": here / "brain.js", root + "seed.db": here / "seed.local.db", root + "config.json": here / "config.local.json"}
for f in (here / "web").iterdir(): new[root + "web/" + f.name] = f
with zipfile.ZipFile(src) as a, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as b:
    assert root + "Aura" in a.namelist(), "this isn't Aura"
    for i in a.infolist():
        if i.filename not in new and not (i.filename.startswith(root + "web/") and not i.is_dir()): b.writestr(i, a.read(i))
    for name, f in new.items():
        i = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0)); i.external_attr = 0o100644 << 16; i.create_system = 3
        b.writestr(i, f.read_bytes(), zipfile.ZIP_DEFLATED)
`;
execFileSync('python', ['-I', '-c', py, ipa, out, here], { stdio: 'inherit' });
console.log(`${out}: ${Math.round(fs.statSync(out).size / 1024)} KB, syncs with ${ip ? 'this computer over Tailscale' : 'nothing yet (Tailscale is not connected)'}`);
