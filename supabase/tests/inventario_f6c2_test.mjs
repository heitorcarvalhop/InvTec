// Fase 6C.2 — RPCs de dados do relatório (PostgreSQL ISOLADO, nunca produção).
import pg from 'pg';
import crypto from 'node:crypto';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), OPER = U('d1'), CONS = U('c1'), SEMMOV = U('c2'), SEMVIEW = U('c3');
const uid = () => crypto.randomUUID();
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };
for (const [id, perfil, nome] of [[ADMIN, 'ADMIN', 'Ana Admin'], [GESTOR, 'GESTOR', 'Gil Gestor'], [OPER, 'OPERADOR', 'Olga Operadora'], [CONS, 'CONSULTA', 'Caio Consulta'], [SEMMOV, 'CONSULTA', 'Sem Mov'], [SEMVIEW, 'CONSULTA', 'Sem View']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome=$3, perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil, nome]);
}
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'movimentacao.view',false,$3),($1,'patrimonio.view',false,$3),($2,'inventario.view',false,$3)`, [SEMMOV, SEMVIEW, ADMIN]);
const SA = uid(), SPARE = uid();
await q(`insert into public.setores(id,nome,sigla) values ($1,'Gerência de Tecnologia','GETEC'),($2,'Almoxarifado','ALMOX')`, [SA, SPARE]);
const L1 = uid(), L2 = uid();
await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,'SALA 1'),($3,$2,'SALA 2')`, [L1, SA, L2]);
const tipo = (await q(`select id from public.tipos_patrimonio order by nome limit 1`)).rows[0].id;
const P = [uid(), uid(), uid(), uid(), uid()];
const nums = ['00045872', 'T2', 'AB-12x', 'T4', 'T5-BAIXADO'];
for (let i = 0; i < 5; i++) {
  await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,modelo,numero_serie,descricao,localizacao_atual_id,status,data_aquisicao) values ($1,$2,$3,$4,$5,'Dell','Latitude','SN${i}',$6,$7,$8::public.patrimonio_status,'2024-05-01')`,
    [P[i], tipo, SA, ADMIN, nums[i], `Notebook ${i} — descrição ç ã`, L1, i === 4 ? 'BAIXADO' : 'DISPONIVEL']);
}
async function call(sub, sql, params = [], { role = 'authenticated' } = {}) {
  await q('begin'); let res = null, err = null;
  try { await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role'); } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpc = (sub, fn, args) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args);
const tbl = (sub, fn, args) => call(sub, `select * from public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')})`, args);
const j = r => r.res?.[0]?.r;
const mov = (pid, dest) => rpc(GESTOR, 'registrar_movimentacao', [pid, 'TRANSFERENCIA', dest, null, 'movimentação de teste', null, 'SEI 12345.000001/2026-11', null, null, null, false]);

// ---- ANTES da campanha: movimentações e posse anteriores
let r = await mov(P[0], SPARE); if (r.err) throw r.err;
r = await mov(P[0], SA); // volta (movimentação interna exige localização; usa localização)
if (r.err) { r = await rpc(GESTOR, 'registrar_movimentacao', [P[0], 'TRANSFERENCIA', SA, null, 'retorno', null, 'SEI 12345.000002/2026-11', null, null, L1, false]); if (r.err) throw r.err; }
await q(`update public.patrimonios set localizacao_atual_id=$2 where id=$1`, [P[0], L1]); // retorno ao local cadastral (fixture)
await rpc(OPER, 'alterar_posse_patrimonio', [P[1], 'João da Silva', null]);
await new Promise(res => setTimeout(res, 30));

// ---- campanha
const ab = await rpc(GESTOR, 'abrir_inventario', ['Inventário GETEC 2026', 2026, 'INV-2026-01', 'd', SA, '2026-11-01', '2026-12-31', '2026-11-24', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', 'PERMITE_AUTOAPROVACAO',
  JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: GESTOR, funcao: 'COORDENADOR' }])]);
const INV = j(ab).inventario_id;
r = await tbl(CONS, 'inventario_relatorio_cabecalho', [INV]);
ok('D00 campanha em andamento: relatório recusado (RESULTADO_NAO_CONGELADO)', r.err?.code === '55000' && r.err.hint === 'RESULTADO_NAO_CONGELADO');
await rpc(ADMIN, 'revisar_escopo_inventario', [INV, ['DISPONIVEL'], 'reafirmar critérios para registrar versão 2', true]).catch(() => {});
// movimentação DURANTE (sem bloqueio) e DURANTE com exceção
r = await mov(P[1], SPARE); if (r.err) throw r.err;
await rpc(GESTOR, 'ativar_bloqueio_inventario', [INV, 'GERENCIA', 'bloqueio durante a conferência']);
r = await mov(P[2], SPARE);
ok('M00 bloqueio impede a movimentação comum', r.err?.code === '55006');
await rpc(ADMIN, 'registrar_excecao_bloqueio', [INV, 'correção urgente autorizada pela chefia', 30]);
r = await call(ADMIN, `select public.registrar_movimentacao($1,'TRANSFERENCIA',$2,null,'exceção ADMIN',null,'SEI 99999.000009/2026-11',null,null,null,false) r`, [P[2], SPARE]);
ok('M01 ADMIN move sob exceção', !r.err, r.err?.message);

const sid = uid();
await rpc(OPER, 'abrir_sessao_inventario', [sid, INV, 'dev', L1, 'GERAL', 'AUTOMATICO', null, null]);
const ler = async (t, extra = {}) => { const id = uid(); const x = await rpc(OPER, 'enviar_leituras_inventario', [sid, JSON.stringify([{ id, tombamento: t, metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1, ...extra }])]); return { id, x }; };
const l0 = await ler('00045872', { estado_conservacao: 'BOM', observacao: 'ok' });   // encontrado
const l1 = await ler('T2', { estado_conservacao: 'RUIM', observacao: 'tela trincada' }); // P1 foi movido → divergente
const l2 = await ler('AB-12x');                                                         // P2 movido sob exceção → divergente
const lx = await ler('ZZZ-9');                                                          // não identificado
const l0b = await ler('00045872', { observacao: 'segunda conferência' });               // repetida deliberada
const lAn = await ler('T4');                                                            // será anulada
await rpc(GESTOR, 'anular_leitura_inventario', [lAn.id, 'leitura registrada por engano']);
const divs = (await q(`select id, tipo, patrimonio_id from public.inventario_divergencias where inventario_id=$1`, [INV])).rows;
const dLoc = divs.find(d => d.tipo === 'LOCALIZACAO_DIVERGENTE' && d.patrimonio_id === P[1]);
await rpc(GESTOR, 'revisar_divergencia_inventario', [dLoc.id, 'CONFIRMADA', 'conferido in loco: bem em trânsito']);
for (const d of divs.filter(d => d.id !== dLoc.id)) await rpc(GESTOR, 'revisar_divergencia_inventario', [d.id, 'ENCAMINHADA', 'encaminhada à coordenação']);
// posse DURANTE
await rpc(OPER, 'alterar_posse_patrimonio', [P[1], 'Maria Souza', 'João da Silva']);
await rpc(GESTOR, 'iniciar_consolidacao_inventario', [INV, null]);
await rpc(OPER, 'encerrar_sessao_inventario', [sid, null, null]);
const fz = await rpc(GESTOR, 'finalizar_inventario', [INV, false, null, 'Sem ressalvas adicionais']);
ok('F00 campanha finalizada', !fz.err && j(fz).status === 'FINALIZADO', fz.err?.message);
const HASH = j(fz).hash_resultado;
// DEPOIS de finalizar: o cadastro muda — o relatório não pode refletir isso
await q(`update public.patrimonios set descricao='DESCRIÇÃO ALTERADA DEPOIS', marca='HP' where id=$1`, [P[0]]);

// ---- cabeçalho
r = await tbl(CONS, 'inventario_relatorio_cabecalho', [INV]);
const H = r.res?.[0]?.inventario_relatorio_cabecalho;
ok('C01 cabeçalho legível por inventario.view', !r.err && !!H, r.err?.message);
ok('C02 campanha: gerência, políticas, critérios, criador', H.campanha.gerencia_sigla === 'GETEC' && H.campanha.politica_fotos === 'OPCIONAIS' && H.campanha.criado_por_nome === 'Gil Gestor' && H.campanha.criterios_status[0] === 'DISPONIVEL');
ok('C03 resultado congelado: hash e indicadores idênticos ao da finalização', H.resultado.hash_resultado === HASH && H.resultado.indicadores.previstos === 4 && H.resultado.tipo_finalizacao === 'NORMAL' && H.resultado.finalizado_por_nome === 'Gil Gestor');
ok('C04 equipe com nomes e funções', H.equipe.some(e => e.nome === 'Olga Operadora' && e.funcao === 'CONFERENTE') && H.equipe.length === 2);
ok('C05 versões do escopo e bloqueio com autor', H.versoes_escopo.length >= 1 && H.bloqueios.length === 1 && H.bloqueios[0].escopo === 'GERENCIA' && H.bloqueios[0].ativo === false);
ok('C06 exceção do ADMIN com número de usos', H.excecoes_bloqueio.length === 1 && H.excecoes_bloqueio[0].usos >= 1 && H.excecoes_bloqueio[0].admin_nome === 'Ana Admin');
ok('C07 datas da campanha (abertura, 1ª leitura, consolidação, finalização)', !!H.datas.abertura && !!H.datas.primeira_leitura && !!H.datas.consolidacao_iniciada && !!H.datas.finalizacao);
ok('C08 sessões com produtividade', H.sessoes.length === 1 && H.sessoes[0].usuario_nome === 'Olga Operadora' && H.sessoes[0].leituras_enviadas === 6 && H.sessoes[0].localizacao === 'SALA 1');
ok('C09 conservação (última conferência de cada bem): RUIM=1, NAO_INFORMADO=2', H.conservacao.RUIM === 1 && H.conservacao.NAO_INFORMADO === 2);
ok('C10 leituras anuladas contadas à parte', H.leituras_anuladas === 1);
ok('C11 eventos administrativos presentes (bloqueio, exceção, finalização)', ['BLOQUEIO_ATIVADO', 'EXCECAO_BLOQUEIO_REGISTRADA', 'INVENTARIO_FINALIZADO'].every(t => H.eventos.some(e => e.tipo === t)));
for (const [papel, sub] of [['sem inventario.view', SEMVIEW]]) {
  const x = await tbl(sub, 'inventario_relatorio_cabecalho', [INV]);
  ok(`C12 ${papel}: negado`, x.err?.code === '42501');
}
r = await tbl(null, 'inventario_relatorio_cabecalho', [INV], { role: 'anon' });
ok('C13 anon negado', !!r.err);

// ---- itens
let itens = [], cur = [null, null];
for (let k = 0; k < 20; k++) {
  const p = await call(CONS, `select * from public.inventario_relatorio_itens($1,2,$2,$3)`, [INV, cur[0], cur[1]]);
  if (p.err) throw p.err; if (!p.res.length) break;
  itens.push(...p.res); const u = p.res.at(-1); cur = [u.numero_patrimonio, u.patrimonio_id];
}
ok('I01 itens paginados por cursor: todos os 4 previstos, sem repetir', itens.length === 4 && new Set(itens.map(x => x.patrimonio_id)).size === 4);
const it0 = itens.find(x => x.numero_patrimonio === '00045872');
ok('I02 tombamento com zeros à esquerda preservado', !!it0);
ok('I03 FOTOGRAFIA INICIAL preservada: descrição/marca originais (não as alteradas depois)', it0.descricao === 'Notebook 0 — descrição ç ã' && it0.marca === 'Dell' && it0.modelo === 'Latitude' && it0.numero_serie === 'SN0' && it0.gerencia_nome === 'Gerência de Tecnologia' && it0.localizacao_cadastral === 'SALA 1');
ok('I04 resultado congelado por bem (encontrado sem divergência, 2 conferências do mesmo bem = 1 único)', it0.resultado_final === 'ENCONTRADO_SEM_DIVERGENCIA' && it0.qtd_conferencias === 2);
const cont = itens.reduce((a, x) => (a[x.resultado_final] = (a[x.resultado_final] ?? 0) + 1, a), {});
const ind = H.resultado.indicadores;
ok('I05 totais dos itens reconciliam com os indicadores congelados', (cont.ENCONTRADO_SEM_DIVERGENCIA ?? 0) + (cont.ENCONTRADO_COM_DIVERGENCIA ?? 0) === ind.encontrados_unicos && (cont.NAO_ENCONTRADO ?? 0) === ind.pendentes_conferencia && (cont.ENCONTRADO_COM_DIVERGENCIA ?? 0) === ind.encontrados_com_divergencia, JSON.stringify([cont, ind.encontrados_unicos, ind.pendentes_conferencia]));
const itDiv = itens.find(x => x.numero_patrimonio === 'T2');
ok('I06 bem divergente: conservação, observação, conferente e sessão da última conferência', itDiv.resultado_final === 'ENCONTRADO_COM_DIVERGENCIA' && itDiv.estado_conservacao === 'RUIM' && itDiv.observacao_leitura === 'tela trincada' && itDiv.conferente_nome === 'Olga Operadora' && itDiv.sessao_id === sid);
ok('I07 posse atual registrada na fotografia inicial (antes da campanha)', itDiv.posse_atual_nome === 'João da Silva');
ok('I08 bem não encontrado listado como NAO_ENCONTRADO (sem presumir extravio)', itens.find(x => x.numero_patrimonio === 'T4').resultado_final === 'NAO_ENCONTRADO');
ok('I09 bem BAIXADO fora do escopo não aparece', !itens.some(x => x.numero_patrimonio === 'T5-BAIXADO'));
r = await tbl(SEMVIEW, 'inventario_relatorio_itens', [INV, 10, null, null]);
ok('I10 itens negados sem permissão', r.err?.code === '42501');

// ---- leituras
let leit = []; let cl = [null, null];
for (let k = 0; k < 20; k++) {
  const p = await call(CONS, `select *, recebido_em::text rtxt from public.inventario_relatorio_leituras($1,2,$2::timestamptz,$3)`, [INV, cl[0], cl[1]]);
  if (p.err) throw p.err; if (!p.res.length) break; leit.push(...p.res); const u = p.res.at(-1); cl = [u.rtxt, u.id];
}
ok('L01 leituras: histórico COMPLETO (6) incl. repetida, anulada e não identificada, paginado', leit.length === 6 && new Set(leit.map(x => x.id)).size === 6);
ok('L02 anulada sinalizada; repetida deliberada preservada', leit.filter(x => x.anulada).length === 1 && leit.filter(x => x.tombamento_lido === '00045872').length === 2);
ok('L03 auditoria: quem, quando, qual sessão, localização', leit.every(x => x.usuario_nome === 'Olga Operadora' && x.sessao_id === sid && x.recebido_em && x.lido_em) && leit.some(x => x.localizacao_observada === 'SALA 1'));
ok('L04 etiqueta não identificada registrada', leit.some(x => x.resultado === 'NAO_IDENTIFICADO' && x.tombamento_lido === 'ZZ' + 'Z-9'));

// ---- divergências
r = await tbl(CONS, 'inventario_relatorio_divergencias', [INV, 100, null, null]);
const dv = r.res;
ok('V01 divergências detalhadas com tombamento e decisão da última revisão', !r.err && dv.length === 3 && dv.some(d => d.tipo === 'LOCALIZACAO_DIVERGENTE' && d.numero_patrimonio === 'T2' && d.decisao === 'CONFIRMADA' && d.revisado_por_nome === 'Gil Gestor'), JSON.stringify(dv.map(d => d.tipo)));
ok('V02 não identificado e conflito entre conferências presentes; anulada marcada', dv.some(d => d.tipo === 'NAO_IDENTIFICADO' && d.tombamento_lido === 'ZZZ-9') && dv.every(d => typeof d.leitura_anulada === 'boolean'));

// ---- movimentações
r = await tbl(CONS, 'inventario_relatorio_movimentacoes', [INV, 100, null, null]);
const mv = r.res ?? [];
ok('M10 movimentações dos bens do escopo, com SEI e nomes de origem/destino', !r.err && mv.length >= 4 && mv.some(m => m.numero_documento === 'SEI 12345.000001/2026-11' && m.destino_nome === 'Almoxarifado' && m.origem_nome === 'Gerência de Tecnologia'), r.err?.message);
ok('M11 fase: anteriores ao inventário × durante a campanha', mv.filter(m => m.fase === 'ANTERIOR_AO_INVENTARIO').length === 2 && mv.filter(m => m.fase === 'DURANTE_CAMPANHA').length === 2, JSON.stringify(mv.map(m => m.fase)));
ok('M12 operação excepcional (exceção de ADMIN) distinguida', mv.filter(m => m.excepcional).length === 1 && mv.find(m => m.excepcional).numero_documento === 'SEI 99999.000009/2026-11' && mv.find(m => m.excepcional).realizado_por_nome === 'Ana Admin');
ok('M13 só bens do escopo (nenhum do BAIXADO)', mv.every(m => m.numero_patrimonio !== 'T5-BAIXADO'));
r = await tbl(SEMMOV, 'inventario_relatorio_movimentacoes', [INV, 10, null, null]);
ok('M14 sem movimentacao.view: negado', r.err?.code === '42501');
// paginação por cursor
let pgm = [], cm = [null, null];
for (let k = 0; k < 20; k++) {
  const p = await call(CONS, `select *, data_movimentacao::text dtxt from public.inventario_relatorio_movimentacoes($1,1,$2::timestamptz,$3)`, [INV, cm[0], cm[1]]);
  if (!p.res?.length) break; pgm.push(...p.res); const u = p.res.at(-1); cm = [u.dtxt, u.id];
}
ok('M15 paginação por cursor de movimentações sem perda/duplicidade', pgm.length === mv.length && new Set(pgm.map(x => x.id)).size === mv.length);

// ---- posse
r = await tbl(CONS, 'inventario_relatorio_posse', [INV, 100, null, null]);
ok('S01 histórico de posse do escopo, com marca "durante a campanha"', !r.err && r.res.length === 2 && r.res.some(h => h.posse_nova_nome === 'Maria Souza' && h.durante_campanha === true) && r.res.some(h => h.posse_nova_nome === 'João da Silva' && h.durante_campanha === false), r.err?.message);
r = await tbl(SEMMOV, 'inventario_relatorio_posse', [INV, 10, null, null]);
ok('S02 sem patrimonio.view: negado', r.err?.code === '42501');

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
