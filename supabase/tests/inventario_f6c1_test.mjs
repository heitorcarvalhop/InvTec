// Fase 6C.1 — evidências fotográficas, em PostgreSQL ISOLADO com schema "storage" de FIXTURE
// (NÃO é o Supabase Storage real). Nunca produção.
import pg from 'pg';
import crypto from 'node:crypto';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), OPER = U('d1'), OPER2 = U('d2'), CONS = U('c1'), SEMVIEW = U('c2');
const uid = () => crypto.randomUUID();
const sha = s => crypto.createHash('sha256').update(s).digest('hex');
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [OPER, 'OPERADOR'], [OPER2, 'OPERADOR'], [CONS, 'CONSULTA'], [SEMVIEW, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2)`, [SEMVIEW, ADMIN]);
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('X') returning id`)).rows[0].id;

async function call(sub, sql, params = [], { role = 'authenticated' } = {}) {
  await q('begin'); let res = null, err = null, rc = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    try { const r = await q(sql, params); res = r.rows; rc = r.rowCount; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err, rc };
}
const rpc = (sub, fn, args) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args);
const j = r => r.res?.[0]?.r;
const hint = r => r.err?.hint;

let seq = 0;
async function mk({ pol = 'OBRIGATORIAS_TODOS', n = 3 } = {}) {
  const k = ++seq; const setor = uid();
  await q(`insert into public.setores(id,nome) values ($1,$2)`, [setor, 'SET' + k]);
  const pats = [];
  for (let i = 0; i < n; i++) {
    const id = uid(); pats.push(id);
    await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca) values ($1,$2,$3,$4,$5,'Dell')`, [id, tipo, setor, ADMIN, `E${k}_${i}`]);
  }
  const r = await rpc(GESTOR, 'abrir_inventario', [`Camp ${k}`, 2026, `E${k}`, 'd', setor, '2026-11-01', '2026-12-31', '2026-11-23', ['DISPONIVEL'], pol, 'OPCIONAL', 'PERMITE_AUTOAPROVACAO',
    JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: OPER2, funcao: 'CONFERENTE' }])]);
  return { k, setor, pats, inv: j(r)?.inventario_id, err: r.err };
}
const sess = async (sub, inv) => { const id = uid(); const r = await rpc(sub, 'abrir_sessao_inventario', [id, inv, 'dev', null, 'SOMENTE_GERENCIA', 'AUTOMATICO', null, null]); if (r.err) throw r.err; return id; };
const ler = async (sub, sid, tomb, extra = {}) => { const id = uid(); const r = await rpc(sub, 'enviar_leituras_inventario', [sid, JSON.stringify([{ id, tombamento: tomb, metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1, ...extra }])]); return { id, r }; };
const caminho = (inv, leitura, ev, ext = 'jpg') => `${inv}/${leitura}/${ev}.${ext}`;
const subir = (sub, name, size = 1000, mime = 'image/jpeg') => call(sub, `insert into storage.objects(bucket_id,name,owner,metadata) values ('inventario-evidencias',$1,$2,$3::jsonb)`, [name, sub, JSON.stringify({ size, mimetype: mime })]);
const evid = (sub, id, leitura, tipoE = 'ETIQUETA', mime = 'image/jpeg', size = 1000, sh = sha(id), obs = null) => rpc(sub, 'registrar_evidencia_inventario', [id, leitura, tipoE, mime, size, sh, obs]);
const exig = async inv => (await call(GESTOR, `select * from public.inventario_listar_exigencias_evidencia($1,false)`, [inv])).res;
const prontidao = async inv => j(await rpc(GESTOR, 'inventario_prontidao_finalizacao', [inv]));

// ---------- Sem Storage
let A = await mk();
ok('S01 sem Storage, política de fotos é recusada (EVIDENCIA_FOTOGRAFICA_INDISPONIVEL)', A.err?.code === '55000' && A.err.hint === 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL', A.err?.message);
const sc = (await q(`select private.inventario_fotos_suportadas() s`)).rows[0].s;
ok('S02 fotos_suportadas = false sem Storage', sc === false);

// ---------- Fixture de Storage + configuração
await q(`create schema if not exists storage`);
await q(`create table storage.buckets(id text primary key, name text, public boolean default false, file_size_limit bigint, allowed_mime_types text[])`);
await q(`create table storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id), name text, owner uuid, metadata jsonb)`);
await q(`alter table storage.objects enable row level security`);
await q(`grant usage on schema storage to authenticated, service_role; grant select, insert, update, delete on storage.objects to authenticated; grant select on storage.buckets to authenticated`);
const cfg = (await q(`select private.inventario_configurar_storage() r`)).rows[0].r;
ok('S03 configuração do Storage cria o bucket e as policies', cfg === 'CONFIGURADO');
const b = (await q(`select public, file_size_limit, allowed_mime_types from storage.buckets where id='inventario-evidencias'`)).rows[0];
ok('S04 bucket PRIVADO, limite 8 MB, só imagens', b.public === false && +b.file_size_limit === 8388608 && b.allowed_mime_types.join() === 'image/jpeg,image/png,image/webp');
const cfg2 = (await q(`select private.inventario_configurar_storage() r`)).rows[0].r;
ok('S05 configuração é idempotente', cfg2 === 'CONFIGURADO');
ok('S06 fotos_suportadas = true com Storage + bucket privado', (await q(`select private.inventario_fotos_suportadas() s`)).rows[0].s === true);

A = await mk({ pol: 'OBRIGATORIAS_TODOS' });
ok('S07 campanha com fotos obrigatórias agora pode ser aberta', !A.err, A.err?.message);

// ---------- Upload (policies) e registro
const sA = await sess(OPER, A.inv);
const lA = await ler(OPER, sA, `E${A.k}_0`);
const idL = lA.id;
ok('R00 leitura aceita', lA.r.res?.[0]?.r?.resultados?.[0]?.status === 'ACEITA');
const ev1 = uid(), p1 = caminho(A.inv, idL, ev1);
let r = await evid(OPER, ev1, idL);
ok('R01 registrar sem o arquivo no Storage é recusado', hint(r) === 'ARQUIVO_NAO_ENCONTRADO', r.err?.message);
r = await subir(OPER2, p1);
ok('U01 outro usuário NÃO envia para o caminho de uma leitura alheia', !!r.err);
r = await subir(OPER, `${A.inv}/${uid()}/${uid()}.jpg`);
ok('U02 caminho de leitura inexistente é recusado', !!r.err);
r = await subir(OPER, `${A.inv}/${idL}/${ev1}/extra.jpg`);
ok('U03 caminho com níveis extras é recusado', !!r.err);
r = await subir(CONS, p1);
ok('U04 CONSULTA não envia', !!r.err);
r = await subir(null, p1, 1000, 'image/jpeg');
ok('U05 anon/sem usuário não envia', !!r.err);
r = await subir(OPER, p1);
ok('U06 dono da leitura envia o arquivo no caminho correto', !r.err, r.err?.message);
r = await call(CONS, `select name from storage.objects where name=$1`, [p1]);
ok('U07 objeto ainda NÃO registrado: ninguém lê (nem CONSULTA)', r.res.length === 0);
r = await call(OPER, `select name from storage.objects where name=$1`, [p1]);
ok('U08 nem o dono lê um upload não registrado', r.res.length === 0);

r = await evid(OPER2, ev1, idL);
ok('R02 outro usuário não registra evidência de leitura alheia', r.err?.code === '42501');
r = await evid(CONS, ev1, idL);
ok('R03 CONSULTA não registra', r.err?.code === '42501');
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/jpeg', 999);
ok('R04 tamanho diferente do objeto: recusado', hint(r) === 'ARQUIVO_NAO_ENCONTRADO');
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/gif', 1000);
ok('R05 formato não permitido: recusado', r.err?.code === '22023');
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/jpeg', 9000000);
ok('R06 acima de 8 MB: recusado', r.err?.code === '22023');
r = await evid(OPER, ev1, idL, 'SELFIE');
ok('R07 tipo inválido: recusado', r.err?.code === '22023');
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/jpeg', 1000, 'zz');
ok('R08 hash malformado: recusado', r.err?.code === '22023');
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/jpeg', 1000, sha('x'), 'etiqueta legível');
ok('R09 registro válido', !r.err && j(r).status === 'REGISTRADA' && j(r).repetida === false && j(r).storage_path === p1, r.err?.message);
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/jpeg', 1000, sha('x'));
ok('R10 reenvio idempotente (mesmo id e hash)', j(r)?.repetida === true && +(await q(`select count(*) c from public.inventario_evidencias`)).rows[0].c === 1);
r = await evid(OPER, ev1, idL, 'ETIQUETA', 'image/jpeg', 1000, sha('outro'));
ok('R11 mesmo id com outro conteúdo: conflito', r.err?.code === '23505');
r = await call(CONS, `select name from storage.objects where name=$1`, [p1]);
ok('A01 registrada: quem tem inventario.view lê o objeto', r.res.length === 1);
r = await call(SEMVIEW, `select name from storage.objects where name=$1`, [p1]);
ok('A02 sem inventario.view (override negado): NÃO lê, mesmo conhecendo o caminho', r.res.length === 0);
r = await call(null, `select name from storage.objects where name=$1`, [p1], { role: 'anon' });
ok('A03 anon não lê', !!r.err || r.res.length === 0);
r = await call(OPER, `update storage.objects set name=name||'x' where name=$1`, [p1]);
ok('A04 cliente não altera objeto (sem UPDATE)', (r.rc ?? 0) === 0);
r = await call(OPER, `delete from storage.objects where name=$1`, [p1]);
ok('A05 cliente não apaga objeto (sem DELETE)', (r.rc ?? 0) === 0 && +(await q(`select count(*) c from storage.objects where name=$1`, [p1])).rows[0].c === 1);
r = await call(GESTOR, `update public.inventario_evidencias set mime='image/png'`, [], { role: 'postgres' });
ok('A06 evidência registrada é imutável', !!r.err);
r = await call(OPER, `insert into public.inventario_evidencias(id) values ($1)`, [uid()]);
ok('A07 sem INSERT direto na tabela', !!r.err);
r = await call(CONS, `select * from public.inventario_listar_evidencias($1)`, [A.inv]);
ok('A08 listagem de metadados por inventario.view', !r.err && r.res.length === 1 && r.res[0].tombamento_lido === `E${A.k}_0`);
r = await call(SEMVIEW, `select * from public.inventario_listar_evidencias($1)`, [A.inv]);
ok('A09 listagem negada sem permissão', r.err?.code === '42501');

// limite de 5 por leitura
for (let i = 0; i < 4; i++) {
  const e = uid(); await subir(OPER, caminho(A.inv, idL, e)); const x = await evid(OPER, e, idL, 'EQUIPAMENTO'); if (x.err) throw x.err;
}
const e6 = uid(); await subir(OPER, caminho(A.inv, idL, e6));
r = await evid(OPER, e6, idL, 'DANO');
ok('R12 limite de 5 evidências por leitura', hint(r) === 'LIMITE_EVIDENCIAS');

// ---------- Políticas e finalização
const B = await mk({ pol: 'OBRIGATORIAS_TODOS', n: 3 });
const sB = await sess(OPER, B.inv);
const lB0 = await ler(OPER, sB, `E${B.k}_0`), lB1 = await ler(OPER, sB, `E${B.k}_1`);
let ex = await exig(B.inv);
ok('P01 política "todos": 2 patrimônios encontrados exigem foto (pendentes)', ex.length === 2 && ex.every(x => !x.tem_evidencia && x.motivo === 'POLITICA_TODOS'));
await rpc(GESTOR, 'iniciar_consolidacao_inventario', [B.inv, null]);
await rpc(OPER, 'encerrar_sessao_inventario', [sB, null, null]);
let P = await prontidao(B.inv);
ok('P02 prontidão: EVIDENCIAS_PENDENTES bloqueia a finalização normal', P.motivos_bloqueio.includes('EVIDENCIAS_PENDENTES') && P.pendencias.evidencias_pendentes === 2, JSON.stringify(P.pendencias));
r = await rpc(GESTOR, 'finalizar_inventario', [B.inv, false, null, null]);
ok('P03 finalização normal recusada com evidência pendente', r.err?.code === '55000' && /evidência/.test(r.err.message), r.err?.message);
const eB = uid(); await subir(OPER, caminho(B.inv, lB0.id, eB)); await evid(OPER, eB, lB0.id, 'ETIQUETA');
P = await prontidao(B.inv);
ok('P04 uma foto registrada cumpre a exigência daquele patrimônio', P.pendencias.evidencias_pendentes === 1 && P.pendencias.evidencias_cumpridas === 1);
r = await rpc(OPER2, 'justificar_ausencia_evidencia', [lB1.id, 'câmera sem permissão']);
ok('P05 só quem fez a leitura justifica', r.err?.code === '42501');
r = await rpc(OPER, 'justificar_ausencia_evidencia', [lB1.id, 'curta']);
ok('P06 justificativa exige texto', r.err?.code === '22023');
r = await rpc(OPER, 'justificar_ausencia_evidencia', [lB1.id, 'câmera do aparelho sem permissão de uso']);
const exc = j(r)?.excecao_id;
ok('P07 justificativa registrada (pendente de revisão)', !r.err && j(r).status === 'PENDENTE_REVISAO', r.err?.message);
P = await prontidao(B.inv);
ok('P08 justificativa em revisão AINDA bloqueia a finalização normal (não é cumprimento)', P.motivos_bloqueio.includes('EVIDENCIAS_PENDENTES') && P.pendencias.excecoes_evidencia_em_revisao === 1);
r = await rpc(OPER, 'revisar_excecao_evidencia', [exc, 'ACEITA', 'justificativa aceita']);
ok('P09 OPERADOR não revisa', r.err?.code === '42501');
r = await rpc(GESTOR, 'revisar_excecao_evidencia', [exc, 'ACEITA', 'justificativa aceita']);
ok('P10 GESTOR aceita a justificativa', !r.err && j(r).status === 'ACEITA', r.err?.message);
r = await call(GESTOR, `update public.inventario_evidencia_excecoes set justificativa='outra' where id=$1`, [exc], { role: 'postgres' });
ok('P11 justificativa original imutável', !!r.err);
P = await prontidao(B.inv);
ok('P12 pronto para finalizar normalmente', P.pode_finalizar_normal === true, JSON.stringify(P.motivos_bloqueio));
r = await rpc(GESTOR, 'finalizar_inventario', [B.inv, false, null, null]);
ok('P13 finalização normal conclui com evidências cumpridas/justificadas', !r.err && j(r).status === 'FINALIZADO', r.err?.message);
r = await subir(OPER, caminho(B.inv, lB1.id, uid()));
ok('P15 upload recusado em campanha finalizada (policy)', !!r.err);

// Excepcional com evidência pendente
const C2 = await mk({ pol: 'OBRIGATORIAS_TODOS', n: 2 });
const sC = await sess(OPER, C2.inv); await ler(OPER, sC, `E${C2.k}_0`);
await rpc(GESTOR, 'iniciar_consolidacao_inventario', [C2.inv, null]); await rpc(OPER, 'encerrar_sessao_inventario', [sC, null, null]);
r = await rpc(ADMIN, 'finalizar_inventario', [C2.inv, true, 'prazo regimental encerrado; foto pendente de uma leitura', 'Evidência fotográfica incompleta']);
ok('P16 ADMIN finaliza excepcionalmente com evidência pendente REGISTRADA como ressalva', !r.err && j(r).pendencias.evidencias_pendentes === 1, r.err?.message);

// Situação problemática
const D = await mk({ pol: 'OBRIGATORIAS_SITUACAO_PROBLEMATICA', n: 3 });
const sD = await sess(OPER, D.inv);
const lD0 = await ler(OPER, sD, `E${D.k}_0`);                                   // normal
const lD1 = await ler(OPER, sD, `E${D.k}_1`, { estado_conservacao: 'RUIM' });   // problemática
ex = await exig(D.inv);
ok('P17 política "situação problemática": só o bem em estado RUIM exige foto', ex.length === 1 && ex[0].motivo === 'CONSERVACAO_PROBLEMATICA' && ex[0].numero_patrimonio === `E${D.k}_1`, JSON.stringify(ex.map(x => x.motivo)));
// anulação: leitura anulada deixa de exigir
await rpc(GESTOR, 'anular_leitura_inventario', [lD1.id, 'leitura registrada por engano']);
ex = await exig(D.inv);
ok('P18 leitura anulada deixa de gerar exigência', ex.length === 0);
r = await evid(OPER, uid(), lD1.id);
ok('P19 evidência para leitura anulada é recusada', r.err?.code === '55000' || r.err?.code === '22023' || !!r.err);

// Suspensa
const E = await mk({ pol: 'OBRIGATORIAS_TODOS', n: 1 });
const sE = await sess(OPER, E.inv); const lE = await ler(OPER, sE, `E${E.k}_0`);
const eE = uid(); await subir(OPER, caminho(E.inv, lE.id, eE));
await rpc(GESTOR, 'alterar_status_inventario', [E.inv, 'SUSPENDER', 'pausa operacional da conferência']);
r = await evid(OPER, eE, lE.id);
ok('P20 campanha suspensa: registro adiado (INVENTARIO_SUSPENSO)', hint(r) === 'INVENTARIO_SUSPENSO');
await rpc(GESTOR, 'alterar_status_inventario', [E.inv, 'RETOMAR', 'retomada da conferência']);
r = await evid(OPER, eE, lE.id);
ok('P21 depois de retomada, o mesmo envio é aceito', !r.err);

// OPCIONAIS
const F = await mk({ pol: 'OPCIONAIS', n: 1 });
const sF = await sess(OPER, F.inv); const lF = await ler(OPER, sF, `E${F.k}_0`);
ok('P22 campanha OPCIONAIS não gera exigência', (await exig(F.inv)).length === 0);
r = await rpc(OPER, 'justificar_ausencia_evidencia', [lF.id, 'não se aplica a esta campanha']);
ok('P23 justificar ausência em campanha OPCIONAIS é recusado', r.err?.code === '55000');

// Evidência posterior (campanha finalizada): permanece, mas não conta
const G = await mk({ pol: 'OBRIGATORIAS_TODOS', n: 1 });
const sG = await sess(OPER, G.inv); const lG = await ler(OPER, sG, `E${G.k}_0`);
const eG = uid(); await subir(OPER, caminho(G.inv, lG.id, eG));
await rpc(GESTOR, 'iniciar_consolidacao_inventario', [G.inv, null]); await rpc(OPER, 'encerrar_sessao_inventario', [sG, null, null]);
await rpc(ADMIN, 'finalizar_inventario', [G.inv, true, 'finalização excepcional para teste de evidência posterior', null]);
r = await evid(OPER, eG, lG.id);
ok('P24 evidência recebida após a finalização é preservada como POSTERIOR', !r.err && j(r).posterior === true, r.err?.message);
const ps = await rpc(GESTOR, 'inventario_resultado_final', [G.inv]);
ok('P25 e não altera o resultado congelado (pendência registrada na finalização permanece)', j(ps).pendencias_na_finalizacao.evidencias_pendentes === 1);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
