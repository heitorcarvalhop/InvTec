// Testes funcionais de public.alterar_posse_patrimonio (migration
// 20261116100000) em Postgres ISOLADO — nunca produção. Ver README.md.
import pg from 'pg';
import crypto from 'node:crypto';
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), OPERADOR = U('d1'), CONSULTA = U('c1'), INATIVO = U('e1'),
  OPER_REVOGADO = U('d2'), CONS_OVERRIDE = U('c2'), ADMIN_REVOGADO = U('a2');
const SA = '11111111-1111-1111-1111-111111111111', SB = '22222222-2222-2222-2222-222222222222';
const P = i => `ffffffff-0000-0000-0000-0000000000${String(i).padStart(2, '0')}`;
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

for (const [id, perfil, ativo] of [[ADMIN, 'ADMIN', true], [GESTOR, 'GESTOR', true], [OPERADOR, 'OPERADOR', true],
  [CONSULTA, 'CONSULTA', true], [INATIVO, 'OPERADOR', false], [OPER_REVOGADO, 'OPERADOR', true],
  [CONS_OVERRIDE, 'CONSULTA', true], [ADMIN_REVOGADO, 'ADMIN', true]]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}') on conflict do nothing`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=$3::boolean, access_status=(case when $3::boolean then 'ACTIVE' else 'BLOCKED' end)::public.profile_access_status where id=$1`, [id, perfil, ativo]);
}
// overrides: operador revogado; consulta COM override concedido (não pode burlar perfil); admin revogado
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'patrimonio.alterar_posse',false,$3),($2,'patrimonio.alterar_posse',true,$3),($4,'patrimonio.alterar_posse',false,$3) on conflict (user_id,permission_key) do update set granted=excluded.granted`, [OPER_REVOGADO, CONS_OVERRIDE, ADMIN, ADMIN_REVOGADO]);
await q(`insert into public.setores(id,nome) values ($1,'Gerencia A'),($2,'Gerencia B') on conflict do nothing`, [SA, SB]);
const tipo = (await q(`select id from public.tipos_patrimonio limit 1`)).rows[0]?.id ?? (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
for (let i = 1; i <= 12; i++) await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca) values ($1,$2,$3,$4,$5,'Dell') on conflict do nothing`, [P(i), tipo, SA, ADMIN, `PS${i}`]);
await q(`update public.patrimonios set status='BAIXADO' where id=$1`, [P(9)]); // como dono do banco (fixture)

const as = async (cl, sub, role = 'authenticated') => { await cl.query(`set local role ${role}`); await cl.query(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']); };
const snap = async (id) => (await q(`select setor_atual_id s, localizacao_atual_id l, status, responsavel_atual r, numero_patrimonio n, posse_atual_nome p from public.patrimonios where id=$1`, [id])).rows[0];
const nHist = async (id) => +(await q(`select count(*) from public.patrimonio_historico_posse where patrimonio_id=$1`, [id])).rows[0].count;
const counts = async () => (await q(`select (select count(*) from public.movimentacoes) m, (select count(*) from public.documentos_sei) d, (select count(*) from public.patrimonio_ajustes_diretos) a`)).rows[0];

// executa a RPC numa transação (rollback por padrão), devolvendo {res, err}
async function rpc(sub, id, nova, esperada, { role = 'authenticated', keep = false } = {}) {
  await q('begin');
  try {
    await as(c, sub, role); await q('savepoint s');
    let res = null, err = null;
    try { res = (await q(`select public.alterar_posse_patrimonio($1,$2,$3) r`, [id, nova, esperada])).rows[0].r; } catch (e) { err = e; await q('rollback to savepoint s'); }
    await q('reset role');
    return { res, err };
  } finally { await q(keep ? 'commit' : 'rollback'); }
}
const commitRpc = (sub, id, nova, esperada) => rpc(sub, id, nova, esperada, { keep: true });

// ---- Funcionais
{ const b = await snap(P(1)); const c0 = await counts();
  const r = await commitRpc(ADMIN, P(1), '  João   da  Silva ', null);
  ok('F01 atribuir posse (NULL -> nome normalizado)', !r.err && r.res.alterado && r.res.tipo_operacao === 'ATRIBUICAO' && r.res.posse_atual === 'João da Silva' && r.res.posse_anterior === null, r.err?.message);
  const a = await snap(P(1));
  ok('F02 posse persistida e consultável', a.p === 'João da Silva');
  ok('I01 gerência/localização/situação/responsavel_atual/tombamento intactos', a.s === b.s && a.l === b.l && a.status === b.status && a.r === b.r && a.n === b.n);
  const c1 = await counts();
  ok('I02 nenhuma movimentação/SEI/ajuste direto criado', c0.m === c1.m && c0.d === c1.d && c0.a === c1.a);
  const h = (await q(`select * from public.patrimonio_historico_posse where patrimonio_id=$1`, [P(1)])).rows;
  ok('I03 histórico da atribuição: anterior NULL, novo, tipo, autor, data', h.length === 1 && h[0].tipo_operacao === 'ATRIBUICAO' && h[0].posse_anterior_nome === null && h[0].posse_nova_nome === 'João da Silva' && h[0].realizado_por === ADMIN && h[0].realizado_em instanceof Date && h[0].numero_patrimonio_snapshot === 'PS1');
}
{ const r = await commitRpc(GESTOR, P(1), "Maria D'Ávila-Souza", 'João da Silva');
  ok('F03 alterar posse existente (GESTOR) com acento, hífen, apóstrofo', !r.err && r.res.tipo_operacao === 'ALTERACAO' && r.res.posse_anterior === 'João da Silva' && r.res.posse_atual === "Maria D'Ávila-Souza", r.err?.message);
  const r2 = await commitRpc(OPERADOR, P(1), null, "Maria D'Ávila-Souza");
  ok('F04 retirar posse (OPERADOR): NULL no banco, tipo REMOCAO', !r2.err && r2.res.tipo_operacao === 'REMOCAO' && (await snap(P(1))).p === null, r2.err?.message);
  const h = (await q(`select tipo_operacao t, posse_anterior_nome a, posse_nova_nome n, realizado_por u from public.patrimonio_historico_posse where patrimonio_id=$1 order by realizado_em, id`, [P(1)])).rows;
  ok('F05 histórico preservado após retirar (3 eventos, autores corretos)', h.length === 3 && h.map(x => x.t).join() === 'ATRIBUICAO,ALTERACAO,REMOCAO' && h[1].u === GESTOR && h[2].u === OPERADOR && h[2].n === null);
}
{ await commitRpc(ADMIN, P(2), 'Ana', null);
  const n0 = await nHist(P(2));
  const r = await commitRpc(ADMIN, P(2), '  Ana ', 'Ana'); const r0 = await commitRpc(ADMIN, P(3), null, null);
  ok('F06 sem mudança efetiva: alterado=false, sem nova linha de histórico', !r.err && r.res.alterado === false && await nHist(P(2)) === n0, r.err?.message);
  ok('F07 remover quem já está sem posse: no-op sem histórico', !r0.err && r0.res.alterado === false && await nHist(P(3)) === 0);
}
for (const [nome, v] of [['só espaços', '   '], ['vazio', ''], ['151 chars', 'a'.repeat(151)], ['só dígitos', '1234'], ['só pontuação', '---'], ['caractere de controle', 'Ana\u0001']]) {
  const r = await rpc(ADMIN, P(4), v, null);
  ok(`F08 rejeita nome inválido (${nome})`, r.err?.code === 'P0001' && (await snap(P(4))).p === null && await nHist(P(4)) === 0, r.err?.message);
}
{ const r = await rpc(ADMIN, P(4), 'a'.repeat(150), null); ok('F09 aceita exatamente 150 chars', !r.err, r.err?.message);
  const r2 = await rpc(ADMIN, P(4), 'Zé Ñandú', null); ok('F10 aceita acentos e nome curto', !r2.err, r2.err?.message); }
{ const r = await rpc(ADMIN, P(9), 'Fulano', null);
  ok('F11 patrimônio BAIXADO não recebe posse', (await snap(P(9))).status === 'BAIXADO' && r.err?.code === 'P0001', r.err?.message); }

// ---- Segurança
const sec = async (nome, sub, expectErr, role) => {
  const r = await rpc(sub, P(5), 'Intruso', null, { role });
  ok(nome, (expectErr ? r.err?.code === '42501' : !r.err) && (expectErr ? (await snap(P(5))).p === null && await nHist(P(5)) === 0 : true), r.err?.message ?? 'ok');
};
await sec('S01 ADMIN autorizado', ADMIN, false);
await sec('S02 GESTOR autorizado', GESTOR, false);
await sec('S03 OPERADOR autorizado', OPERADOR, false);
await sec('S04 CONSULTA bloqueado', CONSULTA, true);
await sec('S05 sem sessão (auth.uid nulo) bloqueado', null, true);
await sec('S06 conta inativa/bloqueada bloqueada', INATIVO, true);
await sec('S07 OPERADOR com permissão individual REVOGADA bloqueado', OPER_REVOGADO, true);
await sec('S08 CONSULTA com override CONCEDIDO continua bloqueado (trava de perfil)', CONS_OVERRIDE, true);
await sec('S09 ADMIN com permissão individual revogada bloqueado', ADMIN_REVOGADO, true);
await sec('S10 role anon sem EXECUTE', ADMIN, true, 'anon');
{ // bypass por UPDATE direto / INSERT direto no histórico / adulteração do histórico
  await q('begin'); await as(c, OPERADOR); let e1 = null, e2 = null, e3 = null, e4 = null;
  await q('savepoint a'); try { await q(`update public.patrimonios set posse_atual_nome='Hack' where id=$1`, [P(6)]); } catch (e) { e1 = e; await q('rollback to savepoint a'); }
  await q('savepoint b'); try { await q(`insert into public.patrimonio_historico_posse(patrimonio_id,tipo_operacao,posse_nova_nome,realizado_por) values ($1,'ATRIBUICAO','x',$2)`, [P(6), OPERADOR]); } catch (e) { e2 = e; await q('rollback to savepoint b'); }
  await q('savepoint c'); try { await q(`delete from public.patrimonio_historico_posse`); } catch (e) { e3 = e; await q('rollback to savepoint c'); }
  await q('savepoint d'); try { await q(`update public.patrimonio_historico_posse set posse_nova_nome='x'`); } catch (e) { e4 = e; await q('rollback to savepoint d'); }
  await q('reset role'); await q('rollback');
  ok('S11 UPDATE direto da coluna por authenticated negado', e1?.code === '42501', e1?.message);
  ok('S12 INSERT direto no histórico negado', e2?.code === '42501', e2?.message);
  ok('S13 DELETE direto no histórico negado', e3?.code === '42501', e3?.message);
  ok('S14 UPDATE direto no histórico negado', e4?.code === '42501', e4?.message);
  await q('begin'); await q('savepoint z'); let e5 = null, e6 = null;
  try { await q(`delete from public.patrimonio_historico_posse`); } catch (e) { e5 = e; } await q('rollback to savepoint z');
  try { await q(`truncate public.patrimonio_historico_posse`); } catch (e) { e6 = e; } await q('rollback');
  ok('S15 histórico imutável até para o dono (DELETE e TRUNCATE bloqueados por trigger)', e5?.code === '42501' && e6?.code === '42501', `${e5?.code}/${e6?.code}`);
}
{ // leitura: CONSULTA lê posse e histórico; usuário inativo não
  await q('begin'); await as(c, CONSULTA);
  const a = (await q(`select posse_atual_nome from public.patrimonios where id=$1`, [P(1)])).rows.length;
  const h = (await q(`select count(*) from public.patrimonio_historico_posse where patrimonio_id=$1`, [P(1)])).rows[0].count;
  await q('reset role'); await q('rollback');
  await q('begin'); await as(c, INATIVO);
  const hi = (await q(`select count(*) from public.patrimonio_historico_posse`)).rows[0].count; await q('reset role'); await q('rollback');
  ok('S16 CONSULTA consegue LER posse e histórico', a === 1 && +h === 3, `h=${h}`);
  ok('S17 conta inativa não lê histórico (RLS)', +hi === 0, hi);
}
{ const rows = (await q(`select perfil, permission_key from public.role_permissions where permission_key in ('patrimonio.alterar_posse','patrimonio.ajuste_direto') order by 2,1`)).rows;
  const posse = rows.filter(r => r.permission_key === 'patrimonio.alterar_posse').map(r => r.perfil).sort().join();
  ok('S18 preset da permissão: ADMIN,GESTOR,OPERADOR (sem CONSULTA)', posse === 'ADMIN,GESTOR,OPERADOR', posse);
  ok('S19 patrimonio.ajuste_direto continua só ADMIN (distinta)', rows.filter(r => r.permission_key === 'patrimonio.ajuste_direto').map(r => r.perfil).join() === 'ADMIN'); }

// ---- Integridade
{ // falha na auditoria => rollback do UPDATE
  await q('begin'); await q(`create function public.__falha() returns trigger language plpgsql as $f$ begin raise exception 'auditoria quebrada'; end $f$`);
  await q(`create trigger __t before insert on public.patrimonio_historico_posse for each row execute function public.__falha()`);
  await as(c, ADMIN); await q('savepoint s'); let err = null;
  try { await q(`select public.alterar_posse_patrimonio($1,'Rollback Teste',null)`, [P(7)]); } catch (e) { err = e; await q('rollback to savepoint s'); }
  const dentro = (await q(`select posse_atual_nome p from public.patrimonios where id=$1`, [P(7)])).rows[0].p;
  await q('reset role'); await q('rollback');
  ok('I04 falha na auditoria => erro e posse NÃO alterada (atomicidade)', err?.message.includes('auditoria quebrada') && dentro === null, err?.message);
}
{ // concorrência 1: posse mudou durante a edição (esperada divergente)
  await commitRpc(ADMIN, P(8), 'Primeiro', null);
  const r = await rpc(GESTOR, P(8), 'Segundo', null); // usuário viu "nenhuma"
  ok('I05 esperada divergente recusa sem sobrescrever', r.err?.code === 'P0001' && /outra operação/.test(r.err.message) && (await snap(P(8))).p === 'Primeiro' && await nHist(P(8)) === 1, r.err?.message);
}
{ // concorrência 2: duas sessões simultâneas, mesma posse esperada
  const A = new pg.Client(cfg), B = new pg.Client(cfg); await A.connect(); await B.connect();
  await A.query('begin'); await as(A, ADMIN); await B.query('begin'); await as(B, GESTOR);
  await A.query(`select public.alterar_posse_patrimonio($1,'Vencedor A',null)`, [P(10)]);
  const pb = B.query(`select public.alterar_posse_patrimonio($1,'Perdedor B',null)`, [P(10)]).then(() => null, e => e);
  await new Promise(r => setTimeout(r, 400)); await A.query('commit');
  const eb = await pb; await B.query('rollback'); await A.end(); await B.end();
  ok('I06 sessões concorrentes: segunda espera o lock e é recusada, 1 só evento', eb?.code === 'P0001' && (await snap(P(10))).p === 'Vencedor A' && await nHist(P(10)) === 1, eb?.message);
}
{ // reimportação / atualização cadastral preserva posse
  await commitRpc(ADMIN, P(11), 'Posse Preservada', null);
  const ver = (await q(`select atualizado_em::text v from public.patrimonios where id=$1`, [P(11)])).rows[0].v;
  await q('begin'); await as(c, ADMIN); let e1 = null, e2 = null, e3 = null, e4 = null;
  await q('savepoint a'); try { await q(`select public.aplicar_decisao_comparacao_patrimonio($1,$2,$3,$4,null,null,'Lenovo')`, [crypto.randomUUID(), crypto.randomUUID(), P(11), ver]); } catch (e) { e1 = e; await q('rollback to savepoint a'); }
  const m1 = (await q(`select marca, posse_atual_nome p from public.patrimonios where id=$1`, [P(11)])).rows[0];
  await q('savepoint b'); try { await q(`select public.ajustar_patrimonio_admin($1,$2,null,'t')`, [P(11), SB]); } catch (e) { e2 = e; await q('rollback to savepoint b'); }
  await q('savepoint d'); try { await q(`update public.patrimonios set marca='HP', descricao='x' where id=$1`, [P(11)]); } catch (e) { e4 = e; await q('rollback to savepoint d'); }
  const fim = (await q(`select posse_atual_nome p, marca, setor_atual_id s from public.patrimonios where id=$1`, [P(11)])).rows[0];
  await q('reset role'); await q('rollback');
  ok('R01 reimportação/Comparar e Atualizar (metadados) preserva posse', !e1 && m1.marca === 'Lenovo' && m1.p === 'Posse Preservada', e1?.message);
  ok('R02 ajuste direto de gerência preserva posse', !e2 && fim.p === 'Posse Preservada', e2?.message);
  ok('R03 edição de metadados direta preserva posse', !e4 && fim.marca === 'HP' && fim.p === 'Posse Preservada', e4?.message);
}
{ // movimentação formal NÃO altera posse
  await q('begin'); await as(c, ADMIN); let e3 = null; await q('savepoint c');
  try { await q(`select public.registrar_movimentacao($1,'TRANSFERENCIA',$2)`, [P(11), SB]); } catch (e) { e3 = e; await q('rollback to savepoint c'); }
  const p = (await q(`select posse_atual_nome p from public.patrimonios where id=$1`, [P(11)])).rows[0].p;
  await q('reset role'); await q('rollback');
  ok('R04 movimentação formal preserva posse', p === 'Posse Preservada', e3 ? 'movimentação recusada: ' + e3.message : 'ok');
}
{ // cadastro/importação de patrimônio novo entra com posse NULL
  await q('begin'); await as(c, ADMIN); let err = null;
  try { await q(`select public.cadastrar_patrimonio_lote($1,$2,$3,$4,'IMP-1')`, [tipo, SA, crypto.randomUUID(), crypto.randomUUID()]); } catch (e) { err = e; }
  await q('reset role'); const p = err ? null : (await q(`select posse_atual_nome p from public.patrimonios where numero_patrimonio='IMP-1'`)).rows[0]; await q('rollback');
  ok('R05 patrimônio importado novo entra com posse NULL (atribuível depois)', !err && p && p.p === null, err?.message);
}
console.log(out.join('\n')); console.log(`\nTOTAL: ${pass} PASS, ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
