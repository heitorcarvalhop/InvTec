// Integridade do resultado congelado do inventário (migration 20261126100000) — PostgreSQL LOCAL DESCARTÁVEL
// (porta 54329, db invtec_test, já com TODAS as migrations do repositório aplicadas). NUNCA toca produção.
//   node supabase/tests/inventario_integridade_resultado_test.mjs
// Adulterações "como dono" (session_replication_role = replica) rodam em transação com ROLLBACK, exceto onde dito.
import pg from 'pg';
import crypto from 'node:crypto';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const BASE = process.env.INVTEC_SUPABASE_DIR ?? path.join(path.dirname(fileURLToPath(import.meta.url)), '..');   // raiz supabase/
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
let _assinador = null; const assinador = async () => (_assinador ??= await prepararAssinatura(q));
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a7'), GESTOR = U('b7'), GESTOR2 = U('b6'), OPER = U('d7'), CONS = U('c7');
const uid = () => crypto.randomUUID();
const sha = s => crypto.createHash('sha256').update(s, 'utf8').digest('hex');
const h64 = ch => ch.repeat(64);
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

// O Supabase real PODE conceder ALL a service_role em tabelas novas do schema public (default privileges de
// supabase_admin); em PRODUÇÃO verificou-se que NÃO concede (só postgres e SELECT para authenticated). Cobrimos as duas situações.
async function comoProducao() { await q(`revoke all on all tables in schema public from service_role`); }
async function comoHipoteseGrantAll() {
  await q(`grant all on public.inventarios, public.inventario_resultados, public.inventario_resultado_itens, public.inventario_correcoes_posteriores,
    public.inventario_leituras, public.inventario_documentos, public.inventario_aprovacoes, public.inventario_eventos to service_role`);
}

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [GESTOR2, 'GESTOR'], [OPER, 'OPERADOR'], [CONS, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
async function call(sub, sql, params = [], { role = 'authenticated', claim = null } = {}) {
  await q('begin'); let res = null, err = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await q(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? 'authenticated']);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpcBase = (sub, fn, args, o) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args, o);
// AUTENTICIDADE (20261127): relatório aprovável só nasce como documento OFICIAL (service_role). Esta suíte testa OUTRAS regras
// (aprovação, revisões, integridade…); por isso o registro de RELATORIO_GERAL feito por service_role usa o RPC oficial, com o
// digest do dossiê e a revisão lidos do banco. Quem testa a autenticidade em si é inventario_autenticidade_test.mjs.
const rpc = async (sub, fn, args, o) => {
  if (fn === 'registrar_documento_inventario' && o?.role === 'service_role' && args[1] === 'RELATORIO_GERAL') {
    const cl = o?.cl ?? c;
    const dos = (await cl.query(`select sha256 from public.inventario_dossies where inventario_id = $1`, [args[0]])).rows[0]?.sha256 ?? '0'.repeat(64);
    const rev = +(await cl.query(`select coalesce(max(revisao), 0) + 1 n from public.inventario_documentos where inventario_id = $1 and tipo = 'RELATORIO_GERAL'`, [args[0]])).rows[0].n;
    // ASSINATURA (20261128): o RPC oficial exige assinatura RSA válida de chave pública cadastrada; a suíte assina como a Edge Function (chave de teste)
    const a9 = [args[0], args[1], args[2], args[3], args[4], args[5], dos, rev, `edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:${args[6]}`];
    return rpcBase(sub, 'registrar_documento_oficial_inventario', await (await assinador()).args11(a9), o);
  }
  return rpcBase(sub, fn, args, o);
};
const svc = (fn, args) => rpc(null, fn, args, { role: 'service_role', claim: 'service_role' });
const j = r => r.res?.[0]?.r;
const one = async (s, p) => (await q(s, p)).rows[0];

// tentativa dentro de uma transação que SEMPRE é revertida; `pre` roda como dono (postgres) antes de trocar de papel
async function tentar({ pre = [], role, sub = null, claim = null, sql, params = [] }) {
  await q('begin'); let res = null, err = null;
  try {
    for (const p of pre) await q(p.sql, p.params ?? []);
    if (role !== 'postgres') await q(`set local role ${role}`);
    await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await q(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? (role === 'service_role' ? 'service_role' : 'authenticated')]);
    try { await q('savepoint t'); res = (await q(sql, params)).rows; } catch (e) { err = e; }
  } finally { await q('rollback'); }
  return { res, err };
}

// ---- cenários
let seq = 0;
async function mk() {
  const k = ++seq; const setor = uid();
  await q(`insert into public.setores(id,nome) values ($1,$2)`, [setor, 'IR' + k]);
  const pats = [], nums = [];
  for (let i = 0; i < 4; i++) { const id = uid(), n = `IR${k}_${i}`; await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status) values ($1,$2,$3,$4,$5,'Dell','DISPONIVEL')`, [id, tipo, setor, ADMIN, n]); pats.push(id); nums.push(n); }
  const r = await rpc(GESTOR, 'abrir_inventario', [`Integridade ${k}`, 2026, `IR${k}`, 'd', setor, '2026-11-01', '2026-12-31', '2026-11-20', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }])]);
  if (r.err) throw r.err; return { setor, inv: j(r).inventario_id, pats, nums };
}
await q(`create schema if not exists storage; create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, metadata jsonb)`);
await q(`grant usage on schema storage to service_role; grant select on storage.objects to service_role`);
async function ate(estado, { aprovar = false } = {}) {   // 'andamento' | 'consolidacao' | 'finalizada'
  const k = await mk(); const s = uid();
  await rpc(OPER, 'abrir_sessao_inventario', [s, k.inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
  await rpc(OPER, 'enviar_leituras_inventario', [s, JSON.stringify(k.nums.slice(0, 2).map(t => ({ id: uid(), tombamento: t, metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1 })))]);
  await rpc(OPER, 'encerrar_sessao_inventario', [s, 'fim', null]);
  if (estado === 'andamento') return k;
  const ic = await rpc(GESTOR, 'iniciar_consolidacao_inventario', [k.inv, null]); if (ic.err) throw ic.err;
  if (estado === 'consolidacao') return k;
  const f = await rpc(GESTOR, 'finalizar_inventario', [k.inv, false, null, null]); if (f.err) throw f.err;
  k.hash = j(f).hash_resultado;
  const pth = `${k.inv}/r1.pdf`; await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":1000}'::jsonb)`, [pth]);
  const d = await svc('registrar_documento_inventario', [k.inv, 'RELATORIO_GERAL', pth, 1000, h64('a'), k.hash, 'gerador-teste']); if (d.err) throw d.err;
  k.doc = j(d).documento_id;
  const cf = await svc('confirmar_integridade_documento_inventario', [k.doc, h64('a')]); if (cf.err) throw cf.err;
  if (aprovar) { const a = await rpc(GESTOR2, 'aprovar_inventario', [k.inv, k.doc, 'ok']); if (a.err) throw a.err; }
  return k;
}
await comoProducao();
const FZ = await ate('finalizada');                 // FINALIZADO, relatório confirmado, sem decisão
const AP = await ate('finalizada', { aprovar: true }); // APROVADO
const EA = await ate('andamento');                  // EM_ANDAMENTO
const EC = await ate('consolidacao');               // EM_CONSOLIDACAO, sem resultado
ok('I00 preparação: campanhas FINALIZADA, APROVADA, EM_ANDAMENTO e EM_CONSOLIDACAO',
  (await one(`select count(*)::int n from public.inventarios where status in ('FINALIZADO','APROVADO','EM_ANDAMENTO','EM_CONSOLIDACAO')`)).n === 4);

const insItem = `insert into public.inventario_resultado_itens(inventario_id,patrimonio_id,versao_escopo,resultado_final,qtd_conferencias) values ($1,$2,1,'ENCONTRADO_SEM_DIVERGENCIA',1)`;
const outroPat = async inv => (await one(`select id from public.patrimonios where id not in (select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1) limit 1`, [inv])).id;
const patEscopo = async inv => (await one(`select patrimonio_id id from public.inventario_escopo_itens where inventario_id=$1 and versao_saida is null limit 1`, [inv])).id;
const pat2 = async () => { const setor = uid(); await q(`insert into public.setores(id,nome) values ($1,$2)`, [setor, 'FORA' + uid().slice(0, 6)]); const id = uid(); await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status) values ($1,$2,$3,$4,$5,'Dell','DISPONIVEL')`, [id, tipo, setor, ADMIN, 'FORA' + uid().slice(0, 6)]); return id; };
const PAT_FORA = await pat2();
const protegido = (r, hint = 'RESULTADO_IMUTAVEL') => r.err?.code === (hint === 'RESULTADO_INCONSISTENTE' ? '55000' : '42501') && r.err.hint === hint;

// =====================================================================================
// A. INSERT não autorizado de itens/cabeçalho — dono, service_role, ADMIN, anon
// =====================================================================================
for (const [rot, K] of [['FINALIZADO', FZ], ['APROVADO', AP]]) {
  const po = await outroPat(K.inv);
  let r = await tentar({ role: 'postgres', sql: insItem, params: [K.inv, po] });
  ok(`A01 dono da tabela: INSERT de item forjado em resultado ${rot} recusado (RESULTADO_IMUTAVEL)`, protegido(r), r.err?.message);
  r = await tentar({ role: 'postgres', sql: insItem, params: [K.inv, await patEscopo(K.inv)] });
  ok(`A01b dono: mesmo item DENTRO do escopo é recusado em ${rot} (já existe cabeçalho)`, !!r.err && (protegido(r) || r.err.code === '23505'), r.err?.message);
  r = await tentar({ role: 'service_role', claim: 'service_role', sql: insItem, params: [K.inv, po] });
  ok(`A02 service_role como em PRODUÇÃO (sem privilégio algum): INSERT em ${rot} recusado por privilégio`, r.err?.code === '42501', r.err?.message);
}
let r = await tentar({ role: 'authenticated', sub: ADMIN, sql: insItem, params: [FZ.inv, await outroPat(FZ.inv)] });
ok('A03 authenticated (inclusive ADMIN): INSERT sempre recusado (só SELECT)', r.err?.code === '42501', r.err?.message);
r = await tentar({ role: 'anon', claim: 'anon', sql: insItem, params: [FZ.inv, await outroPat(FZ.inv)] });
ok('A03b anon: INSERT recusado', r.err?.code === '42501', r.err?.message);

// hipótese: um GRANT futuro devolve privilégio a service_role -> o trigger continua barrando (defesa em profundidade)
await comoHipoteseGrantAll();
for (const [rot, K] of [['FINALIZADO', FZ], ['APROVADO', AP]]) {
  r = await tentar({ role: 'service_role', claim: 'service_role', sql: insItem, params: [K.inv, await outroPat(K.inv)] });
  ok(`A04 service_role COM ALL concedido por engano: INSERT em ${rot} recusado pelo TRIGGER (RESULTADO_IMUTAVEL)`, protegido(r), r.err?.message);
}
r = await tentar({ role: 'service_role', claim: 'service_role', sql: `insert into public.inventario_resultados(inventario_id,versao_escopo,tipo_finalizacao,finalizado_por,pendencias_na_finalizacao,indicadores,hash_resultado) values ($1,1,'NORMAL',$2,'{}','{}',repeat('a',64))`, params: [EA.inv, ADMIN] });
ok('A05 service_role COM ALL: cabeçalho forjado para campanha EM_ANDAMENTO recusado (RESULTADO_IMUTAVEL)', protegido(r), r.err?.message);
await comoProducao();

// janela legítima (EM_CONSOLIDACAO, sem cabeçalho): só o que a finalização faria
r = await tentar({ role: 'postgres', sql: insItem, params: [EC.inv, PAT_FORA] });
ok('A10 EM_CONSOLIDACAO: item de bem FORA do escopo vigente recusado', protegido(r), r.err?.message);
r = await tentar({ role: 'postgres', sql: `insert into public.inventario_resultado_itens(inventario_id,patrimonio_id,versao_escopo,resultado_final,qtd_conferencias) values ($1,$2,7,'NAO_ENCONTRADO',0)`, params: [EC.inv, await patEscopo(EC.inv)] });
ok('A11 EM_CONSOLIDACAO: item com versão de escopo que não é a vigente recusado', protegido(r), r.err?.message);
r = await tentar({ role: 'postgres', sql: insItem, params: [EA.inv, await patEscopo(EA.inv)] });
ok('A12 EM_ANDAMENTO (nunca consolidada): item recusado', protegido(r), r.err?.message);
const indVazio = '{"previstos":0,"encontrados_unicos":0,"encontrados_com_divergencia":0,"pendentes_conferencia":0}';
const insCab = (ind, hash) => `insert into public.inventario_resultados(inventario_id,versao_escopo,tipo_finalizacao,finalizado_por,pendencias_na_finalizacao,indicadores,hash_resultado) values ($1,1,'NORMAL',$2,'{}','${ind}'::jsonb,${hash})`;
r = await tentar({ role: 'postgres', sql: insCab(indVazio, `repeat('a',64)`), params: [EA.inv, ADMIN] });
ok('A20 cabeçalho para campanha EM_ANDAMENTO recusado', protegido(r), r.err?.message);
r = await tentar({ role: 'postgres', sql: insCab(indVazio, `repeat('a',64)`), params: [EC.inv, ADMIN] });
ok('A21 EM_CONSOLIDACAO: cabeçalho com hash que NÃO é o dos itens gravados recusado (RESULTADO_INCONSISTENTE)', protegido(r, 'RESULTADO_INCONSISTENTE'), r.err?.message);
r = await tentar({ role: 'postgres', sql: insCab(indVazio, `private.inventario_hash_calcular($1,1,'${indVazio}'::jsonb)`), params: [EC.inv, ADMIN] });
ok('A22 EM_CONSOLIDACAO: cabeçalho "vazio" coerente consigo mesmo (0 itens, hash certo), mas o escopo vigente tem 4 bens — recusado (itens ≠ escopo)', protegido(r, 'RESULTADO_INCONSISTENTE'), r.err?.message);
r = await tentar({ role: 'postgres', sql: insCab('{"previstos":9,"encontrados_unicos":9,"encontrados_com_divergencia":0,"pendentes_conferencia":0}', `private.inventario_hash_calcular($1,1,'{"previstos":9,"encontrados_unicos":9,"encontrados_com_divergencia":0,"pendentes_conferencia":0}'::jsonb)`), params: [EC.inv, ADMIN] });
ok('A23 EM_CONSOLIDACAO: hash coerente com o JSON, mas indicadores (9 previstos) NÃO reconciliam com os itens gravados (0) — recusado', protegido(r, 'RESULTADO_INCONSISTENTE'), r.err?.message);
r = await tentar({ role: 'postgres', sql: `insert into public.inventario_resultados(inventario_id,versao_escopo,tipo_finalizacao,finalizado_por,pendencias_na_finalizacao,indicadores,hash_resultado) values ($1,9,'NORMAL',$2,'{}','${indVazio}'::jsonb,private.inventario_hash_calcular($1,9,'${indVazio}'::jsonb))`, params: [EC.inv, ADMIN] });
ok('A24 EM_CONSOLIDACAO: cabeçalho de versão de escopo que não é a vigente recusado', protegido(r), r.err?.message);
for (const [rot, sql, par] of [['UPDATE item', `update public.inventario_resultado_itens set qtd_conferencias=9 where inventario_id=$1`, [FZ.inv]],
  ['DELETE item', `delete from public.inventario_resultado_itens where inventario_id=$1`, [FZ.inv]],
  ['UPDATE cabeçalho', `update public.inventario_resultados set hash_resultado=repeat('0',64) where inventario_id=$1`, [FZ.inv]],
  ['DELETE cabeçalho', `delete from public.inventario_resultados where inventario_id=$1`, [FZ.inv]],
  ['TRUNCATE itens', `truncate public.inventario_resultado_itens`, []]]) {
  for (const role of ['postgres', 'service_role', 'authenticated']) {
    r = await tentar({ role, sub: ADMIN, sql, params: par }); ok(`A30 ${role}: ${rot} recusado (trigger de imutabilidade ou privilégio)`, !!r.err, r.err?.message?.slice(0, 70));
  }
}
// quem NÃO é dono não consegue desligar a proteção
for (const role of ['authenticated', 'service_role']) {
  r = await tentar({ role, sub: ADMIN, sql: `set local session_replication_role = replica` });
  ok(`A40 ${role} não consegue desligar triggers (session_replication_role exige superusuário)`, r.err?.code === '42501', r.err?.message);
  r = await tentar({ role, sub: ADMIN, sql: `alter table public.inventario_resultado_itens disable trigger trg_inv_resultado_itens_somente_finalizacao` });
  ok(`A41 ${role} não consegue DISABLE TRIGGER (não é dono)`, r.err?.code === '42501', r.err?.message);
  r = await tentar({ role, sub: ADMIN, sql: `drop trigger trg_inv_resultados_somente_finalizacao on public.inventario_resultados` });
  ok(`A42 ${role} não consegue DROP TRIGGER (não é dono)`, r.err?.code === '42501', r.err?.message);
  r = await tentar({ role, sub: ADMIN, sql: `select private.inventario_hash_calcular($1,1,'{}'::jsonb)`, params: [FZ.inv] });
  ok(`A43 ${role} não executa funções do schema private`, r.err?.code === '42501', r.err?.message);
}
// SIMULAÇÃO de identidade por chamada SQL: o papel de banco continua o de origem, independentemente de claims
r = await tentar({ role: 'authenticated', sub: ADMIN, claim: 'service_role', sql: insItem, params: [FZ.inv, await outroPat(FZ.inv)] });
ok('A50 authenticated com claim role=service_role forjada: continua sem INSERT (a autorização é do papel do banco, não do claim)', r.err?.code === '42501', r.err?.message);
r = await tentar({ role: 'authenticated', sub: ADMIN, claim: 'service_role', sql: `select public.registrar_documento_inventario($1,'RELATORIO_GERAL','x',1,$2,$3,'g')`, params: [FZ.inv, h64('b'), FZ.hash] });
ok('A51 authenticated com claim forjada não executa RPC exclusiva de service_role (EXECUTE por papel)', r.err?.code === '42501', r.err?.message);
for (const guc of ['app.integridade_bypass', 'app.finalizando', 'inventario.finalizacao']) {
  r = await tentar({ pre: [{ sql: `select set_config('${guc}','1',true)` }], role: 'postgres', sql: insItem, params: [FZ.inv, await outroPat(FZ.inv)] });
  ok(`A52 não existe variável de sessão/flag de bypass: definir "${guc}" não libera o INSERT (nem para o dono)`, protegido(r), r.err?.message);
}

// =====================================================================================
// B. Decisão por chamada direta à RPC (independente da interface Flutter) sobre resultado adulterado
// =====================================================================================
const replica = { sql: `set local session_replication_role = replica` };    // dono desliga triggers de usuário só nesta transação
const adultera = async (K, t) => {
  const it = (await one(`select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 and resultado_final like 'ENCONTRADO%' limit 1`, [K.inv])).patrimonio_id;
  const po = await outroPat(K.inv);
  return {
    insert: [replica, { sql: insItem, params: [K.inv, po] }],
    qtd: [replica, { sql: `update public.inventario_resultado_itens set qtd_conferencias=qtd_conferencias+5 where inventario_id=$1 and patrimonio_id=$2`, params: [K.inv, it] }],
    flip: [replica, { sql: `update public.inventario_resultado_itens set resultado_final='NAO_ENCONTRADO', qtd_conferencias=0, ultima_leitura_id=null where inventario_id=$1 and patrimonio_id=$2`, params: [K.inv, it] }],
    apaga: [replica, { sql: `delete from public.inventario_resultado_itens where inventario_id=$1 and patrimonio_id=$2`, params: [K.inv, it] }],
    indic: [replica, { sql: `update public.inventario_resultados set indicadores = jsonb_set(indicadores,'{encontrados_unicos}','99') where inventario_id=$1`, params: [K.inv] }],
    hash: [replica, { sql: `update public.inventario_resultados set hash_resultado=repeat('0',64) where inventario_id=$1`, params: [K.inv] }],
    evento: [replica, { sql: `update public.inventario_eventos set detalhes = jsonb_set(detalhes,'{hash_resultado}', to_jsonb(repeat('0',64))) where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, params: [K.inv] }],
    versao: [replica, { sql: `update public.inventario_resultado_itens set versao_escopo=9 where inventario_id=$1 and patrimonio_id=$2`, params: [K.inv, it] }],
    sem_evento: [replica, { sql: `delete from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, params: [K.inv] }],
  }[t];
};
const ESPERADO = {   // tipo -> falha que a verificação deve apontar
  insert: 'ITENS_NAO_RECONCILIAM', qtd: 'HASH_DIVERGENTE', flip: 'HASH_DIVERGENTE', apaga: 'ITENS_NAO_RECONCILIAM',
  indic: 'HASH_DIVERGENTE', hash: 'HASH_DIVERGENTE', evento: 'EVENTO_FINALIZACAO_DIVERGENTE', versao: 'ITENS_VERSAO_DIVERGENTE',
  sem_evento: 'EVENTO_FINALIZACAO_DIVERGENTE',
};
for (const perfilRot of [['GESTOR (outro aprovador)', GESTOR2], ['ADMIN', ADMIN]]) {
  for (const t of Object.keys(ESPERADO)) {
    r = await tentar({ pre: await adultera(FZ, t), role: 'authenticated', sub: perfilRot[1], sql: `select public.aprovar_inventario($1,$2,'obs') r`, params: [FZ.inv, FZ.doc] });
    ok(`B01 RPC direta aprovar_inventario como ${perfilRot[0]} com adulteração "${t}": RECUSADA (INTEGRIDADE_RESULTADO_COMPROMETIDA, cita ${ESPERADO[t]})`,
      // "hash": o cabeçalho trocado já é barrado pela checagem anterior documento × cabeçalho (também 55000)
      t === 'hash' ? r.err?.code === '55000'
        : (r.err?.code === '55000' && r.err.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && r.err.message.includes(ESPERADO[t])), r.err?.message ?? JSON.stringify(r.res));
  }
}
for (const t of ['qtd', 'insert', 'flip', 'apaga', 'indic', 'hash', 'evento']) {
  r = await tentar({ pre: await adultera(FZ, t), role: 'authenticated', sub: GESTOR2, sql: `select public.devolver_inventario($1,$2,'devolução de teste da integridade') r`, params: [FZ.inv, FZ.doc] });
  ok(`B02 RPC direta devolver_inventario com adulteração "${t}": RECUSADA (mesmo ponto único de decisão)`, t === 'hash' ? r.err?.code === '55000' : r.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', r.err?.message);
}
// adulteração que também reescreve o documento: não passa nem pela checagem original (documento × cabeçalho)
r = await tentar({ pre: [replica, { sql: `update public.inventario_resultados set hash_resultado=repeat('1',64) where inventario_id=$1`, params: [FZ.inv] }], role: 'authenticated', sub: GESTOR2, sql: `select public.aprovar_inventario($1,$2,'obs') r`, params: [FZ.inv, FZ.doc] });
ok('B03 cabeçalho com hash trocado e documento intacto: recusado (por documento × cabeçalho ou por integridade)', !!r.err && r.err.code === '55000', r.err?.message);
// nenhuma recusa deixou efeito: tudo foi revertido, a campanha segue FINALIZADA sem aprovação
ok('B04 nada ficou gravado pelas tentativas (campanha segue FINALIZADO, sem aprovação)',
  (await one(`select status from public.inventarios where id=$1`, [FZ.inv])).status === 'FINALIZADO' && (await one(`select count(*)::int n from public.inventario_aprovacoes where inventario_id=$1`, [FZ.inv])).n === 0);

// adulteração PERSISTIDA (commit) por um operador privilegiado; depois chamadas diretas pelas várias vias
const TP = await ate('finalizada');
{
  const it = (await one(`select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 and resultado_final like 'ENCONTRADO%' limit 1`, [TP.inv])).patrimonio_id;
  await q('begin'); await q(`set local session_replication_role = replica`);
  await q(`update public.inventario_resultado_itens set qtd_conferencias = qtd_conferencias + 5 where inventario_id=$1 and patrimonio_id=$2`, [TP.inv, it]);
  await q('commit');
}
for (const [rot, sub] of [['GESTOR', GESTOR2], ['ADMIN', ADMIN]]) {
  r = await rpc(sub, 'aprovar_inventario', [TP.inv, TP.doc, 'tentativa']);
  ok(`B10 adulteração persistida: aprovar_inventario como ${rot} recusado`, r.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', r.err?.message);
}
r = await rpc(GESTOR2, 'devolver_inventario', [TP.inv, TP.doc, 'devolução de teste da integridade']);
ok('B11 adulteração persistida: devolver_inventario recusado', r.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', r.err?.message);
r = await call(GESTOR2, `select public.aprovar_inventario($1,$2,'via sql direto') r`, [TP.inv, TP.doc]);
ok('B12 chamada SQL direta como authenticated (equivalente ao PostgREST): recusada', r.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', r.err?.message);
r = await call(null, `select public.aprovar_inventario($1,$2,'service') r`, [TP.inv, TP.doc], { role: 'service_role', claim: 'service_role' });
ok('B13 service_role não aprova (RPC não concedida a ele)', r.err?.code === '42501', r.err?.message);
const stTP = await one(`select (select status from public.inventarios where id=$1) s, (select count(*)::int from public.inventario_aprovacoes where inventario_id=$1) a, (select status from public.inventario_documentos where id=$2) d`, [TP.inv, TP.doc]);
ok('B14 a campanha adulterada segue FINALIZADO, sem aprovação e com o documento REGISTRADO', stTP.s === 'FINALIZADO' && stTP.a === 0 && stTP.d === 'REGISTRADO', JSON.stringify(stTP));
r = await rpc(CONS, 'inventario_verificar_integridade_resultado', [TP.inv]);
ok('B15 a verificação aponta COMPROMETIDO (HASH_DIVERGENTE) para a adulteração persistida', j(r)?.estado === 'COMPROMETIDO' && j(r).integro === false && j(r).falhas.includes('HASH_DIVERGENTE'), r.err?.message ?? JSON.stringify(j(r)));

// =====================================================================================
// C. Verificação de integridade (somente leitura)
// =====================================================================================
const ver = (sub, inv) => rpc(sub, 'inventario_verificar_integridade_resultado', [inv]);
for (const [rot, K] of [['FZ', FZ], ['AP', AP]]) {
  r = await ver(CONS, K.inv);
  ok(`C01 ${rot}: INTEGRO, falhas vazias, hash recalculado = gravado = hash devolvido por finalizar_inventario`,
    !r.err && j(r).estado === 'INTEGRO' && j(r).integro === true && j(r).falhas.length === 0 && j(r).hash_recalculado === K.hash && j(r).hash_gravado === K.hash && j(r).hash_confere === true, r.err?.message ?? JSON.stringify(j(r)));
}
{
  const todas = (await q(`select inventario_id from public.inventario_resultados where inventario_id <> $1`, [TP.inv])).rows;
  let todasOk = true; for (const { inventario_id } of todas) { const v = await ver(ADMIN, inventario_id); if (v.err || j(v).integro !== true) todasOk = false; }
  ok(`C02 verificação íntegra em TODOS os ${todas.length} resultados legítimos (nenhum falso positivo)`, todasOk);
}
const FRESH = await ate('finalizada');
for (const t of Object.keys(ESPERADO)) {
  r = await tentar({ pre: await adultera(FRESH, t), role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [FRESH.inv] });
  const v = r.res?.[0]?.r;
  ok(`C10 adulteração "${t}" DETECTADA: estado COMPROMETIDO e falha ${ESPERADO[t]}`, !r.err && v.estado === 'COMPROMETIDO' && v.integro === false && v.falhas.includes(ESPERADO[t]), r.err?.message ?? JSON.stringify(v));
}
r = await tentar({ pre: await adultera(FRESH, 'qtd'), role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [FRESH.inv] });
ok('C11 "qtd" não altera contagens: só o recálculo do hash o detecta (ITENS_NAO_RECONCILIAM ausente)', !!r.res && !r.res[0].r.falhas.includes('ITENS_NAO_RECONCILIAM') && r.res[0].r.falhas.includes('HASH_DIVERGENTE'), r.err?.message);
r = await tentar({ pre: [replica, { sql: `update public.inventario_aprovacoes set resultado_hash=repeat('2',64) where inventario_id=$1`, params: [AP.inv] }], role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [AP.inv] });
ok('C12 cópia do hash na APROVAÇÃO adulterada: detectada (APROVACAO_HASH_DIVERGENTE)', r.res?.[0]?.r.falhas.includes('APROVACAO_HASH_DIVERGENTE'), r.err?.message);
r = await tentar({ pre: [replica, { sql: `update public.inventario_documentos set resultado_hash=repeat('2',64) where inventario_id=$1`, params: [AP.inv] }], role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [AP.inv] });
ok('C13 cópia do hash no DOCUMENTO adulterada: detectada (DOCUMENTO_HASH_DIVERGENTE)', r.res?.[0]?.r.falhas.includes('DOCUMENTO_HASH_DIVERGENTE'), r.err?.message);
r = await ver(CONS, EA.inv); ok('C20 campanha sem resultado (EM_ANDAMENTO): P0002 — "não finalizada" não é "íntegra"', r.err?.code === 'P0002', r.err?.message);
r = await call(null, `select public.inventario_verificar_integridade_resultado($1) r`, [AP.inv], { role: 'anon', claim: 'anon' });
ok('C21 anônimo não verifica', !!r.err);
r = await rpc(OPER, 'inventario_verificar_integridade_resultado', [AP.inv]);
ok('C22 qualquer perfil com inventario.view verifica (leitura apenas)', !r.err && j(r).integro === true, r.err?.message);
const antesEv = (await one(`select (select count(*) from public.inventario_eventos)::int e, (select count(*) from public.inventario_aprovacoes)::int a`));
const v1 = await ver(ADMIN, AP.inv), v2 = await ver(ADMIN, AP.inv);
const dep = (await one(`select (select count(*) from public.inventario_eventos)::int e, (select count(*) from public.inventario_aprovacoes)::int a`));
ok('C23 a verificação não grava nada e é idempotente (mesma resposta, exceto o carimbo de hora)',
  antesEv.e === dep.e && antesEv.a === dep.a && JSON.stringify({ ...j(v1), verificado_em: 0 }) === JSON.stringify({ ...j(v2), verificado_em: 0 }));
ok('C24 a função é STABLE (provolatile = s)', (await one(`select provolatile from pg_proc where proname='inventario_verificar_integridade_resultado'`)).provolatile === 's');
ok('C25 EXECUTE: authenticated sim; anon e public não',
  (await one(`select has_function_privilege('authenticated','public.inventario_verificar_integridade_resultado(uuid)','execute') a, has_function_privilege('anon','public.inventario_verificar_integridade_resultado(uuid)','execute') n`)).a === true
  && (await one(`select has_function_privilege('anon','public.inventario_verificar_integridade_resultado(uuid)','execute') n`)).n === false);

{
  const jv = j(v1);
  ok('C26 contrato com o Flutter: a resposta traz todas as chaves lidas por VerificacaoIntegridade.fromJson, com os tipos esperados',
    ['estado', 'integro', 'falhas', 'hash_gravado', 'hash_recalculado', 'hash_confere', 'itens', 'verificado_em'].every(k => k in jv)
    && typeof jv.estado === 'string' && typeof jv.integro === 'boolean' && Array.isArray(jv.falhas) && typeof jv.hash_confere === 'boolean' && Number.isInteger(jv.itens));
}

// =====================================================================================
// D. Compatibilidade e idempotência do fluxo legítimo
// =====================================================================================
{
  const rep = await rpc(GESTOR, 'finalizar_inventario', [FZ.inv, false, null, null]);
  ok('D01 finalizar_inventario repetido: idempotente (repetida=true, mesmo hash) — o trigger não é acionado de novo', !rep.err && j(rep).repetida === true && j(rep).hash_resultado === FZ.hash, rep.err?.message);
  const a = await rpc(GESTOR2, 'aprovar_inventario', [FZ.inv, FZ.doc, 'ok']);
  ok('D02 fluxo legítimo: aprovar_inventario aprova o resultado íntegro', !a.err && j(a).status === 'APROVADO', a.err?.message);
  const a2 = await rpc(GESTOR2, 'aprovar_inventario', [FZ.inv, FZ.doc, 'ok']);
  ok('D03 aprovar de novo: comportamento anterior preservado (recusa, não duplica aprovação)', !!a2.err || j(a2)?.repetida === true, a2.err?.message);
  ok('D04 uma única aprovação gravada', (await one(`select count(*)::int n from public.inventario_aprovacoes where inventario_id=$1`, [FZ.inv])).n === 1);
  // devolução → nova revisão → aprovação
  const DV = await ate('finalizada');
  const dvr = await rpc(GESTOR2, 'devolver_inventario', [DV.inv, DV.doc, 'devolução de teste com motivo suficiente']);
  ok('D10 devolver resultado íntegro funciona como antes', !dvr.err, dvr.err?.message);
  const pth2 = `${DV.inv}/r2.pdf`; await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":1100}'::jsonb)`, [pth2]);
  const d2 = await svc('registrar_documento_inventario', [DV.inv, 'RELATORIO_GERAL', pth2, 1100, h64('c'), DV.hash, 'gerador-teste']);
  ok('D11 nova revisão do relatório após devolução registra normalmente (registrar_documento_inventario não mudou)', !d2.err, d2.err?.message);
  if (!d2.err) {
    await svc('confirmar_integridade_documento_inventario', [j(d2).documento_id, h64('c')]);
    const sr = await rpc(GESTOR, 'submeter_revisao_inventario', [DV.inv]);
    ok('D12 submeter_revisao_inventario segue funcionando', !sr.err, sr.err?.message);
    const a3 = await rpc(GESTOR2, 'aprovar_inventario', [DV.inv, j(d2).documento_id, 'ok']);
    ok('D13 revisão 2 íntegra aprovada normalmente', !a3.err && j(a3).status === 'APROVADO', a3.err?.message);
  }
}
// a campanha em consolidação é finalizada com o trigger ativo (inclusive com leituras tardias e todos os caminhos da suíte de finalização)
{
  const f = await rpc(GESTOR, 'finalizar_inventario', [EC.inv, false, null, null]);
  ok('D20 finalizar_inventario de campanha EM_CONSOLIDACAO funciona com os triggers (itens + cabeçalho + hash autoverificado)', !f.err && j(f).status === 'FINALIZADO' && /^[0-9a-f]{64}$/.test(j(f).hash_resultado), f.err?.message);
  const v = await ver(ADMIN, EC.inv); ok('D21 e o resultado resultante é INTEGRO', j(v)?.integro === true, v.err?.message);
  const lt = await rpc(OPER, 'abrir_sessao_inventario', [uid(), EC.inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
  const v2 = await ver(ADMIN, EC.inv); ok('D22 leitura tardia/sessão recusada após a finalização não afeta o resultado (continua INTEGRO)', j(v2)?.integro === true && !!lt.err, lt.err?.message);
}
// finalização excepcional também passa pelo trigger
{
  const EX = await mk(); const s = uid();
  await rpc(OPER, 'abrir_sessao_inventario', [s, EX.inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
  await rpc(GESTOR, 'iniciar_consolidacao_inventario', [EX.inv, null]);
  const fx = await rpc(ADMIN, 'finalizar_inventario', [EX.inv, true, 'justificativa excepcional de teste da integridade', null]);
  ok('D30 finalização EXCEPCIONAL (com sessão aberta) continua funcionando e fica íntegra', !fx.err && j(fx).tipo_finalizacao === 'EXCEPCIONAL' && j(await ver(ADMIN, EX.inv))?.integro === true, fx.err?.message);
}

// =====================================================================================
// E. LIMITES REAIS (o que NÃO é resolvido dentro do mesmo banco)
// =====================================================================================
{
  const L = await ate('finalizada');
  const it = (await one(`select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 and resultado_final like 'ENCONTRADO%' limit 1`, [L.inv])).patrimonio_id;
  await q('begin'); await q(`set local session_replication_role = replica`);
  await q(`select set_config('request.jwt.claim.sub',$1,true)`, [ADMIN]);
  await q(`update public.inventario_resultado_itens set qtd_conferencias = qtd_conferencias + 5 where inventario_id=$1 and patrimonio_id=$2`, [L.inv, it]);
  const novo = (await one(`select private.inventario_hash_recalculado($1) h`, [L.inv])).h;
  await q(`update public.inventario_resultados set hash_resultado=$2 where inventario_id=$1`, [L.inv, novo]);
  const v1 = (await one(`select public.inventario_verificar_integridade_resultado($1) r`, [L.inv])).r;
  await q(`update public.inventario_eventos set detalhes = jsonb_set(detalhes,'{hash_resultado}', to_jsonb($2::text)) where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, [L.inv, novo]);
  await q(`update public.inventario_documentos set resultado_hash=$2 where inventario_id=$1`, [L.inv, novo]);
  const v1b = (await one(`select public.inventario_verificar_integridade_resultado($1) r`, [L.inv])).r;   // selo v2 ainda NÃO reescrito
  await q(`update public.inventario_resultado_selos set selo_sha256 = private.inventario_selo_calcular($1) where inventario_id=$1`, [L.inv]);
  const v2 = (await one(`select public.inventario_verificar_integridade_resultado($1) r`, [L.inv])).r;
  await q('rollback');
  ok('E01 dono reescreve itens + hash mas esquece evento/documento: DETECTADO pelas cópias', v1.integro === false && v1.falhas.includes('EVENTO_FINALIZACAO_DIVERGENTE') && v1.falhas.includes('DOCUMENTO_HASH_DIVERGENTE'), JSON.stringify(v1.falhas));
  ok('E02a o dono reescreveu itens, hash, evento e documentos, mas NÃO o selo v2: DETECTADO (SELO_DIVERGENTE) — antes do selo este caso era indetectável',
    v1b.integro === false && v1b.falhas.length === 1 && v1b.falhas[0] === 'SELO_DIVERGENTE', JSON.stringify(v1b.falhas));
  ok('E02 LIMITE REAL: dono com triggers desligados reescrevendo TODAS as cópias, INCLUSIVE o selo v2, de forma consistente NÃO é detectado (só âncora externa do hash/selo resolve)', v2.integro === true, JSON.stringify(v2.falhas));
  // emulação de finalização pelo dono na janela EM_CONSOLIDACAO: indistinguível da real (mesmas regras), documentado
  const EM = await ate('consolidacao');
  await q('begin');
  let emulou = false;
  try {
    await q(`insert into public.inventario_resultado_itens(inventario_id,patrimonio_id,versao_escopo,resultado_final,qtd_conferencias) select inventario_id, patrimonio_id, 1, 'NAO_ENCONTRADO', 0 from public.inventario_escopo_itens where inventario_id=$1 and versao_saida is null`, [EM.inv]);
    const ind = JSON.stringify({ previstos: 4, encontrados_unicos: 0, encontrados_com_divergencia: 0, pendentes_conferencia: 4 });
    await q(`insert into public.inventario_resultados(inventario_id,versao_escopo,tipo_finalizacao,finalizado_por,pendencias_na_finalizacao,indicadores,hash_resultado) values ($1,1,'NORMAL',$2,'{}',$3::jsonb,private.inventario_hash_calcular($1,1,$3::jsonb))`, [EM.inv, ADMIN, ind]);
    emulou = true;
  } catch (e) { emulou = false; }
  await q('rollback');
  ok('E03 LIMITE REAL: o dono pode reproduzir à mão o que finalizar_inventario faz na janela EM_CONSOLIDACAO (itens do escopo + hash coerente) — os gatilhos só garantem as MESMAS invariantes, não a origem da chamada', emulou === true);
}

// =====================================================================================
// G0. Cobertura do selo v2: adulterações em colunas que o hash_resultado (v1) NÃO cobre
// =====================================================================================
const ITEM_ENC = `patrimonio_id = (select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 and resultado_final like 'ENCONTRADO%' order by patrimonio_id limit 1)`;
const SELO_TAMPERS = {   // nome -> [sql, params extra]; $1 = inventario_id
  item_setor: [`update public.inventario_resultado_itens set setor_observado_id = $2::uuid where inventario_id=$1 and ${ITEM_ENC}`, () => [uid()]],
  item_localizacao: [`update public.inventario_resultado_itens set localizacao_observada_id = $2::uuid where inventario_id=$1 and ${ITEM_ENC}`, () => [uid()]],
  item_conservacao: [`update public.inventario_resultado_itens set estado_conservacao = coalesce(estado_conservacao,'') || 'X' where inventario_id=$1 and ${ITEM_ENC}`, () => []],
  item_primeira_leitura: [`update public.inventario_resultado_itens set primeira_lido_em = coalesce(primeira_lido_em, now()) + interval '1 second' where inventario_id=$1 and ${ITEM_ENC}`, () => []],
  item_ultima_leitura_em: [`update public.inventario_resultado_itens set ultima_lido_em = coalesce(ultima_lido_em, now()) + interval '1 second' where inventario_id=$1 and ${ITEM_ENC}`, () => []],
  cab_justificativa: [`update public.inventario_resultados set justificativa = 'texto alterado depois' where inventario_id=$1`, () => []],
  cab_ressalvas: [`update public.inventario_resultados set ressalvas = coalesce(ressalvas,'') || ' alterada' where inventario_id=$1`, () => []],
  cab_tipo: [`update public.inventario_resultados set tipo_finalizacao = 'EXCEPCIONAL', justificativa = repeat('j', 25) where inventario_id=$1`, () => []],
  cab_finalizado_por: [`update public.inventario_resultados set finalizado_por = $2::uuid where inventario_id=$1`, () => [GESTOR2]],
  cab_finalizado_em: [`update public.inventario_resultados set finalizado_em = finalizado_em + interval '1 second' where inventario_id=$1`, () => []],
  cab_pendencias: [`update public.inventario_resultados set pendencias_na_finalizacao = jsonb_set(pendencias_na_finalizacao, '{alterada}', '1') where inventario_id=$1`, () => []],
  cab_bloqueios: [`update public.inventario_resultados set bloqueios_liberados = bloqueios_liberados + 1 where inventario_id=$1`, () => []],
  cab_sessoes: [`update public.inventario_resultados set sessoes_encerradas_na_finalizacao = sessoes_encerradas_na_finalizacao + 1 where inventario_id=$1`, () => []],
  cab_ressalva_sincronizacao: [`update public.inventario_resultados set ressalva_sincronizacao = 'texto alterado' where inventario_id=$1`, () => []],
};
const preSelo = (K, t) => [replica, { sql: SELO_TAMPERS[t][0], params: [K.inv, ...SELO_TAMPERS[t][1]()] }];
const FS = await ate('finalizada');
{
  // 1. nenhuma coluna das duas tabelas fica fora da serialização do selo (guarda contra colunas futuras)
  const def = (await one(`select pg_get_functiondef('private.inventario_selo_calcular(uuid)'::regprocedure) d`)).d;
  for (const [tab, ignora] of [['inventario_resultados', []], ['inventario_resultado_itens', ['inventario_id']]]) {
    const cols = (await q(`select column_name from information_schema.columns where table_schema='public' and table_name=$1 order by ordinal_position`, [tab])).rows.map(x => x.column_name);
    const fora = cols.filter(cn => !ignora.includes(cn) && !def.includes(`'${cn}'`));
    ok(`G01 selo v2 cobre TODAS as ${cols.length} colunas de ${tab} (nenhuma fora; nova coluna futura quebra este teste)`, fora.length === 0, `fora: ${fora.join(',')}`);
  }
  for (const t of Object.keys(SELO_TAMPERS)) {
    r = await tentar({ pre: preSelo(FS, t), role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [FS.inv] });
    const v = r.res?.[0]?.r;
    ok(`G02 ${t}: coluna que o hash v1 NÃO cobria agora é DETECTADA (COMPROMETIDO, SELO_DIVERGENTE) com hash_confere=true`,
      !r.err && v.estado === 'COMPROMETIDO' && v.falhas.includes('SELO_DIVERGENTE') && v.hash_confere === true && v.selo_confere === false, r.err?.message ?? JSON.stringify(v));
  }
  for (const t of Object.keys(SELO_TAMPERS)) {
    r = await tentar({ pre: preSelo(FS, t), role: 'authenticated', sub: GESTOR2, sql: `select public.aprovar_inventario($1,$2,'obs') r`, params: [FS.inv, FS.doc] });
    ok(`G03 ${t}: aprovar_inventario por RPC direta RECUSADO`, r.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && r.err.message.includes('SELO_DIVERGENTE'), r.err?.message ?? JSON.stringify(r.res));
  }
  // 2. o hash_resultado v1 continua exatamente o da fórmula original (nenhuma alteração de formato)
  const rows = (await q(`select r.inventario_id, r.hash_resultado = encode(sha256(convert_to(r.inventario_id::text || '|v' || r.versao_escopo || '|' || r.indicadores::text || '|' ||
      coalesce((select string_agg(ri.patrimonio_id::text || '|' || ri.resultado_final || '|' || ri.qtd_conferencias || '|' || coalesce(ri.ultima_leitura_id::text, ''), ';' order by ri.patrimonio_id)
                  from public.inventario_resultado_itens ri where ri.inventario_id = r.inventario_id), ''), 'UTF8')), 'hex') as igual
      from public.inventario_resultados r where r.inventario_id <> $1`, [TP.inv])).rows;
  ok(`G04 hash_resultado (v1) de TODOS os ${rows.length} resultados legítimos é exatamente o da fórmula original de finalizar_inventario (formato não mudou)`, rows.length > 0 && rows.every(x => x.igual));
  // 3. todo resultado legítimo tem selo da finalização
  const sel = await one(`select (select count(*)::int from public.inventario_resultados) r, (select count(*)::int from public.inventario_resultado_selos) s,
      (select count(*)::int from public.inventario_resultado_selos where origem = 'FINALIZACAO') f, (select count(*)::int from public.inventario_resultados r where not exists (select 1 from public.inventario_resultado_selos s where s.inventario_id = r.inventario_id)) sem`);
  ok('G05 todo resultado gravado tem exatamente um selo v2 (origem FINALIZACAO), gravado no mesmo ato da finalização', sel.r === sel.s && sel.f === sel.s && sel.sem === 0, JSON.stringify(sel));
  // 4. determinismo: a serialização não depende de TimeZone/DateStyle/extra_float_digits da sessão
  const base = (await one(`select private.inventario_selo_calcular($1) s`, [FS.inv])).s;
  let det = true; const detalhe = [];
  for (const cfgSessao of [`set local timezone='Asia/Tokyo'`, `set local timezone='America/Sao_Paulo'`, `set local datestyle='German, DMY'`, `set local datestyle='SQL, MDY'`, `set local extra_float_digits=-3`, `set local bytea_output='escape'`, `set local intervalstyle='iso_8601'`]) {
    r = await tentar({ pre: [{ sql: cfgSessao }], role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [FS.inv] });
    const v = r.res?.[0]?.r; const igual = !r.err && v.estado === 'INTEGRO' && v.selo_recalculado === base && v.selo_gravado === base;
    if (!igual) { det = false; detalhe.push(cfgSessao); }
  }
  ok('G06 o selo é DETERMINÍSTICO: a verificação segue INTEGRO e o selo recalculado idêntico sob outras configurações de sessão (fuso, estilo de data, float)', det, detalhe.join(' | '));
  // 5. guardas do selo
  const semSelo = [replica, { sql: `delete from public.inventario_resultado_selos where inventario_id=$1`, params: [FS.inv] }, { sql: `set local session_replication_role = origin` }];
  const insSelo = (origem, selo) => `insert into public.inventario_resultado_selos(inventario_id, selo_sha256, itens, origem) values ($1, ${selo}, 4, '${origem}')`;
  r = await tentar({ pre: semSelo, role: 'postgres', sql: insSelo('FINALIZACAO', `private.inventario_selo_calcular($1)`), params: [FS.inv] });
  ok('G10 dono: selo "da finalização" fora da janela EM_CONSOLIDACAO recusado (RESULTADO_IMUTAVEL)', protegido(r), r.err?.message);
  r = await tentar({ pre: semSelo, role: 'postgres', sql: insSelo('RETROATIVO', `repeat('a',64)`), params: [FS.inv] });
  ok('G11 dono: selo com valor que não é o dos dados gravados recusado (RESULTADO_INCONSISTENTE)', protegido(r, 'RESULTADO_INCONSISTENTE'), r.err?.message);
  r = await tentar({ pre: semSelo, role: 'postgres', sql: insSelo('RETROATIVO', `private.inventario_selo_calcular($1)`), params: [FS.inv] });
  ok('G12 selo RETROATIVO correto é aceito (caminho da selagem de resultados legados)', !r.err, r.err?.message);
  r = await tentar({ role: 'postgres', sql: insSelo('RETROATIVO', `private.inventario_selo_calcular($1)`), params: [FS.inv] });
  ok('G13 resultado já selado: segundo selo recusado (chave primária)', r.err?.code === '23505', r.err?.message);
  r = await tentar({ role: 'postgres', sql: insSelo('RETROATIVO', `repeat('a',64)`), params: [EA.inv] });
  ok('G14 selo para campanha sem resultado recusado', !!r.err, r.err?.message);
  for (const [rot, sql] of [['UPDATE', `update public.inventario_resultado_selos set selo_sha256 = repeat('0',64) where inventario_id=$1`], ['DELETE', `delete from public.inventario_resultado_selos where inventario_id=$1`]]) {
    for (const role of ['postgres', 'service_role', 'authenticated']) {
      r = await tentar({ role, sub: ADMIN, sql, params: [FS.inv] }); ok(`G15 ${role}: ${rot} do selo recusado (imutável / sem privilégio)`, !!r.err, r.err?.message?.slice(0, 70));
    }
  }
  r = await tentar({ role: 'postgres', sql: `truncate public.inventario_resultado_selos` });
  ok('G16 TRUNCATE do selo recusado até para o dono', !!r.err, r.err?.message?.slice(0, 70));
  const pv = await one(`select has_table_privilege('service_role','public.inventario_resultado_selos','insert') i, has_table_privilege('service_role','public.inventario_resultado_selos','update') u,
      has_table_privilege('service_role','public.inventario_resultado_selos','delete') d, has_table_privilege('authenticated','public.inventario_resultado_selos','insert') ai,
      has_table_privilege('authenticated','public.inventario_resultado_selos','select') s, has_table_privilege('anon','public.inventario_resultado_selos','select') ans`);
  ok('G17 privilégios do selo: service_role sem escrita; authenticated só SELECT; anon nada', !pv.i && !pv.u && !pv.d && !pv.ai && pv.s && !pv.ans, JSON.stringify(pv));
  // 6. selo ausente = falha (resultado não verificável não é íntegro)
  r = await tentar({ pre: [replica, { sql: `delete from public.inventario_resultado_selos where inventario_id=$1`, params: [FS.inv] }], role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [FS.inv] });
  ok('G20 resultado SEM selo: COMPROMETIDO (SELO_AUSENTE) — ausência de selo nunca é "íntegro"', r.res?.[0]?.r.estado === 'COMPROMETIDO' && r.res[0].r.falhas.includes('SELO_AUSENTE') && r.res[0].r.selo_confere === false, r.err?.message);
  r = await tentar({ pre: [replica, { sql: `delete from public.inventario_resultado_selos where inventario_id=$1`, params: [FS.inv] }], role: 'authenticated', sub: GESTOR2, sql: `select public.aprovar_inventario($1,$2,'obs') r`, params: [FS.inv, FS.doc] });
  ok('G21 resultado SEM selo: aprovar_inventario recusado', r.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && r.err.message.includes('SELO_AUSENTE'), r.err?.message);
  // 7. idempotência: finalizar de novo não gera nem altera selo
  const mdSelos = async () => (await one(`select md5(coalesce(string_agg(x::text, '|' order by x.inventario_id), '')) h, count(*)::int n from public.inventario_resultado_selos x`));
  const s0 = await mdSelos();
  await rpc(GESTOR, 'finalizar_inventario', [FS.inv, false, null, null]); await rpc(GESTOR, 'finalizar_inventario', [FS.inv, false, null, null]);
  const s1 = await mdSelos();
  ok('G30 finalizar_inventario repetido não cria nem altera selos (idempotência)', s0.h === s1.h && s0.n === s1.n);
  ok('G31 o selo é amarrado ao hash v1 (cabeçalho inclui hash_resultado): trocar só o hash_resultado já diverge o selo',
    (await tentar({ pre: [replica, { sql: `update public.inventario_resultados set hash_resultado=repeat('0',64) where inventario_id=$1`, params: [FS.inv] }], role: 'authenticated', sub: CONS, sql: `select public.inventario_verificar_integridade_resultado($1) r`, params: [FS.inv] })).res?.[0]?.r.falhas.includes('SELO_DIVERGENTE'));
}

// =====================================================================================
// F. REGISTRO DE DOCUMENTOS no servidor (registrar_documento_inventario / inventario_pode_registrar_documento)
//    Chamadas DIRETAS à RPC como service_role (sem Flutter e sem Edge Function): íntegro, comprometido e indisponível.
// =====================================================================================
// Autenticidade (20261127): RELATORIO_GERAL/EXPORTACAO_DADOS/PACOTE_ANALISE só entram pelo RPC OFICIAL (service_role); só o
// CADERNO_EVIDENCIAS usa a assinatura antiga (7 args, NAO_CERTIFICADO). EXPORTACAO_DADOS exige o texto canônico gerado pelo banco
// (testado em inventario_autenticidade_test.mjs); aqui ela só entra nos testes de RECUSA, onde a integridade é checada ANTES do conteúdo.
const OFICIAIS = ['RELATORIO_GERAL', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE'];
// PACOTE_ANALISE (TXT) e EXPORTACAO_DADOS (JSON) exigem o texto canônico do banco byte a byte: só nos testes de recusa (integridade vem antes do conteúdo) e em inventario_autenticidade_test.mjs
const TIPOS_DOC = ['RELATORIO_GERAL', 'CADERNO_EVIDENCIAS'];
const TIPOS_DOC_RECUSA = ['RELATORIO_GERAL', 'CADERNO_EVIDENCIAS', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE'];
let nObj = 0;
const novoObjeto = async inv => { const p = `${inv}/f${++nObj}-${uid().slice(0, 8)}.bin`; await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":2000}'::jsonb)`, [p]); return p; };
const sha64 = () => crypto.randomBytes(32).toString('hex');
const regSql = `select public.registrar_documento_inventario($1,$2,$3,$4,$5,$6,$7) r`;
const regParams = (K, tipoDoc, p, hash = K.hash) => [K.inv, tipoDoc, p, 2000, sha64(), hash, 'gerador-teste'];
const regOficialSql = `select public.registrar_documento_oficial_inventario($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) r`;
// monta a chamada de registro conforme o tipo (digest do dossiê e revisão vêm do banco, como faz a Edge Function)
const regDoc = async (K, tipoDoc, p, hash = K.hash) => {
  if (!OFICIAIS.includes(tipoDoc)) return { sql: regSql, params: regParams(K, tipoDoc, p, hash) };
  const dos = (await one(`select sha256 from public.inventario_dossies where inventario_id=$1`, [K.inv]))?.sha256 ?? '0'.repeat(64);
  const rev = (await one(`select coalesce(max(revisao),0)+1 n from public.inventario_documentos where inventario_id=$1 and tipo=$2`, [K.inv, tipoDoc])).n;
  return { sql: regOficialSql, params: await (await assinador()).args11([K.inv, tipoDoc, p, 2000, sha64(), hash, dos, rev, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:gerador-teste']) };
};
const comoServico = (d) => call(null, d.sql, d.params, { role: 'service_role', claim: 'service_role' });
const tentarReg = async (K, tipoDoc, p, extra = {}) => { const d = await regDoc(K, tipoDoc, p, extra.hash); return tentar({ role: 'service_role', claim: 'service_role', sql: d.sql, params: d.params, pre: extra.pre ?? [] }); };
const tentarPode = (sub, inv, pre = []) => tentar({ pre, role: 'authenticated', sub, sql: `select public.inventario_pode_registrar_documento($1) r`, params: [inv] });
const comprometida = (r, cod) => r.err?.code === '55000' && r.err.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && (!cod || r.err.message.includes(cod));
const contagem = async inv => one(`select (select count(*)::int from public.inventario_documentos where inventario_id=$1) d, (select count(*)::int from public.inventario_eventos where inventario_id=$1) e,
    (select string_agg(status, ',' order by revisao) from public.inventario_documentos where inventario_id=$1 and tipo='RELATORIO_GERAL') st`, [inv]);

// ---- F1. resultado ÍNTEGRO: tudo funciona como antes (compatibilidade com a Edge Function)
const FI = await ate('finalizada');
{
  const antes = await contagem(FI.inv);
  const gerados = [];
  for (const t of TIPOS_DOC) {
    const p = await novoObjeto(FI.inv); const par = await regDoc(FI, t, p);
    const d = await comoServico(par);
    ok(`F01 resultado ÍNTEGRO: registrar_documento_inventario aceita ${t} por chamada direta (service_role)`, !d.err && j(d).repetida === false && Number.isInteger(j(d).revisao) && !!j(d).documento_id, d.err?.message);
    if (!d.err) gerados.push({ t, p, par, id: j(d).documento_id });
  }
  const rep = gerados[0] && await comoServico(gerados[0].par);
  ok('F02 chamada repetida (mesmo caminho e SHA-256) segue idempotente: repetida=true, sem duplicar', rep && !rep.err && j(rep).repetida === true && j(rep).documento_id === gerados[0].id, rep?.err?.message);
  const dep = await contagem(FI.inv);
  ok('F03 só entraram os 2 documentos novos (nenhum a mais pela repetição)', dep.d === antes.d + 2, JSON.stringify({ antes, dep }));
  // fluxo EXATO da Edge Function: pode_registrar (JWT do usuário) -> registrar (service_role) -> confirmar (service_role) -> aprovar
  const FE = await ate('finalizada');
  const pode = await rpc(GESTOR, 'inventario_pode_registrar_documento', [FE.inv]);
  ok('F10 fluxo da Edge Function, passo 1: pode_registrar devolve as chaves que ela lê (status, hash_resultado, versao_escopo, usuario_id)', !pode.err && ['status', 'hash_resultado', 'versao_escopo', 'usuario_id'].every(k => k in j(pode)) && j(pode).hash_resultado === FE.hash, pode.err?.message);
  const pe = await novoObjeto(FE.inv); const sh = sha64();
  const reg = await svc('registrar_documento_inventario', [FE.inv, 'RELATORIO_GERAL', pe, 2000, sh, j(pode).hash_resultado, `edge:inventario-registrar-documento:conteudo-nao-regenerado-no-servidor:${j(pode).usuario_id}`]);
  ok('F11 passo 2: registrar devolve documento_id/revisao/repetida (contrato lido pela Edge Function)', !reg.err && ['documento_id', 'revisao', 'repetida'].every(k => k in j(reg)) && j(reg).revisao === 2, reg.err?.message);
  const cf = await svc('confirmar_integridade_documento_inventario', [j(reg).documento_id, sh]);
  ok('F12 passo 3: confirmar_integridade_documento_inventario confirma', !cf.err && j(cf).confirmado === true, cf.err?.message);
  const ap = await rpc(GESTOR2, 'aprovar_inventario', [FE.inv, j(reg).documento_id, 'ok']);
  ok('F13 passo 4: a nova revisão registrada pelo fluxo da Edge Function é aprovável', !ap.err && j(ap).status === 'APROVADO', ap.err?.message);
}
{
  const args = (await one(`select pg_get_function_arguments('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure) a`)).a;
  ok('F20 assinatura de registrar_documento_inventario inalterada (nomes e tipos que a Edge Function usa)',
    ['p_inventario_id uuid', 'p_tipo text', 'p_storage_path text', 'p_tamanho_bytes bigint', 'p_sha256 text', 'p_resultado_hash text', 'p_gerador text'].every(a => args.includes(a)), args);
  const edge = fs.readFileSync(path.join(BASE, 'functions', 'inventario-registrar-documento', 'index.ts'), 'utf8');
  ok('F21 a Edge Function atual NÃO precisa mudar: repassa hint/code de erro das duas RPCs e usa só os parâmetros/retornos acima',
    edge.includes('ePode.hint ?? ePode.code') && edge.includes('reg.error.hint ?? reg.error.code') && edge.includes('pode.hash_resultado') && edge.includes('reg.data.documento_id')
    && ['p_inventario_id', 'p_tipo', 'p_storage_path', 'p_tamanho_bytes', 'p_sha256', 'p_resultado_hash', 'p_gerador'].every(a => edge.includes(a)) && edge.includes('42501') && edge.includes('P0002'));
  const g = await one(`select has_function_privilege('service_role','public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)','execute') s, has_function_privilege('authenticated','public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)','execute') a,
      has_function_privilege('anon','public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)','execute') n, has_function_privilege('authenticated','public.inventario_pode_registrar_documento(uuid)','execute') pa, has_function_privilege('anon','public.inventario_pode_registrar_documento(uuid)','execute') pn`);
  ok('F22 grants inalterados: registrar só service_role; pode_registrar só authenticated', g.s && !g.a && !g.n && g.pa && !g.pn, JSON.stringify(g));
  let r2 = await call(ADMIN, regSql, regParams(FI, 'RELATORIO_GERAL', 'x'), { role: 'authenticated', claim: 'authenticated' });
  ok('F23 authenticated (inclusive ADMIN) continua sem executar registrar_documento_inventario', r2.err?.code === '42501', r2.err?.message);
  r2 = await call(null, regSql, regParams(FI, 'RELATORIO_GERAL', 'x'), { role: 'service_role', claim: 'authenticated' });
  ok('F24 papel service_role com claim que não é de service_role: a verificação original (auth.role) continua recusando', r2.err?.code === '42501', r2.err?.message);
}

// ---- F2. resultado COMPROMETIDO: recusado em chamada direta, para cada tipo de adulteração
const FC = await ate('finalizada');
{
  for (const t of Object.keys(ESPERADO).filter(x => x !== 'hash')) {
    const p = await novoObjeto(FC.inv);
    r = await tentarReg(FC, 'RELATORIO_GERAL', p, { pre: await adultera(FC, t) });
    ok(`F30 service_role, registrar direto com adulteração "${t}": RECUSADO (INTEGRIDADE_RESULTADO_COMPROMETIDA, cita ${ESPERADO[t]})`, comprometida(r, ESPERADO[t]), r.err?.message ?? JSON.stringify(r.res));
    r = await tentarPode(GESTOR, FC.inv, await adultera(FC, t));
    ok(`F31 passo 1 da Edge Function (pode_registrar, JWT do usuário) com adulteração "${t}": recusa ANTES de qualquer upload`, comprometida(r, ESPERADO[t]), r.err?.message ?? JSON.stringify(r.res));
  }
  // hash do cabeçalho trocado: com o hash antigo cai na checagem existente; com o hash forjado (coerente com o cabeçalho) cai na integridade
  let p = await novoObjeto(FC.inv);
  r = await tentarReg(FC, 'RELATORIO_GERAL', p, { pre: await adultera(FC, 'hash') });
  ok('F32 cabeçalho com hash trocado + documento com o hash ANTIGO: recusado (RESULTADO_HASH_DIVERGENTE)', r.err?.code === '22023' && r.err.hint === 'RESULTADO_HASH_DIVERGENTE', r.err?.message);
  r = await tentarReg(FC, 'RELATORIO_GERAL', p, { pre: await adultera(FC, 'hash'), hash: h64('0') });
  ok('F33 cabeçalho com hash trocado + documento forjado com o hash NOVO (passa a checagem antiga): recusado pela integridade (HASH_DIVERGENTE)', comprometida(r, 'HASH_DIVERGENTE'), r.err?.message ?? JSON.stringify(r.res));
  for (const t of TIPOS_DOC_RECUSA) {
    p = await novoObjeto(FC.inv);
    r = await tentarReg(FC, t, p, { pre: await adultera(FC, 'qtd') });
    ok(`F34 adulteração "qtd": tipo ${t} também recusado (todos os tipos carregam a marca do resultado)`, comprometida(r, 'HASH_DIVERGENTE'), r.err?.message);
  }
  // colunas que o hash v1 não cobria (selo v2)
  for (const t of Object.keys(SELO_TAMPERS)) {
    p = await novoObjeto(FC.inv);
    r = await tentarReg(FC, 'RELATORIO_GERAL', p, { pre: preSelo(FC, t) });
    const r2 = await tentarPode(GESTOR, FC.inv, preSelo(FC, t));
    ok(`F35 ${t}: registrar direto E pode_registrar recusados (SELO_DIVERGENTE)`, comprometida(r, 'SELO_DIVERGENTE') && comprometida(r2, 'SELO_DIVERGENTE'), (r.err ?? r2.err)?.message);
  }
  // sem selo
  p = await novoObjeto(FC.inv);
  r = await tentarReg(FC, 'RELATORIO_GERAL', p, { pre: [replica, { sql: `delete from public.inventario_resultado_selos where inventario_id=$1`, params: [FC.inv] }] });
  ok('F36 resultado SEM selo: registro recusado (SELO_AUSENTE)', comprometida(r, 'SELO_AUSENTE'), r.err?.message);
  // cópia do hash no documento/aprovação já existentes adulterada
  p = await novoObjeto(FC.inv);
  r = await tentarReg(FC, 'RELATORIO_GERAL', p, { pre: [replica, { sql: `update public.inventario_documentos set resultado_hash=repeat('2',64) where inventario_id=$1`, params: [FC.inv] }] });
  ok('F37 cópia do hash num documento anterior adulterada: registro recusado (DOCUMENTO_HASH_DIVERGENTE)', comprometida(r, 'DOCUMENTO_HASH_DIVERGENTE'), r.err?.message);
}
// adulteração PERSISTIDA: nada é gravado por nenhuma via (inclui o retorno idempotente e os 4 tipos)
const TP2 = await ate('finalizada');
{
  const it = (await one(`select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 and resultado_final like 'ENCONTRADO%' limit 1`, [TP2.inv])).patrimonio_id;
  await q('begin'); await q(`set local session_replication_role = replica`);
  await q(`update public.inventario_resultado_itens set qtd_conferencias = qtd_conferencias + 5 where inventario_id=$1 and patrimonio_id=$2`, [TP2.inv, it]);
  await q('commit');
  const antes = await contagem(TP2.inv);
  const existente = (await one(`select storage_path, sha256, tamanho_bytes from public.inventario_documentos where inventario_id=$1`, [TP2.inv]));
  const resultados = [];
  for (const t of TIPOS_DOC_RECUSA) resultados.push(await comoServico(await regDoc(TP2, t, await novoObjeto(TP2.inv))));
  ok('F40 adulteração persistida: os 4 tipos recusados por chamada direta', resultados.every(x => x.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA'), resultados.map(x => x.err?.message).join(' | '));
  const idem = await svc('registrar_documento_inventario', [TP2.inv, 'RELATORIO_GERAL', existente.storage_path, Number(existente.tamanho_bytes), existente.sha256, TP2.hash, 'gerador-teste']);
  ok('F41 o retorno idempotente (documento já registrado) também é recusado: resultado comprometido não "confirma" documento nenhum', idem.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && !idem.res, idem.err?.message);
  const dep = await contagem(TP2.inv);
  ok('F42 nada foi gravado: mesmos documentos e eventos, documento anterior continua REGISTRADO (não foi SUBSTITUIDO)', JSON.stringify(antes) === JSON.stringify(dep) && dep.st === 'REGISTRADO', JSON.stringify({ antes, dep }));
  for (const [rot, sub] of [['GESTOR', GESTOR], ['ADMIN', ADMIN]]) {
    const pr = await rpc(sub, 'inventario_pode_registrar_documento', [TP2.inv]);
    ok(`F43 pode_registrar como ${rot}: recusado (a Edge Function nem chega a receber os bytes)`, pr.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA' && pr.err.code === '55000', pr.err?.message);
  }
  const pc = await rpc(CONS, 'inventario_pode_registrar_documento', [TP2.inv]);
  ok('F44 permissão continua sendo checada primeiro (CONSULTA recebe 42501, não detalhes da integridade)', pc.err?.code === '42501', pc.err?.message);
  const vv = await rpc(CONS, 'inventario_verificar_integridade_resultado', [TP2.inv]);
  ok('F45 e a verificação pública aponta COMPROMETIDO para o mesmo resultado', j(vv)?.estado === 'COMPROMETIDO', vv.err?.message);
}

// ---- F3. verificação INDISPONÍVEL: falha fechada (nenhum registro é feito)
const FD = await ate('finalizada');
{
  const defAntes = (await one(`select md5(pg_get_functiondef('private.inventario_integridade_falhas(uuid)'::regprocedure)) m`)).m;
  const antes = await contagem(FD.inv);
  const FALHA = 'create or replace function private.inventario_integridade_falhas(p_inventario_id uuid) returns text[] language plpgsql as $f$ begin raise exception \'falha simulada da verificação\'; end $f$';
  const NULO = 'create or replace function private.inventario_integridade_falhas(p_inventario_id uuid) returns text[] language sql as $f$ select null::text[] $f$';
  const LENTA = 'create or replace function private.inventario_integridade_falhas(p_inventario_id uuid) returns text[] language plpgsql as $f$ begin perform pg_sleep(2); return array[]::text[]; end $f$';
  const VARIANTES = [['função de verificação lança erro', [{ sql: FALHA }], 'INTEGRIDADE_INDISPONIVEL'],
    ['função de verificação devolve NULL', [{ sql: NULO }], 'INTEGRIDADE_INDISPONIVEL'],
    ['função de verificação ausente (removida)', [{ sql: 'drop function private.inventario_integridade_falhas(uuid)' }], 'INTEGRIDADE_INDISPONIVEL'],
    ['verificação estoura o tempo (statement_timeout)', [{ sql: LENTA }, { sql: `set local statement_timeout = '200ms'` }], null]];
  for (const [rot, pre, hint] of VARIANTES) {
    const p = await novoObjeto(FD.inv);
    r = await tentarReg(FD, 'RELATORIO_GERAL', p, { pre });
    ok(`F50 service_role, registrar direto com ${rot}: RECUSADO${hint ? ` (${hint})` : ' (cancelamento por tempo, 57014)'} — nunca tratado como íntegro`, !r.res && (hint ? r.err?.code === '55000' && r.err.hint === hint : r.err?.code === '57014'), r.err?.message ?? JSON.stringify(r.res));
    r = await tentarPode(GESTOR, FD.inv, pre);
    ok(`F51 pode_registrar com ${rot}: RECUSADO — a Edge Function não recebe nem grava bytes`, !r.res && (hint ? r.err?.code === '55000' && r.err.hint === hint : r.err?.code === '57014'), r.err?.message ?? JSON.stringify(r.res));
  }
  const depois = await contagem(FD.inv);
  ok('F52 as simulações não deixaram rastro: mesma contagem de documentos/eventos e a função de verificação original intacta (md5)',
    JSON.stringify(antes) === JSON.stringify(depois) && (await one(`select md5(pg_get_functiondef('private.inventario_integridade_falhas(uuid)'::regprocedure)) m`)).m === defAntes);
  // sanidade: sem simulação, o mesmo cenário registra normalmente
  const ok1 = await svc('registrar_documento_inventario', regParams(FD, 'RELATORIO_GERAL', await novoObjeto(FD.inv)));
  ok('F53 sanidade: sem a falha simulada o mesmo resultado registra normalmente', !ok1.err, ok1.err?.message);
}

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
