// The parts of node:sqlite Aura uses, on the iPhone's own SQLite.
const answer = (s) => { const r = JSON.parse(s); if (r.error) throw new Error('SQLite: ' + r.error); return r.rows; };
const args = (a) => JSON.stringify(a.map(v => v === undefined ? null : v));
export class DatabaseSync {
  constructor(file) { answer(__dbOpen(file)); }
  exec(sql) { answer(__dbExec(sql)); }
  prepare(sql) {
    return {
      run: (...a) => { answer(__dbQuery(sql, args(a))); },
      all: (...a) => answer(__dbQuery(sql, args(a))),
      get: (...a) => answer(__dbQuery(sql, args(a)))[0],
    };
  }
}
