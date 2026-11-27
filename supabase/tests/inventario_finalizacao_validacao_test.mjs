// Validação da FINALIZAÇÃO do inventário — PostgreSQL ISOLADO (porta 54329, db invtec_test). Nunca produção.
// Complementa inventario_f5_test.mjs: cada cenário abaixo exercita as RPCs REAIS (security definer, RLS, triggers),
// com sessões simuladas por request.jwt.claim.sub + set role. Nada é simulado por repositório falso.
// Cenários: 1 normal completa · 2 NAO_ENCONTRADO · 3 sessões abertas · 4 envios pendentes · 5 divergências ·
//           6 excepcional/justificativa · 7 preservação de leituras e revisões · 8 resultado e hash ·
//           9 imutabilidade · 10 leituras após a finalização.
import pg from 'pg';
import crypto from 'node:crypto';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
if (cfg.port !== 54329 || cfg.host !== 'localhost') throw new Error('Somente Postgres local isolado');
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
let _assinador = null; const assinador = async () => (_assinador ??= await prepararAssinatura(q));
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a9'), GESTOR = U('b9'), GESTOR2 = U('b8'), OPER = U('d9'), OPER2 = U('d8'), CONS = U('c9');
const uid = () => crypto.randomUUID();
const sha = s => crypto.createHash('sha256').update(s, 'utf8').digest('hex');
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [GESTOR2, 'GESTOR'], [OPER, 'OPERADOR'], [OPER2, 'OPERADOR'], [CONS, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
const SPARE = uid(); await q(`insert into public.setores(id,nome) values ($1,'SPARE')`, [SPARE]);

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
const j = r => r.res?.[0]?.r;
const hint = r => r.err?.hint;

let seq = 0;
async function mk({ n = 3, aprov = 'EXIGE_OUTRO_APROVADOR' } = {}) {
  const k = ++seq; const setor = uid();
  await q(`insert into public.setores(id,nome) values ($1,$2)`, [setor, 'VAL' + k]);
  const pats = [], nums = [];
  for (let i = 0; i < n; i++) {
    const id = uid(), num = `V${k}_${i}`;
    await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status) values ($1,$2,$3,$4,$5,'Dell','DISPONIVEL')`, [id, tipo, setor, ADMIN, num]);
    pats.push(id); nums.push(num);
  }
  const r = await rpc(GESTOR, 'abrir_inventario', [`Validação ${k}`, 2026, `VAL${k}`, 'd', setor, '2026-11-01', '2026-12-31', '2026-11-20', ['DISPONIVEL'],
    'OPCIONAIS', 'OPCIONAL', aprov, JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: OPER2, funcao: 'CONFERENTE' }])]);
  if (r.err) throw r.err;
  return { k, setor, inv: j(r).inventario_id, pats, nums };
}
const sess = async (sub, inv) => { const id = uid(); const r = await rpc(sub, 'abrir_sessao_inventario', [id, inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]); if (r.err) throw r.err; return id; };
const item = (t, extra = {}) => ({ id: uid(), tombamento: t, metodo: 'CODIGO_BARRAS', lido_em: new Date().toISOString(), versao_escopo: 1, ...extra });
const send = (sub, sid, itens) => rpc(sub, 'enviar_leituras_inventario', [sid, JSON.stringify(itens)]);
const ind = async inv => j(await rpc(GESTOR, 'inventario_indicadores', [inv]));
const prontidao = async inv => j(await rpc(GESTOR, 'inventario_prontidao_finalizacao', [inv]));
const consolidar = inv => rpc(GESTOR, 'iniciar_consolidacao_inventario', [inv, null]);
const finalizar = (sub, inv, exc = false, just = null, res = null) => rpc(sub, 'finalizar_inventario', [inv, exc, just, res]);
const status = async inv => (await q(`select status from public.inventarios where id=$1`, [inv])).rows[0].status;
const one = async (s, p) => (await q(s, p)).rows[0];
const snapPat = async () => (await one(`select (select count(*) from public.movimentacoes) m, (select md5(string_agg(t::text, '|' order by id)) from public.patrimonios t) p`));

// "nada mudou" depois de uma finalização RECUSADA (a transação da RPC é revertida por inteiro)
async function estadoCampanha(inv) {
  return one(`select
    (select status from public.inventarios where id=$1) status,
    (select count(*) from public.inventario_resultados where inventario_id=$1)::int resultados,
    (select count(*) from public.inventario_resultado_itens where inventario_id=$1)::int itens,
    (select count(*) from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO')::int ev_fin,
    (select count(*) from public.inventario_sessoes where inventario_id=$1 and status='ABERTA')::int abertas,
    (select count(*) from public.inventario_bloqueios where inventario_id=$1 and ativo)::int bloqueios_ativos,
    (select md5(coalesce(string_agg(s::text, '|' order by id), '')) from public.inventario_sessoes s where inventario_id=$1) sessoes_md5`, [inv]);
}
async function recusada(r, inv, antes, codigo, h) {
  const depois = await estadoCampanha(inv);
  return r.err?.code === codigo && (h ? r.err?.hint === h : true) && depois.status === 'EM_CONSOLIDACAO' && depois.resultados === 0 && depois.itens === 0
    && depois.ev_fin === 0 && JSON.stringify(depois) === JSON.stringify(antes);
}
// fotografia das tabelas de evidência/revisão que a finalização NÃO pode tocar
async function snapEvidencias(inv) {
  return one(`select
    (select md5(coalesce(string_agg(l::text, '|' order by id), '')) from public.inventario_leituras l where inventario_id=$1) leituras,
    (select count(*) from public.inventario_leituras where inventario_id=$1)::int n_leituras,
    (select md5(coalesce(string_agg(d::text, '|' order by id), '')) from public.inventario_divergencias d where inventario_id=$1) divergencias,
    (select md5(coalesce(string_agg(r::text, '|' order by r.id), '')) from public.inventario_divergencia_revisoes r
        where r.divergencia_id in (select id from public.inventario_divergencias where inventario_id=$1)) revisoes,
    (select count(*) from public.inventario_divergencia_revisoes r where r.divergencia_id in (select id from public.inventario_divergencias where inventario_id=$1))::int n_revisoes,
    (select md5(coalesce(string_agg(a::text, '|' order by a.leitura_id), '')) from public.inventario_leitura_anulacoes a
        where a.leitura_id in (select id from public.inventario_leituras where inventario_id=$1)) anulacoes,
    (select md5(coalesce(string_agg(e::text, '|' order by e.patrimonio_id), '')) from public.inventario_escopo_itens e where inventario_id=$1) escopo`, [inv]);
}
const itensCongelados = async inv => (await q(`select patrimonio_id, resultado_final, qtd_conferencias, ultima_leitura_id from public.inventario_resultado_itens where inventario_id=$1 order by patrimonio_id`, [inv])).rows;

// =====================================================================================
// 1. Finalização NORMAL com todos os bens conferidos
// =====================================================================================
const N1 = await mk({ n: 3 }); const snapPat1 = await snapPat();
const sN1 = await sess(OPER, N1.inv);
await send(OPER, sN1, N1.nums.map(t => item(t)));
await rpc(OPER, 'encerrar_sessao_inventario', [sN1, 'fim', null]);
await consolidar(N1.inv);
let P = await prontidao(N1.inv);
ok('V01 prontidão: 3/3 conferidos, sem pendências, normal liberada', P.pode_finalizar_normal === true && P.motivos_bloqueio.length === 0 && P.previstos === 3 && P.encontrados_unicos === 3 && P.nao_encontrados_ate_agora === 0, JSON.stringify(P));
let r = await finalizar(GESTOR, N1.inv, false, null, 'sem ressalvas');
const FN1 = j(r);
ok('V02 GESTOR finaliza: FINALIZADO/NORMAL, hash de 64 hex, sem sessão encerrada à força', !r.err && FN1.status === 'FINALIZADO' && FN1.tipo_finalizacao === 'NORMAL' && /^[0-9a-f]{64}$/.test(FN1.hash_resultado) && FN1.sessoes_encerradas === 0, r.err?.message);
let it = await itensCongelados(N1.inv);
ok('V03 congelou 3 itens, TODOS ENCONTRADO_SEM_DIVERGENCIA, nenhum NAO_ENCONTRADO', it.length === 3 && it.every(x => x.resultado_final === 'ENCONTRADO_SEM_DIVERGENCIA' && x.qtd_conferencias === 1 && x.ultima_leitura_id), JSON.stringify(it.map(x => x.resultado_final)));
let RF = j(await rpc(CONS, 'inventario_resultado_final', [N1.inv]));
ok('V04 indicadores congelados: 3 previstos, 3 encontrados, 0 pendentes', RF.indicadores.previstos === 3 && RF.indicadores.encontrados_unicos === 3 && RF.indicadores.pendentes_conferencia === 0 && RF.visao === 'CONGELADO_NA_FINALIZACAO');
ok('V05 pendências na finalização todas zeradas; ressalva do operador preservada', RF.pendencias_na_finalizacao.sessoes_abertas === 0 && RF.pendencias_na_finalizacao.leituras_pendentes_declaradas === 0
  && RF.pendencias_na_finalizacao.divergencias_pendentes_revisao === 0 && RF.ressalvas === 'sem ressalvas' && RF.justificativa == null);
ok('V06 finalizar não escreve em patrimonios nem em movimentacoes', JSON.stringify(await snapPat()) === JSON.stringify(snapPat1));
ok('V07 evento INVENTARIO_FINALIZADO único, com o mesmo hash', (await one(`select count(*)::int n, min(detalhes->>'hash_resultado') h from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, [N1.inv])).n === 1
  && (await one(`select detalhes->>'hash_resultado' h from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, [N1.inv])).h === FN1.hash_resultado);

// =====================================================================================
// 2. Bens NÃO conferidos → NAO_ENCONTRADO (sem presumir extravio, sem tocar o cadastro)
// =====================================================================================
const N2 = await mk({ n: 4 }); const snapPat2 = await snapPat();
const sN2 = await sess(OPER, N2.inv);
const l1 = item(N2.nums[1]);
await send(OPER, sN2, [item(N2.nums[0]), l1, item('TOMB-FORA-DO-ESCOPO')]);
const lid1 = (await one(`select id from public.inventario_leituras where id=$1`, [l1.id])).id;
r = await rpc(GESTOR, 'anular_leitura_inventario', [lid1, 'leitura equivocada: era outro equipamento']);
ok('V10 setup: leitura do bem 1 anulada pela gestão antes da consolidação', !r.err, r.err?.message);
const dvf = (await one(`select id from public.inventario_divergencias where inventario_id=$1 and status='PENDENTE' and leitura_id <> $2 limit 1`, [N2.inv, lid1]));
ok('V11 setup: a leitura de tombamento desconhecido gerou divergência PENDENTE', !!dvf?.id);
r = await rpc(GESTOR, 'revisar_divergencia_inventario', [dvf.id, 'DESCARTADA', 'tombamento não pertence à campanha']);
await rpc(OPER, 'encerrar_sessao_inventario', [sN2, 'fim', null]); await consolidar(N2.inv);
P = await prontidao(N2.inv);
ok('V12 requisitos técnicos atendidos MESMO com 3 de 4 bens sem conferência (cobertura ≠ requisito)', P.pode_finalizar_normal === true && P.previstos === 4 && P.encontrados_unicos === 1 && P.nao_encontrados_ate_agora === 3, JSON.stringify(P));
r = await finalizar(GESTOR, N2.inv);
const FN2 = j(r);
it = await itensCongelados(N2.inv);
const porPat = Object.fromEntries(it.map(x => [x.patrimonio_id, x]));
ok('V13 finaliza com 4 itens congelados: 1 encontrado e 3 NAO_ENCONTRADO', !r.err && it.length === 4 && it.filter(x => x.resultado_final === 'NAO_ENCONTRADO').length === 3 && it.filter(x => x.resultado_final === 'ENCONTRADO_SEM_DIVERGENCIA').length === 1, r.err?.message ?? JSON.stringify(it.map(x => x.resultado_final)));
ok('V14 bem lido e depois ANULADO fica NAO_ENCONTRADO, sem conferência nem leitura vigente', porPat[N2.pats[1]].resultado_final === 'NAO_ENCONTRADO' && porPat[N2.pats[1]].qtd_conferencias === 0 && porPat[N2.pats[1]].ultima_leitura_id === null);
ok('V15 bens nunca lidos: NAO_ENCONTRADO com qtd 0 e sem leitura', [2, 3].every(i => porPat[N2.pats[i]].resultado_final === 'NAO_ENCONTRADO' && porPat[N2.pats[i]].qtd_conferencias === 0 && porPat[N2.pats[i]].ultima_leitura_id === null));
ok('V16 leitura de bem fora do escopo não vira item congelado', it.length === 4 && !(await one(`select 1 x from public.inventario_resultado_itens ri join public.patrimonios p on p.id=ri.patrimonio_id where ri.inventario_id=$1 and p.numero_patrimonio='TOMB-FORA-DO-ESCOPO'`, [N2.inv])));
RF = j(await rpc(CONS, 'inventario_resultado_final', [N2.inv]));
ok('V17 indicadores congelados: 4 previstos, 1 encontrado, 3 pendentes_conferencia (= os 3 NAO_ENCONTRADO)', RF.indicadores.previstos === 4 && RF.indicadores.encontrados_unicos === 1 && RF.indicadores.pendentes_conferencia === 3);
ok('V18 NAO_ENCONTRADO não altera o bem: status segue DISPONIVEL, cadastro e movimentações idênticos', JSON.stringify(await snapPat()) === JSON.stringify(snapPat2)
  && (await one(`select count(*)::int n from public.patrimonios where id = any($1) and status='DISPONIVEL'`, [N2.pats])).n === 4);
r = await call(CONS, `select * from public.inventario_listar_resultado_itens($1,'NAO_ENCONTRADO',50,null,null)`, [N2.inv]);
ok('V19 a lista de NAO_ENCONTRADO traz exatamente os 3 bens', !r.err && r.res.length === 3 && new Set(r.res.map(x => x.patrimonio_id)).size === 3 && [1, 2, 3].every(i => r.res.some(x => x.patrimonio_id === N2.pats[i])));

// =====================================================================================
// 3. Bloqueio por SESSÕES ABERTAS
// =====================================================================================
const N3 = await mk({ n: 2 }); await rpc(GESTOR, 'ativar_bloqueio_inventario', [N3.inv, 'GERENCIA', 'bloqueio da campanha 3']);
const sN3 = await sess(OPER, N3.inv); await send(OPER, sN3, [item(N3.nums[0])]); await consolidar(N3.inv);
let antes = await estadoCampanha(N3.inv);
P = await prontidao(N3.inv);
ok('V20 prontidão acusa SESSOES_ABERTAS (e só ela)', P.pode_finalizar_normal === false && P.motivos_bloqueio.length === 1 && P.motivos_bloqueio[0] === 'SESSOES_ABERTAS');
r = await finalizar(GESTOR, N3.inv);
ok('V21 finalização normal recusada (55000 / FINALIZACAO_NORMAL_BLOQUEADA) SEM nenhum efeito colateral', await recusada(r, N3.inv, antes, '55000', 'FINALIZACAO_NORMAL_BLOQUEADA'), r.err?.message);
ok('V22 a sessão continua ABERTA e o bloqueio da campanha continua ATIVO após a recusa', antes.abertas === 1 && antes.bloqueios_ativos === 1);
r = await finalizar(ADMIN, N3.inv);
ok('V23 nem ADMIN contorna pela via normal', r.err?.code === '55000' && hint(r) === 'FINALIZACAO_NORMAL_BLOQUEADA');
await rpc(OPER, 'encerrar_sessao_inventario', [sN3, 'fim', null]);
r = await finalizar(GESTOR, N3.inv);
ok('V24 encerrada a sessão, a finalização normal passa (1 encontrado, 1 NAO_ENCONTRADO, bloqueio liberado)', !r.err && j(r).tipo_finalizacao === 'NORMAL' && j(r).bloqueios_liberados === 1, r.err?.message);

// =====================================================================================
// 4. Bloqueio por ENVIOS PENDENTES declarados
// =====================================================================================
const N4 = await mk({ n: 2 }); const sN4 = await sess(OPER, N4.inv); await send(OPER, sN4, [item(N4.nums[0])]);
r = await rpc(OPER, 'declarar_pendencias_sessao', [sN4, 4, null]);
await rpc(OPER, 'encerrar_sessao_inventario', [sN4, 'fim', null]); await consolidar(N4.inv);
antes = await estadoCampanha(N4.inv);
P = await prontidao(N4.inv);
ok('V30 sessão ENCERRADA com 4 envios pendentes declarados: só ENVIOS_PENDENTES_DECLARADOS bloqueia', P.motivos_bloqueio.length === 1 && P.motivos_bloqueio[0] === 'ENVIOS_PENDENTES_DECLARADOS' && P.pendencias.leituras_pendentes_declaradas === 4 && antes.abertas === 0);
r = await finalizar(GESTOR, N4.inv);
ok('V31 finalização normal recusada sem efeito colateral', await recusada(r, N4.inv, antes, '55000', 'FINALIZACAO_NORMAL_BLOQUEADA'), r.err?.message);
r = await rpc(GESTOR, 'declarar_pendencias_sessao', [sN4, 0, 'dispositivo descartado e leituras refeitas']);
r = await finalizar(GESTOR, N4.inv);
ok('V32 pendência zerada com motivo (auditado) libera a finalização normal', !r.err && j(r).tipo_finalizacao === 'NORMAL', r.err?.message);
ok('V33 o resultado congelado guarda a ressalva de que o servidor só conhece o que foi enviado', /dispositivos desconectados/.test(j(await rpc(CONS, 'inventario_resultado_final', [N4.inv])).ressalva_sincronizacao));

// =====================================================================================
// 5. Bloqueio por DIVERGÊNCIAS pendentes de revisão
// =====================================================================================
const N5 = await mk({ n: 2 }); const sN5 = await sess(OPER, N5.inv); await send(OPER, sN5, [item(N5.nums[0]), item('TOMB-DESCONHECIDO-5')]);
await rpc(OPER, 'encerrar_sessao_inventario', [sN5, 'fim', null]); await consolidar(N5.inv);
antes = await estadoCampanha(N5.inv);
P = await prontidao(N5.inv);
ok('V40 divergência PENDENTE: só DIVERGENCIAS_PENDENTES_REVISAO bloqueia', P.motivos_bloqueio.length === 1 && P.motivos_bloqueio[0] === 'DIVERGENCIAS_PENDENTES_REVISAO' && P.pendencias.divergencias_pendentes_revisao === 1);
r = await finalizar(GESTOR, N5.inv);
ok('V41 finalização normal recusada sem efeito colateral', await recusada(r, N5.inv, antes, '55000', 'FINALIZACAO_NORMAL_BLOQUEADA'), r.err?.message);
const dv5 = (await one(`select id from public.inventario_divergencias where inventario_id=$1`, [N5.inv])).id;
await rpc(GESTOR, 'revisar_divergencia_inventario', [dv5, 'ENCAMINHADA', 'encaminhada ao setor responsável']);
P = await prontidao(N5.inv);
ok('V42 divergência ENCAMINHADA ("em análise") NÃO impede a finalização normal e é registrada como pendência', P.pode_finalizar_normal === true && P.pendencias.divergencias_em_analise === 1);
r = await finalizar(GESTOR, N5.inv);
RF = j(await rpc(CONS, 'inventario_resultado_final', [N5.inv]));
ok('V43 finaliza e congela a divergência em análise como pendência conhecida', !r.err && RF.pendencias_na_finalizacao.divergencias_em_analise === 1, r.err?.message);
// divergência confirmada/descartada também não bloqueia
const N5b = await mk({ n: 2 }); const sN5b = await sess(OPER, N5b.inv); await send(OPER, sN5b, [item(N5b.nums[0]), item('TOMB-DESCONHECIDO-5B')]);
await rpc(OPER, 'encerrar_sessao_inventario', [sN5b, 'fim', null]); await consolidar(N5b.inv);
const dv5b = (await one(`select id from public.inventario_divergencias where inventario_id=$1`, [N5b.inv])).id;
await rpc(GESTOR, 'revisar_divergencia_inventario', [dv5b, 'CONFIRMADA', 'divergência confirmada em campo']);
r = await finalizar(GESTOR, N5b.inv);
ok('V44 divergência CONFIRMADA (revisada) não bloqueia', !r.err && j(r).tipo_finalizacao === 'NORMAL', r.err?.message);
// as três causas ao mesmo tempo
const N5c = await mk({ n: 2 }); const sN5c = await sess(OPER, N5c.inv); await send(OPER, sN5c, [item('TOMB-DESCONHECIDO-5C')]);
await rpc(OPER, 'declarar_pendencias_sessao', [sN5c, 2, null]); await consolidar(N5c.inv);
P = await prontidao(N5c.inv);
ok('V45 as 3 causas juntas: 3 motivos listados e normal bloqueada', P.pode_finalizar_normal === false && ['SESSOES_ABERTAS', 'ENVIOS_PENDENTES_DECLARADOS', 'DIVERGENCIAS_PENDENTES_REVISAO'].every(m => P.motivos_bloqueio.includes(m)), JSON.stringify(P.motivos_bloqueio));

// =====================================================================================
// 6. Finalização EXCEPCIONAL e exigência de justificativa
// =====================================================================================
const N6 = await mk({ n: 3 }); const sN6 = await sess(OPER, N6.inv); await send(OPER, sN6, [item(N6.nums[0]), item('TOMB-DESCONHECIDO-6')]);
await rpc(OPER, 'declarar_pendencias_sessao', [sN6, 2, null]); await consolidar(N6.inv);
antes = await estadoCampanha(N6.inv);
const JUST = 'Equipe encerrou o expediente com dispositivo offline; prazo regimental';
r = await finalizar(GESTOR, N6.inv, true, JUST);
ok('V50 GESTOR NÃO finaliza excepcionalmente (42501), mesmo com justificativa', await recusada(r, N6.inv, antes, '42501'));
for (const [rot, just] of [['nula', null], ['vazia', ''], ['só espaços', ' '.repeat(40)], ['19 caracteres', 'a'.repeat(19)], ['curta com espaços ao redor (10 úteis)', '   ' + 'b'.repeat(10) + '   '.repeat(5)]]) {
  r = await finalizar(ADMIN, N6.inv, true, just);
  ok(`V51 excepcional com justificativa ${rot} recusada (22023) e sem efeito colateral`, await recusada(r, N6.inv, antes, '22023'), r.err?.message);
}
r = await finalizar(ADMIN, N6.inv, true, 'c'.repeat(20), 'Resultado limitado às leituras enviadas');
const FN6 = j(r);
ok('V52 exatamente 20 caracteres úteis é aceito (limite do banco = 20; a tela exige 10 → ver relatório)', !r.err && FN6.tipo_finalizacao === 'EXCEPCIONAL', r.err?.message);
RF = j(await rpc(CONS, 'inventario_resultado_final', [N6.inv]));
ok('V53 resultado guarda tipo EXCEPCIONAL, justificativa, ressalvas e as 3 pendências existentes', RF.tipo_finalizacao === 'EXCEPCIONAL' && RF.justificativa === 'c'.repeat(20) && RF.ressalvas === 'Resultado limitado às leituras enviadas'
  && RF.pendencias_na_finalizacao.sessoes_abertas === 1 && RF.pendencias_na_finalizacao.leituras_pendentes_declaradas === 2 && RF.pendencias_na_finalizacao.divergencias_pendentes_revisao === 1, JSON.stringify(RF.pendencias_na_finalizacao));
ok('V54 a sessão que estava aberta foi encerrada pela finalização (1) e o motivo ficou registrado', FN6.sessoes_encerradas === 1 && (await one(`select observacao_encerramento o, status s from public.inventario_sessoes where id=$1`, [sN6])).o === 'Encerrada automaticamente na finalização do inventário');
ok('V55 evento registra a justificativa e as pendências', (await one(`select detalhes->>'justificativa' j, detalhes->'pendencias'->>'sessoes_abertas' s from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, [N6.inv])).j === 'c'.repeat(20));
// campanha EM_CONSOLIDACAO: é a única janela em que um cabeçalho de resultado pode existir (a finalização insere nela);
// o cabeçalho precisa ser CONSISTENTE (hash dos itens gravados e indicadores batendo, como exige a migration de
// integridade 20261126100000) para que o INSERT chegue ao CHECK da tabela, que é o que este teste exercita.
const V56 = await mk({ n: 1 }); await consolidar(V56.inv);
// itens do escopo (como a finalização os criaria) para que o cabeçalho cubra o escopo vigente inteiro
await call(null, `insert into public.inventario_resultado_itens(inventario_id,patrimonio_id,versao_escopo,resultado_final,qtd_conferencias) select inventario_id, patrimonio_id, 1, 'NAO_ENCONTRADO', 0 from public.inventario_escopo_itens where inventario_id=$1 and versao_saida is null`, [V56.inv], { role: 'postgres' });
const IND56 = '{"previstos":1,"encontrados_unicos":0,"encontrados_com_divergencia":0,"pendentes_conferencia":1}';
r = await call(null, `insert into public.inventario_resultados(inventario_id,versao_escopo,tipo_finalizacao,finalizado_por,justificativa,pendencias_na_finalizacao,indicadores,hash_resultado) values ($1,1,'EXCEPCIONAL',$2,'curta','{}',$3::jsonb,
  encode(sha256(convert_to($1::uuid::text || '|v1|' || $3::jsonb::text || '|' || coalesce((select string_agg(ri.patrimonio_id::text || '|' || ri.resultado_final || '|' || ri.qtd_conferencias || '|' || coalesce(ri.ultima_leitura_id::text, ''), ';' order by ri.patrimonio_id) from public.inventario_resultado_itens ri where ri.inventario_id = $1), ''), 'UTF8')), 'hex'))`,
  [V56.inv, ADMIN, IND56], { role: 'postgres' });
ok('V56 defesa em profundidade: o CHECK da tabela também recusa EXCEPCIONAL sem justificativa ≥ 20', r.err?.code === '23514', r.err?.message);
r = await finalizar(ADMIN, N1.inv, true, 'tentativa em campanha já finalizada normalmente');
ok('V57 excepcional sobre campanha já finalizada é idempotente (devolve o resultado normal, não troca o tipo)', j(r)?.repetida === true && j(r).tipo_finalizacao === 'NORMAL' && j(r).hash_resultado === FN1.hash_resultado);

// =====================================================================================
// 7. Preservação das leituras e das revisões administrativas
// =====================================================================================
const N7 = await mk({ n: 4 }); const sN7 = await sess(OPER, N7.inv);
const lA = item(N7.nums[0]), lB = item(N7.nums[1]), lC = item(N7.nums[2]);
await send(OPER, sN7, [lA, lB, lC, item('TOMB-DESCONHECIDO-7'), item(N7.nums[0])]);   // 5ª leitura = repetida deliberada
await rpc(GESTOR, 'anular_leitura_inventario', [lB.id, 'leitura anulada pela gestão antes do fechamento']);
const dvs = (await q(`select id from public.inventario_divergencias where inventario_id=$1`, [N7.inv])).rows;
await rpc(GESTOR, 'revisar_divergencia_inventario', [dvs[0].id, 'ENCAMINHADA', 'primeira análise da divergência']);
await rpc(GESTOR2, 'revisar_divergencia_inventario', [dvs[0].id, 'CONFIRMADA', 'segunda análise: confirmada']);
await rpc(OPER, 'encerrar_sessao_inventario', [sN7, 'fim', null]); await consolidar(N7.inv);
const ev0 = await snapEvidencias(N7.inv);
ok('V60 setup: 5 leituras, 1 anulação, 2 revisões da mesma divergência', ev0.n_leituras === 5 && ev0.n_revisoes === 2);
r = await finalizar(GESTOR, N7.inv); const FN7 = j(r);
const ev1 = await snapEvidencias(N7.inv);
ok('V61 leituras idênticas byte a byte antes e depois de finalizar (nenhuma apagada, alterada ou reaceita)', !r.err && ev0.leituras === ev1.leituras && ev1.n_leituras === 5, r.err?.message);
ok('V62 divergências, TODAS as revisões e a anulação preservadas sem alteração', ev0.divergencias === ev1.divergencias && ev0.revisoes === ev1.revisoes && ev1.n_revisoes === 2 && ev0.anulacoes === ev1.anulacoes);
ok('V63 escopo (fotografia inicial dos itens) inalterado pela finalização', ev0.escopo === ev1.escopo);
const rev = (await q(`select decisao, observacao, revisado_por from public.inventario_divergencia_revisoes where divergencia_id=$1 order by revisado_em, id`, [dvs[0].id])).rows;
ok('V64 histórico das revisões mantém decisões, observações e autores (GESTOR e GESTOR2)', rev.length === 2 && rev[0].decisao === 'ENCAMINHADA' && rev[1].decisao === 'CONFIRMADA' && rev[0].revisado_por === GESTOR && rev[1].revisado_por === GESTOR2 && /segunda análise/.test(rev[1].observacao));
it = await itensCongelados(N7.inv); const byP = Object.fromEntries(it.map(x => [x.patrimonio_id, x]));
ok('V65 bem lido 2× (repetida) = 1 conferência única; bem com leitura anulada = NAO_ENCONTRADO', byP[N7.pats[0]].resultado_final === 'ENCONTRADO_SEM_DIVERGENCIA' && byP[N7.pats[0]].qtd_conferencias === 2 && byP[N7.pats[1]].resultado_final === 'NAO_ENCONTRADO' && byP[N7.pats[2]].resultado_final === 'ENCONTRADO_SEM_DIVERGENCIA');
ok('V66 a leitura apontada em cada item congelado existe e pertence ao bem (rastreabilidade)', (await one(`select count(*)::int n from public.inventario_resultado_itens ri join public.inventario_leituras l on l.id=ri.ultima_leitura_id where ri.inventario_id=$1 and l.patrimonio_id=ri.patrimonio_id`, [N7.inv])).n === 2);

// =====================================================================================
// 8. Resultado congelado e HASH
// =====================================================================================
async function hashIndependente(inv) {
  const hdr = await one(`select versao_escopo, indicadores::text ind, hash_resultado from public.inventario_resultados where inventario_id=$1`, [inv]);
  const itens = (await q(`select patrimonio_id::text pid, resultado_final rf, qtd_conferencias qtd, coalesce(ultima_leitura_id::text,'') ul from public.inventario_resultado_itens where inventario_id=$1`, [inv])).rows
    .sort((a, b) => (a.pid < b.pid ? -1 : a.pid > b.pid ? 1 : 0)).map(x => `${x.pid}|${x.rf}|${x.qtd}|${x.ul}`).join(';');
  return { calc: sha(`${inv}|v${hdr.versao_escopo}|${hdr.ind}|${itens}`), gravado: hdr.hash_resultado };
}
for (const [rot, K, F] of [['normal completa', N1, FN1], ['com NAO_ENCONTRADO', N2, FN2], ['excepcional', N6, FN6], ['com revisões', N7, FN7]]) {
  const h = await hashIndependente(K.inv);
  ok(`V70 hash recalculado FORA do banco (SHA-256 sobre id|versão|indicadores|itens) confere — ${rot}`, h.calc === h.gravado && h.gravado === F.hash_resultado, `${h.calc} vs ${h.gravado}`);
}
ok('V71 campanhas diferentes, hashes diferentes', new Set([FN1, FN2, FN6, FN7].map(x => x.hash_resultado)).size === 4);
r = await finalizar(ADMIN, N2.inv);
ok('V72 repetir a finalização devolve o MESMO hash e não gera 2º resultado nem 2º evento', j(r)?.repetida === true && j(r).hash_resultado === FN2.hash_resultado
  && (await one(`select (select count(*) from public.inventario_resultados where inventario_id=$1)::int r, (select count(*) from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO')::int e`, [N2.inv])).r === 1);
r = await rpc(CONS, 'inventario_resultado_final', [N2.inv]);
ok('V73 leitura do resultado por inventario.view devolve o hash gravado e o estado congelado', j(r).hash_resultado === FN2.hash_resultado && j(r).versao_escopo === 1 && !!j(r).finalizado_em && j(r).finalizado_por === GESTOR);
r = await call(null, `select public.inventario_resultado_final($1) r`, [N2.inv], { role: 'anon', claim: 'anon' });
ok('V74 anônimo não lê o resultado', !!r.err);
const novaMes = await rpc(CONS, 'inventario_resultado_final', [(await mk({ n: 1 })).inv]);
ok('V75 campanha não finalizada não tem resultado congelado (P0002)', novaMes.err?.code === 'P0002', novaMes.err?.message);

// =====================================================================================
// 9. Impossibilidade de ALTERAR o resultado após finalizar
// =====================================================================================
const T = N2;   // campanha com NAO_ENCONTRADO
const h0 = await hashIndependente(T.inv);
const sqlNeg = [
  ['UPDATE em resultado_itens (dono)', `update public.inventario_resultado_itens set resultado_final='ENCONTRADO_SEM_DIVERGENCIA' where inventario_id=$1`, 'postgres'],
  ['DELETE em resultado_itens (dono)', `delete from public.inventario_resultado_itens where inventario_id=$1`, 'postgres'],
  ['TRUNCATE em resultado_itens (dono)', `truncate public.inventario_resultado_itens`, 'postgres'],
  ['UPDATE em resultados — hash (dono)', `update public.inventario_resultados set hash_resultado=repeat('0',64) where inventario_id=$1`, 'postgres'],
  ['UPDATE em resultados — indicadores (dono)', `update public.inventario_resultados set indicadores='{}'::jsonb where inventario_id=$1`, 'postgres'],
  ['DELETE em resultados (dono)', `delete from public.inventario_resultados where inventario_id=$1`, 'postgres'],
  ['TRUNCATE em resultados (dono)', `truncate public.inventario_resultados`, 'postgres'],
  ['UPDATE em resultados (authenticated)', `update public.inventario_resultados set hash_resultado=repeat('0',64) where inventario_id=$1`, 'authenticated'],
  ['INSERT em resultado_itens (authenticated)', `insert into public.inventario_resultado_itens(inventario_id,patrimonio_id,versao_escopo,resultado_final,qtd_conferencias) values ($1,gen_random_uuid(),1,'NAO_ENCONTRADO',0)`, 'authenticated'],
  ['DELETE em resultado_itens (authenticated)', `delete from public.inventario_resultado_itens where inventario_id=$1`, 'authenticated'],
  ['status direto → APROVADO (authenticated)', `update public.inventarios set status='APROVADO' where id=$1`, 'authenticated'],
  ['status direto FINALIZADO → EM_ANDAMENTO (dono)', `update public.inventarios set status='EM_ANDAMENTO' where id=$1`, 'postgres'],
  ['status direto FINALIZADO → EM_CONSOLIDACAO (dono)', `update public.inventarios set status='EM_CONSOLIDACAO' where id=$1`, 'postgres'],
  ['DELETE da campanha finalizada (dono)', `delete from public.inventarios where id=$1`, 'postgres'],
];
for (const [rot, sql, role] of sqlNeg) {
  r = await call(GESTOR, sql, sql.includes('$1') ? [T.inv] : [], { role });
  ok(`V80 recusado: ${rot}`, !!r.err, r.err ? r.err.message.slice(0, 80) : 'NÃO FOI RECUSADO');
}
const lidT = (await one(`select id from public.inventario_leituras where inventario_id=$1 limit 1`, [T.inv])).id;
r = await rpc(GESTOR, 'anular_leitura_inventario', [lidT, 'tentativa de anular após o congelamento']);
ok('V81 anular leitura após finalizar: 55000', r.err?.code === '55000');
r = await rpc(GESTOR, 'revisar_divergencia_inventario', [(await one(`select id from public.inventario_divergencias where inventario_id=$1 limit 1`, [T.inv])).id, 'CONFIRMADA', 'tentativa pós-congelamento']);
ok('V82 revisar divergência após finalizar: 55000', r.err?.code === '55000');
r = await rpc(ADMIN, 'revisar_escopo_inventario', [T.inv, ['DISPONIVEL', 'BAIXADO'], 'tentativa de alterar o escopo depois', true]);
ok('V83 revisar escopo após finalizar: recusado (55000)', r.err?.code === '55000', r.err?.message);
r = await rpc(GESTOR, 'iniciar_consolidacao_inventario', [T.inv, null]);
ok('V84 reiniciar consolidação em campanha FINALIZADA: recusado (55000) e o estado não muda', r.err?.code === '55000' && (await status(T.inv)) === 'FINALIZADO', r.err?.message);
r = await rpc(ADMIN, 'reverter_consolidacao_inventario', [T.inv, 'tentativa de reabrir campanha já finalizada']);
ok('V85 nem ADMIN reabre campanha FINALIZADA pela reversão de consolidação (55000)', r.err?.code === '55000' && (await status(T.inv)) === 'FINALIZADO', r.err?.message);
const sNova = uid(); r = await rpc(OPER2, 'abrir_sessao_inventario', [sNova, T.inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
ok('V86 nova sessão em campanha finalizada: recusada (55000)', r.err?.code === '55000', r.err?.message);
r = await rpc(ADMIN, 'ativar_bloqueio_inventario', [T.inv, 'GERENCIA', 'tentativa de bloquear campanha finalizada']);
ok('V87 não ativa bloqueio de campanha finalizada (55000)', r.err?.code === '55000', r.err?.message);
const h1 = await hashIndependente(T.inv);
ok('V88 após TODAS as tentativas, resultado, itens e hash seguem idênticos', h1.calc === h0.calc && h1.gravado === h0.gravado && h1.gravado === FN2.hash_resultado && (await itensCongelados(T.inv)).length === 4);
r = await rpc(GESTOR, 'registrar_correcao_posterior_inventario', [T.inv, 'OUTRA', 'correção documental posterior à finalização', null, null]);
ok('V89 correção POSTERIOR é o caminho permitido: registra, não altera o congelado e não muda o hash', !r.err && j(r).altera_resultado_congelado === false && (await hashIndependente(T.inv)).gravado === FN2.hash_resultado, r.err?.message);

// =====================================================================================
// 10. Comportamento das leituras recebidas APÓS a finalização
// =====================================================================================
const I0 = await ind(T.inv); const itens0 = JSON.stringify(await itensCongelados(T.inv));
const snapPat10 = await snapPat();
const nDiv0 = (await one(`select count(*)::int n from public.inventario_divergencias where inventario_id=$1`, [T.inv])).n;
const sGhost = sN2;                                    // sessão que ficou ENCERRADA (normal) antes da finalização
const tardia = item(N2.nums[2], { lido_em: new Date(Date.now() - 7200000).toISOString() });   // bem que ficou NAO_ENCONTRADO
r = await send(OPER, sGhost, [tardia]);
ok('V90 leitura de bem NAO_ENCONTRADO chegando depois: aceita só como EVIDENCIA_POSTERIOR', !r.err && j(r).resultados[0].aceite === 'EVIDENCIA_POSTERIOR', r.err?.message ?? JSON.stringify(j(r)));
ok('V91 a evidência guarda autor, sessão e horário originais', await (async () => { const l = await one(`select user_id,sessao_id,lido_em,recebido_em,aceite from public.inventario_leituras where id=$1`, [tardia.id]); return l.user_id === OPER && l.sessao_id === sGhost && new Date(l.lido_em) < new Date(l.recebido_em) && l.aceite === 'EVIDENCIA_POSTERIOR'; })());
ok('V92 o bem continua NAO_ENCONTRADO no resultado congelado; itens e hash intactos', JSON.stringify(await itensCongelados(T.inv)) === itens0 && (await hashIndependente(T.inv)).gravado === FN2.hash_resultado
  && (await one(`select resultado_final r from public.inventario_resultado_itens where inventario_id=$1 and patrimonio_id=$2`, [T.inv, N2.pats[2]])).r === 'NAO_ENCONTRADO');
const I1 = await ind(T.inv);
ok('V93 indicadores vivos não mudam (encontrados/pendentes); só o contador de evidências posteriores sobe', I1.encontrados_unicos === I0.encontrados_unicos && I1.pendentes_conferencia === I0.pendentes_conferencia && I1.evidencias_posteriores === (I0.evidencias_posteriores ?? 0) + 1, JSON.stringify([I0.evidencias_posteriores, I1.evidencias_posteriores]));
r = await send(OPER, sGhost, [tardia]);
ok('V94 reenvio do mesmo UUID depois da finalização: DUPLICADA (idempotente), sem 2ª evidência', !r.err && j(r).resultados[0].status === 'DUPLICADA' && j(r).duplicadas === 1 && j(r).aceitas === 0 && (await one(`select count(*)::int n from public.inventario_leituras where id=$1`, [tardia.id])).n === 1, JSON.stringify(j(r)));
r = await send(OPER, sGhost, [item('TOMB-DESCONHECIDO-POS')]);
const nDiv1 = (await one(`select count(*)::int n from public.inventario_divergencias where inventario_id=$1`, [T.inv])).n;
ok('V95 leitura posterior de tombamento desconhecido: EVIDENCIA_POSTERIOR e nenhuma divergência nova a revisar', !r.err && j(r).resultados[0].aceite === 'EVIDENCIA_POSTERIOR' && nDiv1 === nDiv0, r.err?.message ?? JSON.stringify({ aceite: j(r)?.resultados?.[0]?.aceite, nDiv0, nDiv1 }));
ok('V96 a campanha segue FINALIZADA e o hash continua o mesmo depois das leituras tardias', (await status(T.inv)) === 'FINALIZADO' && (await hashIndependente(T.inv)).gravado === FN2.hash_resultado);
// sessão que ESTAVA ABERTA na finalização excepcional
r = await send(OPER, sN6, [item(N6.nums[1])]);
ok('V97 sessão encerrada À FORÇA pela finalização excepcional só gera evidência posterior', !r.err && j(r).resultados[0].aceite === 'EVIDENCIA_POSTERIOR', r.err?.message ?? JSON.stringify(j(r)));
RF = j(await rpc(CONS, 'inventario_resultado_final', [N6.inv]));
ok('V98 resultado excepcional intacto após a leitura tardia (mesmo hash, mesmos indicadores)', RF.hash_resultado === FN6.hash_resultado && RF.indicadores.encontrados_unicos === 1 && (await hashIndependente(N6.inv)).calc === FN6.hash_resultado);
// a leitura tardia não pode mais ser anulada nem revista; e não altera o resultado
r = await rpc(GESTOR, 'anular_leitura_inventario', [tardia.id, 'tentando anular evidência posterior']);
ok('V99 evidência posterior também não é anulável (campanha congelada)', r.err?.code === '55000', r.err?.message);
// leituras tardias pelo operador sem sessão válida / sessão de outro usuário
r = await send(OPER2, sGhost, [item(N2.nums[3])]);
ok('V9A operador diferente não envia por sessão alheia depois da finalização', !!r.err || j(r)?.resultados?.[0]?.aceite !== 'CONTABILIZAVEL', r.err?.message ?? JSON.stringify(j(r)));
ok('V9B leituras tardias nunca viram CONTABILIZAVEL em nenhuma campanha finalizada deste teste', (await one(`select count(*)::int n from public.inventario_leituras l join public.inventarios i on i.id=l.inventario_id where i.status='FINALIZADO' and l.aceite='CONTABILIZAVEL' and l.recebido_em > (select finalizado_em from public.inventario_resultados where inventario_id=l.inventario_id)`)).n === 0);
ok('V9C evidências tardias não alteraram patrimonios nem movimentacoes', JSON.stringify(await snapPat()) === JSON.stringify(snapPat10));

// =====================================================================================
// 11. Leituras tardias em campanha APROVADA (RPCs reais; Storage = FIXTURE de teste)
// =====================================================================================
const svc = (fn, args) => rpc(null, fn, args, { role: 'service_role', claim: 'service_role' });
const h64 = ch => ch.repeat(64);
await q(`create schema if not exists storage; create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, metadata jsonb)`);
await q(`grant usage on schema storage to service_role; grant select on storage.objects to service_role`);
const putObj = (name, size) => q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,$2::jsonb)`, [name, JSON.stringify({ size })]);

const AP = await mk({ n: 3 });
const sAP = await sess(OPER, AP.inv);
await send(OPER, sAP, [item(AP.nums[0]), item(AP.nums[1]), item('TOMB-DESCONHECIDO-AP')]);
const dvAP = (await one(`select id from public.inventario_divergencias where inventario_id=$1`, [AP.inv])).id;
await rpc(GESTOR, 'revisar_divergencia_inventario', [dvAP, 'DESCARTADA', 'tombamento não pertence à campanha']);
await rpc(OPER, 'encerrar_sessao_inventario', [sAP, 'fim', null]); await consolidar(AP.inv);
r = await finalizar(GESTOR, AP.inv); const FAP = j(r);
await putObj(`${AP.inv}/r1.pdf`, 1000);
r = await svc('registrar_documento_inventario', [AP.inv, 'RELATORIO_GERAL', `${AP.inv}/r1.pdf`, 1000, h64('a'), FAP.hash_resultado, 'gerador-teste']);
const docAP = j(r)?.documento_id;
await svc('confirmar_integridade_documento_inventario', [docAP, h64('a')]);
r = await rpc(GESTOR2, 'aprovar_inventario', [AP.inv, docAP, 'conferido pela segunda pessoa']);
ok('V100 setup: campanha FINALIZADA, documento registrado com integridade e APROVADA por outra pessoa', !r.err && j(r).status === 'APROVADO' && (await status(AP.inv)) === 'APROVADO', r.err?.message);

// fotografia de tudo que a aprovação consolidou
async function snapAprovado(inv) {
  return one(`select
    (select md5(r::text) from public.inventario_resultados r where inventario_id=$1) resultado,
    (select md5(coalesce(string_agg(i::text, '|' order by i.patrimonio_id), '')) from public.inventario_resultado_itens i where inventario_id=$1) itens,
    (select md5(coalesce(string_agg(d::text, '|' order by d.id), '')) from public.inventario_documentos d where inventario_id=$1) documentos,
    (select md5(coalesce(string_agg(a::text, '|' order by a.id), '')) from public.inventario_aprovacoes a where inventario_id=$1) aprovacoes,
    (select md5(coalesce(string_agg(e::text, '|' order by e.id), '')) from public.inventario_eventos e where inventario_id=$1
        and tipo in ('INVENTARIO_FINALIZADO','INVENTARIO_APROVADO','DOCUMENTO_REGISTRADO','DOCUMENTO_INTEGRIDADE_CONFIRMADA')) eventos_marcos,
    (select status from public.inventarios where id=$1) status`, [inv]);
}
const sn0 = await snapAprovado(AP.inv); const hAP0 = await hashIndependente(AP.inv); const itAP0 = JSON.stringify(await itensCongelados(AP.inv));
const snapPatAP = await snapPat(); const indAP0 = await ind(AP.inv);
ok('V101 estado inicial da campanha aprovada: 1 documento APROVADO, 1 aprovação, 3 itens congelados', (await one(`select (select count(*) from public.inventario_documentos where inventario_id=$1 and status='APROVADO')::int d, (select count(*) from public.inventario_aprovacoes where inventario_id=$1)::int a`, [AP.inv])).a === 1 && JSON.parse(itAP0).length === 3);

// (a) bem NAO_ENCONTRADO lido depois de aprovada
const tAP = item(AP.nums[2], { lido_em: new Date(Date.now() - 3600000).toISOString() });
r = await send(OPER, sAP, [tAP]);
ok('V102 leitura de bem NAO_ENCONTRADO após a APROVAÇÃO: aceita só como EVIDENCIA_POSTERIOR (status_inventario = APROVADO)', !r.err && j(r).resultados[0].aceite === 'EVIDENCIA_POSTERIOR' && j(r).status_inventario === 'APROVADO' && j(r).aceitas === 1, r.err?.message ?? JSON.stringify(j(r)));
// (b) bem já encontrado lido de novo
r = await send(OPER, sAP, [item(AP.nums[0])]);
ok('V103 releitura de bem já encontrado: também só EVIDENCIA_POSTERIOR (não soma conferência)', !r.err && j(r).resultados[0].aceite === 'EVIDENCIA_POSTERIOR', r.err?.message);
// (c) tombamento desconhecido
const nDivAP0 = (await one(`select count(*)::int n from public.inventario_divergencias where inventario_id=$1`, [AP.inv])).n;
r = await send(OPER, sAP, [item('TOMB-DESCONHECIDO-POS-APROVACAO')]);
ok('V104 tombamento desconhecido após a aprovação: EVIDENCIA_POSTERIOR e nenhuma divergência nova para revisar', !r.err && j(r).resultados[0].aceite === 'EVIDENCIA_POSTERIOR'
  && (await one(`select count(*)::int n from public.inventario_divergencias where inventario_id=$1`, [AP.inv])).n === nDivAP0, r.err?.message ?? JSON.stringify(j(r)));
const lAP = await one(`select user_id, sessao_id, lido_em, recebido_em, aceite from public.inventario_leituras where id=$1`, [tAP.id]);
ok('V105 a evidência preserva autor, sessão, horário lido e horário de recebimento', lAP.user_id === OPER && lAP.sessao_id === sAP && new Date(lAP.lido_em) < new Date(lAP.recebido_em) && lAP.aceite === 'EVIDENCIA_POSTERIOR');
// (d) reenvio do mesmo UUID
const nLeiAP = (await one(`select count(*)::int n from public.inventario_leituras where inventario_id=$1`, [AP.inv])).n;
r = await send(OPER, sAP, [tAP]);
ok('V106 reenvio do mesmo UUID depois da aprovação: DUPLICADA, 0 aceitas, nenhuma linha nova', !r.err && j(r).resultados[0].status === 'DUPLICADA' && j(r).duplicadas === 1 && j(r).aceitas === 0
  && (await one(`select count(*)::int n from public.inventario_leituras where inventario_id=$1`, [AP.inv])).n === nLeiAP, r.err?.message ?? JSON.stringify(j(r)));
r = await send(OPER, sAP, [tAP, item(AP.nums[2])]);
ok('V107 lote misto (1 duplicada + 1 nova): só a nova entra, como evidência posterior', !r.err && j(r).duplicadas === 1 && j(r).aceitas === 1 && j(r).resultados.filter(x => x.status !== 'DUPLICADA').every(x => x.aceite === 'EVIDENCIA_POSTERIOR'), JSON.stringify(j(r)));
// (e) preservação
const sn1 = await snapAprovado(AP.inv); const hAP1 = await hashIndependente(AP.inv);
ok('V108 resultado congelado, itens e hash IDÊNTICOS depois das leituras tardias', sn1.resultado === sn0.resultado && sn1.itens === sn0.itens && JSON.stringify(await itensCongelados(AP.inv)) === itAP0 && hAP1.gravado === FAP.hash_resultado && hAP1.calc === hAP1.gravado);
ok('V109 documentos, aprovação e eventos de marco (finalização/aprovação/documento) IDÊNTICOS', sn1.documentos === sn0.documentos && sn1.aprovacoes === sn0.aprovacoes && sn1.eventos_marcos === sn0.eventos_marcos && sn1.status === 'APROVADO');
const indAP1 = await ind(AP.inv);
ok('V10A indicadores vivos: encontrados/pendentes iguais; só evidências posteriores sobem (+4 leituras: 3 novas e 1 duplicada não conta)', indAP1.encontrados_unicos === indAP0.encontrados_unicos && indAP1.pendentes_conferencia === indAP0.pendentes_conferencia
  && indAP1.evidencias_posteriores === (indAP0.evidencias_posteriores ?? 0) + 4, JSON.stringify([indAP0.evidencias_posteriores, indAP1.evidencias_posteriores]));
ok('V10B evidências tardias não tocaram patrimonios nem movimentacoes', JSON.stringify(await snapPat()) === JSON.stringify(snapPatAP));
// (f) o que continua impossível depois de aprovada
r = await rpc(OPER2, 'abrir_sessao_inventario', [uid(), AP.inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
ok('V10C nova sessão em campanha APROVADA: recusada (55000)', r.err?.code === '55000', r.err?.message);
r = await rpc(GESTOR, 'anular_leitura_inventario', [tAP.id, 'tentando anular evidência após a aprovação']);
ok('V10D anular leitura/evidência após a aprovação: recusado (55000)', r.err?.code === '55000', r.err?.message);
r = await rpc(GESTOR, 'revisar_divergencia_inventario', [dvAP, 'CONFIRMADA', 'tentativa de revisar depois de aprovada']);
ok('V10E revisar divergência após a aprovação: recusado (55000)', r.err?.code === '55000', r.err?.message);
r = await finalizar(ADMIN, AP.inv, true, 'tentativa excepcional em campanha já aprovada');
ok('V10F finalizar de novo (inclusive excepcional) é idempotente: APROVADO, mesmo hash, sem 2º resultado', j(r)?.repetida === true && j(r).status === 'APROVADO' && j(r).hash_resultado === FAP.hash_resultado
  && (await one(`select count(*)::int n from public.inventario_resultados where inventario_id=$1`, [AP.inv])).n === 1, r.err?.message ?? JSON.stringify(j(r)));
r = await rpc(GESTOR2, 'aprovar_inventario', [AP.inv, docAP, null]);
ok('V10G aprovar de novo após as leituras tardias: idempotente (repetida), 1 aprovação só', j(r)?.repetida === true && (await one(`select count(*)::int n from public.inventario_aprovacoes where inventario_id=$1`, [AP.inv])).n === 1, r.err?.message);
r = await rpc(ADMIN, 'reverter_consolidacao_inventario', [AP.inv, 'tentativa de reabrir campanha aprovada']);
ok('V10H nem a reversão de consolidação reabre campanha aprovada (55000)', r.err?.code === '55000' && (await status(AP.inv)) === 'APROVADO', r.err?.message);
// (g) documentos: revisão posterior não sobrescreve o aprovado e as leituras tardias não a impedem
await putObj(`${AP.inv}/r2.pdf`, 2000);
r = await svc('registrar_documento_inventario', [AP.inv, 'RELATORIO_GERAL', `${AP.inv}/r2.pdf`, 2000, h64('d'), FAP.hash_resultado, 'gerador-teste']);
ok('V10I após leituras tardias, nova revisão do relatório (rev. 2) é registrada SEM sobrescrever o documento aprovado', j(r)?.revisao === 2
  && (await one(`select status, sha256 from public.inventario_documentos where id=$1`, [docAP])).status === 'APROVADO' && (await one(`select sha256 s from public.inventario_documentos where id=$1`, [docAP])).s === h64('a') && (await status(AP.inv)) === 'APROVADO', r.err?.message);
ok('V10J a aprovação continua apontando para o documento rev. 1 e para o hash do resultado original', (await one(`select documento_revisao rv, resultado_hash h, documento_sha256 s from public.inventario_aprovacoes where inventario_id=$1`, [AP.inv])).rv === 1
  && (await one(`select resultado_hash h from public.inventario_aprovacoes where inventario_id=$1`, [AP.inv])).h === FAP.hash_resultado);
r = await rpc(CONS, 'inventario_resultado_final', [AP.inv]);
ok('V10K leitura do resultado por inventario.view segue devolvendo o hash original após as evidências', j(r).hash_resultado === FAP.hash_resultado && j(r).indicadores.pendentes_conferencia === 1);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
