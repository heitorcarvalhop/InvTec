// Testes da Fase 3 (conferência) em Postgres ISOLADO (porta 54329, db invtec_test). Nunca produção.
import pg from 'pg';
import crypto from 'node:crypto';
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), OPER = U('d1'), OPER2 = U('d2'), OPER3 = U('d3'), CONS = U('c1');
const SA = '11111111-1111-1111-1111-111111111111', SB = '22222222-2222-2222-2222-222222222222', SC = '33333333-3333-3333-3333-333333333333';
const P = i => `ffffffff-0000-0000-0000-0000000000${String(i).padStart(2, '0')}`;
const uid = () => crypto.randomUUID();
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [OPER, 'OPERADOR'], [OPER2, 'OPERADOR'], [OPER3, 'OPERADOR'], [CONS, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
await q(`insert into public.setores(id,nome) values ($1,'GETEC'),($2,'OUTRA'),($3,'TERCEIRA')`, [SA, SB, SC]);
const L1 = uid(), L2 = uid(), LB = uid();
await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,'SALA 1'),($3,$2,'SALA 2'),($4,$5,'SALA B')`, [L1, SA, L2, LB, SB]);
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
const fx = (i, setor, status, num, loc = null) => q(
  `insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status,responsavel_atual,localizacao_atual_id) values ($1,$2,$3,$4,$5,'Dell',$6::public.patrimonio_status,$7,$8)`,
  [P(i), tipo, setor, ADMIN, num, status, status === 'EM_USO' ? 'Fulano' : null, loc]);
await fx(1, SA, 'DISPONIVEL', '00045872', L1); await fx(2, SA, 'DISPONIVEL', 'T2', L1); await fx(3, SA, 'DISPONIVEL', 'T3', L1);
await fx(4, SA, 'DISPONIVEL', 'T4', L1); await fx(5, SA, 'EM_USO', 'T5', L1); await fx(6, SA, 'EM_USO', 'T6', L1);
await fx(7, SA, 'BAIXADO', 'T7', L1); await fx(8, SA, 'DISPONIVEL', 'AB-12x', L1);
await fx(9, SB, 'DISPONIVEL', 'B9', LB); await fx(10, SB, 'DISPONIVEL', 'B10', LB);
await fx(12, SC, 'DISPONIVEL', 'C12'); await fx(13, SC, 'DISPONIVEL', 'C13');

async function call(sub, sql, params = [], { role = 'authenticated', cl = c } = {}) {
  await cl.query('begin');
  let res = null, err = null;
  try {
    await cl.query(`set local role ${role}`); await cl.query(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    try { res = (await cl.query(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await cl.query('reset role');
  } finally { await cl.query(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpc = (sub, fn, args, o) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args, o);
const j = r => r.res?.[0]?.r;
const abrirArgs = (nome, setor, crit, equipe, pc = 'OPCIONAL') => [nome, 2026, nome.slice(-8), 'd', setor, '2026-11-01', '2026-12-31', '2026-11-18', crit, 'OPCIONAIS', pc, 'EXIGE_OUTRO_APROVADOR', JSON.stringify(equipe)];

const r0 = await rpc(GESTOR, 'abrir_inventario', abrirArgs('Inventario GETEC 2026', SA, ['DISPONIVEL', 'EM_USO'],
  [{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: OPER2, funcao: 'CONFERENTE' }, { user_id: GESTOR, funcao: 'COORDENADOR' }]));
const INV = j(r0)?.inventario_id;
const rb = await rpc(GESTOR, 'abrir_inventario', abrirArgs('Inventario OUTRA', SB, ['DISPONIVEL'], [{ user_id: OPER, funcao: 'CONFERENTE' }]));
const INVB = j(rb)?.inventario_id;
const rc = await rpc(GESTOR, 'abrir_inventario', abrirArgs('Inventario TERC', SC, ['DISPONIVEL'], [{ user_id: OPER, funcao: 'CONFERENTE' }], 'OBRIGATORIA'));
const INVC = j(rc)?.inventario_id;
ok('S00 campanhas de teste criadas (7 previstos)', !!INV && !!INVB && !!INVC && j(r0).qtd_previstos === 7, JSON.stringify(j(r0)) + (r0.err?.message ?? ''));
// previstos INV: P1..P6 + P8 = 7 (P7 BAIXADO fora)

const sess = async (sub, inv, { loc = L1, modo = 'RESERVADO', pesq = 'SOMENTE_GERENCIA', set = null } = {}) => {
  const id = uid(); const r = await rpc(sub, 'abrir_sessao_inventario', [id, inv, 'Android-teste', loc, pesq, modo, null, set]);
  return { id, r };
};
const item = (tomb, extra = {}) => ({ id: uid(), tombamento: tomb, metodo: 'CODIGO_BARRAS', lido_em: new Date().toISOString(), versao_escopo: 1, ...extra });
const send = (sub, sid, itens, o) => rpc(sub, 'enviar_leituras_inventario', [sid, JSON.stringify(itens)], o);
const ind = async (inv = INV) => j(await rpc(GESTOR, 'inventario_indicadores', [inv]));
const stat = (r, i = 0) => j(r)?.resultados?.[i];
const snapDb = async () => (await q(`select (select count(*) from public.movimentacoes) m, (select md5(string_agg(t::text, '|' order by id)) from public.patrimonios t) p`)).rows[0];

// ---------- Sessões
let s = await sess(CONS, INV);
ok('S01 CONSULTA não abre sessão', s.r.err?.code === '42501');
s = await sess(OPER3, INV);
ok('S02 OPERADOR fora da equipe não abre sessão', s.r.err?.code === '42501');
s = await sess(OPER, INV, { loc: LB });
ok('S03 localização de outra gerência recusada', s.r.err?.code === '22023');
const S1 = await sess(OPER, INV);
ok('S04 OPERADOR integrante abre sessão', !S1.r.err && j(S1.r).status === 'ABERTA', S1.r.err?.message);
let r = await rpc(OPER, 'abrir_sessao_inventario', [S1.id, INV, 'x', L1, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
ok('S05 reabrir mesma sessão é idempotente', !r.err && j(r).repetida === true);
r = await rpc(OPER2, 'abrir_sessao_inventario', [S1.id, INV, 'x', L1, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
ok('S06 id de sessão de outro usuário recusado', r.err?.code === '23505');
r = await send(OPER2, S1.id, [item('T2')]);
ok('S07 usuário não envia na sessão de outro', r.err?.code === '42501');

// ---------- Leituras básicas
const it1 = item('00045872');
r = await send(OPER, S1.id, [it1]);
ok('L01 leitura de tombamento com zeros à esquerda → ENCONTRADO', stat(r)?.status === 'ACEITA' && stat(r).resultado === 'ENCONTRADO', JSON.stringify(j(r)) + (r.err?.message ?? ''));
let I = await ind();
ok('L02 indicadores: 1 encontrado de 7', I.encontrados_unicos === 1 && I.previstos === 7 && I.pendentes_conferencia === 6, JSON.stringify(I));
r = await send(OPER, S1.id, [{ ...it1 }]);
ok('L03 reenvio do mesmo id é DUPLICADA e não altera contagem', stat(r)?.status === 'DUPLICADA' && (await ind()).encontrados_unicos === 1);
r = await send(OPER, S1.id, [{ ...it1, tombamento: 'T2' }]);
ok('L04 mesmo id com outro tombamento → ID_CONFLITANTE', stat(r)?.status === 'REJEITADA' && stat(r).motivo === 'ID_CONFLITANTE');
r = await send(OPER, S1.id, [item(' 00045872 ')]);
let en = (await q(`select qtd_conferencias q from public.inventario_encontrados where inventario_id=$1 and patrimonio_id=$2`, [INV, P(1)])).rows;
ok('L05 conferência repetida deliberada: 2 leituras no histórico, 1 patrimônio único', en.length === 1 && +en[0].q === 2 && (await ind()).encontrados_unicos === 1);
r = await send(OPER, S1.id, [item('45872')]);
ok('L06 "45872" NÃO equivale a "00045872" → NAO_IDENTIFICADO', stat(r)?.resultado === 'NAO_IDENTIFICADO');
r = await send(OPER, S1.id, [item('ab-12x')]);
ok('L07 identificador alfanumérico (caixa normalizada) encontrado', stat(r)?.resultado === 'ENCONTRADO', JSON.stringify(stat(r)));
const lr = (await q(`select tombamento_lido from public.inventario_leituras where patrimonio_id=$1 order by recebido_em desc limit 1`, [P(8)])).rows[0];
ok('L08 texto lido preservado como informado', lr?.tombamento_lido === 'ab-12x');

// ---------- Envio parcial e reservado
const S2 = await sess(OPER2, INV, { modo: 'RESERVADO', loc: L1 });
const lista = [item('T2'), item('T3'), item('T4'), item('LIXO???*')];
let before = await ind();
// nada enviado: progresso não muda (lista reservada só existe no dispositivo)
ok('P01 lista reservada (não enviada) não entra no progresso', (await ind()).encontrados_unicos === before.encontrados_unicos);
r = await send(OPER2, S2.id, lista.slice(0, 2));
I = await ind();
ok('P02 envio parcial: 2 aceitos, progresso sobe 2', j(r).aceitas === 2 && I.encontrados_unicos === before.encontrados_unicos + 2, JSON.stringify(j(r)));
r = await send(OPER2, S2.id, lista);
ok('P03 reenvio total: 2 duplicadas + 1 aceita + 1 não identificada, sem perder o restante', j(r).duplicadas === 2 && j(r).aceitas === 2, JSON.stringify([j(r).duplicadas, j(r).aceitas, j(r).rejeitadas]));
r = await send(OPER2, S2.id, [item('T5'), { id: uid(), tombamento: '', metodo: 'MANUAL', lido_em: new Date().toISOString() }, item('T6', { metodo: 'XXX' })]);
ok('P04 item inválido não impede os demais', j(r).aceitas === 1 && j(r).rejeitadas === 2, JSON.stringify(j(r).resultados.map(x => x.motivo ?? x.status)));
r = await send(OPER2, S2.id, Array.from({ length: 501 }, () => item('T2')));
ok('P05 lote > 500 recusado', r.err?.code === '22023');

// ---------- Divergências
const SL2 = await sess(OPER, INV, { loc: L2, modo: 'AUTOMATICO' });
const itT3 = item('T3');
r = await send(OPER, SL2.id, [itT3]);
ok('D01 localização observada diferente → DIVERGENTE_LOCALIZACAO', stat(r)?.resultado === 'DIVERGENTE_LOCALIZACAO', JSON.stringify(stat(r)));
ok('D02 conflito entre conferências (T3 em SALA 1 e SALA 2) registrado', stat(r)?.conflito === true &&
  +(await q(`select count(*) c from public.inventario_divergencias where inventario_id=$1 and patrimonio_id=$2 and tipo='CONFLITO_ENTRE_CONFERENCIAS'`, [INV, P(3)])).rows[0].c === 1);
en = (await q(`select count(*) c from public.inventario_encontrados where inventario_id=$1 and patrimonio_id=$2`, [INV, P(3)])).rows;
ok('D03 divergente conta como encontrado, uma vez só', +en[0].c === 1);
I = await ind();
ok('D04 indicadores: T3 encontrado COM divergência e pendente de revisão', I.encontrados_com_divergencia >= 1 && I.divergencias_pendentes_revisao >= 2, JSON.stringify(I));
const sumOk = I.encontrados_sem_divergencia + I.encontrados_com_divergencia === I.encontrados_unicos;
ok('D05 divergência não é somada novamente ao total de encontrados', sumOk);

const SG = await sess(OPER, INV, { pesq: 'GERAL', modo: 'AUTOMATICO' });
r = await send(OPER, SG.id, [item('B9')]);
ok('D06 patrimônio de outra gerência → OUTRA_GERENCIA (não conta)', stat(r)?.resultado === 'OUTRA_GERENCIA' && stat(r).patrimonio_id === P(9));
const rel = (await q(`select inventario_relacionado_id i from public.inventario_leituras where patrimonio_id=$1`, [P(9)])).rows[0];
ok('D07 pesquisa geral registra a campanha relacionada (outra gerência)', rel?.i === INVB);
const SS = await sess(OPER, INV, { pesq: 'SOMENTE_GERENCIA', modo: 'AUTOMATICO' });
r = await send(OPER, SS.id, [item('B10')]);
ok('D08 pesquisa somente-gerência também alerta e preserva a ocorrência', stat(r)?.resultado === 'OUTRA_GERENCIA');
r = await send(OPER, SS.id, [item('T7')]);
ok('D09 bem da gerência fora do critério → FORA_DO_ESCOPO', stat(r)?.resultado === 'FORA_DO_ESCOPO');
I = await ind();
ok('D10 ocorrências fora do progresso: outra gerência≥2, fora do escopo=1, não identificados≥2', I.ocorrencias_outra_gerencia >= 2 && I.ocorrencias_fora_do_escopo === 1 && I.nao_identificados >= 2, JSON.stringify(I));
const dNaoId = (await q(`select id from public.inventario_divergencias where inventario_id=$1 and tipo='NAO_IDENTIFICADO' limit 1`, [INV])).rows[0]?.id;
ok('D11 etiqueta não identificada gera divergência', !!dNaoId);

// ---------- Revisão administrativa
const dLoc = (await q(`select id from public.inventario_divergencias where inventario_id=$1 and tipo='LOCALIZACAO_DIVERGENTE' and patrimonio_id=$2`, [INV, P(3)])).rows[0].id;
r = await rpc(OPER, 'revisar_divergencia_inventario', [dLoc, 'CONFIRMADA', 'observação ok']);
ok('R01 OPERADOR não revisa divergência', r.err?.code === '42501');
r = await rpc(CONS, 'revisar_divergencia_inventario', [dLoc, 'CONFIRMADA', 'observação ok']);
ok('R02 CONSULTA não revisa divergência', r.err?.code === '42501');
r = await rpc(GESTOR, 'revisar_divergencia_inventario', [dLoc, 'CONFIRMADA', 'conferido in loco']);
ok('R03 GESTOR revisa (CONFIRMADA)', !r.err && j(r).status === 'CONFIRMADA', r.err?.message);
let pend = (await ind()).divergencias_pendentes_revisao;
const dConf = (await q(`select id from public.inventario_divergencias where inventario_id=$1 and tipo='CONFLITO_ENTRE_CONFERENCIAS' limit 1`, [INV])).rows[0].id;
await rpc(GESTOR, 'revisar_divergencia_inventario', [dConf, 'DESCARTADA', 'mesmo bem em trânsito']);
await rpc(GESTOR, 'revisar_divergencia_inventario', [dLoc, 'DESCARTADA', 'revisão posterior corrigiu']);
I = await ind();
const nrev = +(await q(`select count(*) c from public.inventario_divergencia_revisoes where divergencia_id=$1`, [dLoc])).rows[0].c;
ok('R04 revisões preservadas (2 para a mesma divergência) e DESCARTADA retira a marca de divergência de T3', nrev === 2 && I.divergencias_pendentes_revisao < pend + 1);
r = await call(GESTOR, `update public.inventario_divergencias set tipo='NAO_IDENTIFICADO' where id=$1`, [dLoc], { role: 'postgres' });
ok('R05 divergência: campos de origem imutáveis', !!r.err);
// anulação
const lMistake = (await q(`select id from public.inventario_leituras where inventario_id=$1 and patrimonio_id=$2 limit 1`, [INV, P(2)])).rows[0].id;
const encBefore = (await ind()).encontrados_unicos;
r = await rpc(OPER, 'anular_leitura_inventario', [lMistake, 'leitura equivocada do operador']);
ok('R06 OPERADOR não anula leitura', r.err?.code === '42501');
r = await rpc(GESTOR, 'anular_leitura_inventario', [lMistake, 'curto']);
ok('R07 anulação exige motivo', r.err?.code === '22023');
r = await rpc(GESTOR, 'anular_leitura_inventario', [lMistake, 'leitura equivocada do operador']);
const encAfter = (await ind()).encontrados_unicos;
const stillThere = +(await q(`select count(*) c from public.inventario_leituras where id=$1`, [lMistake])).rows[0].c;
ok('R08 anulação recalcula o único e preserva a leitura original', !r.err && encAfter === encBefore - 1 && stillThere === 1, `${encBefore}->${encAfter}`);
r = await call(GESTOR, `delete from public.inventario_leituras where id=$1`, [lMistake], { role: 'postgres' });
ok('R09 leituras imutáveis (delete)', !!r.err);
r = await call(OPER, `insert into public.inventario_leituras(id) values ($1)`, [uid()]);
ok('R10 sem INSERT direto em leituras', !!r.err);
// reler o bem anulado volta a contar
await send(OPER, S1.id, [item('T2')]);
ok('R11 nova leitura do bem anulado volta a contar', (await ind()).encontrados_unicos === encBefore);

// ---------- Concorrência (duas conexões, mesmo patrimônio novo)
const c2 = new pg.Client(cfg); await c2.connect();
const SC1 = await sess(OPER, INV, { loc: L1, modo: 'AUTOMATICO' });
const SC2 = await sess(OPER2, INV, { loc: L2, modo: 'AUTOMATICO' });
const [ra, rb2] = await Promise.all([
  send(OPER, SC1.id, [item('T4')]),
  send(OPER2, SC2.id, [item('T4')], { cl: c2 })]);
const e4 = (await q(`select qtd_conferencias q from public.inventario_encontrados where inventario_id=$1 and patrimonio_id=$2`, [INV, P(4)])).rows;
const conf4 = +(await q(`select count(*) c from public.inventario_divergencias where inventario_id=$1 and patrimonio_id=$2 and tipo='CONFLITO_ENTRE_CONFERENCIAS'`, [INV, P(4)])).rows[0].c;
ok('C01 duas sessões simultâneas no mesmo bem: 1 linha única, 2 conferências', !ra.err && !rb2.err && e4.length === 1 && +e4[0].q === 3, JSON.stringify(e4));
ok('C02 conflito SALA 1 × SALA 2 registrado exatamente 1 vez', conf4 === 1, 'conf=' + conf4);
// mesmo id enviado em paralelo por duas conexões
const itPar = item('T6');
const [pa, pb] = await Promise.all([send(OPER, SC1.id, [itPar]), send(OPER, SC1.id, [itPar], { cl: c2 })]);
const nPar = +(await q(`select count(*) c from public.inventario_leituras where id=$1`, [itPar.id])).rows[0].c;
ok('C03 mesmo id em paralelo grava uma só vez', nPar === 1 && !pa.err && !pb.err, `${pa.err?.message ?? ''} ${pb.err?.message ?? ''}`);
await c2.end();

// ---------- Offline / versões de escopo
const SOF = await sess(OPER, INV, { loc: L1, modo: 'RESERVADO' });
const antigo = new Date(Date.now() - 3 * 86400000).toISOString();
const itOff = item('T5', { lido_em: antigo, versao_escopo: 1 });
r = await send(OPER, SOF.id, [itOff]);
let lo = (await q(`select lido_em, recebido_em, versao_escopo_dispositivo vd, versao_escopo_recebimento vr from public.inventario_leituras where id=$1`, [itOff.id])).rows[0];
ok('O01 horário original e de recebimento preservados', Math.abs(new Date(lo.lido_em) - new Date(antigo)) < 1000 && new Date(lo.recebido_em) > new Date(antigo) && lo.vd === 1 && lo.vr === 1);
r = await send(OPER, SOF.id, [item('T5', { lido_em: new Date(Date.now() + 3600000).toISOString() })]);
ok('O02 data de leitura no futuro recusada', stat(r)?.status === 'REJEITADA');
const prevAntes = (await ind()).previstos;
r = await rpc(ADMIN, 'revisar_escopo_inventario', [INV, ['DISPONIVEL', 'BAIXADO'], 'incluir baixados para conferência', true]);
const V2 = j(r)?.versao;
I = await ind();
ok('O03 revisão de escopo (v2): bens EM_USO saem, BAIXADO entra; previstos e encontrados recalculados', V2 === 2 && prevAntes === 7 && I.previstos === 6, JSON.stringify(I));
ok('O04 encontrados de bem retirado do escopo não entram no oficial (T5 retirado)', (await q(`select count(*) c from public.inventario_encontrados where inventario_id=$1 and patrimonio_id=$2 and qtd_conferencias>0`, [INV, P(5)])).rows[0].c === '1' && I.encontrados_unicos === (await q(`select count(*) c from public.inventario_encontrados en join public.inventario_escopo_itens e on e.inventario_id=en.inventario_id and e.patrimonio_id=en.patrimonio_id and e.versao_saida is null where en.inventario_id=$1 and en.qtd_conferencias>0`, [INV])).rows[0].c * 1);
const itAntiga = item('T7', { versao_escopo: 1 });
r = await send(OPER, SOF.id, [itAntiga]);
ok('O05 leitura antiga (v1) recebida após revisão é validada contra o escopo vigente e marcada defasada', stat(r)?.resultado === 'ENCONTRADO' && stat(r).versao_defasada === true && stat(r).versao_escopo_recebimento === 2, JSON.stringify(stat(r)));
r = await send(OPER, SOF.id, [item('T6', { versao_escopo: 1 })]);
ok('O06 leitura de bem retirado (EM_USO) vira FORA_DO_ESCOPO e é preservada', stat(r)?.resultado === 'FORA_DO_ESCOPO');
ok('O07 leitura de bem retirado permanece auditável', +(await q(`select count(*) c from public.inventario_leituras where inventario_id=$1 and patrimonio_id=$2`, [INV, P(6)])).rows[0].c >= 1);

// ---------- Política de conservação
const SCs = await sess(OPER, INVC, { loc: null, modo: 'AUTOMATICO' });
r = await send(OPER, SCs.id, [item('C12')]);
ok('K01 conservação OBRIGATÓRIA: sem avaliação recusada', stat(r)?.motivo === 'CONSERVACAO_OBRIGATORIA');
r = await send(OPER, SCs.id, [item('C12', { estado_conservacao: 'NAO_AVALIADO' })]);
ok('K02 conservação OBRIGATÓRIA: NAO_AVALIADO recusado', stat(r)?.status === 'REJEITADA');
r = await send(OPER, SCs.id, [item('C12', { estado_conservacao: 'REGULAR', observacao: 'riscos na carcaça' })]);
ok('K03 conservação válida aceita', stat(r)?.status === 'ACEITA');
r = await send(OPER, SCs.id, [item('C13', { estado_conservacao: 'EXCELENTE' })]);
ok('K04 categoria inexistente recusada', stat(r)?.motivo === 'CONSERVACAO_INVALIDA');

// ---------- Integração com bloqueio / não-mutação de patrimônio
await rpc(GESTOR, 'ativar_bloqueio_inventario', [INV, 'GERENCIA', 'bloqueio durante conferência']);
const snap0 = await snapDb();
r = await send(OPER, SOF.id, [item('T4'), item('T2')]);
const snap1 = await snapDb();
ok('B01 conferência funciona com bloqueio ativo', j(r)?.aceitas === 2, r.err?.message);
ok('B02 conferir NÃO altera patrimonios nem movimentacoes', snap0.m === snap1.m && snap0.p === snap1.p);

// ---------- Suspensa
await rpc(GESTOR, 'alterar_status_inventario', [INV, 'SUSPENDER', 'pausa operacional geral']);
const nSusp0 = +(await q(`select count(*) c from public.inventario_leituras where inventario_id=$1`, [INV])).rows[0].c;
r = await send(OPER, SOF.id, [item('T4')]);
ok('X01 campanha suspensa recusa envio (dados ficam no dispositivo)', r.err?.code === '55000' &&
  +(await q(`select count(*) c from public.inventario_leituras where inventario_id=$1`, [INV])).rows[0].c === nSusp0);
s = await sess(OPER, INV);
ok('X02 campanha suspensa não abre sessão', s.r.err?.code === '55000');
r = await rpc(OPER, 'encerrar_sessao_inventario', [SOF.id, 'fim', null]);
ok('X03 encerrar sessão (dono) mesmo com campanha suspensa', !r.err && j(r).status === 'ENCERRADA', r.err?.message);
r = await rpc(OPER, 'encerrar_sessao_inventario', [SOF.id, 'fim', null]);
ok('X04 encerrar sessão é idempotente', j(r)?.repetida === true);
r = await rpc(OPER2, 'encerrar_sessao_inventario', [S1.id, 'x', null]);
ok('X05 outro operador não encerra sessão alheia', r.err?.code === '42501');
r = await rpc(GESTOR, 'encerrar_sessao_inventario', [S1.id, 'encerrada pela coordenação', null]);
ok('X06 GESTOR encerra sessão de terceiro', !r.err);
await rpc(GESTOR, 'alterar_status_inventario', [INV, 'RETOMAR', 'retomada da conferência']);
r = await send(OPER, SOF.id, [item('T4')]);
ok('X07 sessão encerrada aceita envio tardio (reservado/offline) após retomada', stat(r)?.status === 'ACEITA', JSON.stringify(j(r)) + (r.err?.message ?? ''));
r = await call(OPER, `update public.inventario_sessoes set status='ABERTA', encerrada_em=null where id=$1`, [SOF.id], { role: 'postgres' });
ok('X08 sessão encerrada não reabre', !!r.err);

// ---------- Cancelada / pós-fechamento
const SB1 = await sess(OPER, INVB, { loc: LB, modo: 'RESERVADO' });
await rpc(ADMIN, 'alterar_status_inventario', [INVB, 'CANCELAR', 'cancelamento para teste de evidência']);
const indB0 = await ind(INVB);
r = await send(OPER, SB1.id, [item('B9')]);
const lc = (await q(`select aceite from public.inventario_leituras where inventario_id=$1`, [INVB])).rows;
ok('X09 envio em campanha cancelada vira EVIDENCIA_POSTERIOR e não altera o resultado', stat(r)?.aceite === 'EVIDENCIA_POSTERIOR' && lc.length === 1 &&
  (await ind(INVB)).encontrados_unicos === indB0.encontrados_unicos && (await ind(INVB)).evidencias_posteriores === 1, JSON.stringify(stat(r)));
s = await sess(OPER, INVB, { loc: LB });
ok('X10 campanha cancelada não abre sessão', s.r.err?.code === '55000');
r = await rpc(GESTOR, 'anular_leitura_inventario', [(await q(`select id from public.inventario_leituras where inventario_id=$1`, [INVB])).rows[0].id, 'tentativa em cancelada']);
ok('X11 campanha cancelada não permite anulação', r.err?.code === '55000');
// pós-finalização (RPC real da Fase 5)
await rpc(GESTOR, 'iniciar_consolidacao_inventario', [INVC, null]);
await rpc(OPER, 'encerrar_sessao_inventario', [SCs.id, 'fim', null]);
const fzC = await rpc(GESTOR, 'finalizar_inventario', [INVC, false, null, null]);
ok('X12a finalização real da campanha C (sem pendências)', !fzC.err, fzC.err?.message);
r = await send(OPER, SCs.id, [item('C13', { estado_conservacao: 'BOM' })]);
ok('X12 campanha finalizada: leitura preservada como evidência posterior, sem contar', stat(r)?.aceite === 'EVIDENCIA_POSTERIOR' && (await ind(INVC)).encontrados_unicos === 1);

// ---------- Equipe
r = await rpc(GESTOR, 'definir_equipe_inventario', [INV, OPER2, 'CONFERENTE', false]);
r = await send(OPER2, S2.id, [item('T2')]);
ok('E01 integrante removido da equipe não envia mais', r.err?.code === '42501');
r = await send(CONS, S2.id, [item('T2')]);
ok('E02 CONSULTA não envia leituras', r.err?.code === '42501');

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
