// Confere TODAS as chamadas RPC/tabelas do Flutter (inventário) contra o esquema local construído das migrations.
import pg from 'pg'; import fs from 'fs'; import path from 'path';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const root = 'C:/Users/heitor.pereira/Documents/Heitor/InvTech/lib';
const arquivos = [];
(function walk(d) { for (const f of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, f.name); f.isDirectory() ? walk(p) : p.endsWith('.dart') && arquivos.push(p); } })(root);
const procs = (await c.query(`select p.proname, p.proargnames, p.proargmodes::text modos, p.pronargdefaults, p.pronargs, p.proargmodes from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public'`)).rows;
const porNome = {}; for (const p of procs) (porNome[p.proname] ??= []).push(p);
let problemas = 0, checadas = 0;
for (const f of arquivos) {
  const src = fs.readFileSync(f, 'utf8');
  if (!/_rpc\(|\.rpc\(/.test(src)) continue;
  // _rpc('nome', {...}) / _rpc('nome') / client.rpc('nome', params: {...})
  const re = /(?:_rpc|\.rpc)\(\s*'([a-z_0-9]+)'\s*(?:,\s*(?:params:\s*)?(?:_p\(\s*)?\{([\s\S]*?)\}\s*\)?)?\s*\)/g;
  let m;
  while ((m = re.exec(src))) {
    const nome = m[1]; checadas++;
    const cand = porNome[nome];
    if (!cand) { console.log(`✘ ${path.basename(f)}: RPC inexistente no esquema: ${nome}`); problemas++; continue; }
    const usados = m[2] ? [...m[2].matchAll(/'(p_[a-z_0-9]+)'\s*:/g)].map(x => x[1]) : [];
    const ok = cand.some(p => {
      const modos = p.modos ? p.modos.replace(/[{}]/g, '').split(',') : null;
      const args = (p.proargnames ?? []).filter((_, i) => !modos || modos[i] === 'i' || modos[i] === 'v');
      const obrig = args.slice(0, p.pronargs - p.pronargdefaults);
      return usados.every(u => args.includes(u)) && obrig.every(o => usados.includes(o));
    });
    if (!ok) { console.log(`✘ ${path.basename(f)}: ${nome}(${usados}) não casa com ${JSON.stringify(cand.map(p => p.proargnames))} (obrigatórios: ${cand.map(p => (p.proargnames ?? []).slice(0, p.pronargs - p.pronargdefaults))})`); problemas++; }
  }
}
// tabelas lidas direto
const tabelas = new Set();
for (const f of arquivos) for (const m of fs.readFileSync(f, 'utf8').matchAll(/\.from\('([a-z_0-9]+)'\)/g)) if (/inventario/.test(m[1])) tabelas.add(m[1]);
for (const t of tabelas) {
  const r = await c.query(`select 1 from information_schema.tables where table_schema='public' and table_name=$1`, [t]);
  if (!r.rowCount) { console.log(`✘ tabela inexistente: ${t}`); problemas++; } else checadas++;
}
console.log(`${checadas} contratos conferidos; ${problemas} problema(s)`);
await c.end(); process.exit(problemas ? 1 : 0);
