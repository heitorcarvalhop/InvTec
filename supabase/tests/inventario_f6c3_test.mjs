// Fase 6C.3 — fluxo confiável de documentos, aprovação e exceções (PostgreSQL ISOLADO; Storage = FIXTURE).
import pg from 'pg';
import crypto from 'node:crypto';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
let _assinador = null; const assinador = async () => (_assinador ??= await prepararAssinatura(q));
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a3'), GESTOR = U('b3'), OPER = U('d3'), CONS = U('c3'), SEMVIEW = U('e3'), GESTOR2 = U('f3');
const uid = () => crypto.randomUUID();
const sha = s => crypto.createHash('sha256').update(s).digest('hex');
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };
for (const [id, perfil, nome] of [[ADMIN, 'ADMIN', 'Ana Admin'], [GESTOR, 'GESTOR', 'Gil Gestor'], [GESTOR2, 'GESTOR', 'Gabi Gestora'], [OPER, 'OPERADOR', 'Olga'], [CONS, 'CONSULTA', 'Caio'], [SEMVIEW, 'CONSULTA', 'Sem View']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome=$3, perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil, nome]);
}
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2)`, [SEMVIEW, ADMIN]);
async function call(sub, sql, params = [], { role = 'authenticated', claim } = {}) {
  await q('begin'); let res = null, err = null;
  try { await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await q(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? role]);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role'); } finally { await q(err ? 'rollback' : 'commit'); }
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
const tbl = (sub, fn, args) => call(sub, `select * from public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')})`, args);
const j = r => r.res?.[0]?.r;

// ---- Storage FIXTURE
await q(`create schema if not exists storage`);
await q(`create table if not exists storage.buckets(id text primary key, name text, public boolean default false, file_size_limit bigint, allowed_mime_types text[])`);
await q(`create table if not exists storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id), name text, owner uuid, metadata jsonb)`);
await q(`alter table storage.objects enable row level security`);
await q(`grant usage on schema storage to authenticated, service_role; grant select, insert, update, delete on storage.objects to authenticated; grant select on storage.objects to service_role; grant select on storage.buckets to authenticated`);
const cfg = (await q(`select private.inventario_configurar_storage_documentos() r`)).rows[0].r;
ok('B01 bucket de documentos configurado quando o Storage existe', cfg === 'CONFIGURADO');
const b = (await q(`select public, file_size_limit, allowed_mime_types from storage.buckets where id='inventario-documentos'`)).rows[0];
ok('B02 bucket PRIVADO, limite 200 MB, só PDF/JSON/texto/CSV', b.public === false && +b.file_size_limit === 209715200 && b.allowed_mime_types.includes('application/pdf') && !b.allowed_mime_types.includes('image/png'));
ok('B03 reconfigurar é idempotente', (await q(`select private.inventario_configurar_storage_documentos() r`)).rows[0].r === 'CONFIGURADO');

// ---- campanha finalizada
const SA = uid(); await q(`insert into public.setores(id,nome,sigla) values ($1,'Gerência de Tecnologia','GETEC')`, [SA]);
const L1 = uid(); await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,'SALA 1')`, [L1, SA]);
const tipo = (await q(`select id from public.tipos_patrimonio order by nome limit 1`)).rows[0].id;
const P = [uid(), uid()];
for (let i = 0; i < 2; i++) await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,descricao,localizacao_atual_id,status) values ($1,$2,$3,$4,$5,'n',$6,'DISPONIVEL')`, [P[i], tipo, SA, ADMIN, `D${i}`, L1]);
async function campanha(nome, politica) {
  const ab = await rpc(GESTOR, 'abrir_inventario', [nome, 2026, nome, 'd', SA, '2026-11-01', '2026-12-31', '2026-11-24', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', politica, JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: GESTOR, funcao: 'COORDENADOR' }])]);
  if (ab.err) throw ab.err; return j(ab).inventario_id;
}
async function finalizar(INV, usuario = GESTOR) {
  const sid = uid();
  await rpc(OPER, 'abrir_sessao_inventario', [sid, INV, 'dev', L1, 'GERAL', 'AUTOMATICO', null, null]);
  await rpc(OPER, 'enviar_leituras_inventario', [sid, JSON.stringify(['D0', 'D1'].map(t => ({ id: uid(), tombamento: t, metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1 })))]);
  await rpc(GESTOR, 'iniciar_consolidacao_inventario', [INV, null]);
  await rpc(OPER, 'encerrar_sessao_inventario', [sid, null, null]);
  const f = await rpc(usuario, 'finalizar_inventario', [INV, false, null, 'ressalva de teste']);
  if (f.err) throw f.err; return j(f).hash_resultado;
}
const INV = await campanha('Inv A', 'EXIGE_OUTRO_APROVADOR');
let r = await rpc(GESTOR, 'inventario_pode_registrar_documento', [INV]);
ok('P01 campanha ainda aberta: registro de documento recusado', r.err?.hint === 'RESULTADO_NAO_CONGELADO', r.err?.message);
const HASH = await finalizar(INV);

// ---- autorização do solicitante
for (const [n, sub, esperado] of [['ADMIN', ADMIN, true], ['GESTOR', GESTOR, true], ['OPERADOR', OPER, false], ['CONSULTA', CONS, false]]) {
  r = await rpc(sub, 'inventario_pode_registrar_documento', [INV]);
  ok(`P02 ${n} ${esperado ? 'pode' : 'NÃO pode'} registrar documento`, esperado ? (!r.err && j(r).hash_resultado === HASH && j(r).usuario_id === sub) : r.err?.code === '42501', r.err?.message);
}
r = await rpc(null, 'inventario_pode_registrar_documento', [INV], { role: 'anon' });
ok('P03 anon negado', !!r.err);
r = await rpc(GESTOR, 'inventario_pode_registrar_documento', [uid()]);
ok('P04 inventário inexistente', r.err?.code === 'P0002');

// ---- fluxo da Edge Function (simulado com service_role + objeto no Storage fixture)
const bytes = 'conteudo do relatorio v1'; const S1 = sha(bytes);
const caminho1 = `${INV}/RELATORIO_GERAL/${S1}.pdf`;
r = await rpc(GESTOR, 'registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho1, bytes.length, S1, HASH, 'edge']);
ok('E01 o aplicativo (authenticated) NÃO registra documento', r.err?.code === '42501');
r = await svc('registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho1, bytes.length, S1, HASH, 'edge']);
ok('E02 sem objeto no Storage: registro recusado (ARQUIVO_NAO_ENCONTRADO)', r.err?.hint === 'ARQUIVO_NAO_ENCONTRADO', r.err?.message);
await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,$2::jsonb)`, [caminho1, JSON.stringify({ size: bytes.length, mimetype: 'application/pdf' })]);
r = await svc('registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho1, bytes.length, S1, 'deadbeef'.repeat(8), 'edge']);
ok('E03 hash do resultado divergente: recusado', r.err?.hint === 'RESULTADO_HASH_DIVERGENTE');
r = await svc('registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho1, bytes.length, S1, HASH, 'edge']);
ok('E04 registro válido: revisão 1', !r.err && j(r).revisao === 1 && j(r).repetida === false, r.err?.message);
const DOC1 = j(r).documento_id;
r = await svc('registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho1, bytes.length, S1, HASH, 'edge']);
ok('E05 repetir o mesmo arquivo é idempotente (sem 2ª revisão)', !r.err && j(r).repetida === true && j(r).revisao === 1);
const outro = 'conteudo DIFERENTE';
r = await svc('registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho1, outro.length, sha(outro), HASH, 'edge']);
ok('E06 outro conteúdo no MESMO caminho: recusado (sem substituição silenciosa)', r.err?.code === '23505');
// aprovação sem integridade confirmada
r = await rpc(ADMIN, 'aprovar_inventario', [INV, DOC1, 'ok']);
ok('E07 SEM integridade confirmada: aprovação impossível', r.err?.hint === 'INTEGRIDADE_NAO_CONFIRMADA', r.err?.message);
// leitura de arquivo: ainda não confirmado
r = await call(CONS, `select name from storage.objects where name=$1`, [caminho1]);
ok('S01 arquivo NÃO confirmado: não visível ao cliente', r.res.length === 0);
r = await rpc(CONS, 'inventario_documento_caminho', [DOC1]);
ok('S02 caminho/download bloqueado até confirmar integridade', r.err?.hint === 'INTEGRIDADE_NAO_CONFIRMADA');
r = await svc('confirmar_integridade_documento_inventario', [DOC1, sha('adulterado')]);
ok('E08 hash recalculado DIFERENTE: não confirma', !r.err && j(r).confirmado === false);
r = await rpc(ADMIN, 'aprovar_inventario', [INV, DOC1, 'ok']);
ok('E09 após hash divergente, aprovação segue impossível', r.err?.hint === 'INTEGRIDADE_NAO_CONFIRMADA');
r = await svc('confirmar_integridade_documento_inventario', [DOC1, S1]);
ok('E10 hash recalculado igual: integridade confirmada', !r.err && j(r).confirmado === true);
r = await call(CONS, `select name from storage.objects where name=$1`, [caminho1]);
ok('S03 confirmado: CONSULTA (inventario.view) lê o arquivo', r.res.length === 1);
r = await call(SEMVIEW, `select name from storage.objects where name=$1`, [caminho1]);
ok('S04 sem inventario.view: não lê', r.res.length === 0);
r = await call(null, `select name from storage.objects where name=$1`, [caminho1], { role: 'anon' });
ok('S05 anon não lê', !r.err && r.res.length === 0 || !!r.err);
r = await call(GESTOR, `insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":1}'::jsonb)`, [`${INV}/x.pdf`]);
ok('S06 cliente NÃO envia arquivo ao bucket de documentos', !!r.err);
r = await call(ADMIN, `update storage.objects set name=name||'x' where name=$1`, [caminho1]);
const nomeInalterado = (await q(`select count(*) c from storage.objects where name=$1`, [caminho1])).rows[0].c;
ok('S07 cliente (nem ADMIN) altera objeto', +nomeInalterado === 1);
r = await call(ADMIN, `delete from storage.objects where name=$1`, [caminho1]);
ok('S08 cliente (nem ADMIN) apaga objeto', +(await q(`select count(*) c from storage.objects where name=$1`, [caminho1])).rows[0].c === 1);
r = await rpc(CONS, 'inventario_documento_caminho', [DOC1]);
ok('S09 caminho liberado após integridade (com hash e tamanho)', !r.err && j(r).path === caminho1 && j(r).sha256 === S1 && +j(r).tamanho_bytes === bytes.length);
r = await rpc(SEMVIEW, 'inventario_documento_caminho', [DOC1]);
ok('S10 caminho negado sem inventario.view', r.err?.code === '42501');

// ---- políticas de aprovação
r = await rpc(GESTOR, 'aprovar_inventario', [INV, DOC1, 'tentando']);
ok('A01 EXIGE_OUTRO_APROVADOR: quem finalizou NÃO aprova', !!r.err, r.err?.message);
r = await rpc(GESTOR2, 'aprovar_inventario', [INV, DOC1, 'conferido pelo independente']);
ok('A02 aprovador independente aprova (relatório real verificado)', !r.err && j(r).status === 'APROVADO', r.err?.message);
r = await rpc(OPER, 'aprovar_inventario', [INV, DOC1, null]);
ok('A03 OPERADOR não aprova', !!r.err);
let sd = await rpc(CONS, 'inventario_situacao_documental', [INV]);
ok('A04 situação: revisão 1 aprovada vigente, sem pendente', j(sd).versao_aprovada_vigente?.revisao === 1 && j(sd).ha_revisao_pendente === false, JSON.stringify(j(sd)));

// ---- revisão APÓS aprovado
const bytes2 = 'relatorio v2 revisado'; const S2 = sha(bytes2); const caminho2 = `${INV}/RELATORIO_GERAL/${S2}.pdf`;
await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,$2::jsonb)`, [caminho2, JSON.stringify({ size: bytes2.length })]);
r = await svc('registrar_documento_inventario', [INV, 'RELATORIO_GERAL', caminho2, bytes2.length, S2, HASH, 'edge']);
ok('V01 nova revisão registrada após aprovação (rev 2)', !r.err && j(r).revisao === 2, r.err?.message);
const DOC2 = j(r).documento_id;
await svc('confirmar_integridade_documento_inventario', [DOC2, S2]);
sd = await rpc(CONS, 'inventario_situacao_documental', [INV]);
ok('V02 DISTINGUE versão aprovada vigente (rev 1) de revisão pendente (rev 2)', j(sd).versao_aprovada_vigente.revisao === 1 && j(sd).ha_revisao_pendente === true && j(sd).revisao_pendente.revisao === 2, JSON.stringify(j(sd)));
let vs = await tbl(CONS, 'inventario_versoes_documentais', [INV, 'RELATORIO_GERAL']);
ok('V03 lista de versões preserva as duas revisões', vs.res.length === 2 && vs.res.find(v => v.revisao === 1).versao_aprovada_vigente === true && vs.res.find(v => v.revisao === 2).versao_aprovada_vigente === false);
r = await rpc(GESTOR2, 'devolver_inventario', [INV, DOC2, 'faltou detalhar divergências da sala 2']);
ok('V04 devolução da revisão 2 (com observação)', !r.err, r.err?.message);
r = await rpc(GESTOR, 'submeter_revisao_inventario', [INV]);
ok('V05 sem nova revisão registrada, não há o que submeter', !!r.err);

// ---- exceções ao bloqueio (auditoria)
r = await rpc(GESTOR, 'registrar_excecao_bloqueio', [INV, 'justificativa longa o bastante', 30]);
ok('X01 GESTOR NÃO registra exceção ao bloqueio', r.err?.code === '42501');
const INV2 = await campanha('Inv B', 'PERMITE_AUTOAPROVACAO');
await rpc(GESTOR, 'ativar_bloqueio_inventario', [INV2, 'GERENCIA', 'bloqueio durante a conferência']);
r = await rpc(ADMIN, 'registrar_excecao_bloqueio', [INV2, 'curta', 30]);
ok('X02 exceção exige justificativa ≥ 10 caracteres', !!r.err);
r = await rpc(ADMIN, 'registrar_excecao_bloqueio', [INV2, 'correção urgente autorizada pela chefia', 30]);
ok('X03 ADMIN registra exceção com justificativa', !r.err, r.err?.message);
r = await call(ADMIN, `select * from public.inventario_excecoes_bloqueio where inventario_id=$1`, [INV2]);
ok('X04 auditoria: ADMIN/gerência lê as exceções', r.res.length === 1 && r.res[0].admin_id === ADMIN);
r = await call(OPER, `select * from public.inventario_excecoes_bloqueio where inventario_id=$1`, [INV2]);
ok('X05 OPERADOR não vê as exceções', r.res.length === 0);
r = await call(ADMIN, `update public.inventario_excecoes_bloqueio set justificativa='alterada alterada' where inventario_id=$1`, [INV2]);
ok('X06 exceção é imutável (trigger)', !!r.err);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
