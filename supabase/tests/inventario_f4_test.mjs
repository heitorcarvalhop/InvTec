// Testes da Fase 4 (acompanhamento) em Postgres ISOLADO (porta 54329, db invtec_test). Nunca produção.
import pg from 'pg';
import crypto from 'node:crypto';
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), OPER = U('d1'), OPER2 = U('d2'), CONS = U('c1'), SEMVIEW = U('c2');
const SA = '11111111-1111-1111-1111-111111111111', SB = '22222222-2222-2222-2222-222222222222';
const P = i => `ffffffff-0000-0000-0000-0000000000${String(i).padStart(2, '0')}`;
const uid = () => crypto.randomUUID();
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [OPER, 'OPERADOR'], [OPER2, 'OPERADOR'], [CONS, 'CONSULTA'], [SEMVIEW, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome=$3, perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil, 'Nome ' + id.slice(-2)]);
}
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2)`, [SEMVIEW, ADMIN]);
await q(`insert into public.setores(id,nome) values ($1,'GETEC'),($2,'OUTRA')`, [SA, SB]);
const L1 = uid(), L2 = uid(), LB = uid();
await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,'SALA 1'),($3,$2,'SALA 2'),($4,$5,'SALA B')`, [L1, SA, L2, LB, SB]);
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
const fx = (i, setor, status, num, loc) => q(
  `insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status,responsavel_atual,localizacao_atual_id) values ($1,$2,$3,$4,$5,'Dell',$6::public.patrimonio_status,$7,$8)`,
  [P(i), tipo, setor, ADMIN, num, status, status === 'EM_USO' ? 'Fulano' : null, loc]);
await fx(1, SA, 'DISPONIVEL', '00045872', L1); await fx(2, SA, 'DISPONIVEL', 'T2', L1); await fx(3, SA, 'DISPONIVEL', 'T3', L1);
await fx(4, SA, 'DISPONIVEL', 'T4', L1); await fx(5, SA, 'DISPONIVEL', 'T5', L2); await fx(6, SA, 'DISPONIVEL', 'T6', L2);
await fx(7, SA, 'BAIXADO', 'T7', L1); await fx(8, SA, 'EM_USO', 'T8', L1); await fx(9, SB, 'DISPONIVEL', 'B9', LB);

async function call(sub, sql, params = [], { role = 'authenticated' } = {}) {
  await q('begin'); let res = null, err = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpc = (sub, fn, args) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args);
const tbl = (sub, fn, args) => call(sub, `select * from public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')})`, args);
const j = r => r.res?.[0]?.r;
const abrirArgs = (nome, setor, crit, equipe) => [nome, 2026, nome.slice(-8), 'd', setor, '2026-11-01', '2026-12-31', '2026-11-19', crit, 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify(equipe)];
const r0 = await rpc(GESTOR, 'abrir_inventario', abrirArgs('Inventario Painel', SA, ['DISPONIVEL', 'EM_USO'],
  [{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: OPER2, funcao: 'CONFERENTE' }]));
const INV = j(r0)?.inventario_id;
const rB = await rpc(GESTOR, 'abrir_inventario', abrirArgs('Inventario Vazio', SB, ['DISPONIVEL'], []));
const INVB = j(rB)?.inventario_id;
ok('Z00 campanhas criadas (7 previstos; 1 previsto)', j(r0)?.qtd_previstos === 7 && j(rB)?.qtd_previstos === 1);

const sess = async (sub, loc, modo = 'AUTOMATICO', pesq = 'SOMENTE_GERENCIA') => { const id = uid(); const r = await rpc(sub, 'abrir_sessao_inventario', [id, INV, 'dev', loc, pesq, modo, null, null]); if (r.err) throw r.err; return id; };
const item = (t, extra = {}) => ({ id: uid(), tombamento: t, metodo: 'CODIGO_BARRAS', lido_em: new Date().toISOString(), versao_escopo: 1, ...extra });
const send = (sub, sid, itens) => rpc(sub, 'enviar_leituras_inventario', [sid, JSON.stringify(itens)]);
const ind = async (inv = INV) => j(await rpc(GESTOR, 'inventario_indicadores', [inv]));

const S1 = await sess(OPER, L1, 'RESERVADO');
const S2 = await sess(OPER2, L2, 'AUTOMATICO', 'GERAL');
const rep = item('00045872');
await send(OPER, S1, [item('00045872'), rep, item('T2'), item('X999'), item('B9'), item('T7')]);
await send(OPER, S1, [rep]);                       // reenvio idempotente (não distorce)
await send(OPER2, S2, [item('T5'), item('T3'), item('T2')]);
let I = await ind();
// Esperado: únicos P1,P2,P3,P5 = 4. Divergentes: P3 (loc), P2 (loc+conflito) = 2. Sem divergência: P1,P5.
ok('I01 encontrados únicos = 4 (duplicada e reenvio não distorcem)', I.encontrados_unicos === 4, JSON.stringify(I));
ok('I02 com divergência = 2, sem divergência = 2, soma = únicos', I.encontrados_com_divergencia === 2 && I.encontrados_sem_divergencia === 2);
ok('I03 pendentes = previstos - encontrados = 3', I.previstos === 7 && I.pendentes_conferencia === 3);
ok('I04 percentual = 57.14', Number(I.percentual_conferido) === 57.14, String(I.percentual_conferido));
ok('I05 fora do escopo=1, outra gerência=1, não identificado=1 (fora dos encontrados)', I.ocorrencias_fora_do_escopo === 1 && I.ocorrencias_outra_gerencia === 1 && I.nao_identificados === 1);
ok('I06 leituras válidas = 6 (P1×2, P2×2, P3, P5)', I.leituras_validas === 6, String(I.leituras_validas));
ok('I07 versão do escopo e status expostos', I.versao_escopo === 1 && I.status === 'EM_ANDAMENTO');
ok('I08 divergências pendentes = 6, em análise = 0', I.divergencias_pendentes_revisao === 6 && I.divergencias_em_analise === 0, JSON.stringify([I.divergencias_pendentes_revisao, I.divergencias_em_analise]));

// revisão -> em análise / confirmadas / descartadas
const divs = (await q(`select id, tipo, patrimonio_id from public.inventario_divergencias where inventario_id=$1`, [INV])).rows;
const dConf = divs.find(d => d.tipo === 'CONFLITO_ENTRE_CONFERENCIAS').id;
const dNaoId = divs.find(d => d.tipo === 'NAO_IDENTIFICADO').id;
const dLoc3 = divs.find(d => d.tipo === 'LOCALIZACAO_DIVERGENTE' && d.patrimonio_id === P(3)).id;
await rpc(GESTOR, 'revisar_divergencia_inventario', [dConf, 'ENCAMINHADA', 'encaminhada à coordenação']);
await rpc(GESTOR, 'revisar_divergencia_inventario', [dNaoId, 'CONFIRMADA', 'etiqueta inexistente']);
I = await ind();
ok('I09 em análise = 1, confirmadas = 1, pendentes = 4', I.divergencias_em_analise === 1 && I.divergencias_confirmadas === 1 && I.divergencias_pendentes_revisao === 4);
await rpc(GESTOR, 'revisar_divergencia_inventario', [dLoc3, 'DESCARTADA', 'bem em trânsito autorizado']);
I = await ind();
ok('I10 descartar divergência de P3 reduz "com divergência" para 1 (P2), sem mudar únicos', I.encontrados_com_divergencia === 1 && I.encontrados_unicos === 4);
// anulação da leitura repetida de P1: leituras_validas cai, único permanece
const lRep = rep.id;
await rpc(GESTOR, 'anular_leitura_inventario', [lRep, 'leitura duplicada por engano']);
I = await ind();
ok('I11 anulada: leituras_validas 5, únicos 4, anuladas 1', I.leituras_validas === 5 && I.encontrados_unicos === 4 && I.leituras_anuladas === 1);

// por localização
let r = await tbl(CONS, 'inventario_progresso_por_localizacao', [INV]);
const pl = r.res ?? [];
const sum = (k) => pl.reduce((a, x) => a + Number(x[k]), 0);
ok('L01 progresso por localização: soma bate com indicadores', !r.err && sum('previstos') === 7 && sum('encontrados') === 4 && sum('pendentes') === 3, r.err?.message ?? JSON.stringify(pl));
const l1 = pl.find(x => x.localizacao_id === L1);
ok('L02 SALA 1: 5 previstos (P1-4, P8), encontrados 3 (P1,P2,P3)', Number(l1.previstos) === 5 && Number(l1.encontrados) === 3 && Number(l1.pendentes) === 2, JSON.stringify(l1));

// sessões
r = await tbl(GESTOR, 'inventario_sessoes_resumo', [INV, null, null, 50, 0]);
const sr = r.res ?? [];
const s1 = sr.find(x => x.sessao_id === S1), s2 = sr.find(x => x.sessao_id === S2);
ok('S01 resumo de sessões: 2 sessões com funcionário', !r.err && sr.length === 2 && !!s1?.funcionario && s1.user_id === OPER, r.err?.message);
ok('S02 produtividade S1: 6 enviadas(+reenvio duplicado não conta), 2 válidas (P1, P2) após anulação, 1 distinto…', Number(s1.leituras_enviadas) === 6 && Number(s1.leituras_validas) === 2 && Number(s1.patrimonios_distintos) === 2 && Number(s1.ocorrencias) === 3, JSON.stringify(s1));
ok('S03 produtividade S2: 3 válidas, 3 distintos', Number(s2.leituras_validas) === 3 && Number(s2.patrimonios_distintos) === 3);
await rpc(OPER, 'encerrar_sessao_inventario', [S1, 'fim', null]);
r = await tbl(GESTOR, 'inventario_sessoes_resumo', [INV, 'ENCERRADA', null, 50, 0]);
ok('S04 filtro por status', r.res?.length === 1 && r.res[0].sessao_id === S1);
r = await tbl(GESTOR, 'inventario_sessoes_resumo', [INV, null, OPER2, 50, 0]);
ok('S05 filtro por funcionário', r.res?.length === 1 && r.res[0].sessao_id === S2);
r = await tbl(GESTOR, 'inventario_sessoes_resumo', [INV, null, null, 1, 1]);
ok('S06 paginação (limite 1, offset 1)', r.res?.length === 1);
r = await tbl(GESTOR, 'inventario_sessoes_resumo', [INV, 'XXX', null, 50, 0]);
ok('S07 status inválido recusado', r.err?.code === '22023');
I = await ind();
ok('S08 indicadores: 1 sessão aberta, 1 encerrada', I.sessoes_abertas === 1 && I.sessoes_encerradas === 1);

// evolução da conferência
r = await tbl(GESTOR, 'inventario_evolucao_conferencia', [INV, 'dia', null, null]);
const ev = r.res ?? [];
ok('V01 série por dia: soma de novos = únicos; acumulado final = únicos; válidas = 5', !r.err && ev.length >= 1 &&
  ev.reduce((a, x) => a + Number(x.novos_encontrados_reprocessado), 0) === 4 && Number(ev.at(-1).acumulado_encontrados_reprocessado) === 4 &&
  ev.reduce((a, x) => a + Number(x.leituras_validas_reprocessado), 0) === 5, r.err?.message ?? JSON.stringify(ev));
r = await tbl(GESTOR, 'inventario_evolucao_conferencia', [INV, 'semana', null, null]);
ok('V02 intervalo inválido recusado', r.err?.code === '22023');
r = await tbl(GESTOR, 'inventario_evolucao_conferencia', [INVB, 'hora', null, null]);
ok('V03 campanha sem leituras: série vazia', !r.err && r.res.length === 0);

// evolução do escopo: versões isoladas
await new Promise(res => setTimeout(res, 50));
const antes = await tbl(GESTOR, 'inventario_evolucao_escopo', [INV, ].slice(0, 1));
const rv = await rpc(ADMIN, 'revisar_escopo_inventario', [INV, ['DISPONIVEL'], 'retirar bem em uso do escopo', true]);
await send(OPER2, S2, [item('T4', { versao_escopo: 2 })]);
r = await tbl(CONS, 'inventario_evolucao_escopo', [INV]);
const es = r.res ?? [];
const v1 = es.find(x => x.versao === 1), v2 = es.find(x => x.versao === 2);
ok('E01 duas versões listadas, só a 2 vigente', es.length === 2 && v1.vigente === false && v2.vigente === true && !rv.err, rv.err?.message ?? JSON.stringify(es));
ok('E02 v1: 7 previstos, 4 encontrados (T4 recebido depois NÃO entra na v1) = 57.14%', Number(v1.previstos) === 7 && Number(v1.encontrados_epoca) === 4 && Number(v1.percentual_epoca) === 57.14, JSON.stringify(v1));
ok('E03 v2: 6 previstos, 5 encontrados = 83.33%', Number(v2.previstos) === 6 && Number(v2.encontrados_epoca) === 5 && Number(v2.percentual_epoca) === 83.33, JSON.stringify(v2));
I = await ind();
ok('E04 percentual atual = versão vigente (6 previstos, 5 encontrados)', I.versao_escopo === 2 && I.previstos === 6 && I.encontrados_unicos === 5 && Number(I.percentual_conferido) === 83.33);
ok('E05 justificativa/critérios/adicionados/retirados da v2 expostos', v2.justificativa === 'retirar bem em uso do escopo' && v2.retirados === 1 && v2.adicionados === 0 && v2.criterios_status.length === 1);

// leituras filtradas + paginação (keyset)
const all = (await q(`select id from public.inventario_leituras where inventario_id=$1 order by recebido_em desc, id desc`, [INV])).rows.map(x => x.id);
const anuladas = (await q(`select count(*) c from public.inventario_leitura_anulacoes where inventario_id=$1`, [INV])).rows[0].c * 1;
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, null, null, null, null, null, false, 200, null, null]);
ok('F01 listagem padrão exclui anuladas', !r.err && r.res.length === all.length - anuladas, r.err?.message);
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, null, null, null, null, null, true, 200, null, null]);
ok('F02 incluir anuladas mostra todas, marcando', r.res.length === all.length && r.res.filter(x => x.anulada).length === anuladas);
// paginação keyset de 2 em 2 sem repetir nem perder
const seen = []; let cur = [null, null];
for (let k = 0; k < 20; k++) {
  const p = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, null, null, null, null, null, true, 2, cur[0], cur[1]]);
  if (!p.res.length) break; seen.push(...p.res.map(x => x.id)); const last = p.res.at(-1); cur = [(await q(`select recebido_em::text t from public.inventario_leituras where id=$1`, [last.id])).rows[0].t, last.id];
}
ok('F03 paginação keyset percorre todas, sem duplicar/perder', seen.length === all.length && new Set(seen).size === all.length && JSON.stringify(seen) === JSON.stringify(all), `${seen.length}/${all.length}`);
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, OPER2, null, null, null, null, false, 200, null, null]);
ok('F04 filtro por funcionário', r.res.length === 4 && r.res.every(x => x.user_id === OPER2), String(r.res?.length));
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, null, 'OUTRA_GERENCIA', null, null, null, false, 200, null, null]);
ok('F05 filtro por situação (resultado)', r.res.length === 1 && r.res[0].patrimonio_id === P(9));
r = await tbl(CONS, 'inventario_listar_leituras', [INV, L2, null, null, null, null, null, null, null, false, 200, null, null]);
ok('F06 filtro por localização observada', r.res.length === 4 && r.res.every(x => x.localizacao_observada_id === L2));
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, P(2), null, null, null, null, null, null, false, 200, null, null]);
ok('F07 filtro por patrimônio', r.res.length === 2);
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, '0004', null, null, null, null, null, false, 200, null, null]);
ok('F08 prefixo de tombamento preserva zeros ("0004" ≠ "4")', r.res.length === 1 && r.res[0].tombamento_lido === '00045872');
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, 'T%', null, null, null, null, null, false, 200, null, null]);
ok('F09 curinga % do usuário é escapado (não vira "tudo")', r.res.length === 0);
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, null, null, null, '2999-01-01', null, false, 200, null, null]);
ok('F10 filtro por período', r.res.length === 0);
r = await tbl(CONS, 'inventario_listar_leituras', [INV, null, null, null, null, null, null, null, null, false, 100000, null, null]);
ok('F11 teto de 200 linhas por página', r.res.length <= 200 && !r.err);
r = await tbl(CONS, 'inventario_listar_leituras', [INVB, null, null, null, null, null, null, null, null, true, 200, null, null]);
ok('F12 filtro por campanha: outra campanha não vê leituras desta', r.res.length === 0);

// pendentes
r = await tbl(CONS, 'inventario_listar_pendentes', [INV, null, null, null, 200, null, null]);
const pend = r.res ?? [];
ok('N01 pendentes (v2) = 1: só P6 (P4 foi lido; P8 saiu do escopo)', !r.err && pend.length === 1 && pend[0].patrimonio_id === P(6), r.err?.message ?? JSON.stringify(pend.map(x => x.numero_patrimonio)));
r = await tbl(CONS, 'inventario_listar_pendentes', [INV, L2, 'DISPONIVEL', 'T', 200, null, null]);
ok('N02 filtros localização+situação+prefixo', r.res.length === 1);
r = await tbl(CONS, 'inventario_listar_pendentes', [INV, L1, null, null, 200, null, null]);
ok('N03 filtro por localização sem pendentes', r.res.length === 0);
// campanha limpa para paginar pendentes
const rp = await tbl(CONS, 'inventario_listar_pendentes', [INVB, null, null, null, 1, null, null]);
ok('N04 pendentes da campanha B = 1 (nada conferido)', rp.res.length === 1 && rp.res[0].patrimonio_id === P(9));
// divergências
r = await tbl(CONS, 'inventario_listar_divergencias', [INV, null, 'PENDENTE', null, 200, null, null]);
ok('G01 divergências filtradas por status', !r.err && r.res.every(x => x.status === 'PENDENTE') && r.res.length > 0);
r = await tbl(CONS, 'inventario_listar_divergencias', [INV, 'NAO_IDENTIFICADO', null, null, 200, null, null]);
ok('G02 divergências filtradas por tipo', r.res.length === 1);
r = await tbl(CONS, 'inventario_listar_divergencias', [INV, null, null, P(2), 200, null, null]);
ok('G03 divergências filtradas por patrimônio (P2: loc + conflito)', r.res.length === 2);

// segurança
for (const [fn, args] of [['inventario_indicadores', [INV]], ['inventario_progresso_por_localizacao', [INV]],
  ['inventario_sessoes_resumo', [INV, null, null, 10, 0]], ['inventario_evolucao_conferencia', [INV, 'dia', null, null]],
  ['inventario_evolucao_escopo', [INV]], ['inventario_listar_leituras', [INV, null, null, null, null, null, null, null, null, false, 10, null, null]],
  ['inventario_listar_pendentes', [INV, null, null, null, 10, null, null]], ['inventario_listar_divergencias', [INV, null, null, null, 10, null, null]]]) {
  const rr = await tbl(SEMVIEW, fn, args);
  ok(`X-${fn}: usuário sem inventario.view negado`, rr.err?.code === '42501', rr.err?.message);
}
r = await call(SEMVIEW, `select count(*) c from public.inventario_encontrados`, []);
ok('X10 RLS: usuário sem inventario.view enxerga 0 linhas nas tabelas', r.res?.[0].c === '0');
r = await call(null, `select * from public.inventario_indicadores($1)`, [INV], { role: 'anon' });
ok('X11 anon sem acesso às RPCs', !!r.err);
r = await call(CONS, `select * from private.v_inventario_encontrados_vigentes`, []);
ok('X12 view interna não acessível ao cliente', !!r.err);
r = await call(CONS, `select count(*) c from public.inventario_leituras`, []);
ok('X13 CONSULTA lê (inventario.view) mas não escreve', !r.err && !(await call(CONS, `delete from public.inventario_encontrados`, [])).res);

// tempo real
const pubs = (await q(`select tablename from pg_publication_tables where pubname='supabase_realtime' and tablename like 'inventario%' order by 1`)).rows.map(x => x.tablename);
ok('T01 publicação realtime: encontrados, sessões, divergências, bloqueios, campanhas (sem leituras)',
  ['inventario_bloqueios', 'inventario_divergencias', 'inventario_encontrados', 'inventario_sessoes', 'inventarios'].every(t => pubs.includes(t)) && !pubs.includes('inventario_leituras'), pubs.join(','));
const pols = (await q(`select tablename, qual from pg_policies where tablename in ('inventario_encontrados','inventario_sessoes','inventario_divergencias','inventario_bloqueios','inventarios')`)).rows;
ok('T02 todas as tabelas publicadas têm policy SELECT condicionada a inventario.view', pols.length === 5 && pols.every(p => p.qual.includes('inventario.view')));
const relrls = (await q(`select count(*) c from pg_class where relname in ('inventario_encontrados','inventario_sessoes','inventario_divergencias','inventario_bloqueios','inventarios') and relrowsecurity`)).rows[0].c;
ok('T03 RLS ativo em todas as tabelas publicadas', relrls === '5');

// índices
const idx = (await q(`select indexname from pg_indexes where schemaname='public' and indexname like 'inventario_%'`)).rows.map(x => x.indexname);
ok('P01 índices de paginação/filtro existem', ['inventario_leituras_cursor_idx', 'inventario_leituras_user_idx', 'inventario_leituras_tomb_idx', 'inventario_fotografia_loc_idx', 'inventario_fotografia_num_idx', 'inventario_divergencias_cursor_idx'].every(i => idx.includes(i)));
await q('begin'); await q('set local enable_seqscan = off');
const plan = (await q(`explain select * from public.inventario_leituras where inventario_id=$1 order by recebido_em desc, id desc limit 50`, [INV])).rows.map(x => x['QUERY PLAN']).join('\n');
await q('rollback');
ok('P02 listagem de leituras usa o índice de cursor (sem sort completo)', /inventario_leituras_cursor_idx/.test(plan), plan.split('\n')[0]);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
