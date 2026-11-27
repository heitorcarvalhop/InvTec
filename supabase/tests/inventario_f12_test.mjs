// Testes das Fases 1-2 do Inventário em Postgres ISOLADO (porta 54329, db invtec_test). Nunca produção.
import pg from 'pg';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), OPER = U('d1'), CONS = U('c1'), GESTOR_GL = U('b2');
const SC = '33333333-3333-3333-3333-333333333333';
const SA = '11111111-1111-1111-1111-111111111111', SB = '22222222-2222-2222-2222-222222222222';
const P = i => `ffffffff-0000-0000-0000-0000000000${String(i).padStart(2, '0')}`;
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [OPER, 'OPERADOR'], [CONS, 'CONSULTA'], [GESTOR_GL, 'GESTOR']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
// GESTOR_GL recebe override explícito do bloqueio global
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.bloqueio_global',true,$2)`, [GESTOR_GL, ADMIN]);
await q(`insert into public.setores(id,nome) values ($1,'GETEC'),($2,'OUTRA'),($3,'TERCEIRA')`, [SA, SB, SC]);
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
const fx = (i, setor, status, num) => q(
  `insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status,responsavel_atual) values ($1,$2,$3,$4,$5,'Dell',$6::public.patrimonio_status,$7)`,
  [P(i), tipo, setor, ADMIN, num, status, status === 'EM_USO' ? 'Fulano' : null]);
await fx(1, SA, 'DISPONIVEL', '00045872'); await fx(2, SA, 'DISPONIVEL', 'T2'); await fx(3, SA, 'DISPONIVEL', 'T3');
await fx(4, SA, 'DISPONIVEL', 'T4'); await fx(5, SA, 'EM_USO', 'T5'); await fx(6, SA, 'EM_USO', 'T6');
await fx(7, SA, 'BAIXADO', 'T7'); await fx(8, SA, 'BAIXADO', 'T8');
await fx(9, SB, 'DISPONIVEL', 'B9'); await fx(10, SB, 'DISPONIVEL', 'B10'); await fx(11, SB, 'DISPONIVEL', 'B11');

async function call(sub, sql, params = [], { role = 'authenticated' } = {}) {
  await q('begin');
  let res = null, err = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await q('savepoint s');
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpc = (sub, fn, args) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args);
const j = r => r.res?.[0]?.r;
const abrirArgs = (nome, setor, ini, fim, crit, equipe = []) => [nome, 2026, nome.slice(-8), 'desc', setor, ini, fim, '2026-11-17', crit, 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify(equipe)];
const FN = 'abrir_inventario';

// ---------- Fase 1
let r = await rpc(GESTOR, 'inventario_previa_escopo', [SA, ['DISPONIVEL', 'EM_USO']]);
ok('F01 prévia: GESTOR vê 6 no escopo / 8 na gerência', j(r)?.total_no_escopo === 6 && j(r)?.total_gerencia === 8, r.err?.message);
r = await rpc(OPER, 'inventario_previa_escopo', [SA, ['DISPONIVEL']]);
ok('F02 prévia: OPERADOR negado', r.err?.code === '42501');
r = await rpc(GESTOR, 'inventario_previa_escopo', [SA, ['INEXISTENTE']]);
ok('F03 prévia: status inexistente recusado', !!r.err);

r = await rpc(OPER, FN, abrirArgs('Inventario Operador', SA, '2026-11-01', '2026-12-31', ['DISPONIVEL']));
ok('F04 abrir: OPERADOR negado', r.err?.code === '42501');
r = await rpc(CONS, FN, abrirArgs('Inventario Consulta', SA, '2026-11-01', '2026-12-31', ['DISPONIVEL']));
ok('F05 abrir: CONSULTA negado', r.err?.code === '42501');
r = await rpc(GESTOR, FN, abrirArgs('Inventario GETEC 2026', SA, '2026-11-01', '2026-12-31', ['DISPONIVEL', 'EM_USO'],
  [{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: GESTOR, funcao: 'COORDENADOR' }]));
const INV = j(r)?.inventario_id;
ok('F06 abrir: GESTOR cria com 6 previstos, v1', !r.err && j(r).qtd_previstos === 6 && j(r).versao_escopo === 1, r.err?.message);
let n = (await q(`select (select count(*) from public.inventario_fotografia_itens where inventario_id=$1) f, (select count(*) from public.inventario_escopo_itens where inventario_id=$1 and versao_saida is null) e, (select count(*) from public.inventario_equipe where inventario_id=$1) q`, [INV])).rows[0];
ok('F07 fotografia = 6, escopo vigente = 6, equipe = 2', +n.f === 6 && +n.e === 6 && +n.q === 2, JSON.stringify(n));
const z = (await q(`select numero_patrimonio from public.inventario_fotografia_itens where inventario_id=$1 and patrimonio_id=$2`, [INV, P(1)])).rows[0];
ok('F08 zeros à esquerda preservados na fotografia', z?.numero_patrimonio === '00045872');
r = await rpc(GESTOR, FN, abrirArgs('Inventario Conflito', SA, '2026-12-15', '2027-01-31', ['DISPONIVEL']));
ok('F09 campanha conflitante na mesma gerência/período recusada', r.err?.code === '23P01', r.err?.message);
r = await rpc(GESTOR, FN, abrirArgs('Inventario Posterior', SA, '2027-02-01', '2027-03-01', ['DISPONIVEL']));
ok('F10 campanha em período sem sobreposição permitida', !r.err, r.err?.message);
r = await rpc(GESTOR, FN, abrirArgs('Inventario OUTRA', SB, '2026-11-01', '2026-12-31', ['DISPONIVEL']));
const INVB = j(r)?.inventario_id;
ok('F11 campanha independente em outra gerência permitida', !r.err, r.err?.message);
r = await rpc(GESTOR, 'definir_equipe_inventario', [INV, OPER, 'REVISOR', true]);
ok('F12 OPERADOR não pode ser revisor', !!r.err);
r = await rpc(OPER, 'definir_equipe_inventario', [INV, OPER, 'CONFERENTE', false]);
ok('F13 OPERADOR não altera equipe', r.err?.code === '42501');
r = await rpc(GESTOR, 'definir_equipe_inventario', [INV, OPER, 'CONFERENTE', false]);
const eq = (await q(`select ativo from public.inventario_equipe where inventario_id=$1 and user_id=$2`, [INV, OPER])).rows[0];
ok('F14 remoção preserva histórico (linha inativa)', !r.err && eq.ativo === false, r.err?.message);

r = await rpc(GESTOR, 'revisar_escopo_inventario', [INV, ['DISPONIVEL', 'BAIXADO'], 'justificativa longa', true]);
ok('F15 GESTOR não revisa critérios', r.err?.code === '42501');
r = await rpc(ADMIN, 'revisar_escopo_inventario', [INV, ['DISPONIVEL', 'BAIXADO'], null, false]);
ok('F16 prévia de impacto: +2 / -2 sem gravar', j(r)?.adicionados === 2 && j(r)?.retirados === 2 &&
  (await q(`select versao_escopo_atual v from public.inventarios where id=$1`, [INV])).rows[0].v === 1);
r = await rpc(ADMIN, 'revisar_escopo_inventario', [INV, ['DISPONIVEL', 'BAIXADO'], 'curta', true]);
ok('F17 revisão sem justificativa suficiente recusada', r.err?.code === '22023');
r = await rpc(ADMIN, 'revisar_escopo_inventario', [INV, ['DISPONIVEL', 'BAIXADO'], 'Inclusão de bens baixados para conferência', true]);
ok('F18 ADMIN revisa: versão 2', !r.err && j(r).versao === 2, r.err?.message);
n = (await q(`select (select count(*) from public.inventario_escopo_itens where inventario_id=$1 and versao_saida is null) vig, (select count(*) from public.inventario_escopo_itens where inventario_id=$1 and versao_saida=2) ret, (select count(*) from public.inventario_fotografia_itens where inventario_id=$1) foto, (select count(*) from public.inventario_fotografia_itens where inventario_id=$1 and versao_origem=1) foto1`, [INV])).rows[0];
ok('F19 vigentes=6, retirados preservados=2, fotografia v1 intacta (6) + 2 novos', +n.vig === 6 && +n.ret === 2 && +n.foto === 8 && +n.foto1 === 6, JSON.stringify(n));
r = await call(ADMIN, `delete from public.inventario_eventos`, []);
ok('F20 eventos imutáveis (delete bloqueado)', !!r.err);
r = await call(ADMIN, `update public.inventario_fotografia_itens set marca='X'`, []);
ok('F21 fotografia imutável', !!r.err);
r = await call(GESTOR, `insert into public.inventarios(nome,exercicio,identificacao,setor_id,periodo_inicio,periodo_fim,data_referencia,criterios_status,criado_por) values ('xxxxxx',2026,'x',$1,'2026-01-01','2026-01-02','2026-01-01','{DISPONIVEL}',$2)`, [SA, GESTOR]);
ok('F22 sem INSERT direto em inventarios', !!r.err);

// ---------- Fase 2
const mov = (sub, pid, destino) => rpc(sub, 'registrar_movimentacao', [pid, 'TRANSFERENCIA', destino, null, 'teste de bloqueio', null, null, null, null, null, false]);
r = await mov(GESTOR, P(2), SB);
ok('B00 sem bloqueio: movimentação normal ok (A→B)', !r.err, r.err?.message);
await rpc(GESTOR, 'registrar_movimentacao', [P(2), 'TRANSFERENCIA', SA, null, 'volta', null, null, null, null, null, false]);

r = await rpc(OPER, 'ativar_bloqueio_inventario', [INV, 'GERENCIA', 'x']);
ok('B01 OPERADOR não ativa bloqueio', r.err?.code === '42501');
r = await rpc(GESTOR, 'ativar_bloqueio_inventario', [INV, 'GLOBAL', 'tentativa']);
ok('B02 GESTOR sem permissão especial não ativa GLOBAL', r.err?.code === '42501');
r = await rpc(GESTOR, 'ativar_bloqueio_inventario', [INV, 'GERENCIA', 'Conferência em andamento']);
const BG = j(r)?.bloqueio_id;
ok('B03 GESTOR ativa bloqueio GERENCIA', !r.err, r.err?.message);
r = await rpc(GESTOR, 'ativar_bloqueio_inventario', [INV, 'GERENCIA', 'dup']);
ok('B04 bloqueio duplicado recusado', r.err?.code === '23505');
r = await mov(GESTOR, P(3), SB);
ok('B05 saída da GETEC bloqueada (RPC)', r.err?.code === '55006', r.err?.message);
r = await mov(GESTOR, P(9), SA);
ok('B06 entrada na GETEC bloqueada (RPC)', r.err?.code === '55006', r.err?.message);
r = await mov(GESTOR, P(9), SC);
ok('B07 movimentação interna de outra gerência NÃO bloqueada', !r.err, r.err?.message);
r = await call(GESTOR, `update public.patrimonios set status='EM_MANUTENCAO' where id=$1`, [P(4)], { role: 'postgres' });
ok('B08 tentativa de contornar via UPDATE direto (dono do banco) bloqueada', r.err?.code === '55006', r.err?.message);
r = await call(GESTOR, `insert into public.movimentacoes(patrimonio_id,tipo,origem_id,destino_id,realizado_por) values ($1,'TRANSFERENCIA',$2,$3,$4)`, [P(4), SA, SB, GESTOR], { role: 'postgres' });
ok('B09 INSERT direto em movimentacoes bloqueado', r.err?.code === '55006', r.err?.message);
r = await call(GESTOR, `insert into public.patrimonios(tipo_id,setor_atual_id,criado_por,numero_patrimonio) values ($1,$2,$3,'NOVO1')`, [tipo, SA, GESTOR], { role: 'postgres' });
ok('B10 cadastro novo na GETEC bloqueado', r.err?.code === '55006', r.err?.message);
r = await call(GESTOR, `update public.patrimonios set marca='HP' where id=$1`, [P(4)], { role: 'postgres' });
ok('B11 alteração sem efeito patrimonial (marca) permitida', !r.err, r.err?.message);
r = await call(OPER, `select public.alterar_posse_patrimonio($1,'Maria Teste',null) r`, [P(4)]);
ok('B12 posse não é bloqueada', !r.err, r.err?.message);
r = await mov(ADMIN, P(3), SB);
ok('B13 ADMIN sem exceção também é bloqueado', r.err?.code === '55006');

r = await rpc(GESTOR, 'registrar_excecao_bloqueio', [INV, 'justificativa suficiente', 30]);
ok('B14 GESTOR não registra exceção', r.err?.code === '42501');
r = await rpc(ADMIN, 'registrar_excecao_bloqueio', [INV, 'curta', 30]);
ok('B15 exceção exige justificativa', r.err?.code === '22023');
r = await rpc(ADMIN, 'registrar_excecao_bloqueio', [INV, 'Correção urgente autorizada pela chefia', 30]);
ok('B16 ADMIN registra exceção', !r.err, r.err?.message);
r = await mov(ADMIN, P(3), SB);
ok('B17 ADMIN com exceção move durante o bloqueio', !r.err, r.err?.message);
const uso = +(await q(`select count(*) from public.inventario_excecoes_uso`)).rows[0].count;
ok('B18 uso da exceção auditado', uso >= 1, 'usos=' + uso);
r = await mov(GESTOR, P(4), SB);
ok('B19 exceção do ADMIN não vale para GESTOR', r.err?.code === '55006');
n = (await q(`select count(*) c from public.inventario_fotografia_itens where inventario_id=$1 and patrimonio_id=$2 and setor_id=$3`, [INV, P(3), SA])).rows[0];
ok('B20 fotografia histórica preservada após exceção', +n.c === 1);

r = await rpc(GESTOR, 'alterar_status_inventario', [INV, 'SUSPENDER', 'pausa para almoço da equipe']);
ok('B21 suspender inventário', !r.err && j(r).status === 'SUSPENSO', r.err?.message);
r = await mov(GESTOR, P(4), SB);
ok('B22 suspender inventário NÃO suspende o bloqueio', r.err?.code === '55006');
r = await rpc(GESTOR, 'alterar_status_inventario', [INV, 'RETOMAR', 'retomada após pausa']);
ok('B23 retomar inventário', !r.err && j(r).status === 'EM_ANDAMENTO');

// bloqueio global + campanha independente
r = await rpc(GESTOR_GL, 'ativar_bloqueio_inventario', [INVB, 'GLOBAL', 'janela de inventário geral']);
const BGL = j(r)?.bloqueio_id;
ok('B24 GESTOR com override explícito ativa GLOBAL', !r.err, r.err?.message);
r = await mov(GESTOR, P(10), SC);
ok('B25 bloqueio global barra movimentação de qualquer gerência', r.err?.code === '55006');
r = await rpc(GESTOR, 'suspender_bloqueio_inventario', [BGL, 'fim da janela global']);
ok('B26 GESTOR sem permissão não suspende bloqueio GLOBAL', r.err?.code === '42501');
r = await rpc(ADMIN, 'suspender_bloqueio_inventario', [BGL, 'fim da janela global']);
ok('B27 ADMIN suspende bloqueio GLOBAL', !r.err, r.err?.message);
r = await mov(GESTOR, P(10), SC);
ok('B28 após suspender GLOBAL, gerência B liberada', !r.err, r.err?.message);
r = await mov(GESTOR, P(4), SB);
ok('B29 bloqueio GETEC (outra campanha) continua ativo', r.err?.code === '55006');

// cancelamento
r = await rpc(GESTOR, 'alterar_status_inventario', [INV, 'CANCELAR', 'cancelamento solicitado']);
ok('B30 GESTOR não cancela', r.err?.code === '42501');
await rpc(GESTOR_GL, 'ativar_bloqueio_inventario', [INVB, 'GERENCIA', 'bloqueio da campanha B']);
r = await rpc(ADMIN, 'alterar_status_inventario', [INV, 'CANCELAR', 'cancelamento por erro de escopo']);
ok('B31 ADMIN cancela e libera só bloqueios da campanha', !r.err && j(r).bloqueios_liberados === 1, r.err?.message);
const outro = +(await q(`select count(*) from public.inventario_bloqueios where inventario_id=$1 and ativo`, [INVB])).rows[0].count;
ok('B32 bloqueio de outra campanha preservado', outro === 1);
r = await mov(GESTOR, P(4), SB);
ok('B33 destino SB segue bloqueado pela campanha B', r.err?.code === '55006');
r = await call(GESTOR, `update public.patrimonios set status='EM_MANUTENCAO' where id=$1`, [P(4)], { role: 'postgres' });
ok('B33b GETEC liberada após cancelamento (campanha A)', !r.err, r.err?.message);
r = await call(ADMIN, `update public.inventarios set status='EM_ANDAMENTO' where id=$1`, [INV], { role: 'postgres' });
ok('B34 cancelada não retoma (trigger)', !!r.err);
r = await rpc(ADMIN, 'alterar_status_inventario', [INV, 'RETOMAR', 'tentativa de retomada']);
ok('B35 cancelada não retoma (RPC)', !!r.err);
const ev = +(await q(`select count(*) from public.inventario_eventos where inventario_id=$1`, [INV])).rows[0].count;
ok('B36 trilha de eventos registrada', ev >= 8, 'eventos=' + ev);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
