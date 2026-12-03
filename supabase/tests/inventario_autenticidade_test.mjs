// AUTENTICIDADE DOS DOCUMENTOS OFICIAIS (dossiê canônico + geração no servidor) — PostgreSQL LOCAL ISOLADO.
//
// O QUE É REAL: o código da Edge Function (supabase/functions/inventario-registrar-documento/index.ts + pdf_oficial.ts,
//   só a linha de import do supabase-js é redirecionada ao shim); as migrations/RPCs SQL; o PostgreSQL local; os
//   geradores Flutter (usados aqui apenas para fabricar os arquivos FALSOS do atacante).
// O QUE É SIMULADO: PostgREST (RPC = SQL com SET LOCAL ROLE + claims), JWT, Storage (memória + tabela storage.objects de
//   fixture) e o runtime Deno. Storage/Edge/JWT/limites de CPU reais NÃO foram exercitados.
//
// Convenções: PASS = o sistema se comportou como exigido. `[LIMITE]` = limite REMANESCENTE comprovado e declarado
// (PASS = o limite existe como descrito; NÃO é um controle). Fases: tudo|preparar|verificar (fixtures em INVTEC_AUTENTICIDADE_DIR).
import pg from 'pg';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { execFileSync } from 'node:child_process';
import { prepararAssinatura, gerarPar, inserirChave, mensagem as mensagemIndep, assinarHex, ZEROS, textoSha } from './inventario_assinatura_helper.mjs';

const aqui = path.dirname(fileURLToPath(import.meta.url));
const BASE = process.env.INVTEC_SUPABASE_DIR ?? path.join(aqui, '..');
const REPO = path.join(BASE, '..');
const DIR = process.env.INVTEC_AUTENTICIDADE_DIR ?? path.join(os.tmpdir(), 'invtec_autenticidade');
const FASE = process.argv[2] ?? 'tudo';
const SHIM = path.join(aqui, 'inventario_autenticidade_shim.mjs');
fs.mkdirSync(DIR, { recursive: true });

const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
const U = (n) => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a9'), GESTOR = U('b9'), GESTOR2 = U('f9'), OPER = U('d9'), CONS = U('c9'), SEMVIEW = U('e9');
const uid = () => crypto.randomUUID();
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); if (process.env.AUT_VERBOSE) console.error(`${cond ? 'PASS' : 'FAIL'}  ${n.slice(0, 90)}${cond ? '' : '  -> ' + String(extra).slice(0, 300)}`); };

async function call(sub, sql, params = [], { role = 'authenticated', claim } = {}) {
  await q('begin'); let res = null, err = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await q(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? role]);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpc = (sub, fn, args, o) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args, o);
const rpcSrv = (fn, args) => rpc(null, fn, args, { role: 'service_role' });
const j = (r) => r.res?.[0]?.r;
/** executa SQL como dono do banco com os gatilhos de aplicação desligados (simula adulteração por quem tem acesso ao banco) */
async function comoDono(sql, params = []) {
  await q('begin'); try { await q(`set local session_replication_role = replica`); await q(sql, params); await q('commit'); } catch (e) { await q('rollback'); throw e; }
}

// ----------------------------------------------------------------------------- dados-base
for (const [id, perfil, nome] of [[ADMIN, 'ADMIN', 'Ana Admin'], [GESTOR, 'GESTOR', 'Gil Gestor'], [GESTOR2, 'GESTOR', 'Gabi Gestora'], [OPER, 'OPERADOR', 'Olga'], [CONS, 'CONSULTA', 'Caio'], [SEMVIEW, 'CONSULTA', 'Sem View']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome=$3, perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil, nome]);
}
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2)`, [SEMVIEW, ADMIN]);

// Storage FIXTURE (idêntico ao das suítes F6C3)
await q(`create schema if not exists storage`);
await q(`create table if not exists storage.buckets(id text primary key, name text, public boolean default false, file_size_limit bigint, allowed_mime_types text[])`);
await q(`create table if not exists storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id), name text, owner uuid, metadata jsonb)`);
await q(`alter table storage.objects enable row level security`);
await q(`grant usage on schema storage to authenticated, service_role; grant select, insert, update, delete on storage.objects to authenticated; grant select on storage.objects to service_role; grant select on storage.buckets to authenticated`);
await q(`select private.inventario_configurar_storage_documentos()`);

async function campanhaFinalizada(rotulo, tombs, lidos, ressalva, { descr = (t) => `Bem ${t}`, setorNome, localNome } = {}) {
  const SETOR = uid(); await q(`insert into public.setores(id,nome,sigla) values ($1,$2,$3)`, [SETOR, setorNome ?? `Gerência ${rotulo}`, `G${rotulo}`]);
  const L = uid(); await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,$3)`, [L, SETOR, localNome ?? `SALA ${rotulo}`]);
  const tipo = (await q(`select id from public.tipos_patrimonio order by nome limit 1`)).rows[0].id;
  for (const t of tombs) await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,descricao,localizacao_atual_id,status) values ($1,$2,$3,$4,$5,$6,$7,'DISPONIVEL')`, [uid(), tipo, SETOR, ADMIN, t, descr(t), L]);
  const ab = await rpc(GESTOR, 'abrir_inventario', [`Campanha ${rotulo}`, 2026, `INV-${rotulo}`, 'd', SETOR, '2026-11-01', '2026-12-31', '2026-11-24', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: GESTOR, funcao: 'COORDENADOR' }])]);
  if (ab.err) throw ab.err;
  const INV = j(ab).inventario_id; const sid = uid();
  await rpc(OPER, 'abrir_sessao_inventario', [sid, INV, 'dev', L, 'GERAL', 'AUTOMATICO', null, null]);
  await rpc(OPER, 'enviar_leituras_inventario', [sid, JSON.stringify(lidos.map((x) => ({ id: uid(), tombamento: typeof x === 'string' ? x : x.t, ...(typeof x === 'string' || !x.obs ? {} : { observacao: x.obs }), metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1 })))]);
  await rpc(GESTOR, 'iniciar_consolidacao_inventario', [INV, null]);
  await rpc(OPER, 'encerrar_sessao_inventario', [sid, null, null]);
  const f = await rpc(GESTOR, 'finalizar_inventario', [INV, false, null, ressalva]);
  if (f.err) throw f.err;
  return { id: INV, hash: j(f).hash_resultado, setor: SETOR, local: L };
}
async function dump(camp) {
  const cab = j(await call(GESTOR, `select public.inventario_relatorio_cabecalho($1) r`, [camp.id]));
  const tab = async (fn) => { const r = await call(GESTOR, `select to_jsonb(t) r from public.${fn}(p_inventario_id => $1, p_limite => 500) t`, [camp.id]); return r.err ? [] : r.res.map((x) => x.r); };
  return { id: camp.id, hash: camp.hash, cabecalho: cab, itens: await tab('inventario_relatorio_itens'), leituras: await tab('inventario_relatorio_leituras'), divergencias: await tab('inventario_relatorio_divergencias'), movimentacoes: await tab('inventario_relatorio_movimentacoes'), posse: await tab('inventario_relatorio_posse') };
}

// ----------------------------------------------------------------------------- fase 1: preparar
const A = await campanhaFinalizada('A', ['A0', 'A1', 'A2'], ['A0', 'A1'], 'ressalva real A: dispositivos pendentes de sincronização');
const B = await campanhaFinalizada('B', ['B0', 'B1', 'B2', 'B3'], ['B0', 'B1', 'B2'], 'ressalva real B');
const C = await campanhaFinalizada('C', ['C0', 'C1'], ['C0'], 'ressalva real C');
const D = await campanhaFinalizada('D', ['D0', 'D1'], ['D0'], 'ressalva real D');
const E = await campanhaFinalizada('E', ['E0', 'E1'], ['E0'], 'ressalva real E');
const F = await campanhaFinalizada('F', ['F0', 'F1', 'F2'], ['F0', 'F1'], 'ressalva real F');
const G = await campanhaFinalizada('G', ['G0'], ['G0'], 'ressalva real G');
// campanha UNICODE (hardening): acentos, símbolos, caracteres SEM glifo na fonte, texto longo, token sem espaços, quebras/tabulações
// injetadas em valores, e >100 itens (várias páginas). O nome do conferente também é especial (só durante esta campanha).
const NOME_U = 'Ágata Çalçada-Müller Ñandú Łukasz Żółć';
const OBS_LONGA = Array.from({ length: 90 }, (_, i) => `palavra${i} ação coração João`).join(' ');
const OBS_U0 = `${OBS_LONGA} ${'X'.repeat(700)} linha1\nlinha2\ttab sep\u0007bell é fim`;
const DESCR_U = (t) => t === 'U0' ? 'Notebook «Dell» 15" — número ≥ 2º André’s “teste” 100% € 5,00 ½ ² ‰ • … – ± × ÷ ° µ'
  : t === 'U1' ? 'Ωmega ЖЫ Łódź 中文 😀 ✓ → ≥ ∑ ñ' : `Bem ${t}`;
await q(`update public.profiles set nome=$2 where id=$1`, [OPER, NOME_U]);
const UNI = await campanhaFinalizada('U', Array.from({ length: 110 }, (_, i) => `U${i}`), [{ t: 'U0', obs: OBS_U0 }, { t: 'U1', obs: 'Observação com “aspas”, tab\tnovalinha\nfim — ok 😀' }],
  'Ressalva: “não conformidade” ação — Łódź 😀 é', { descr: DESCR_U, setorNome: 'Gerência Ünicode — São João', localNome: 'SALA Ç/Ñ 1º andar' });
await q(`update public.profiles set nome='Olga' where id=$1`, [OPER]);
if (FASE === 'preparar' || FASE === 'tudo') {
  fs.writeFileSync(path.join(DIR, 'dados.json'), JSON.stringify({ A: await dump(A), B: await dump(B), C: await dump(C) }));
  console.log(`fixtures: dados do resultado congelado gravados em ${DIR}`);
}
if (FASE === 'tudo') {
  console.log('executando o gerador Flutter real para fabricar os arquivos FALSOS do atacante (flutter test)…');
  try {
    execFileSync('flutter', ['test', 'test/features/inventario/relatorio/autenticidade_pdf_fixtures_test.dart'], { cwd: REPO, env: { ...process.env, INVTEC_AUTENTICIDADE_DIR: DIR }, shell: true, stdio: 'pipe', timeout: 900000 });
  } catch (e) { console.log(String(e.stdout ?? e.message).slice(-3000)); throw new Error('flutter test falhou'); }
}
if (FASE === 'preparar') { await c.end(); process.exit(0); }

// ----------------------------------------------------------------------------- fase 2: verificar
const arq = (n) => fs.readFileSync(path.join(DIR, 'arquivos', n));
const shimUrl = pathToFileURL(SHIM).href;
const shim = await import(shimUrl);
shim.abrirPool();

// handler REAL: só a linha de import do supabase-js é redirecionada ao shim; pdf_oficial.ts vai junto, sem alteração
const origem = fs.readFileSync(path.join(BASE, 'functions', 'inventario-registrar-documento', 'index.ts'), 'utf8');
const IMP = 'import { createClient } from "npm:@supabase/supabase-js@2.45.4";';
if (!origem.includes(IMP)) throw new Error('linha de import da Edge Function mudou: ajuste o shim');
for (const f of ['pdf_oficial.ts', 'ttf.ts', 'fonte_roboto.ts', 'assinatura.ts']) fs.copyFileSync(path.join(BASE, 'functions', 'inventario-registrar-documento', f), path.join(DIR, f));
const tsFile = path.join(DIR, 'edge_handler.ts');
fs.writeFileSync(tsFile, origem.replace(IMP, `import { createClient } from "${shimUrl}";`));
let handler;
// ASSINATURA: o par RSA é gerado AQUI (WebCrypto); só a chave PÚBLICA vai ao banco (como dono). A privada só existe no "ambiente" da Edge Function
// (este objeto ENV, lido por Deno.env.get a cada requisição) — o teste altera o ENV para simular rotação, ausência e chave errada.
const SIG = await prepararAssinatura(q, 'edge-teste-1');
const ENV = { SUPABASE_URL: 'http://local', SUPABASE_ANON_KEY: 'ANON-KEY', SUPABASE_SERVICE_ROLE_KEY: 'SERVICE-KEY', INVTEC_ASSINATURA_CHAVE_PKCS8: SIG.par.pkcs8B64, INVTEC_ASSINATURA_KID: SIG.kid };
const ENV_OK = { ...ENV };
const regSrv = async (a9, o) => rpcSrv('registrar_documento_oficial_inventario', await SIG.args11(a9, o));
globalThis.Deno = { serve: (h) => { handler = h; }, env: { get: (k) => ENV[k] } };
await import(pathToFileURL(tsFile).href);
const gerador = await import(pathToFileURL(path.join(DIR, 'pdf_oficial.ts')).href);

async function enviar(sub, inv, tipo, bytes, { headers = {}, method = 'POST' } = {}) {
  const h = { 'x-inventario-id': inv, 'x-tipo': tipo, ...(sub ? { authorization: `Bearer jwt:${sub}` } : {}), ...headers };
  const res = await handler(new Request('http://edge.local/inventario-registrar-documento', { method, headers: h, body: method === 'GET' ? undefined : bytes }));
  let corpo = null; try { corpo = await res.json(); } catch { /* sem corpo */ }
  return { status: res.status, j: corpo ?? {} };
}
const aceitoOk = (r) => r.status === 200 && r.j.confirmado === true;
const docsDe = async (inv, tipo) => (await q(`select id, tipo, revisao, status, sha256, tamanho_bytes, gerador, natureza, dossie_sha256, integridade_confirmada_em, storage_path from public.inventario_documentos where inventario_id=$1 ${tipo ? 'and tipo=$2' : ''} order by tipo, revisao`, tipo ? [inv, tipo] : [inv])).rows;
const nObjetos = () => shim.estado.objetos.size;
const objeto = (doc) => Buffer.from(shim.estado.objetos.get(`inventario-documentos/${doc.storage_path}`));
const decidivel = async (inv, doc) => { try { await q(`select (private.inventario_documento_decidivel($1,$2)).id`, [inv, doc]); return { ok: true }; } catch (e) { return { ok: false, hint: e.hint, msg: e.message }; } };
const dossieDe = async (inv) => (await q(`select conteudo, conteudo::text t, sha256, itens, leituras from public.inventario_dossies where inventario_id=$1`, [inv])).rows[0];

// leitor INDEPENDENTE do PDF oficial (NÃO usa o gerador): xref -> objetos -> árvore de páginas -> ToUnicode -> texto desenhado.
// Conteúdo das páginas = hex de CIDs (Identity-H); o texto vem do ToUnicode DO PRÓPRIO ARQUIVO.
function lerPdf(buf) {
  const s = buf.toString('latin1');
  if (!s.startsWith('%PDF-1.5\n')) throw new Error('cabeçalho');
  const mx = /startxref\n(\d+)\n%%EOF\n$/.exec(s); if (!mx) throw new Error('startxref/%%EOF');
  const ls = s.slice(+mx[1]).split('\n'); if (ls[0] !== 'xref') throw new Error('xref fora do lugar');
  const n = +ls[1].split(' ')[1]; const off = [];
  for (let i = 1; i < n; i++) { const o = +ls[2 + i].slice(0, 10); if (!s.startsWith(`${i} 0 obj\n`, o)) throw new Error(`offset do objeto ${i}`); off[i] = o; }
  const obj = (i) => {
    const ini = off[i] + `${i} 0 obj\n`.length; const fimObj = s.indexOf('\nendobj\n', ini); const st = s.indexOf('\nstream\n', ini);
    if (st >= 0 && st < fimObj) {
      const dict = s.slice(ini, st); const len = +/\/Length (\d+)/.exec(dict)[1]; const d0 = st + 8;
      if (s.slice(d0 + len, d0 + len + 18) !== '\nendstream\nendobj\n') throw new Error(`fluxo do objeto ${i}`);
      let data = buf.subarray(d0, d0 + len); if (/\/FlateDecode/.test(dict)) data = zlib.inflateSync(data);
      return { dict, data };
    }
    return { dict: s.slice(ini, fimObj), data: null };
  };
  const ref = (txt, chave) => { const m = new RegExp(`/${chave} (\\d+) 0 R`).exec(txt); return m ? +m[1] : null; };
  const raiz = obj(+/\/Root (\d+) 0 R/.exec(s.slice(+mx[1]))[1]);
  const pagesObj = obj(ref(raiz.dict, 'Pages'));
  const kids = [...pagesObj.dict.match(/\[([^\]]*)\]/)[1].matchAll(/(\d+) 0 R/g)].map((m) => +m[1]);
  const count = +/\/Count (\d+)/.exec(pagesObj.dict)[1];
  const tipoPag = kids.map((k) => /\/Type \/Page /.test(obj(k).dict));
  const fonteObj = obj(+/\/F1 (\d+) 0 R/.exec(obj(kids[0]).dict)[1]);
  const tu = obj(ref(fonteObj.dict, 'ToUnicode')).data.toString('latin1');
  const cid2cp = new Map();
  for (const m of tu.replace(/begincodespacerange[\s\S]*?endcodespacerange/, '').matchAll(/<([0-9A-F]{4})> <([0-9A-F]{4,8})>/g)) { const h = m[2]; cid2cp.set(parseInt(m[1], 16), h.length === 4 ? parseInt(h, 16) : ((parseInt(h.slice(0, 4), 16) - 0xd800) << 10) + (parseInt(h.slice(4), 16) - 0xdc00) + 0x10000); }
  const dec = (hex) => { let t = ''; for (let i = 0; i < hex.length; i += 4) { const cp = cid2cp.get(parseInt(hex.slice(i, i + 4), 16)); if (cp === undefined) throw new Error('CID sem ToUnicode'); t += String.fromCodePoint(cp); } return t; };
  const paginas = kids.map((k) => {
    const cont = obj(ref(obj(k).dict, 'Contents')).data.toString('latin1').split('\n');
    const i0 = cont.indexOf('BT'); const cab = dec(/^<([0-9A-F]*)> Tj$/.exec(cont[i0 + 4])[1]);
    const corpo = []; let i = i0 + 6;
    for (; cont[i] !== 'ET'; i++) {
      if (cont[i] === 'T*') { corpo.push(''); continue; }
      const m = /^<([0-9A-F]*)> Tj$/.exec(cont[i]); if (!m || cont[i + 1] !== 'T*') throw new Error(`linha de conteúdo inesperada: ${cont[i].slice(0, 40)}`);
      corpo.push(dec(m[1])); i++;
    }
    const rodape = cont.slice(i + 1).map((l) => /^<([0-9A-F]*)> Tj$/.exec(l)).filter(Boolean).map((m) => dec(m[1]));
    return { cab, corpo, rodape };
  });
  const cid = obj(+/\/DescendantFonts \[(\d+) 0 R\]/.exec(fonteObj.dict)[1]);
  return { paginas, kids, count, tipoPag, cid2cp, cid, fonteObj, obj, ref, s };
}
function pdfEstrutura(buf) {
  try { const p = lerPdf(buf); return p.paginas.length === p.count && p.count >= 1 && p.tipoPag.every(Boolean) ? null : `páginas ${p.paginas.length} x Count ${p.count}`; } catch (e) { return e.message; }
}
function pdfTexto(buf) {
  const p = lerPdf(buf);
  return p.paginas.flatMap((g) => [g.cab, ...g.corpo.filter((l) => l !== ''), ...g.rodape]).join('\n');
}
/** linhas LÓGICAS (recompõe a quebra automática: continuação = 4 espaços de recuo), SEM espaços (a quebra consome espaços; o conteúdo é comparado sem eles) */
function pdfLogico(buf) {
  const out = []; const ns = (x) => x.replace(/\s+/g, '');
  for (const g of lerPdf(buf).paginas) for (const l of g.corpo) {
    if (l.startsWith('    ') && l.trim() !== '' && out.length) out[out.length - 1] += ' ' + l; else out.push(l);
  }
  return out.map(ns);
}
// leitor TTF INDEPENDENTE (cmap 12/4 e hmtx) escrito à parte do gerador: decide o que a fonte oficial realmente tem
const TTF_ARQ = fs.readFileSync(path.join(REPO, 'assets', 'fonts', 'roboto-regular.ttf'));
// v2 (implantação): a Edge embute um SUBSET do TTF (IDs de glifo preservados). O leitor independente decide o que a fonte oficial tem
// lendo o SUBSET reconstruído (deflate+base64 do módulo gerado), não o TTF inteiro.
const TTF_SUB = (() => { const m = fs.readFileSync(path.join(REPO, 'supabase', 'functions', 'inventario-registrar-documento', 'fonte_roboto.ts'), 'utf8');
  const b64 = [...m.matchAll(/^\s+"([A-Za-z0-9+\/=]+)",$/gm)].map((x) => x[1]).join(''); return zlib.inflateSync(Buffer.from(b64, 'base64')); })();
const ttfIndep = (() => {
  const b = TTF_SUB; const u16 = (o) => b.readUInt16BE(o), u32 = (o) => b.readUInt32BE(o);
  const T = {}; for (let i = 0; i < u16(4); i++) { const o = 12 + 16 * i; T[b.toString('latin1', o, o + 4)] = u32(o + 8); }
  const cm = T.cmap; const subs = []; for (let i = 0; i < u16(cm + 2); i++) subs.push({ p: u16(cm + 4 + 8 * i), e: u16(cm + 6 + 8 * i), o: cm + u32(cm + 8 + 8 * i) });
  const s12 = subs.find((x) => x.p === 3 && x.e === 10); const s4 = subs.find((x) => x.p === 3 && x.e === 1);
  const gid = (cp) => {
    if (s12) { const n = u32(s12.o + 12); for (let i = 0; i < n; i++) { const g = s12.o + 16 + 12 * i; if (cp >= u32(g) && cp <= u32(g + 4)) return u32(g + 8) + cp - u32(g); } return 0; }
    const sc = u16(s4.o + 6) / 2; const end = s4.o + 14, start = end + 2 * sc + 2, delta = start + 2 * sc, rng = delta + 2 * sc;
    for (let i = 0; i < sc; i++) if (cp <= u16(end + 2 * i)) {
      if (cp < u16(start + 2 * i)) return 0;
      const ro = u16(rng + 2 * i); if (ro === 0) return (cp + b.readInt16BE(delta + 2 * i)) & 0xffff;
      const g = u16(rng + 2 * i + ro + 2 * (cp - u16(start + 2 * i))); return g === 0 ? 0 : (g + b.readInt16BE(delta + 2 * i)) & 0xffff;
    }
    return 0;
  };
  const upm = u16(T.head + 18), nh = u16(T.hhea + 34);
  const adv = (g) => u16(T.hmtx + 4 * Math.min(g, nh - 1));
  return { gid, upm, adv, fsType: u16(T['OS/2'] + 8) };
})();
const suportadoIndep = (cp) => (cp >= 0x20 && cp <= 0x7e) || (cp >= 0xa0 && cp <= 0xffff && ttfIndep.gid(cp) !== 0);
/** o que o PDF deve mostrar para UMA linha do texto do banco: TAB -> espaços; sem glifo -> <U+XXXX>; espaços normalizados */
const esperadoLinha = (l) => [...l.replace(/\t/g, '  ')].map((ch) => { const cp = ch.codePointAt(0); return suportadoIndep(cp) ? ch : `<U+${cp.toString(16).toUpperCase().padStart(4, '0')}>`; }).join('').replace(/\s+/g, '');
const tem = (t, ...ps) => ps.every((p) => t.includes(p));
const falsos = (t) => ['FALSO-', 'JUSTIFICATIVA FALSA', 'Aprovado internamente'].filter((p) => t.includes(p));
const temIntegridade = (await q(`select to_regprocedure('private.inventario_integridade_falhas(uuid)') is not null as t`)).rows[0].t;
ok('PRE migration de integridade (20261126) presente (a de autenticidade depende dela)', temIntegridade);

// ============================================================================= D — dossiê canônico
for (const [nome, X] of [['A', A], ['B', B], ['C', C]]) {
  const d = await dossieDe(X.id);
  ok(`D01 ${nome}: dossiê gravado na finalização; SHA-256 = SHA-256 do texto jsonb; hash do resultado embutido confere`, !!d && d.sha256 === sha(Buffer.from(d.t, 'utf8')) && d.conteudo.hash_resultado === X.hash && d.conteudo.esquema === 1);
}
{
  const d = await dossieDe(A.id);
  const nItens = +(await q(`select count(*) c from public.inventario_resultado_itens where inventario_id=$1`, [A.id])).rows[0].c;
  const nLeit = +(await q(`select count(*) c from public.inventario_leituras where inventario_id=$1`, [A.id])).rows[0].c;
  ok('D02 o dossiê contém TODOS os itens do resultado e TODAS as leituras', d.itens === nItens && d.leituras === nLeit && d.conteudo.itens.length === nItens && d.conteudo.leituras.length === nLeit, `itens=${d.itens} leituras=${d.leituras}`);
  ok('D03 o dossiê não contém dados vivos/posteriores (documentos, aprovações, movimentações, posse, status atual) e DECLARA o que ficou de fora', !['documentos', 'aprovacoes', 'movimentacoes', 'posse', 'status_atual'].some((k) => k in d.conteudo) && d.conteudo.fora_do_dossie.includes('evidencias_posteriores_a_finalizacao'));
  ok('D04 itens trazem os dados CADASTRAIS DA FOTOGRAFIA (descrição, local, gerência), não os vivos', d.conteudo.itens.some((i) => i.numero_patrimonio === 'A0' && i.descricao === 'Bem A0' && i.localizacao_cadastral === 'SALA A' && i.gerencia_nome === 'Gerência A'));
  for (const [rot, sql] of [['UPDATE', `update public.inventario_dossies set itens = itens + 1 where inventario_id=$1`], ['DELETE', `delete from public.inventario_dossies where inventario_id=$1`]]) {
    let e = null; try { await q(sql, [A.id]); } catch (x) { e = x; }
    ok(`D05 ${rot} no dossiê é BLOQUEADO (imutável, mesmo para o dono sem desligar gatilhos)`, !!e, e?.message);
  }
  let e = null; try { await q(`truncate public.inventario_dossies`); } catch (x) { e = x; }
  ok('D06 TRUNCATE do dossiê é bloqueado', !!e, e?.message);
  const r = await call(GESTOR, `insert into public.inventario_dossies(inventario_id, esquema_versao, conteudo, sha256, itens, leituras) values ($1, 1, '{}', $2, 0, 0)`, [uid(), '0'.repeat(64)]);
  ok('D07 cliente autenticado NÃO insere dossiê (sem grant)', !!r.err, r.err?.message);
  const sel = await call(CONS, `select sha256 r from public.inventario_dossies where inventario_id=$1`, [A.id]);
  ok('D08 usuário com inventario.view lê o dossiê (leitura é pública a quem vê o inventário; escrita é nula)', sel.res?.[0]?.r === d.sha256);
}

// ============================================================================= L — documentos oficiais legítimos (campanha A)
const dA = await dossieDe(A.id);
const t0 = performance.now();
let r = await enviar(GESTOR, A.id, 'RELATORIO_GERAL', Buffer.alloc(0));
const msGerar = Math.round(performance.now() - t0);
ok('L01 RELATORIO_GERAL gerado no servidor, registrado e confirmado (rev 1), sem corpo enviado', aceitoOk(r) && r.j.revisao === 1 && r.j.repetida === false && r.j.natureza === 'OFICIAL_SERVIDOR', JSON.stringify(r.j) + ` (${msGerar} ms)`);
if (!aceitoOk(r)) { console.log('L01 FALHOU:', JSON.stringify(r)); }
const relA = (await docsDe(A.id, 'RELATORIO_GERAL'))[0];
const pdfA = objeto(relA);
ok('L02 natureza OFICIAL_SERVIDOR, digest do dossiê gravado, gerador declara "gerado-no-servidor", SHA/tamanho do arquivo corretos', relA.natureza === 'OFICIAL_SERVIDOR' && relA.dossie_sha256 === dA.sha256 && relA.gerador.includes(':gerado-no-servidor:') && relA.sha256 === sha(pdfA) && +relA.tamanho_bytes === pdfA.length);
ok('L03 PDF estruturalmente válido (xref, offsets, páginas) verificado por leitor independente', pdfEstrutura(pdfA) === null, String(pdfEstrutura(pdfA)));
const txtA = pdfTexto(pdfA);
ok('L04 texto VISÍVEL do PDF = dados do dossiê: patrimônios, descrições, campanha, justificativa/ressalvas, hash, revisão, digest do dossiê', tem(txtA, 'A0', 'A1', 'A2', 'Bem A0', 'Bem A2', 'Campanha A', 'ressalva real A: dispositivos pendentes', `invtec-resultado:${A.hash}`, `invtec-dossie:${dA.sha256}`, 'Revisão: 1', 'Tipo: RELATORIO_GERAL', 'Gerência A'));
ok('L05 o texto também traz as leituras reais (A0, A1) e a marca em TODAS as páginas (rodapé)', tem(txtA, 'LEITURAS (2)') && (txtA.match(new RegExp(`invtec-resultado:${A.hash}`, 'g')) ?? []).length >= 2);
ok('L06 nada de outra campanha ou de conteúdo falso no texto', !txtA.includes('Bem B0') && !txtA.includes('Campanha B') && falsos(txtA).length === 0);
const textoBanco = async (inv, tipo, rev = 1) => (await q(`select private.inventario_documento_texto($1,$2,$3,$4) t`, [inv, tipo, rev, gerador.GERADOR_VERSAO])).rows[0].t;
const metaPdf = (X, d, rev = 1) => ({ tipo: 'RELATORIO_GERAL', revisao: rev, hashResultado: X.hash, dossieSha: d.sha256 });
{
  const re = await gerador.renderizarPdf(await textoBanco(A.id, 'RELATORIO_GERAL'), metaPdf(A, dA));
  ok('L07 DETERMINISMO: re-diagramar o texto do banco produz bytes IDÊNTICOS (mesmo SHA-256) ao documento registrado', sha(Buffer.from(re.bytes)) === relA.sha256);
  const logico = pdfLogico(pdfA); const esperado = (await textoBanco(A.id, 'RELATORIO_GERAL')).split('\n').map(esperadoLinha);
  ok('L07b FIDELIDADE TOTAL: as linhas lógicas extraídas do PDF (via ToUnicode do próprio arquivo) são IGUAIS, uma a uma, ao texto produzido pelo banco', logico.length === esperado.length && logico.every((l, i) => l === esperado[i]), `${logico.length} x ${esperado.length}`);
}
r = await enviar(GESTOR, A.id, 'EXPORTACAO_DADOS', Buffer.alloc(0));
const jsonA = (await docsDe(A.id, 'EXPORTACAO_DADOS'))[0];
const bytesJsonA = objeto(jsonA);
const textoCanonico = (await q(`select private.inventario_documento_json_texto($1, 1) t`, [A.id])).rows[0].t;
ok('L08 EXPORTACAO_DADOS oficial: bytes gravados = texto canônico produzido pelo BANCO (byte a byte) e SHA conferido pelo banco', aceitoOk(r) && bytesJsonA.toString('utf8') === textoCanonico && jsonA.sha256 === sha(Buffer.from(textoCanonico, 'utf8')) && jsonA.natureza === 'OFICIAL_SERVIDOR');
{
  const jj = JSON.parse(bytesJsonA.toString('utf8'));
  ok('L09 JSON traz esquema, tipo, natureza, revisão, campanha, hash e o dossiê COMPLETO (mesmo digest)', jj.formato === 'invtec.inventario.documento' && jj.tipo === 'EXPORTACAO_DADOS' && jj.natureza === 'OFICIAL_SERVIDOR' && jj.revisao === 1 && jj.inventario_id === A.id && jj.hash_resultado === A.hash && jj.dossie_sha256 === dA.sha256 && sha(Buffer.from(JSON.stringify(jj.dossie))) !== '' && jj.dossie.itens.length === dA.itens);
}
r = await enviar(GESTOR, A.id, 'PACOTE_ANALISE', Buffer.alloc(0));
const pacA = (await docsDe(A.id, 'PACOTE_ANALISE'))[0];
const txtPac = objeto(pacA).toString('utf8');
ok('L10 PACOTE_ANALISE oficial (TXT): marcas no cabeçalho, itens e leituras do dossiê, TAB como separador', aceitoOk(r) && txtPac.startsWith(`invtec-resultado:${A.hash}\ninvtec-dossie:${dA.sha256}\ninvtec-tipo:PACOTE_ANALISE\ninvtec-revisao:1\n`) && tem(txtPac, 'Bem A0', '\t', 'LEITURAS (2)') && falsos(txtPac).length === 0 && !txtPac.includes('Bem B0'));
{
  const txtBanco = await textoBanco(A.id, 'PACOTE_ANALISE');
  ok('L11 o TXT gravado é, byte a byte, o texto produzido pelo BANCO (UTF-8, sem BOM, LF) — o banco confere o SHA-256 no registro', objeto(pacA).equals(Buffer.from(txtBanco, 'utf8')) && sha(Buffer.from(txtBanco, 'utf8')) === pacA.sha256);
  const tx = await q(`select tipo, sha256, texto_sha256 from public.inventario_documentos where inventario_id=$1 and natureza='OFICIAL_SERVIDOR'`, [A.id]);
  const porTipo = Object.fromEntries(tx.rows.map((x) => [x.tipo, x]));
  ok('L15 texto_sha256 gravado pelo BANCO: PDF = SHA-256 do texto canônico que o PDF apresenta; JSON/TXT = SHA-256 do próprio arquivo', porTipo.RELATORIO_GERAL.texto_sha256 === sha(Buffer.from(await textoBanco(A.id, 'RELATORIO_GERAL'), 'utf8')) && porTipo.EXPORTACAO_DADOS.texto_sha256 === porTipo.EXPORTACAO_DADOS.sha256 && porTipo.PACOTE_ANALISE.texto_sha256 === porTipo.PACOTE_ANALISE.sha256);
  let e = null; try { await q(`update public.inventario_documentos set texto_sha256 = $2 where id=$1`, [relA.id, '0'.repeat(64)]); } catch (x) { e = x; }
  ok('L16 texto_sha256 é IMUTÁVEL depois do registro (UPDATE direto, mesmo como dono, é bloqueado pelo gatilho)', !!e && e.code === '42501', e?.message);
}
r = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', arq('A_caderno_legitimo.pdf'));
const cadA = (await docsDe(A.id, 'CADERNO_EVIDENCIAS'))[0];
ok('L12 CADERNO_EVIDENCIAS (arquivo do cliente) é registrado como NAO_CERTIFICADO, sem digest de dossiê', aceitoOk(r) && r.j.natureza === 'NAO_CERTIFICADO' && cadA.natureza === 'NAO_CERTIFICADO' && cadA.dossie_sha256 === null && cadA.gerador.includes('nao-certificado'));
{
  const v = await call(GESTOR, `select estado_aprovacao r from public.inventario_versoes_documentais($1,'CADERNO_EVIDENCIAS')`, [A.id]);
  ok('L13 a leitura de versões marca o caderno como NAO_CERTIFICADO (nunca "pendente de aprovação")', v.res?.[0]?.r === 'NAO_CERTIFICADO', JSON.stringify(v.res));
  const v2 = await call(GESTOR, `select estado_aprovacao r, natureza from public.inventario_versoes_documentais($1,'RELATORIO_GERAL')`, [A.id]);
  ok('L14 o relatório oficial aparece PENDENTE_APROVACAO com natureza OFICIAL_SERVIDOR', v2.res?.[0]?.r === 'PENDENTE_APROVACAO' && v2.res?.[0]?.natureza === 'OFICIAL_SERVIDOR', JSON.stringify(v2.res));
}
{ // exporta para a verificação independente por PDFium (Dart)
  fs.mkdirSync(path.join(DIR, 'oficiais'), { recursive: true });
  fs.writeFileSync(path.join(DIR, 'oficiais', 'A_relatorio.pdf'), pdfA);
}

// ============================================================================= U — Unicode, quebra de páginas e fidelidade (hardening)
{
  r = await enviar(GESTOR, UNI.id, 'RELATORIO_GERAL', Buffer.alloc(0));
  const docU = (await docsDe(UNI.id, 'RELATORIO_GERAL'))[0]; const dU = await dossieDe(UNI.id);
  const pdfU = objeto(docU); const lido = lerPdf(pdfU); const N = lido.paginas.length;
  const tBanco = await textoBanco(UNI.id, 'RELATORIO_GERAL');
  ok('U01 relatório da campanha Unicode (110 itens, texto longo) gerado e registrado; estrutura válida; várias páginas', aceitoOk(r) && pdfEstrutura(pdfU) === null && N >= 4 && docU.natureza === 'OFICIAL_SERVIDOR', `${JSON.stringify(r.j)} páginas=${N}`);
  ok('U02 quebra de páginas: cabeçalho "página i/N" sequencial e rodapé (resultado/dossiê/tipo/revisão) em TODAS as páginas; Count = páginas', lido.count === N && lido.paginas.every((g, i) => g.cab === `INVTEC — RELATORIO_GERAL — revisão 1 — página ${i + 1}/${N}` && g.rodape.length === 2 && g.rodape[0] === `invtec-resultado:${UNI.hash}` && g.rodape[1] === `invtec-dossie:${dU.sha256} invtec-tipo:RELATORIO_GERAL invtec-revisao:1`) && lido.paginas.slice(0, -1).every((g) => g.corpo.length === 88));
  // fidelidade TOTAL linha a linha (leitor independente + decisão independente do que a fonte tem)
  const sem = [...tBanco.replace(/[\n]/g, '')].filter((ch) => !suportadoIndep(ch.codePointAt(0)) && ch !== '\t').length;
  const nota = `Caracteres sem glifo na fonte oficial, exibidos como <U+XXXX>: ${sem}. O texto íntegro está nos arquivos JSON e TXT oficiais (UTF-8).`;
  const esperado = [...tBanco.split('\n'), ...(sem > 0 ? ['', nota] : [])].map(esperadoLinha);
  const logico = pdfLogico(pdfU);
  const difs = logico.map((l, i) => (l === esperado[i] ? null : i)).filter((x) => x !== null);
  ok('U03 FIDELIDADE TOTAL: cada linha lógica do PDF (ToUnicode do próprio arquivo) = linha do texto do banco (sem glifo -> <U+XXXX>, TAB -> espaços), na mesma ordem e quantidade', logico.length === esperado.length && difs.length === 0, `${logico.length} x ${esperado.length}; 1ª diferença: ${difs[0] === undefined ? '-' : `${difs[0]}: ${logico[difs[0]]?.slice(0, 80)} || ${esperado[difs[0]]?.slice(0, 80)}`}`);
  const txtU = pdfTexto(pdfU);
  const sondas = ['Ágata Çalçada-Müller Ñandú Łukasz Żółć', 'Notebook «Dell» 15" — número ≥ 2º André’s “teste” 100% € 5,00 ½ ² ‰ • … – ± × ÷ ° µ', 'Gerência Ünicode — São João', 'SALA Ç/Ñ 1º andar', 'palavra89 ação coração João', 'Observação com “aspas”'];
  const achouLiteral = (sonda) => pdfLogico(pdfU).join('\n').includes(esperadoLinha(sonda));
  ok('U04 acentos portugueses, nomes, locais, justificativas e símbolos do conteúdo canônico aparecem EXATAMENTE (ç ã õ é ü ñ « » “ ” ’ — – … • º ² ½ € ‰ ± × ÷ ° µ Ł Ż ó ć)', sondas.every(achouLiteral) && ['Ç', 'Ã', 'ã', 'õ', 'é', 'ü', 'ñ', '«', '»', '“', '”', '’', '—', '–', '…', '•', 'º', '²', '½', '€', '‰', 'Ł', 'ó'].every((ch) => !suportadoIndep(ch.codePointAt(0)) || txtU.includes(ch)), sondas.filter((x) => !achouLiteral(x)).join(' | '));
  const nQ = (t) => t.split('?').length - 1;
  ok('U05 NENHUMA substituição silenciosa por "?": o PDF tem exatamente os "?" do texto canônico (zero introduzidos)', nQ(logico.join('\n')) === nQ(esperado.join('\n')) && nQ(tBanco) === nQ(esperado.join('\n')));
  ok('U06 o que a fonte NÃO tem (CJK, emoji, símbolos raros) é VISÍVEL como <U+XXXX>, contado no rodapé, e o PDF registra a contagem no metadado; o texto íntegro está no JSON/TXT', sem > 0 && txtU.includes('<U+4E2D>') && txtU.includes('<U+1F600>') && txtU.includes(`exibidos como <U+XXXX>: ${sem}.`) && lido.s.includes(`sem-glifo:${sem}`), `sem=${sem}`);
  { // JSON e TXT oficiais preservam TUDO (UTF-8) e valores não forjam linhas/colunas
    await enviar(GESTOR, UNI.id, 'PACOTE_ANALISE', Buffer.alloc(0)); await enviar(GESTOR, UNI.id, 'EXPORTACAO_DADOS', Buffer.alloc(0));
    const pacU = (await docsDe(UNI.id, 'PACOTE_ANALISE'))[0]; const jsU = (await docsDe(UNI.id, 'EXPORTACAO_DADOS'))[0];
    const tx = objeto(pacU).toString('utf8'); const js = objeto(jsU).toString('utf8');
    ok('U07 TXT e JSON oficiais preservam os caracteres do conteúdo canônico em UTF-8 (Ł, Ż, ЖЫ, Ω, 中文, 😀, ✓, →, ≥, ∑) e a normalização NFC (e + acento combinante -> é)', ['Łukasz Żółć', 'ЖЫ Łódź 中文 😀 ✓ → ≥ ∑', 'Ωmega', 'bell é fim', 'Ressalva: “não conformidade”'].every((x) => tx.includes(x)) && js.includes('Łukasz Żółć') && js.includes('中文 😀'), '');
    const linhasTx = tx.split('\n'); const iIt = linhasTx.findIndex((l) => l.startsWith('== ITENS DA FOTOGRAFIA'));
    const itens = linhasTx.slice(iIt + 2, iIt + 2 + 110);
    ok('U08 INJEÇÃO NEUTRALIZADA: quebras de linha, TAB e U+2028 dentro de valores viram espaço — 110 linhas de item, todas com exatamente 17 TABs (18 colunas), e nenhuma linha "forjada"', itens.length === 110 && itens.every((l) => (l.match(/\t/g) ?? []).length === 17) && tx.includes('linha1 linha2 tab sep') && !tx.includes(' ') && !linhasTx.some((l) => l.startsWith('linha2') || l.startsWith('sep')));
  }
  const nl = pdfLogico(pdfU); const iObs = nl.findIndex((l) => l.includes('palavra89'));
  const fis = lido.paginas.flatMap((g) => g.corpo); const aqui2 = fis.filter((l) => /^ {4}\S/.test(l));
  ok('U09 texto longo: a observação de ~2.800 caracteres e o token de 700 "X" sem espaço são QUEBRADOS em várias linhas físicas (recuo de continuação), sem perder um caractere (a linha lógica confere em U03)', iObs >= 0 && aqui2.length >= 6 && fis.filter((l) => /^\s*X+$/.test(l)).length >= 2, `continuações=${aqui2.length}`);
  // fonte embutida = o TTF licenciado do repositório; mapeamento CID->glyph e larguras conferidos por leitor TTF independente
  const fd = lido.obj(+/\/FontDescriptor (\d+) 0 R/.exec(lido.cid.dict)[1]); const ff = lido.obj(lido.ref(fd.dict, 'FontFile2'));
  // v2 (implantação): a fonte embutida é o SUBSET gerado do roboto-regular.ttf (mesmos IDs de glifo e mesmos bytes de contorno);
  // o SHA-256 esperado vem do módulo gerado, e a verificação CID->glyph/largura abaixo usa o TTF ORIGINAL (IDs preservados).
  const shaSubset = /FONTE_ROBOTO_SHA256 = "([0-9a-f]{64})"/.exec(fs.readFileSync(path.join(REPO, 'supabase', 'functions', 'inventario-registrar-documento', 'fonte_roboto.ts'), 'utf8'))[1];
  const shaOrig = /FONTE_ROBOTO_ORIGEM_SHA256 = "([0-9a-f]{64})"/.exec(fs.readFileSync(path.join(REPO, 'supabase', 'functions', 'inventario-registrar-documento', 'fonte_roboto.ts'), 'utf8'))[1];
  ok('U10 a fonte EMBUTIDA no PDF é o subset do roboto-regular.ttf do repositório (SHA-256 do módulo; origem conferida; Apache-2.0; fsType 0 = embutir permitido)', sha(ff.data) === shaSubset && sha(TTF_ARQ) === shaOrig && ttfIndep.fsType === 0 && fd.dict.includes('/FontFile2'));
  const c2g = lido.obj(lido.ref(lido.cid.dict, 'CIDToGIDMap')).data; const W = new Map([...lido.cid.dict.matchAll(/(\d+) \[(\d+)\]/g)].map((m) => [+m[1], +m[2]]));
  const errosMapa = []; for (const [cidn, cp] of lido.cid2cp) {
    const g = ttfIndep.gid(cp); if (c2g.readUInt16BE(cidn * 2) !== g || g === 0) errosMapa.push(`cid ${cidn} U+${cp.toString(16)}`);
    if (W.get(cidn) !== Math.round((ttfIndep.adv(g) * 1000) / ttfIndep.upm)) errosMapa.push(`largura ${cidn}`);
  }
  ok('U11 para CADA caractere usado: CID -> glyph (CIDToGIDMap) = cmap do TTF e largura = hmtx, verificados por leitor TTF INDEPENDENTE (o texto extraído é o glifo realmente desenhado)', lido.cid2cp.size > 80 && errosMapa.length === 0, errosMapa.slice(0, 3).join('; '));
  const re = await gerador.renderizarPdf(tBanco, metaPdf(UNI, dU));
  ok('U12 DETERMINISMO: re-diagramar o texto do banco reproduz o PDF registrado (mesmo SHA-256); e o documento é aprovável (decidível)', sha(Buffer.from(re.bytes)) === docU.sha256 && (await decidivel(UNI.id, docU.id)).ok);
  fs.mkdirSync(path.join(DIR, 'oficiais'), { recursive: true });
  fs.writeFileSync(path.join(DIR, 'oficiais', 'U_relatorio.pdf'), pdfU);
  fs.writeFileSync(path.join(DIR, 'oficiais', 'U_logico.json'), JSON.stringify({ esperado, sondas: sondas.map(esperadoLinha), sem }));
}

// ============================================================================= I — idempotência
const nDocs0 = (await docsDe(A.id)).length, nObj0 = nObjetos();
r = await enviar(GESTOR, A.id, 'RELATORIO_GERAL', Buffer.alloc(0));
ok('I01 repetir o pedido: 200, repetida=true, mesma revisão e mesmo documento', aceitoOk(r) && r.j.repetida === true && r.j.revisao === 1 && r.j.documento_id === relA.id, JSON.stringify(r.j));
ok('I02 repetir não cria documento nem objeto', (await docsDe(A.id)).length === nDocs0 && nObjetos() === nObj0);
r = await enviar(ADMIN, A.id, 'EXPORTACAO_DADOS', Buffer.alloc(0));
ok('I03 ADMIN também pode pedir (repetida)', aceitoOk(r) && r.j.repetida === true);
{
  const [ra, rb] = await Promise.all([enviar(GESTOR, G.id, 'RELATORIO_GERAL', Buffer.alloc(0)), enviar(GESTOR, G.id, 'RELATORIO_GERAL', Buffer.alloc(0))]);
  const dg = await docsDe(G.id, 'RELATORIO_GERAL');
  ok('I04 duas requisições SIMULTÂNEAS (campanha G, sem documento): ambas 200, UM documento, um objeto', aceitoOk(ra) && aceitoOk(rb) && dg.length === 1 && ra.j.documento_id === rb.j.documento_id && [...shim.estado.objetos.keys()].filter((k) => k.includes(`${G.id}/RELATORIO_GERAL/`)).length === 1, JSON.stringify([ra.j, rb.j]));
}

// ============================================================================= ATAQUES (casos obrigatórios 1–8)
const forjados = ['A_patrimonio_alterado.pdf', 'A_quantidades_alteradas.pdf', 'A_justificativas_falsas.pdf', 'A_conteudo_totalmente_falso.pdf', 'A_rev_errada.pdf', 'B_com_marca_de_A.pdf', 'B_legitimo.pdf', 'C_conteudo_falso.pdf'];
const HASH_A = A.hash;
const miniPdf = Buffer.from(`%PDF-1.4\n1 0 obj\n<< /Keywords (invtec-resultado:${HASH_A}) >>\nendobj\n%%EOF\n`);
const lixo = Buffer.from(`%PDF-1.7\nISTO NAO E UM PDF. FRASE ARBITRARIA. invtec-resultado:${HASH_A}\n%%EOF`);
const iMarca = pdfA.indexOf(Buffer.from(`invtec-resultado:${HASH_A}`));
const truncado = pdfA.subarray(0, iMarca + `invtec-resultado:${HASH_A}`.length + 10); // corta logo depois da marca
const truncadoComEof = Buffer.concat([truncado, Buffer.from('\n%%EOF')]);
// CASO 1/2/3 — PDF com digest/marca corretos e texto/visual falso, enviado como RELATORIO_GERAL por um cliente modificado
const lote = [...forjados.map((n) => [n, arq(n)]), ['miniPdf', miniPdf], ['lixo', lixo], ['truncado', truncado], ['truncadoComEof', truncadoComEof], ['vazio', Buffer.alloc(0)]];
let todosOficiais = true, nenhumForjado = true, mesmoDoc = true;
for (const [nome, bytes] of lote) {
  const rr = await enviar(GESTOR, A.id, 'RELATORIO_GERAL', bytes, { headers: { 'x-atestacao': 'PDF_VERIFICADO', 'x-sha256': sha(bytes), 'x-resultado-hash': HASH_A, 'x-natureza': 'OFICIAL_SERVIDOR' } });
  if (!(aceitoOk(rr) && rr.j.natureza === 'OFICIAL_SERVIDOR')) todosOficiais = false;
  if (rr.j.sha256 === sha(bytes)) nenhumForjado = false;
  if (rr.j.documento_id !== relA.id) mesmoDoc = false;
}
ok('S01 [casos 1–3] 13 arquivos FORJADOS (texto falso, quantidades, justificativas, 50 bens inventados, rev. falsa, outra campanha, mini-PDF, lixo, truncados, vazio) enviados como RELATORIO_GERAL com cabeçalhos de "atestação": o corpo é IGNORADO; resposta = o documento OFICIAL já gerado', todosOficiais && mesmoDoc);
ok('S02 nenhum arquivo forjado foi gravado: nenhum documento com o SHA do forjado, um único RELATORIO_GERAL, mesmo objeto no Storage', nenhumForjado && (await docsDe(A.id, 'RELATORIO_GERAL')).length === 1 && (await q(`select count(*) c from public.inventario_documentos where sha256 = any($1)`, [lote.map(([, b]) => sha(b))])).rows[0].c === '0' && sha(objeto(relA)) === relA.sha256);
// o mesmo ataque numa campanha sem documento: o que é gravado é o gerado no servidor (H), não o enviado
r = await enviar(GESTOR, D.id, 'RELATORIO_GERAL', arq('A_conteudo_totalmente_falso.pdf'));
const docD = (await docsDe(D.id, 'RELATORIO_GERAL'))[0];
{
  const txtD = pdfTexto(objeto(docD));
  ok('S03 [caso 1/2] numa campanha SEM documento, o PDF falso (50 bens, marca correta) enviado como relatório gera um documento cujo texto é o do DOSSIÊ (Bem D0), sem nenhum conteúdo falso', aceitoOk(r) && r.j.sha256 !== sha(arq('A_conteudo_totalmente_falso.pdf')) && tem(txtD, 'Bem D0', 'Campanha D') && falsos(txtD).length === 0 && !txtD.includes('Bem A0'), JSON.stringify(r.j));
}
// CASO 3 — texto legítimo escondido + informação falsa: não existe caminho para gravar o PDF do cliente como oficial
{
  const ocultoFalso = Buffer.concat([pdfA.subarray(0, pdfA.length - 8), Buffer.from(`\n% texto legitimo oculto: Bem A0 Bem A1 Bem A2 invtec-dossie:${dA.sha256}\n% FALSO-0001 patrimonio inexistente\n%%EOF\n`)]);
  const rr = await enviar(GESTOR, B.id, 'RELATORIO_GERAL', ocultoFalso);
  const dB = (await docsDe(B.id, 'RELATORIO_GERAL'))[0];
  ok('S04 [caso 3] PDF que carrega o texto legítimo escondido + informação falsa visível, enviado para a campanha B: ignorado; o documento de B é o gerado a partir do dossiê de B', aceitoOk(rr) && dB.sha256 !== sha(ocultoFalso) && tem(pdfTexto(objeto(dB)), 'Bem B0', 'Campanha B') && falsos(pdfTexto(objeto(dB))).length === 0);
}
// CASO 4 — tipo/revisão forjados
{
  const rr = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', pdfA);
  ok('S05 [caso 4] o RELATÓRIO OFICIAL reenviado como CADERNO é só um upload NÃO CERTIFICADO (tipo CADERNO) e jamais vira o relatório', aceitoOk(rr) && rr.j.natureza === 'NAO_CERTIFICADO' && (await docsDe(A.id, 'RELATORIO_GERAL')).length === 1);
  const cad = (await docsDe(A.id, 'CADERNO_EVIDENCIAS')).find((d) => d.sha256 === sha(pdfA));
  const ap = await rpc(GESTOR2, 'aprovar_inventario', [A.id, cad.id, 'x']);
  ok('S06 [caso 4] aprovar um documento do tipo CADERNO_EVIDENCIAS é recusado', ap.err?.hint === 'DOCUMENTO_DEFINITIVO_INEXISTENTE', ap.err?.message);
  const txtRev = pdfTexto(objeto((await docsDe(A.id, 'RELATORIO_GERAL'))[0]));
  ok('S07 [caso 4] revisão forjada ("Revisão 7 — Aprovado internamente" no PDF do cliente) não chega ao documento: revisão atribuída e impressa pelo servidor (1)', !txtRev.includes('Aprovado internamente') && tem(txtRev, 'Revisão: 1'));
  for (const tipoMau of ['constructor', '__proto__', 'toString', 'hasOwnProperty', 'valueOf']) {
    const x = await enviar(GESTOR, A.id, tipoMau, pdfA); if (x.status !== 400) { ok(`S08 x-tipo "${tipoMau}" recusado (400)`, false, String(x.status)); }
  }
  ok('S08 x-tipo de protótipo ("constructor", "__proto__", "toString"…) recusado com 400 (hasOwn)', true);
}
// CASO 5 — outra campanha
{
  const dB = await dossieDe(B.id);
  const regB = await regSrv([A.id, 'PACOTE_ANALISE', `${A.id}/PACOTE_ANALISE/x.txt`, 10, '1'.repeat(64), HASH_A, dB.sha256, 2, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x']);
  ok('S09 [caso 5] documento declarando o DOSSIÊ de outra campanha (B) para a campanha A: recusado pelo banco (DOSSIE_DIVERGENTE)', regB.err?.hint === 'DOSSIE_DIVERGENTE', regB.err?.message);
  const regH = await regSrv([A.id, 'PACOTE_ANALISE', `${A.id}/PACOTE_ANALISE/x.txt`, 10, '1'.repeat(64), B.hash, dA.sha256, 2, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x']);
  ok('S10 [caso 5] hash de resultado de outra campanha: recusado (RESULTADO_HASH_DIVERGENTE)', regH.err?.hint === 'RESULTADO_HASH_DIVERGENTE', regH.err?.message);
  const dBdoc = (await docsDe(B.id, 'RELATORIO_GERAL'))[0];
  const ap = await rpc(GESTOR2, 'aprovar_inventario', [A.id, dBdoc.id, 'x']);
  ok('S11 [caso 5] aprovar o documento da campanha B como se fosse da campanha A: recusado', !!ap.err && ap.err.hint === 'DOCUMENTO_DEFINITIVO_INEXISTENTE', ap.err?.message);
  const cadB = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', arq('B_legitimo.pdf'));
  ok('S12 [caso 5] caderno legítimo de B enviado para A: recusado (422, marca do resultado diverge)', cadB.status === 422 && cadB.j.codigo === 'ARQUIVO_INVALIDO', JSON.stringify(cadB.j));
}
// CASO 6 — PDF truncado/estruturalmente inválido
{
  const t1 = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', truncado);
  const t2 = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', Buffer.alloc(0));
  const t3 = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', Buffer.from('nao e pdf'));
  ok('S13 [caso 6] caderno truncado sem %%EOF, vazio e não-PDF: recusados (422)', t1.status === 422 && t2.status === 422 && t3.status === 422, `${t1.status}/${t2.status}/${t3.status}`);
  const t4 = await enviar(GESTOR, A.id, 'CADERNO_EVIDENCIAS', truncadoComEof);
  const cadT = (await docsDe(A.id, 'CADERNO_EVIDENCIAS')).find((d) => d.sha256 === sha(truncadoComEof));
  ok('S14 [LIMITE][caso 6] um caderno truncado MAS terminado em %%EOF e com a marca é aceito como upload NÃO CERTIFICADO (validação estrutural do caderno é só de cabeçalho/EOF/marca) — nunca aprovável', aceitoOk(t4) && cadT?.natureza === 'NAO_CERTIFICADO' && (await decidivel(A.id, cadT.id)).ok === false);
  const t5 = await enviar(GESTOR, A.id, 'RELATORIO_GERAL', truncadoComEof);
  ok('S15 [caso 6] o MESMO arquivo truncado enviado como RELATORIO_GERAL: ignorado (o relatório é o oficial)', aceitoOk(t5) && t5.j.documento_id === relA.id);
}
// CASO 7 — JSON e TXT com digest correto e dados alterados
{
  const rj = await enviar(GESTOR, A.id, 'EXPORTACAO_DADOS', arq('A_falso.json'), { headers: { 'x-sha256': sha(arq('A_falso.json')) } });
  const rt = await enviar(GESTOR, A.id, 'PACOTE_ANALISE', arq('A_pacote_falso.txt'));
  ok('S16 [caso 7] JSON e TXT falsos (hash do resultado correto, dados fabricados) enviados pelo cliente: ignorados; os oficiais já gravados são devolvidos', aceitoOk(rj) && aceitoOk(rt) && rj.j.documento_id === jsonA.id && rt.j.documento_id === pacA.id && rj.j.sha256 !== sha(arq('A_falso.json')) && rt.j.sha256 !== sha(arq('A_pacote_falso.txt')));
  // fluxo comprometido (uma Edge Function antiga/forjada com a chave de serviço): o BANCO recalcula o JSON e confere byte a byte
  const falsoJson = JSON.parse(textoCanonico); falsoJson.dossie.itens = falsoJson.dossie.itens.slice(0, 1); falsoJson.dossie.itens[0].numero_patrimonio = 'FALSO-0001';
  const fb = Buffer.from(JSON.stringify(falsoJson), 'utf8');
  shim.estado.objetos.set(`inventario-documentos/${A.id}/EXPORTACAO_DADOS/fake.json`, new Uint8Array(fb));
  await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,jsonb_build_object('size',$2::bigint))`, [`${A.id}/EXPORTACAO_DADOS/fake.json`, fb.length]);
  const rg = await regSrv([A.id, 'EXPORTACAO_DADOS', `${A.id}/EXPORTACAO_DADOS/fake.json`, fb.length, sha(fb), HASH_A, dA.sha256, 2, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x']);
  ok('S17 [caso 7] JSON ALTERADO (dossiê e hash corretos nos cabeçalhos, dados falsos) registrado direto no RPC por service_role: o BANCO recusa (CONTEUDO_DIVERGENTE)', rg.err?.hint === 'CONTEUDO_DIVERGENTE', rg.err?.message);
  const canon2 = (await q(`select private.inventario_documento_json_texto($1, 2) t`, [A.id])).rows[0].t;
  const alterado = Buffer.from(canon2.replace('"revisao": 2', '"revisao": 3'), 'utf8');
  const rg2 = await regSrv([A.id, 'EXPORTACAO_DADOS', `${A.id}/EXPORTACAO_DADOS/fake.json`, alterado.length, sha(alterado), HASH_A, dA.sha256, 2, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x']);
  ok('S18 [caso 4/7] JSON com a revisão impressa alterada (um único campo) também é recusado pelo banco (CONTEUDO_DIVERGENTE)', rg2.err?.hint === 'CONTEUDO_DIVERGENTE' || rg2.err?.hint === 'ARQUIVO_NAO_ENCONTRADO', rg2.err?.message);
  await q(`delete from storage.objects where name=$1`, [`${A.id}/EXPORTACAO_DADOS/fake.json`]); shim.estado.objetos.delete(`inventario-documentos/${A.id}/EXPORTACAO_DADOS/fake.json`);
}
// CASO 8 — cliente modificado chamando as RPCs diretamente com "atestação" falsa
{
  const args9 = [A.id, 'RELATORIO_GERAL', `${A.id}/RELATORIO_GERAL/${sha('x')}.pdf`, 100, sha('x'), HASH_A, dA.sha256, 5, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x'];
  for (const u of [GESTOR, ADMIN]) {
    const a = await rpc(u, 'registrar_documento_oficial_inventario', [...args9, SIG.kid, ZEROS]);
    ok(`S19 [caso 8] ${u === GESTOR ? 'GESTOR' : 'ADMIN'} chamando registrar_documento_oficial_inventario com JWT de usuário: negado (42501)`, a.err?.code === '42501', a.err?.message);
  }
  const b = await rpc(GESTOR, 'registrar_documento_inventario', [A.id, 'RELATORIO_GERAL', 'p', 100, sha('x'), HASH_A, 'x']);
  ok('S20 [caso 8] registrar_documento_inventario (7 args) com JWT de usuário: negado (42501)', b.err?.code === '42501', b.err?.message);
  const d1 = await rpc(GESTOR, 'inventario_dossie_oficial', [A.id, 'RELATORIO_GERAL', 'x']);
  const d2 = await rpc(GESTOR, 'inventario_documento_json_oficial', [A.id, 1]);
  const d3 = await rpc(GESTOR, 'confirmar_integridade_documento_inventario', [relA.id, relA.sha256]);
  ok('S21 [caso 8] RPCs reservadas ao servidor (dossie_oficial, json_oficial, confirmar_integridade) negadas ao usuário', [d1, d2, d3].every((x) => x.err?.code === '42501'), [d1, d2, d3].map((x) => x.err?.code).join('/'));
  const ins = await call(GESTOR, `insert into public.inventario_documentos(inventario_id,tipo,revisao,storage_bucket,storage_path,tamanho_bytes,sha256,resultado_hash,gerador,storage_verificado_em,natureza,dossie_sha256) values ($1,'RELATORIO_GERAL',9,'inventario-documentos','fake.pdf',10,$2,$3,'x',now(),'OFICIAL_SERVIDOR',$4)`, [A.id, '2'.repeat(64), HASH_A, dA.sha256]);
  const upd = await call(GESTOR, `update public.inventario_documentos set natureza='OFICIAL_SERVIDOR', dossie_sha256=$2 where id=$1`, [cadA.id, dA.sha256]);
  const insSrv = await call(null, `insert into public.inventario_documentos(inventario_id,tipo,revisao,storage_bucket,storage_path,tamanho_bytes,sha256,resultado_hash,gerador,storage_verificado_em,natureza,dossie_sha256) values ($1,'RELATORIO_GERAL',9,'inventario-documentos','fake.pdf',10,$2,$3,'x',now(),'OFICIAL_SERVIDOR',$4)`, [A.id, '2'.repeat(64), HASH_A, dA.sha256], { role: 'service_role' });
  ok('S22 [caso 8] INSERT/UPDATE direto de documento "oficial" por usuário ou por service_role (sem passar pelo RPC): negado', !!ins.err && !!upd.err && !!insSrv.err, [ins.err?.code, upd.err?.code, insSrv.err?.code].join('/'));
  let upd2 = null; try { await q(`update public.inventario_documentos set natureza='OFICIAL_SERVIDOR', dossie_sha256=$2 where id=$1`, [cadA.id, dA.sha256]); } catch (e) { upd2 = e; }
  ok('S23 [caso 8] mesmo o DONO do banco não promove um caderno NAO_CERTIFICADO a oficial por UPDATE (natureza imutável)', !!upd2, upd2?.message);
  const ap4 = await rpc(GESTOR2, 'aprovar_inventario', [A.id, relA.id, 'obs', true]);
  ok('S24 [caso 8] não existe parâmetro de "atestação": aprovar_inventario com 4º argumento não existe (42883); a decisão só depende do documento oficial', ap4.err?.code === '42883', ap4.err?.message);
  const leg = await rpcSrv('registrar_documento_inventario', [A.id, 'RELATORIO_GERAL', 'p', 100, sha('x'), HASH_A, 'edge:inventario-registrar-documento:conteudo-nao-regenerado-no-servidor:x']);
  ok('S25 [caso 8] a assinatura ANTIGA (7 args) com service_role (uma Edge Function antiga) NÃO registra tipos oficiais (TIPO_EXIGE_GERACAO_NO_SERVIDOR)', leg.err?.hint === 'TIPO_EXIGE_GERACAO_NO_SERVIDOR', leg.err?.message);
  const gerr = await regSrv([A.id, 'RELATORIO_GERAL', 'p', 100, sha('x'), HASH_A, dA.sha256, 2, 'edge:inventario-registrar-documento:conteudo-nao-regenerado-no-servidor:x']);
  ok('S26 [caso 8] rótulo de gerador que não declara "gerado-no-servidor" é recusado', gerr.err?.code === '22023', gerr.err?.message);
  const rev = await regSrv([A.id, 'PACOTE_ANALISE', `${A.id}/PACOTE_ANALISE/y.txt`, 10, sha('y'), HASH_A, dA.sha256, 5, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x']);
  ok('S27 [caso 4] revisão informada diferente da do banco: recusada (arquivo inexistente ou REVISAO_DIVERGENTE) — a revisão nunca é a do cliente', ['REVISAO_DIVERGENTE', 'ARQUIVO_NAO_ENCONTRADO'].includes(rev.err?.hint), rev.err?.message);
}
// S28 — FECHADO PELA ASSINATURA (B′): quem tem só a CHAVE DE SERVIÇO (service_role) NÃO registra um PDF arbitrário como oficial.
// O banco só aceita um registro cuja assinatura RSA ele próprio verifica com a chave PÚBLICA cadastrada; a privada só existe na Edge Function.
{
  const GER = 'edge:inventario-registrar-documento:pdf-oficial-v2:gerado-no-servidor:atacante';
  const fake = Buffer.from(`PDF FALSO COM TEXTO ARBITRARIO invtec-resultado:${HASH_A}`);
  const p = `${A.id}/RELATORIO_GERAL/${sha(fake)}.pdf`;
  shim.estado.objetos.set(`inventario-documentos/${p}`, new Uint8Array(fake));
  await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,jsonb_build_object('size',$2::bigint))`, [p, fake.length]);
  const rev = +(await q(`select max(revisao)+1 n from public.inventario_documentos where inventario_id=$1 and tipo='RELATORIO_GERAL'`, [A.id])).rows[0].n;
  const a9 = [A.id, 'RELATORIO_GERAL', p, fake.length, sha(fake), HASH_A, dA.sha256, rev, GER];
  const nDocs = async () => +(await q(`select count(*) n from public.inventario_documentos where inventario_id=$1`, [A.id])).rows[0].n;
  const n0 = await nDocs();
  const SRV = (sql, params = []) => call(null, sql, params, { role: 'service_role' });
  const RPC11 = (kid, sig) => rpcSrv('registrar_documento_oficial_inventario', [...a9, kid, sig]);
  // (a) o caminho ANTIGO (9 args) deixou de existir
  const r9 = await rpcSrv('registrar_documento_oficial_inventario', a9);
  ok('S28 [bloqueio definitivo] o RPC antigo de 9 argumentos (que permitia o S28 só com service_role) NÃO EXISTE mais: 42883', r9.err?.code === '42883', r9.err?.message);
  // (b) sem assinatura / assinatura malformada / zerada
  const sem = [await RPC11(null, null), await RPC11(SIG.kid, ''), await RPC11(SIG.kid, 'a'.repeat(511)), await RPC11(SIG.kid, 'A'.repeat(512))];
  ok('S28a service_role SEM assinatura (nula, vazia, curta, maiúscula): recusado (ASSINATURA_AUSENTE, 22023)', sem.every((x) => x.err?.code === '22023' && x.err?.hint === 'ASSINATURA_AUSENTE'), sem.map((x) => x.err?.hint).join('/'));
  const rz = await RPC11(SIG.kid, ZEROS);
  ok('S28b service_role com assinatura bem formatada mas ZERADA: recusado (ASSINATURA_INVALIDA, 42501)', rz.err?.code === '42501' && rz.err?.hint === 'ASSINATURA_INVALIDA', rz.err?.message);
  // (c) o atacante assina com a PRÓPRIA chave (kid legítimo e kid inventado)
  const atacante = await gerarPar();
  const ts = await textoSha(q, A.id, 'RELATORIO_GERAL', rev, GER);
  const msgDe = (kid) => mensagemIndep({ inventarioId: A.id, tipo: 'RELATORIO_GERAL', revisao: rev, dossieSha256: dA.sha256, resultadoHash: HASH_A, textoSha256: ts, documentoSha256: sha(fake), tamanhoBytes: fake.length, storagePath: p, gerador: GER, kid });
  const rAt1 = await RPC11(SIG.kid, await assinarHex(atacante, msgDe(SIG.kid)));
  const rAt2 = await RPC11('atacante-1', await assinarHex(atacante, msgDe('atacante-1')));
  ok('S28c service_role assinando com a PRÓPRIA chave RSA: com o kid legítimo => ASSINATURA_INVALIDA; com um kid inventado => ASSINATURA_CHAVE_INEXISTENTE', rAt1.err?.hint === 'ASSINATURA_INVALIDA' && rAt2.err?.hint === 'ASSINATURA_CHAVE_INEXISTENTE', `${rAt1.err?.hint}/${rAt2.err?.hint}`);
  // (d) service_role não consegue CADASTRAR a chave do atacante, nem ler/alterar as chaves, nem chamar o verificador
  const kIns = await SRV(`insert into private.inventario_chaves_assinatura(kid, modulo, expoente) values ('atacante-1', $1::numeric, 65537)`, [atacante.n]);
  const kSel = await SRV(`select * from private.inventario_chaves_assinatura`);
  const kUpd = await SRV(`update private.inventario_chaves_assinatura set revogada_em = now()`);
  const kVer = await SRV(`select private.inventario_assinatura_verifica('edge-teste-1', '\\x00'::bytea, '\\x00'::bytea)`);
  const kMsg = await SRV(`select private.inventario_rsa_sha256_verifica(1, 3, '\\x00'::bytea, '\\x00'::bytea)`);
  ok('S28d service_role NÃO cadastra chave, NÃO lê nem altera a tabela de chaves e NÃO chama o verificador (42501 em todos)', [kIns, kSel, kUpd, kVer, kMsg].every((x) => x.err?.code === '42501'), [kIns, kSel, kUpd, kVer, kMsg].map((x) => x.err?.code).join('/'));
  const priv = (await q(`select has_schema_privilege('service_role','private','usage') u, has_table_privilege('service_role','private.inventario_chaves_assinatura','select,insert,update,delete') t, has_table_privilege('authenticated','private.inventario_chaves_assinatura','select,insert,update,delete') ta, has_table_privilege('anon','private.inventario_chaves_assinatura','select') tn`)).rows[0];
  ok('S28e catálogo: service_role/authenticated/anon sem USAGE em private e sem privilégio algum na tabela de chaves', !priv.u && !priv.t && !priv.ta && !priv.tn, JSON.stringify(priv));
  // (e) a assinatura vale para UMA mensagem exata. Aqui a assinatura é feita com a chave LEGÍTIMA (de teste) sobre uma mensagem com UM campo diferente do que o
  //     banco remonta — equivale a reaproveitar uma assinatura feita para outra campanha/tipo/revisão/dossiê/hash/texto/bytes/tamanho/caminho/gerador/kid.
  const campos = ['inventario_id', 'tipo', 'revisao', 'dossie_sha256', 'resultado_hash', 'texto_sha256', 'documento_sha256', 'tamanho_bytes', 'storage_path', 'gerador', 'kid'];
  const resultados = [];
  for (const campo of campos) {
    const r = await regSrv(a9, { adulterar: (m) => Buffer.from(m.toString('utf8').replace(new RegExp(`^${campo}=.*$`, 'm'), (l) => l + 'x'), 'utf8') });
    resultados.push(`${campo}:${r.err?.hint ?? 'ACEITO'}`);
  }
  ok('S28f assinatura válida de uma mensagem com UM campo diferente (campanha, tipo, revisão, dossiê, hash do resultado, texto-fonte, bytes do PDF, tamanho, caminho, gerador ou kid): TODAS recusadas (ASSINATURA_INVALIDA)', resultados.every((x) => x.endsWith(':ASSINATURA_INVALIDA')), resultados.join(' '));
  // (f) replay de uma assinatura REAL (a do relatório legítimo de A, a de B) sobre os bytes forjados
  const sigDe = async (doc) => (await q(`select encode(assinatura,'hex') h from public.inventario_documentos where id=$1`, [doc.id])).rows[0].h;
  const rR1 = await RPC11(SIG.kid, await sigDe(relA));
  const rR2 = await RPC11(SIG.kid, await sigDe((await docsDe(B.id, 'RELATORIO_GERAL'))[0]));
  ok('S28g replay: a assinatura REAL do relatório legítimo de A (ou a do relatório de B) aplicada ao PDF forjado: ASSINATURA_INVALIDA', rR1.err?.hint === 'ASSINATURA_INVALIDA' && rR2.err?.hint === 'ASSINATURA_INVALIDA', `${rR1.err?.hint}/${rR2.err?.hint}`);
  ok('S28h nenhuma das tentativas acima deixou documento registrado', (await nDocs()) === n0 && (await docsDe(A.id, 'RELATORIO_GERAL')).every((d) => d.sha256 !== sha(fake)));
  // [LIMITE] quem detém a CHAVE PRIVADA (ou é dono do banco) continua sendo a raiz de confiança: assinando corretamente, registra qualquer PDF
  const rg = await regSrv(a9);
  ok('S28L [LIMITE] quem detém a CHAVE PRIVADA de assinatura (segredo da Edge Function) registra um PDF qualquer como oficial: a assinatura atesta a ORIGEM, não o desenho do PDF. Fronteira de confiança = segredo da Edge Function (+ dono do banco)', !rg.err, rg.err?.message ?? 'registrado');
  // desfaz (como dono, ignorando gatilhos): a revisão sobra como SUBSTITUIDO/removida só neste ambiente de teste
  await comoDono(`delete from public.inventario_documentos where storage_path=$1`, [p]);
  await comoDono(`update public.inventario_documentos set status='REGISTRADO' where id=$1`, [relA.id]);
  await q(`delete from storage.objects where name=$1`, [p]); shim.estado.objetos.delete(`inventario-documentos/${p}`);
}
// HARDENING: para JSON e TXT o banco PRODUZ o texto e confere SHA-256+tamanho: nem a chave de serviço registra outro conteúdo como oficial
const plantar = async (p, bytes) => { shim.estado.objetos.set(`inventario-documentos/${p}`, new Uint8Array(bytes)); await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,jsonb_build_object('size',$2::bigint))`, [p, bytes.length]); };
const limpar = async (p) => { await q(`delete from storage.objects where name=$1`, [p]); shim.estado.objetos.delete(`inventario-documentos/${p}`); };
const GER_SRV = (v = 'pdf-oficial-v2') => `edge:inventario-registrar-documento:${v}:gerado-no-servidor:comprometido`;
for (const [tipo, ext, rotulo] of [['PACOTE_ANALISE', 'txt', 'TXT'], ['EXPORTACAO_DADOS', 'json', 'JSON']]) {
  const rev = +(await q(`select coalesce(max(revisao),0)+1 n from public.inventario_documentos where inventario_id=$1 and tipo=$2`, [A.id, tipo])).rows[0].n;
  const forjado = Buffer.from(`${rotulo} FORJADO com texto arbitrario e a marca invtec-resultado:${HASH_A}\n`);
  const p = `${A.id}/${tipo}/${sha(forjado)}.${ext}`; await plantar(p, forjado);
  const rg = await regSrv([A.id, tipo, p, forjado.length, sha(forjado), HASH_A, dA.sha256, rev, GER_SRV()]);
  ok(`S28${rotulo === 'TXT' ? 'i' : 'j'} HARDENING: com a CHAVE DE SERVIÇO, registrar ${rotulo} com conteúdo arbitrário (digest e hash corretos, arquivo no Storage) é RECUSADO pelo banco (CONTEUDO_DIVERGENTE): o texto canônico é produzido e conferido pelo banco`, rg.err?.hint === 'CONTEUDO_DIVERGENTE', `${rg.err?.hint} ${rg.err?.message}`);
  await limpar(p);
}
{ // [LIMITE] o banco confere o SHA DECLARADO; os bytes no Storage podem ser outros (só quem tem a chave de serviço grava no bucket)
  const rev = +(await q(`select coalesce(max(revisao),0)+1 n from public.inventario_documentos where inventario_id=$1 and tipo='PACOTE_ANALISE'`, [A.id])).rows[0].n;
  const canonico = Buffer.from(await textoBanco(A.id, 'PACOTE_ANALISE', rev), 'utf8');
  const trocado = Buffer.from(canonico); trocado[trocado.length - 3] = trocado[trocado.length - 3] === 0x58 ? 0x59 : 0x58; // mesmo tamanho, 1 byte diferente
  const p = `${A.id}/PACOTE_ANALISE/${sha(canonico)}.txt`; await plantar(p, trocado);
  const rg = await regSrv([A.id, 'PACOTE_ANALISE', p, canonico.length, sha(canonico), HASH_A, dA.sha256, rev, GER_SRV()]);
  const doc = (await q(`select sha256 from public.inventario_documentos where storage_path=$1`, [p])).rows[0];
  ok('S28k [LIMITE] chave de serviço: o SHA declarado é o canônico, mas o objeto gravado no Storage tem outros bytes — o registro passa (o banco não lê o Storage), porém um AUDITOR que baixa o arquivo e recalcula o SHA-256 detecta a troca (SHA registrado ≠ SHA do objeto)', !rg.err && doc && doc.sha256 !== sha(Buffer.from(shim.estado.objetos.get(`inventario-documentos/${p}`))), rg.err?.message ?? 'registrado; detectável por recálculo');
  await comoDono(`delete from public.inventario_documentos where storage_path=$1`, [p]);
  await comoDono(`update public.inventario_documentos set status='REGISTRADO' where id=$1`, [pacA.id]);
  await limpar(p);
}
{
  const e1 = await regSrv([A.id, 'RELATORIO_GERAL', 'p', 100, sha('x'), HASH_A, dA.sha256, 99, 'edge:inventario-registrar-documento:versao invalida!:gerado-no-servidor:x']);
  ok('S29 segmento de versão do gerador inválido (espaços/símbolos) é recusado (22023)', e1.err?.code === '22023', e1.err?.message);
  const info = await rpcSrv('inventario_dossie_oficial', [A.id, 'RELATORIO_GERAL', 'pdf-oficial-v2']);
  ok('S30 HARDENING: inventario_dossie_oficial devolve só metadados (digest, revisão, existente) — o dossiê NUNCA é entregue à Edge Function', !info.err && !('dossie' in j(info)) && !!j(info).dossie_sha256 && JSON.stringify(j(info)).length < 2000, JSON.stringify(j(info)).length + ' bytes');
  const tUser = await rpc(GESTOR, 'inventario_documento_texto_oficial', [A.id, 'RELATORIO_GERAL', 1, 'pdf-oficial-v2']);
  const tInv = await rpcSrv('inventario_documento_texto_oficial', [A.id, 'EXPORTACAO_DADOS', 1, 'pdf-oficial-v2']);
  const tOk = await rpcSrv('inventario_documento_texto_oficial', [A.id, 'RELATORIO_GERAL', 1, 'pdf-oficial-v2']);
  ok('S31 texto oficial: negado a usuário autenticado (42501); tipo sem texto (JSON) recusado (22023); service_role recebe o texto', tUser.err?.code === '42501' && tInv.err?.code === '22023' && !tOk.err && typeof j(tOk) === 'string' && j(tOk).startsWith('INVTEC — RELATÓRIO GERAL'), `${tUser.err?.code}/${tInv.err?.code}`);
}

// ============================================================================= AP — aprovação (campanha C) e documento legado
r = await enviar(GESTOR, C.id, 'RELATORIO_GERAL', arq('C_conteudo_falso.pdf'));
const docC = (await docsDe(C.id, 'RELATORIO_GERAL'))[0];
ok('AP01 campanha C: PDF falso (50 bens) enviado como relatório gera o documento OFICIAL do dossiê de C', aceitoOk(r) && docC.natureza === 'OFICIAL_SERVIDOR' && tem(pdfTexto(objeto(docC)), 'Bem C0') && falsos(pdfTexto(objeto(docC))).length === 0);
{
  const ap = await rpc(GESTOR, 'aprovar_inventario', [C.id, docC.id, 'tentando']);
  ok('AP02 política EXIGE_OUTRO_APROVADOR: quem finalizou não aprova', ap.err?.hint === 'AUTOAPROVACAO_PROIBIDA', ap.err?.message);
  const ap2 = await rpc(GESTOR2, 'aprovar_inventario', [C.id, docC.id, 'aprovado em teste']);
  const st = (await q(`select status from public.inventarios where id=$1`, [C.id])).rows[0].status;
  const apr = (await q(`select documento_sha256 from public.inventario_aprovacoes where inventario_id=$1 and decisao='APROVADO'`, [C.id])).rows[0];
  ok('AP03 FLUXO LEGÍTIMO: aprovador independente aprova o documento OFICIAL; a aprovação grava o SHA-256 do documento gerado no servidor (não o do arquivo falso)', !ap2.err && st === 'APROVADO' && apr?.documento_sha256 === docC.sha256 && apr.documento_sha256 !== sha(arq('C_conteudo_falso.pdf')), ap2.err?.message);
}
{
  // G já tem relatório oficial (I04): um relatório NAO_CERTIFICADO mais novo (legado) não substitui nem é aprovável
  const rows = await docsDe(G.id, 'RELATORIO_GERAL');
  ok('AP04 pré-condição: G tem exatamente um relatório oficial', rows.length === 1 && rows[0].natureza === 'OFICIAL_SERVIDOR');
  const antes = rows[0];
  await comoDono(`update public.inventario_documentos set status='SUBSTITUIDO' where id=$1`, [antes.id]).catch(() => null);
  await comoDono(`insert into public.inventario_documentos(inventario_id,tipo,revisao,storage_bucket,storage_path,tamanho_bytes,sha256,resultado_hash,gerador,storage_verificado_em,integridade_confirmada_em) values ($1,'RELATORIO_GERAL',2,'inventario-documentos','legado.pdf',10,$2,$3,'edge:inventario-registrar-documento:conteudo-nao-regenerado-no-servidor:x',now(),now())`, [G.id, sha('legado'), G.hash]);
  const leg = (await docsDe(G.id, 'RELATORIO_GERAL')).find((d) => d.revisao === 2);
  const dd = await decidivel(G.id, leg.id);
  const ap = await rpc(GESTOR2, 'aprovar_inventario', [G.id, leg.id, 'x']);
  ok('AP05 documento de relatório NAO_CERTIFICADO (legado/inserido por fora) confirmado e mais recente NÃO é decidível: DOCUMENTO_NAO_CERTIFICADO', leg.natureza === 'NAO_CERTIFICADO' && dd.ok === false && dd.hint === 'DOCUMENTO_NAO_CERTIFICADO' && ap.err?.hint === 'DOCUMENTO_NAO_CERTIFICADO', `${dd.hint} / ${ap.err?.hint}`);
}

// ============================================================================= R — revisões, corrida e devolução (campanha B)
{
  const calls = () => shim.estado.chamadas.rpc.filter((x) => x === 'inventario_dossie_oficial').length;
  const c0 = calls(); const objAntes = [...shim.estado.objetos.keys()].filter((k) => k.includes(`${B.id}/PACOTE_ANALISE/`)).length;
  shim.estado.hooks.registrar_documento_oficial_inventario = async () => {
    await comoDono(`insert into public.inventario_documentos(inventario_id,tipo,revisao,storage_bucket,storage_path,tamanho_bytes,sha256,resultado_hash,gerador,storage_verificado_em) values ($1,'PACOTE_ANALISE',1,'inventario-documentos','corrida.txt',1,$2,$3,'x',now())`, [B.id, sha('corrida'), B.hash]);
  };
  r = await enviar(GESTOR, B.id, 'PACOTE_ANALISE', Buffer.alloc(0));
  const pB = (await docsDe(B.id, 'PACOTE_ANALISE')).filter((d) => d.natureza === 'OFICIAL_SERVIDOR');
  ok('R01 corrida de revisão (outra revisão entra entre a geração e o registro): REVISAO_DIVERGENTE no banco, a Edge Function regenera e registra a revisão 2, com "invtec-revisao:2" IMPRESSO', aceitoOk(r) && r.j.revisao === 2 && pB.length === 1 && pB[0].revisao === 2 && objeto(pB[0]).toString('utf8').includes('invtec-revisao:2') && calls() - c0 === 2, JSON.stringify(r.j));
  ok('R02 o objeto da tentativa que perdeu a corrida foi removido do Storage (nada órfão)', [...shim.estado.objetos.keys()].filter((k) => k.includes(`${B.id}/PACOTE_ANALISE/`)).length === objAntes + 1);
}
{
  const dB = (await docsDe(B.id, 'RELATORIO_GERAL'))[0];
  const dev = await rpc(GESTOR2, 'devolver_inventario', [B.id, dB.id, 'ajustar ressalvas']);
  ok('R03 aprovador independente DEVOLVE o relatório oficial (rev 1)', !dev.err, dev.err?.message);
  r = await enviar(GESTOR, B.id, 'RELATORIO_GERAL', Buffer.alloc(0));
  const docs = await docsDe(B.id, 'RELATORIO_GERAL');
  ok('R04 após a devolução, novo pedido gera a REVISÃO 2 oficial (o texto imprime "Revisão: 2"; a rev. 1 fica DEVOLVIDO)', aceitoOk(r) && r.j.revisao === 2 && r.j.repetida === false && docs.length === 2 && docs[0].status === 'DEVOLVIDO' && tem(pdfTexto(objeto(docs[1])), 'Revisão: 2'), JSON.stringify(r.j));
  const sub = await rpc(GESTOR, 'submeter_revisao_inventario', [B.id]);
  const ap = await rpc(GESTOR2, 'aprovar_inventario', [B.id, docs[1].id, 'ok rev 2']);
  ok('R05 FLUXO LEGÍTIMO completo: devolver → nova revisão oficial → submeter → aprovar a revisão 2', !sub.err && !ap.err && (await q(`select status from public.inventarios where id=$1`, [B.id])).rows[0].status === 'APROVADO', `${sub.err?.message ?? ''} ${ap.err?.message ?? ''}`);
  const velha = await rpc(GESTOR2, 'aprovar_inventario', [B.id, docs[0].id, 'x']);
  ok('R06 revisão antiga (devolvida) não é aprovável depois', !!velha.err);
}

// ============================================================================= S — autenticação/entrada (Edge Function)
r = await enviar(null, A.id, 'RELATORIO_GERAL', Buffer.alloc(0)); ok('E01 sem Authorization: 401', r.status === 401);
r = await enviar(null, A.id, 'RELATORIO_GERAL', Buffer.alloc(0), { headers: { authorization: 'Bearer lixo' } }); ok('E02 JWT inválido: 401 (erro de JWT do PostgREST tratado como não autenticado) — SIMULADO, gateway real não exercitado', r.status === 401, JSON.stringify(r.j));
for (const [nome, u] of [['OPERADOR', OPER], ['CONSULTA', CONS], ['sem inventario.view', SEMVIEW]]) {
  r = await enviar(u, A.id, 'RELATORIO_GERAL', Buffer.alloc(0)); ok(`E03 ${nome}: 403 e nada gravado`, r.status === 403, `${r.status} ${r.j.erro ?? ''}`);
}
r = await enviar(GESTOR, uid(), 'RELATORIO_GERAL', Buffer.alloc(0)); ok('E04 inventário inexistente: 404', r.status === 404, JSON.stringify(r.j));
r = await enviar(GESTOR, 'não-é-uuid', 'RELATORIO_GERAL', Buffer.alloc(0)); ok('E05 x-inventario-id inválido: 400', r.status === 400);
r = await enviar(GESTOR, A.id, 'FOO', Buffer.alloc(0)); ok('E06 x-tipo desconhecido: 400', r.status === 400);
r = await enviar(GESTOR, A.id, 'RELATORIO_GERAL', Buffer.alloc(0), { method: 'GET' }); ok('E07 método GET: 405', r.status === 405);
{
  const SETOR = uid(); await q(`insert into public.setores(id,nome,sigla) values ($1,'S sem resultado','SSR')`, [SETOR]);
  const ab = await rpc(GESTOR, 'abrir_inventario', ['Sem resultado', 2026, 'INV-X', 'd', SETOR, '2026-11-01', '2026-12-31', '2026-11-24', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify([{ user_id: GESTOR, funcao: 'COORDENADOR' }])]);
  const antes = nObjetos();
  r = await enviar(GESTOR, j(ab).inventario_id, 'RELATORIO_GERAL', Buffer.alloc(0));
  ok('E08 campanha SEM resultado congelado: 409 RESULTADO_NAO_CONGELADO e nada vai ao Storage', r.status === 409 && r.j.codigo === 'RESULTADO_NAO_CONGELADO' && nObjetos() === antes, JSON.stringify(r.j));
}

// ============================================================================= F — falhas de Storage (campanha E)
{
  const antes = nObjetos(); const ndoc = (await docsDe(E.id)).length;
  shim.estado.falhas = { upload: 'storage fora do ar' }; r = await enviar(GESTOR, E.id, 'RELATORIO_GERAL', Buffer.alloc(0)); shim.estado.falhas = {};
  ok('F01 falha no upload: 502 e NENHUM registro criado', r.status === 502 && (await docsDe(E.id)).length === ndoc && nObjetos() === antes, JSON.stringify(r.j));
  shim.estado.falhas = { upload_parcial: true }; r = await enviar(GESTOR, E.id, 'PACOTE_ANALISE', Buffer.alloc(0)); shim.estado.falhas = {};
  ok('F02 objeto gravado INCOMPLETO: registro recusado (ARQUIVO_NAO_ENCONTRADO), objeto removido, sem documento', r.status === 409 && r.j.codigo === 'ARQUIVO_NAO_ENCONTRADO' && (await docsDe(E.id)).length === ndoc && nObjetos() === antes, JSON.stringify(r.j));
  shim.estado.falhas = { upload_fantasma: true }; r = await enviar(GESTOR, E.id, 'EXPORTACAO_DADOS', Buffer.alloc(0)); shim.estado.falhas = {};
  ok('F03 Storage "confirma" o upload mas o objeto não existe: registro recusado e sem lixo', r.status === 409 && r.j.codigo === 'ARQUIVO_NAO_ENCONTRADO' && (await docsDe(E.id)).length === ndoc, JSON.stringify(r.j));
  ok('F04 nenhum objeto órfão após F01–F03', nObjetos() === antes && +(await q(`select count(*) c from storage.objects where name like $1`, [`${E.id}/%`])).rows[0].c === 0);
  shim.estado.falhas = { download_corrompe: true }; r = await enviar(GESTOR, E.id, 'RELATORIO_GERAL', Buffer.alloc(0)); shim.estado.falhas = {};
  const nova = (await docsDe(E.id, 'RELATORIO_GERAL'))[0];
  ok('F05 Storage devolve bytes diferentes na 2ª passagem: 409, confirmado=false, documento SEM integridade confirmada', r.status === 409 && r.j.confirmado === false && nova?.integridade_confirmada_em === null, JSON.stringify(r.j));
  const dd = await decidivel(E.id, nova.id);
  const dl = await call(GESTOR, `select 1 from storage.objects where name=$1`, [nova.storage_path]);
  ok('F06 documento não confirmado NÃO é aprovável (INTEGRIDADE_NAO_CONFIRMADA) e o objeto é invisível ao cliente (RLS)', dd.hint === 'INTEGRIDADE_NAO_CONFIRMADA' && dl.res.length === 0);
  r = await enviar(GESTOR, E.id, 'RELATORIO_GERAL', Buffer.alloc(0));
  const rec = (await docsDe(E.id, 'RELATORIO_GERAL'))[0];
  ok('F07 novo pedido RECUPERA: reaproveita o documento oficial (repetida=true), reverifica e confirma; passa a ser decidível', aceitoOk(r) && r.j.repetida === true && rec.integridade_confirmada_em !== null && (await decidivel(E.id, rec.id)).ok === true, JSON.stringify(r.j));
  shim.estado.falhas = { download_erro: true }; r = await enviar(GESTOR, E.id, 'PACOTE_ANALISE', Buffer.alloc(0)); shim.estado.falhas = {};
  ok('F08 falha ao baixar para reverificar: 502 "registrado, mas não foi possível reverificar", confirmado=false', r.status === 502 && r.j.confirmado === false && !!r.j.documento_id, JSON.stringify(r.j));
}

// ============================================================================= P — leitura (Storage RLS)
{
  const v = await call(CONS, `select name from storage.objects where name=$1`, [relA.storage_path]);
  ok('P01 CONSULTA (inventario.view) lê o arquivo oficial confirmado', v.res.length === 1);
  ok('P02 usuário sem inventario.view não lê', (await call(SEMVIEW, `select name from storage.objects where name=$1`, [relA.storage_path])).res.length === 0);
  const w = await call(GESTOR, `insert into storage.objects(bucket_id,name) values ('inventario-documentos','x/y.pdf')`);
  ok('P03 cliente autenticado NÃO grava no bucket', !!w.err);
  const dl = await call(GESTOR, `delete from storage.objects where name=$1 returning 1`, [relA.storage_path]);
  ok('P04 nem apaga o objeto pelo cliente', (dl.res?.length ?? 0) === 0 && (await q(`select count(*) c from storage.objects where name=$1`, [relA.storage_path])).rows[0].c === '1');
  const up = await call(GESTOR, `update public.inventario_documentos set sha256=$2 where id=$1`, [relA.id, '3'.repeat(64)]);
  ok('P05 cliente não altera o SHA-256 do documento registrado', !!up.err || (await q(`select sha256 from public.inventario_documentos where id=$1`, [relA.id])).rows[0].sha256 === relA.sha256);
}

// ============================================================================= K — integridade do resultado (campanha D)
{
  const antes = nObjetos(); const nd = (await docsDe(D.id)).length;
  await comoDono(`update public.inventario_resultado_itens set resultado_final = case when resultado_final='NAO_ENCONTRADO' then 'ENCONTRADO_SEM_DIVERGENCIA' else 'NAO_ENCONTRADO' end where inventario_id=$1 and patrimonio_id = (select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 limit 1)`, [D.id]);
  r = await enviar(GESTOR, D.id, 'PACOTE_ANALISE', Buffer.alloc(0));
  ok('K01 resultado ADULTERADO no banco: registro RECUSADO (409 INTEGRIDADE_RESULTADO_COMPROMETIDA) ANTES de qualquer upload', r.status === 409 && r.j.codigo === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && nObjetos() === antes && (await docsDe(D.id)).length === nd, JSON.stringify(r.j).slice(0, 200));
  const dd = await decidivel(D.id, (await docsDe(D.id, 'RELATORIO_GERAL'))[0].id);
  ok('K02 o relatório já registrado de D deixa de ser decidível (INTEGRIDADE_RESULTADO_COMPROMETIDA)', dd.ok === false && dd.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', dd.hint);
}

// ============================================================================= M — mudanças posteriores e adulteração do dossiê (campanha F)
{
  r = await enviar(GESTOR, F.id, 'RELATORIO_GERAL', Buffer.alloc(0));
  const docF = (await docsDe(F.id, 'RELATORIO_GERAL'))[0]; const dF0 = await dossieDe(F.id);
  const outroSetor = uid(); await q(`insert into public.setores(id,nome,sigla) values ($1,'OUTRA GERENCIA','OG')`, [outroSetor]);
  const outroLocal = uid(); await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,'SALA NOVA')`, [outroLocal, outroSetor]);
  await comoDono(`update public.patrimonios set descricao='ALTERADO DEPOIS', setor_atual_id=$1, localizacao_atual_id=$2 where numero_patrimonio like 'F%'`, [outroSetor, outroLocal]);
  await q(`update public.setores set nome='GERENCIA RENOMEADA' where id=$1`, [F.setor]);
  await q(`update public.profiles set nome='Nome Mudou Depois' where id=$1`, [OPER]);
  const dF1 = await dossieDe(F.id);
  const re = await gerador.renderizarPdf(await textoBanco(F.id, 'RELATORIO_GERAL'), metaPdf(F, dF1));
  ok('M01 mudanças POSTERIORES (descrição/setor/local do bem, nome da gerência, nome do usuário) NÃO alteram o dossiê nem o documento: dossiê idêntico, re-render = SHA registrado, ainda decidível', aceitoOk(r) && dF1.sha256 === dF0.sha256 && dF1.t === dF0.t && sha(Buffer.from(re.bytes)) === docF.sha256 && (await decidivel(F.id, docF.id)).ok, '');
  const txt = pdfTexto(objeto(docF));
  ok('M02 o texto do documento continua com os dados DO MOMENTO DA FINALIZAÇÃO (Bem F0, SALA F, Gerência F, Olga) e nada dos dados posteriores', tem(txt, 'Bem F0', 'SALA F', 'Gerência F', 'Olga') && !tem(txt, 'ALTERADO DEPOIS') && !txt.includes('OUTRA GERENCIA') && !txt.includes('Nome Mudou Depois'));
  // adulteração do dossiê SEM refazer o digest
  await comoDono(`update public.inventario_dossies set conteudo = jsonb_set(conteudo, '{resultado,justificativa}', '"JUSTIFICATIVA FALSA"') where inventario_id=$1`, [F.id]);
  const falhas = (await q(`select private.inventario_dossie_falhas($1) f`, [F.id])).rows[0].f;
  const dd = await decidivel(F.id, docF.id);
  const rp = await enviar(GESTOR, F.id, 'PACOTE_ANALISE', Buffer.alloc(0));
  ok('M03 dossiê ADULTERADO (digest antigo): detectado (DOSSIE_DIVERGENTE), documento existente deixa de ser decidível e NENHUM documento novo é registrado (409 DOSSIE_COMPROMETIDO)', falhas.includes('DOSSIE_DIVERGENTE') && dd.hint === 'DOSSIE_COMPROMETIDO' && rp.status === 409 && rp.j.codigo === 'DOSSIE_COMPROMETIDO', `${falhas} / ${dd.hint} / ${rp.status}`);
  await comoDono(`update public.inventario_dossies set conteudo = $2::jsonb where inventario_id=$1`, [F.id, dF0.t]);
  ok('M04 restaurado o conteúdo original, o dossiê volta a ser íntegro e o documento decidível', (await q(`select private.inventario_dossie_falhas($1) f`, [F.id])).rows[0].f.length === 0 && (await decidivel(F.id, docF.id)).ok);
  // adulteração CONSISTENTE (conteúdo + digest) por quem é DONO do banco
  const forjado = JSON.parse(dF0.t); forjado.resultado.justificativa = 'JUSTIFICATIVA FALSA'; const tf = JSON.stringify(forjado);
  await comoDono(`update public.inventario_dossies set conteudo=$2::jsonb, sha256=encode(sha256(convert_to(($2::jsonb)::text,'UTF8')),'hex') where inventario_id=$1`, [F.id, tf]);
  const dd2 = await decidivel(F.id, docF.id);
  const rf = await enviar(GESTOR, F.id, 'PACOTE_ANALISE', Buffer.alloc(0));
  ok('M05 dossiê reescrito de forma CONSISTENTE: o documento oficial anterior deixa de ser decidível (digest do documento ≠ digest do dossiê)', dd2.ok === false && dd2.hint === 'DOSSIE_COMPROMETIDO', dd2.hint);
  ok('M06 [LIMITE] o DONO do banco que reescreve conteúdo+digest do dossiê E o resultado congelado de forma consistente não é detectado pelo banco: o novo documento é gerado do dossiê reescrito (só ancoragem EXTERNA do digest resolveria)', aceitoOk(rf) && objeto((await docsDe(F.id, 'PACOTE_ANALISE'))[0]).toString('utf8').includes('JUSTIFICATIVA FALSA'), JSON.stringify(rf.j).slice(0, 120));
  await comoDono(`update public.inventario_dossies set conteudo=$2::jsonb, sha256=$3 where inventario_id=$1`, [F.id, dF0.t, dF0.sha256]);
}

// ============================================================================= SG — ASSINATURA RSA (campanhas H e H2): fluxo REAL, rotação, revogação, comprometimento
// Fluxo completo: o PDF é gerado pela Edge Function REAL, assinado por ela com WebCrypto (assinatura.ts + chave PKCS#8 do "ambiente") e o banco verifica
// com a chave PÚBLICA. A verificação INDEPENDENTE usa node:crypto (OpenSSL) com a chave pública que o próprio banco expõe — não só assinaturas fabricadas pelo teste.
const H = await campanhaFinalizada('H', ['H0', 'H1'], ['H0'], 'ressalva real H');
const H2 = await campanhaFinalizada('H2', ['K0', 'K1'], ['K0'], 'ressalva real H2');
{
  const { montarMensagem } = await import(pathToFileURL(path.join(DIR, 'assinatura.ts')).href);
  const sub = globalThis.crypto.subtle; const origSign = sub.sign.bind(sub); const capt = [];
  sub.sign = async (alg, key, data) => { capt.push(Buffer.from(data)); return origSign(alg, key, data); };
  const comEnv = async (patch, fn) => { const salvo = { ...ENV }; Object.assign(ENV, patch); try { return await fn(); } finally { Object.assign(ENV, salvo); } };
  const dH = await dossieDe(H.id);
  const linha = async (id) => (await q(`select id, tipo, revisao, status, natureza, sha256, tamanho_bytes, storage_path, gerador, texto_sha256, assinatura_kid, encode(assinatura,'hex') ass, registrado_em from public.inventario_documentos where id=$1`, [id])).rows[0];
  const estadoDe = async (id) => (await q(`select private.inventario_documento_assinatura_estado(d) e from public.inventario_documentos d where id=$1`, [id])).rows[0].e;
  const pubDe = (info) => crypto.createPublicKey({ key: { kty: 'RSA', n: Buffer.from(BigInt(info.chave_publica.modulo).toString(16).padStart(512, '0'), 'hex').toString('base64url'), e: 'AQAB' }, format: 'jwk' });
  try {
    // SG01 — fluxo completo REAL
    r = await enviar(GESTOR, H.id, 'RELATORIO_GERAL', Buffer.alloc(0));
    const docH = (await docsDe(H.id, 'RELATORIO_GERAL'))[0]; const lH = await linha(docH.id); const pdfH = objeto(docH);
    const info = j(await rpc(GESTOR, 'inventario_documento_assinatura', [docH.id]));
    const txtSha = sha(Buffer.from(await textoBanco(H.id, 'RELATORIO_GERAL', 1), 'utf8'));
    const msgIndep = mensagemIndep({ inventarioId: H.id, tipo: 'RELATORIO_GERAL', revisao: 1, dossieSha256: dH.sha256, resultadoHash: H.hash, textoSha256: txtSha, documentoSha256: sha(pdfH), tamanhoBytes: pdfH.length, storagePath: docH.storage_path, gerador: docH.gerador, kid: SIG.kid });
    const sigBuf = Buffer.from(lH.ass ?? '', 'hex');
    ok('SG01 FLUXO REAL: PDF gerado pela Edge Function, assinado com WebCrypto e registrado; a assinatura tem 256 bytes, o kid é o da chave e o estado no banco é OK', aceitoOk(r) && lH.assinatura_kid === SIG.kid && sigBuf.length === 256 && info.estado === 'OK' && capt.length === 1, `${r.status} ${JSON.stringify(r.j).slice(0, 100)} sig=${sigBuf.length} estado=${info.estado} assinaturas=${capt.length}`);
    ok('SG02 verificação INDEPENDENTE (node:crypto/OpenSSL, RSASSA-PKCS1-v1_5 + SHA-256) com a chave PÚBLICA exposta pelo banco: a assinatura gravada confere sobre a mensagem remontada de forma independente; adulterar 1 byte do PDF, da mensagem ou da assinatura falha',
      crypto.verify('sha256', msgIndep, { key: pubDe(info), padding: crypto.constants.RSA_PKCS1_PADDING }, sigBuf)
      && !crypto.verify('sha256', Buffer.from(msgIndep.toString('utf8').replace(`documento_sha256=${sha(pdfH)}`, `documento_sha256=${sha(Buffer.concat([pdfH, Buffer.from([0])]))}`)), { key: pubDe(info), padding: crypto.constants.RSA_PKCS1_PADDING }, sigBuf)
      && !crypto.verify('sha256', msgIndep, { key: pubDe(info), padding: crypto.constants.RSA_PKCS1_PADDING }, Buffer.concat([sigBuf.subarray(0, 255), Buffer.from([sigBuf[255] ^ 1])])));
    const msgTS = Buffer.from(montarMensagem({ inventarioId: H.id, tipo: 'RELATORIO_GERAL', revisao: 1, dossieSha256: dH.sha256, resultadoHash: H.hash, textoSha256: txtSha, documentoSha256: sha(pdfH), tamanhoBytes: pdfH.length, storagePath: docH.storage_path, gerador: docH.gerador, kid: SIG.kid }));
    ok('SG03 a mensagem é IDÊNTICA byte a byte nos quatro lugares: montada pela Edge (a que o WebCrypto de fato assinou), por montarMensagem (TS), pelo SQL do banco e pelo construtor independente do teste', capt[0].equals(msgTS) && msgTS.equals(msgIndep) && info.mensagem === msgIndep.toString('utf8') && lH.texto_sha256 === txtSha);
    const camposCapt = Object.fromEntries(capt[0].toString('utf8').trim().split('\n').slice(1).map((l) => l.split(/=(.*)/s).slice(0, 2)));
    ok('SG04 a assinatura vincula os BYTES EXATOS do PDF (SHA e tamanho do objeto no Storage), campanha, tipo, revisão, digest do dossiê, hash do resultado, texto-fonte, caminho, gerador e kid', camposCapt.documento_sha256 === sha(pdfH) && +camposCapt.tamanho_bytes === pdfH.length && camposCapt.inventario_id === H.id && camposCapt.tipo === 'RELATORIO_GERAL' && +camposCapt.revisao === 1
      && camposCapt.dossie_sha256 === dH.sha256 && camposCapt.resultado_hash === H.hash && camposCapt.texto_sha256 === txtSha && camposCapt.storage_path === docH.storage_path && camposCapt.gerador === docH.gerador && camposCapt.kid === SIG.kid && Object.keys(camposCapt).length === 11);
    // SG05 — idempotência e determinismo
    const nSig = capt.length; r = await enviar(GESTOR, H.id, 'RELATORIO_GERAL', Buffer.alloc(0));
    const lH2 = await linha(docH.id);
    const reass = Buffer.from(await origSign('RSASSA-PKCS1-v1_5', SIG.par.privateKey, msgIndep)).toString('hex');
    ok('SG05 IDEMPOTÊNCIA: repetir o pedido devolve o MESMO documento (repetida=true), não assina de novo e não altera a assinatura; RSASSA-PKCS1-v1_5 é determinístico (assinar de novo a mesma mensagem dá os mesmos bytes)', aceitoOk(r) && r.j.repetida === true && r.j.documento_id === docH.id && capt.length === nSig && lH2.ass === lH.ass && reass === lH.ass);

    // SG06 — a Edge NUNCA assina bytes recebidos do cliente
    const fakePdf = arq('A_conteudo_totalmente_falso.pdf');
    let n0 = capt.length;
    const rF1 = await enviar(GESTOR, H.id, 'RELATORIO_GERAL', fakePdf);
    ok('SG06a PDF falso do cliente enviado como RELATORIO_GERAL: ignorado (devolve o oficial) e NADA é assinado', aceitoOk(rF1) && rF1.j.documento_id === docH.id && capt.length === n0 && rF1.j.sha256 !== sha(fakePdf));
    const rF2 = await enviar(GESTOR, H.id, 'PACOTE_ANALISE', fakePdf);
    const pacH = (await docsDe(H.id, 'PACOTE_ANALISE'))[0]; const objPac = objeto(pacH); const lPac = await linha(pacH.id);
    const msgPac = capt[capt.length - 1].toString('utf8');
    ok('SG06b o mesmo PDF falso enviado como PACOTE_ANALISE: o corpo é ignorado; assina-se UMA mensagem, cujo documento_sha256 é o do TXT gerado pelo servidor (não o do arquivo do cliente) e que não contém o SHA do arquivo falso', aceitoOk(rF2) && capt.length === n0 + 1 && msgPac.includes(`documento_sha256=${sha(objPac)}`) && !msgPac.includes(sha(fakePdf)) && lPac.sha256 === sha(objPac) && lPac.sha256 !== sha(fakePdf));
    n0 = capt.length;
    const caderno = Buffer.from(`%PDF-1.4\n% caderno do cliente invtec-resultado:${H.hash}\n%%EOF\n`);
    const rC = await enviar(GESTOR, H.id, 'CADERNO_EVIDENCIAS', caderno);
    const cadH = (await docsDe(H.id, 'CADERNO_EVIDENCIAS')).find((d) => d.sha256 === sha(caderno)); const lCad = cadH ? await linha(cadH.id) : null;
    ok('SG06c o CADERNO enviado pelo cliente é só um upload NÃO CERTIFICADO: nada é assinado, sem kid e sem assinatura, e o estado não se aplica', aceitoOk(rC) && !!lCad && lCad.natureza === 'NAO_CERTIFICADO' && lCad.assinatura_kid === null && lCad.ass === null && capt.length === n0 && (await estadoDe(cadH.id)) === 'NAO_APLICAVEL');
    const fonte = fs.readFileSync(path.join(BASE, 'functions', 'inventario-registrar-documento', 'index.ts'), 'utf8');
    const iOf = fonte.indexOf('async function registrarOficial('); const iAss = fonte.indexOf('.assinar(');
    const entre = fonte.slice(iOf, iAss);
    ok('SG06d análise estática da Edge Function: existe UMA única chamada de assinatura (.assinar), dentro de registrarOficial (tipos gerados no servidor); o caminho do caderno e o corpo da requisição nunca chegam a ela', (fonte.match(/\.assinar\(/g) ?? []).length === 1 && iOf > 0 && iAss > iOf && !/\n}\n/.test(entre));

    // SG07 — configuração ausente/ inválida: falha FECHADA, nada gravado
    const nObj0 = nObjetos(); const nDoc0 = (await docsDe(H.id)).length; n0 = capt.length;
    const par3072 = await globalThis.crypto.subtle.generateKey({ name: 'RSASSA-PKCS1-v1_5', modulusLength: 3072, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign']);
    const pk3072 = Buffer.from(await globalThis.crypto.subtle.exportKey('pkcs8', par3072.privateKey)).toString('base64');
    const variantes = { 'sem chave': { INVTEC_ASSINATURA_CHAVE_PKCS8: '' }, 'chave lixo': { INVTEC_ASSINATURA_CHAVE_PKCS8: 'bGl4bw==' }, 'chave RSA-3072': { INVTEC_ASSINATURA_CHAVE_PKCS8: pk3072 }, 'kid vazio': { INVTEC_ASSINATURA_KID: '' }, 'kid inválido': { INVTEC_ASSINATURA_KID: 'EDGE TESTE' }, 'chave ausente (undefined)': { INVTEC_ASSINATURA_CHAVE_PKCS8: undefined } };
    const resV = [];
    for (const [nome, patch] of Object.entries(variantes)) {
      const x = await comEnv(patch, () => enviar(GESTOR, H.id, 'EXPORTACAO_DADOS', Buffer.alloc(0)));
      resV.push(`${nome}:${x.status}/${x.j.codigo}`);
    }
    ok('SG07 sem chave de assinatura válida (ausente, lixo, RSA-3072, kid vazio/inválido): 500 ASSINATURA_NAO_CONFIGURADA, NADA é gerado, gravado no Storage, registrado ou assinado (falha fechada)', resV.every((x) => x.endsWith(':500/ASSINATURA_NAO_CONFIGURADA')) && nObjetos() === nObj0 && (await docsDe(H.id)).length === nDoc0 && capt.length === n0, resV.join(' | '));

    // SG08 — chave privada ERRADA / kid desconhecido: o banco recusa e o objeto é removido
    const atacante = await gerarPar();
    const xErr = await comEnv({ INVTEC_ASSINATURA_CHAVE_PKCS8: atacante.pkcs8B64 }, () => enviar(GESTOR, H.id, 'EXPORTACAO_DADOS', Buffer.alloc(0)));
    const xKid = await comEnv({ INVTEC_ASSINATURA_CHAVE_PKCS8: atacante.pkcs8B64, INVTEC_ASSINATURA_KID: 'edge-inexistente' }, () => enviar(GESTOR, H.id, 'EXPORTACAO_DADOS', Buffer.alloc(0)));
    ok('SG08 a Edge Function com a chave privada ERRADA (outra chave, kid legítimo) => 409 ASSINATURA_INVALIDA; com kid não cadastrado => 409 ASSINATURA_CHAVE_INEXISTENTE; em ambos o objeto é removido e nenhum documento é registrado',
      xErr.status === 409 && xErr.j.codigo === 'ASSINATURA_INVALIDA' && xKid.status === 409 && xKid.j.codigo === 'ASSINATURA_CHAVE_INEXISTENTE' && nObjetos() === nObj0 && (await docsDe(H.id)).length === nDoc0, `${xErr.j.codigo}/${xKid.j.codigo}`);

    // SG09 — ROTAÇÃO: nova chave pública cadastrada pelo dono do banco; a Edge passa a assinar com ela; documentos antigos continuam válidos
    const par2 = await gerarPar(); await inserirChave(q, 'edge-teste-2', par2, 'rotação de teste');
    const xRot = await comEnv({ INVTEC_ASSINATURA_CHAVE_PKCS8: par2.pkcs8B64, INVTEC_ASSINATURA_KID: 'edge-teste-2' }, () => enviar(GESTOR, H.id, 'EXPORTACAO_DADOS', Buffer.alloc(0)));
    const jsonH = (await docsDe(H.id, 'EXPORTACAO_DADOS'))[0]; const lJ = jsonH ? await linha(jsonH.id) : null;
    ok('SG09 ROTAÇÃO: nova chave (edge-teste-2) cadastrada; o JSON novo é assinado com o kid novo e verifica (OK) e o relatório antigo, assinado com a chave anterior, continua OK — as duas chaves convivem', aceitoOk(xRot) && lJ?.assinatura_kid === 'edge-teste-2' && (await estadoDe(jsonH.id)) === 'OK' && (await estadoDe(docH.id)) === 'OK' && lJ.texto_sha256 === lJ.sha256, `${xRot.status} ${xRot.j.codigo ?? ''}`);

    // SG10 — REVOGAÇÃO da chave antiga: documentos antigos seguem válidos; novas assinaturas com ela são recusadas
    await q(`update private.inventario_chaves_assinatura set revogada_em = now() where kid = $1`, [SIG.kid]);
    const nObj1 = nObjetos(); const dH2 = await dossieDe(H2.id);
    const xRev = await enviar(GESTOR, H2.id, 'RELATORIO_GERAL', Buffer.alloc(0)); // a Edge ainda está configurada com a chave antiga (agora REVOGADA)
    ok('SG10 REVOGAÇÃO: com a chave antiga revogada, a Edge Function que ainda a usa é recusada pelo banco (409 ASSINATURA_CHAVE_INATIVA), sem objeto órfão e sem documento',
      xRev.status === 409 && xRev.j.codigo === 'ASSINATURA_CHAVE_INATIVA' && nObjetos() === nObj1 && (await docsDe(H2.id)).length === 0, `${xRev.status} ${xRev.j.codigo ?? ''}`);
    ok('SG10b revogar NÃO invalida o passado: o relatório de H, assinado pela chave agora revogada, continua OK, decidível e aprovável', (await estadoDe(docH.id)) === 'OK' && (await decidivel(H.id, docH.id)).ok);
    const bRev = Buffer.from('revogada'); const pRev = `${H2.id}/RELATORIO_GERAL/${sha(bRev)}.pdf`; await plantar(pRev, bRev);
    const kRev = await rpcSrv('registrar_documento_oficial_inventario', await SIG.args11([H2.id, 'RELATORIO_GERAL', pRev, bRev.length, sha(bRev), H2.hash, dH2.sha256, 1, 'edge:inventario-registrar-documento:pdf-oficial-v2:gerado-no-servidor:x']));
    ok('SG10c direto no RPC (service_role): assinatura criptograficamente VÁLIDA de chave REVOGADA é recusada (ASSINATURA_CHAVE_INATIVA)', kRev.err?.hint === 'ASSINATURA_CHAVE_INATIVA', `${kRev.err?.hint} ${kRev.err?.message}`);
    await limpar(pRev);
  } finally { delete sub.sign; }
}
{
  // SG11/12/13 — COMPROMETIMENTO e recuperação (campanha H2): documento assinado por chave depois comprometida deixa de ser decidível até regerar com chave nova
  const comEnv = async (patch, fn) => { const salvo = { ...ENV }; Object.assign(ENV, patch); try { return await fn(); } finally { Object.assign(ENV, salvo); } };
  const estadoDe = async (id) => (await q(`select private.inventario_documento_assinatura_estado(d) e from public.inventario_documentos d where id=$1`, [id])).rows[0].e;
  const k2 = await gerarPar(); await inserirChave(q, 'edge-teste-k2', k2, 'chave que será comprometida');
  const rA = await comEnv({ INVTEC_ASSINATURA_CHAVE_PKCS8: k2.pkcs8B64, INVTEC_ASSINATURA_KID: 'edge-teste-k2' }, () => enviar(GESTOR, H2.id, 'RELATORIO_GERAL', Buffer.alloc(0)));
  const d1 = (await docsDe(H2.id, 'RELATORIO_GERAL'))[0];
  ok('SG11 pré-condição: relatório de H2 assinado pela chave k2 (kid edge-teste-k2), estado OK e decidível', aceitoOk(rA) && (await estadoDe(d1.id)) === 'OK' && (await decidivel(H2.id, d1.id)).ok, JSON.stringify(rA.j).slice(0, 120));
  // adulteração por quem é DONO do banco: altera o tamanho gravado (a mensagem remontada deixa de bater) e depois zera a assinatura
  await comoDono(`update public.inventario_documentos set tamanho_bytes = tamanho_bytes + 1 where id=$1`, [d1.id]);
  const eT = await estadoDe(d1.id); const dT = await decidivel(H2.id, d1.id); const apT = await rpc(GESTOR2, 'aprovar_inventario', [H2.id, d1.id, 'x']);
  await comoDono(`update public.inventario_documentos set tamanho_bytes = tamanho_bytes - 1 where id=$1`, [d1.id]);
  const trig = await (async () => { try { await q(`update public.inventario_documentos set assinatura = decode(repeat('00',256),'hex') where id=$1`, [d1.id]); return null; } catch (e) { return e.code; } })();
  await comoDono(`update public.inventario_documentos set assinatura = null where id=$1`, [d1.id]);
  const eN = await estadoDe(d1.id); const dN = await decidivel(H2.id, d1.id);
  ok('SG12 ADULTERAÇÃO da linha do documento por quem tem acesso direto ao banco (tamanho +1; assinatura apagada): o estado vira ASSINATURA_INVALIDA / SEM_ASSINATURA, a decisão é recusada (DOCUMENTO_ASSINATURA_INVALIDA / DOCUMENTO_SEM_ASSINATURA) e aprovar falha',
    eT === 'ASSINATURA_INVALIDA' && dT.hint === 'DOCUMENTO_ASSINATURA_INVALIDA' && !!apT.err && eN === 'SEM_ASSINATURA' && dN.hint === 'DOCUMENTO_SEM_ASSINATURA', `${eT}/${dT.hint}/${eN}/${dN.hint}`);
  ok('SG12b a assinatura e o kid gravados são imutáveis por UPDATE comum: o gatilho de proteção recusa (42501) mesmo para o dono com gatilhos ativos', trig === '42501', String(trig));
  // restaura a assinatura original regenerando-a (como a Edge faria) a partir da linha: usa a chave k2
  const l = (await q(`select d.*, private.inventario_assinatura_mensagem(d.inventario_id, d.tipo, d.revisao, d.dossie_sha256, d.resultado_hash, d.texto_sha256, d.sha256, d.tamanho_bytes, d.storage_path, d.gerador, d.assinatura_kid) m from public.inventario_documentos d where id=$1`, [d1.id])).rows[0];
  const sigK2 = await assinarHex(k2, l.m);
  await comoDono(`update public.inventario_documentos set assinatura = decode($2,'hex') where id=$1`, [d1.id, sigK2]);
  ok('SG12c restaurada a assinatura original (a mesma mensagem, a mesma chave): o documento volta a OK e decidível — a verificação depende só dos bytes gravados', (await estadoDe(d1.id)) === 'OK' && (await decidivel(H2.id, d1.id)).ok);
  // comprometimento: a chave k2 vaza; documentos assinados por ela (a partir de comprometida_desde) deixam de ser decidíveis
  await comoDono(`update private.inventario_chaves_assinatura set comprometida_desde = $1::timestamptz - interval '1 second' where kid = 'edge-teste-k2'`, [(await q(`select registrado_em from public.inventario_documentos where id=$1`, [d1.id])).rows[0].registrado_em]);
  const eC = await estadoDe(d1.id); const dC = await decidivel(H2.id, d1.id); const apC = await rpc(GESTOR2, 'aprovar_inventario', [H2.id, d1.id, 'x']);
  ok('SG13 COMPROMETIMENTO: o relatório assinado pela chave comprometida passa a CHAVE_COMPROMETIDA, deixa de ser decidível (DOCUMENTO_ASSINATURA_COMPROMETIDA) e não é aprovável', eC === 'CHAVE_COMPROMETIDA' && dC.hint === 'DOCUMENTO_ASSINATURA_COMPROMETIDA' && apC.err?.hint === 'DOCUMENTO_ASSINATURA_COMPROMETIDA', `${eC}/${dC.hint}/${apC.err?.hint}`);
  const nObjC = nObjetos();
  const xC = await comEnv({ INVTEC_ASSINATURA_CHAVE_PKCS8: k2.pkcs8B64, INVTEC_ASSINATURA_KID: 'edge-teste-k2' }, () => enviar(GESTOR, H2.id, 'RELATORIO_GERAL', Buffer.alloc(0)));
  ok('SG14 com a chave comprometida ainda configurada na Edge, o pedido NÃO reaproveita o documento comprometido e o banco recusa nova assinatura dela (409 ASSINATURA_CHAVE_INATIVA); nada fica gravado', xC.status === 409 && xC.j.codigo === 'ASSINATURA_CHAVE_INATIVA' && nObjetos() === nObjC && (await docsDe(H2.id, 'RELATORIO_GERAL')).length === 1, `${xC.status} ${xC.j.codigo}`);
  const k3 = await gerarPar(); await inserirChave(q, 'edge-teste-k3', k3, 'chave de recuperação');
  const xR = await comEnv({ INVTEC_ASSINATURA_CHAVE_PKCS8: k3.pkcs8B64, INVTEC_ASSINATURA_KID: 'edge-teste-k3' }, () => enviar(GESTOR, H2.id, 'RELATORIO_GERAL', Buffer.alloc(0)));
  const d2 = (await docsDe(H2.id, 'RELATORIO_GERAL')).find((d) => d.revisao === 2);
  ok('SG15 RECUPERAÇÃO: com uma chave nova (k3) o pedido gera a REVISÃO 2 assinada por ela (a rev. 1 comprometida fica para trás) e ela é decidível', aceitoOk(xR) && xR.j.revisao === 2 && xR.j.repetida === false && !!d2 && (await estadoDe(d2.id)) === 'OK' && (await decidivel(H2.id, d2.id)).ok, `${xR.status} ${xR.j.codigo ?? ''}`);
  const apOk = await rpc(GESTOR2, 'aprovar_inventario', [H2.id, d2.id, 'aprovado com chave nova']);
  ok('SG16 FLUXO LEGÍTIMO ponta a ponta: aprovador independente aprova a revisão 2 (PDF gerado pela Edge e assinado com WebCrypto); a aprovação grava o SHA do documento assinado', !apOk.err && (await q(`select status from public.inventarios where id=$1`, [H2.id])).rows[0].status === 'APROVADO' && (await q(`select documento_sha256 from public.inventario_aprovacoes where inventario_id=$1 and decisao='APROVADO'`, [H2.id])).rows[0]?.documento_sha256 === d2.sha256, apOk.err?.message ?? '');
  // constraint: documento OFICIAL sem assinatura não entra nem por quem tem acesso direto (constraint de M2; gatilhos desligados não a desligam)
  let cons = null; try { await comoDono(`insert into public.inventario_documentos(inventario_id,tipo,revisao,storage_bucket,storage_path,tamanho_bytes,sha256,resultado_hash,gerador,storage_verificado_em,natureza,dossie_sha256) values ($1,'RELATORIO_GERAL',9,'inventario-documentos','sem-assinatura.pdf',10,$2,$3,'x',now(),'OFICIAL_SERVIDOR',$4)`, [H2.id, sha('s'), H2.hash, (await dossieDe(H2.id)).sha256]); } catch (e) { cons = e; }
  ok('SG17 a constraint de M2 impede linha OFICIAL_SERVIDOR sem kid/assinatura (23514) mesmo para o dono do banco com gatilhos desligados (só dropar a constraint a reabriria)', cons?.code === '23514' && cons?.constraint === 'inventario_documentos_assinatura', `${cons?.code} ${cons?.constraint}`);
  // outros tipos preservados: PDF, TXT e JSON saem do mesmo fluxo, assinados e verificáveis
  const docsH = (await q(`select d.id, d.tipo, d.natureza, private.inventario_documento_assinatura_estado(d) e from public.inventario_documentos d where d.inventario_id=$1 and d.natureza='OFICIAL_SERVIDOR' and d.status in ('REGISTRADO','APROVADO') order by d.tipo`, [H.id])).rows;
  ok('SG18 os demais tipos continuam sendo GERADOS e REGISTRADOS pelo mesmo fluxo: RELATORIO_GERAL (PDF), PACOTE_ANALISE (TXT) e EXPORTACAO_DADOS (JSON) da campanha H, todos OFICIAL_SERVIDOR com assinatura OK', docsH.map((x) => x.tipo).join(',') === 'EXPORTACAO_DADOS,PACOTE_ANALISE,RELATORIO_GERAL' && docsH.every((x) => x.e === 'OK'), JSON.stringify(docsH));
  // Fluxo de APROVAÇÃO existe SÓ para o RELATORIO_GERAL (PDF): JSON e TXT são registrados e assinados, mas NUNCA decidíveis/aprováveis (nem por aprovador independente)
  const nao = [];
  for (const x of docsH.filter((y) => y.tipo !== 'RELATORIO_GERAL')) { const dc = await decidivel(H.id, x.id); const ap = await rpc(GESTOR2, 'aprovar_inventario', [H.id, x.id, 'tentativa de aprovar ' + x.tipo]); if (dc.ok || dc.hint !== 'DOCUMENTO_DEFINITIVO_INEXISTENTE' || !ap.err || ap.err.hint !== 'DOCUMENTO_DEFINITIVO_INEXISTENTE') nao.push(x.tipo + ':' + dc.hint + '/' + (ap.err?.hint ?? 'APROVOU')); }
  ok('SG18b JSON (EXPORTACAO_DADOS) e TXT (PACOTE_ANALISE) NÃO têm fluxo de aprovação: decidível e aprovar_inventario recusam com DOCUMENTO_DEFINITIVO_INEXISTENTE (só o RELATORIO_GERAL é aprovável)', nao.length === 0 && docsH.filter((y) => y.tipo !== 'RELATORIO_GERAL').length === 2, nao.join(' | '));
}

// ----------------------------------------------------------------------------- exporta expectativas para a verificação independente (PDFium)
{
  const dB = (await docsDe(B.id, 'RELATORIO_GERAL')).at(-1);
  fs.writeFileSync(path.join(DIR, 'oficiais', 'B_relatorio.pdf'), objeto(dB));
  fs.writeFileSync(path.join(DIR, 'oficiais', 'esperado.json'), JSON.stringify({
    A: { incluir: ['A0', 'A1', 'A2', 'Bem A0', 'Campanha A', 'ressalva real A', A.hash, dA.sha256, 'Revisão: 1'], excluir: ['Bem B0', 'FALSO-', 'JUSTIFICATIVA FALSA'] },
    B: { incluir: ['B0', 'B3', 'Bem B0', 'Campanha B', 'ressalva real B', B.hash, 'Revisão: 2'], excluir: ['Bem A0', 'FALSO-', 'Campanha A'] },
  }));
}

console.log(out.join('\n'));
console.log(`\n${pass} PASS / ${fail} FAIL  (geração do relatório de A: ${msGerar} ms em Node, SEM limites de runtime Edge)`);
await shim.fecharPool(); await c.end(); process.exit(fail ? 1 : 0);
