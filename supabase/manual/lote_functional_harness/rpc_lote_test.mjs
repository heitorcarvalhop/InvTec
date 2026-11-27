import pg from 'pg';
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN=U('a1'), GESTOR=U('b1'), ADMIN_SEM=U('a2'), CONSULTA=U('c1'), OPERADOR=U('d1'), ADMIN_INATIVO=U('a3');
const SA='11111111-1111-1111-1111-111111111111', SB='22222222-2222-2222-2222-222222222222';
const LA1='aaaaaaaa-0000-0000-0000-000000000001', LA2='aaaaaaaa-0000-0000-0000-000000000002', LAX='aaaaaaaa-0000-0000-0000-0000000000ff', LB1='bbbbbbbb-0000-0000-0000-000000000001';
const P = i => `eeeeeeee-0000-0000-0000-0000000000${String(i).padStart(2,'0')}`;
const ghost='99999999-9999-9999-9999-999999999999';
const c = new pg.Client({host:'localhost',port:54329,user:'postgres',password:'pw',database:'invtec_test'}); await c.connect();
const q = (s,p)=>c.query(s,p);
// ---------- fixtures (fora de qualquer teste) ----------
for (const [id,perfil,ativo] of [[ADMIN,'ADMIN',true],[GESTOR,'GESTOR',true],[ADMIN_SEM,'ADMIN',true],[CONSULTA,'CONSULTA',true],[OPERADOR,'OPERADOR',true],[ADMIN_INATIVO,'ADMIN',false]]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}') on conflict do nothing`,[id,`${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=$3::boolean, access_status=(case when $3::boolean then 'ACTIVE' else 'BLOCKED' end)::public.profile_access_status where id=$1`,[id,perfil,ativo]);
}
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'patrimonio.ajuste_direto',true,$3),($2,'patrimonio.ajuste_direto',false,$3),($4,'patrimonio.ajuste_direto',true,$3),($5,'patrimonio.ajuste_direto',true,$3) on conflict (user_id,permission_key) do update set granted=excluded.granted`,[GESTOR,ADMIN_SEM,ADMIN,CONSULTA,OPERADOR]);
await q(`insert into public.setores(id,nome) values ($1,'Gerencia A'),($2,'Gerencia B') on conflict do nothing`,[SA,SB]);
await q(`insert into public.localizacoes(id,setor_id,nome,ativo) values ($1,$3,'Sala A1',true),($2,$3,'Sala A2',true),($4,$3,'Sala A inativa',false),($5,$6,'Sala B1',true) on conflict do nothing`,[LA1,LA2,SA,LAX,LB1,SB]);
const tipo = (await q(`select id from public.tipos_patrimonio limit 1`)).rows[0]?.id ?? (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
// p1,p2 em A/A1 ; p3 em B/B1 ; p4 (fora do lote) em A/A1 ; p5 em A sem localizacao ; p6 em B/B1
const fx=[[1,SA,LA1],[2,SA,LA1],[3,SB,LB1],[4,SA,LA1],[5,SA,null],[6,SB,LB1]];
for (const [i,s,l] of fx) await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,localizacao_atual_id,criado_por,numero_patrimonio) values ($1,$2,$3,$4,$5,$6) on conflict do nothing`,[P(i),tipo,s,l,ADMIN,`T${i}`]);
const snap = async()=> (await q(`select id,setor_atual_id s,localizacao_atual_id l,atualizado_em v from public.patrimonios where id::text like 'eeeeeeee%' order by id`)).rows;
const itens = (...ids)=>JSON.stringify(ids.map(i=>({id:P(i)})));
let pass=0, fail=0; const res=[];
const ok=(n,cond,extra='')=>{ (cond?pass++:fail++); res.push(`${cond?'PASS':'FAIL'}  ${n}${extra?'  -> '+extra:''}`); };
async function run(name, sub, args, check, role='authenticated') {
  await q('begin');
  try {
    const before = await snap(); const nAud0=+(await q(`select count(*) from public.patrimonio_ajustes_diretos`)).rows[0].count; const nMov0=+(await q(`select count(*) from public.movimentacoes`)).rows[0].count;
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`,[sub??'']);
    let out=null, err=null; await q('savepoint s');
    try { out=(await q(`select public.ajustar_patrimonios_admin_lote($1::jsonb,$2,$3::uuid,$4,$5::uuid,$6) r`,args)).rows[0].r; } catch(e){ err=e; await q('rollback to savepoint s'); }
    await q('reset role');
    const after=await snap(); const nAud=+(await q(`select count(*) from public.patrimonio_ajustes_diretos`)).rows[0].count; const nMov=+(await q(`select count(*) from public.movimentacoes`)).rows[0].count;
    const audits=(await q(`select * from public.patrimonio_ajustes_diretos order by patrimonio_id`)).rows;
    await check({out,err,before,after,audits,dAud:nAud-nAud0,dMov:nMov-nMov0});
  } catch(e){ ok(name+' (erro de harness)',false,e.message); }
  finally { await q('rollback'); }
}
const by=(rows,i)=>rows.find(r=>r.id===P(i));
const unchanged=(b,a,...is)=>is.every(i=>JSON.stringify(by(b,i))===JSON.stringify(by(a,i)));
const allUnchanged=(b,a)=>JSON.stringify(b)===JSON.stringify(a);

await run('T01', ADMIN, [itens(1,2),true,SB,true,LB1,'obs'], ({out,err,before,after,dMov})=>{
  ok('T01a ADMIN autorizado executa sem erro',!err,err?.message); ok('T01b alterados=2 total=2',out?.alterados===2&&out?.total===2,JSON.stringify(out?.ids));
  ok('T01c p1,p2 foram para B/B1',[1,2].every(i=>by(after,i).s===SB&&by(after,i).l===LB1));
  ok('T01d NAO selecionados (p3,p4,p5,p6) intocados',unchanged(before,after,3,4,5,6));
  ok('T01e nenhuma movimentacao gerada',dMov===0);
});
await run('T02', ADMIN, [itens(1,2),true,SB,true,LB1,'obs auditoria'], ({audits,dAud})=>{
  ok('T02a auditoria individual: 2 linhas para 2 itens alterados',dAud===2,String(dAud));
  const a=audits.find(r=>r.patrimonio_id===P(1));
  ok('T02b auditoria p1: admin, anterior A/A1, novo B/B1',a&&a.realizado_por===ADMIN&&a.setor_anterior_id===SA&&a.localizacao_anterior_id===LA1&&a.setor_novo_id===SB&&a.localizacao_novo_id===LB1,JSON.stringify(a));
  ok('T02c observacao do lote registrada',a&&/Ajuste em lote \(2 patrimônios\).*obs auditoria/.test(a.observacao),a?.observacao);
});
await run('T03', ADMIN, [itens(1,3),true,SB,true,LB1,null], ({out,dAud,before,after})=>{
  ok('T03a item ja igual: alterados=1 ignorados_ja_iguais=1',out?.alterados===1&&out?.ignorados_ja_iguais===1,JSON.stringify(out));
  ok('T03b so 1 auditoria (item igual nao audita)',dAud===1,String(dAud)); ok('T03c p3 inalterado (inclusive atualizado_em)',unchanged(before,after,3));
});
await run('T04', GESTOR, [itens(1),true,SB,false,null,null], ({err,before,after,dAud})=>{
  ok('T04 GESTOR COM override concedido e BLOQUEADO (42501), nada alterado',err?.code==='42501'&&allUnchanged(before,after)&&dAud===0,err?.code+' '+err?.message);
});
await run('T05', CONSULTA, [itens(1),true,SB,false,null,null], ({err,before,after})=>ok('T05 CONSULTA com override concedido bloqueado',err?.code==='42501'&&allUnchanged(before,after),err?.code));
await run('T06', OPERADOR, [itens(1),true,SB,false,null,null], ({err,before,after})=>ok('T06 OPERADOR com override concedido bloqueado',err?.code==='42501'&&allUnchanged(before,after),err?.code));
await run('T07', ADMIN_SEM, [itens(1),true,SB,false,null,null], ({err,before,after})=>ok('T07 ADMIN com override REVOGADO bloqueado',err?.code==='42501'&&allUnchanged(before,after),err?.code));
await run('T08', ADMIN_INATIVO, [itens(1),true,SB,false,null,null], ({err,before,after})=>ok('T08 ADMIN inativo/bloqueado nao executa',err?.code==='42501'&&allUnchanged(before,after),err?.code));
await run('T09', null, [itens(1),true,SB,false,null,null], ({err,before,after})=>ok('T09 sem sessao (auth.uid nulo) bloqueado',err?.code==='42501'&&allUnchanged(before,after),err?.code));
await run('T10', null, [itens(1),true,SB,false,null,null], ({err})=>ok('T10 role anon sem EXECUTE (permission denied)',err?.code==='42501',err?.message),'anon');
await run('T11', ADMIN, [JSON.stringify([{id:P(1)},{id:ghost},{id:P(2)}]),true,SB,true,LB1,null], ({err,before,after,dAud})=>ok('T11 FALHA TRANSACIONAL: id inexistente no meio do lote -> nada alterado, 0 auditoria',err?.code==='P0002'&&allUnchanged(before,after)&&dAud===0,err?.code));
await run('T12', ADMIN, [itens(1,1),true,SB,false,null,null], ({err,before,after})=>ok('T12 ids duplicados rejeitados',err?.code==='P0001'&&/duplicados/.test(err.message)&&allUnchanged(before,after),err?.message));
await run('T13', ADMIN, [JSON.stringify(Array.from({length:501},(_,i)=>({id:`00000000-0000-4000-8000-${String(i).padStart(12,'0')}`}))),true,SB,false,null,null], ({err})=>ok('T13 lote de 501 rejeitado (limite 500)',err?.code==='P0001'&&/limite/.test(err.message),err?.message));
await run('T14', ADMIN, [JSON.stringify(Array.from({length:500},(_,i)=>({id:`00000000-0000-4000-8000-${String(i).padStart(12,'0')}`}))),true,SB,false,null,null], ({err})=>ok('T14 lote de exatamente 500 passa do limite (falha so por inexistente, P0002)',err?.code==='P0002',err?.code+' '+err?.message));
await run('T15', ADMIN, [itens(1,2),true,SB,true,LA1,null], ({err,before,after})=>ok('T15 localizacao de OUTRA gerencia com troca de setor rejeitada',err?.code==='P0001'&&allUnchanged(before,after),err?.message));
await run('T16', ADMIN, [itens(1,3),false,null,true,LA2,null], ({err,before,after})=>ok('T16 so localizacao: itens de gerencias diferentes rejeitado',err?.code==='P0001'&&allUnchanged(before,after),err?.message));
await run('T17', ADMIN, [itens(1,2),false,null,true,LA2,null], ({out,before,after})=>{
  ok('T17a so localizacao altera apenas a localizacao (setor intacto)',[1,2].every(i=>by(after,i).s===SA&&by(after,i).l===LA2)&&out?.alterados===2);
  ok('T17b demais intocados',unchanged(before,after,3,4,5,6));
});
await run('T18', ADMIN, [itens(1,2),false,null,true,null,null], ({out,after,audits})=>{
  ok('T18a localizacao NULL ("Nao informada"), setor mantido',[1,2].every(i=>by(after,i).l===null&&by(after,i).s===SA)&&out?.alterados===2);
  ok('T18b auditoria com localizacao_novo NULL e anterior A1',audits.filter(a=>a.localizacao_novo_id===null&&a.localizacao_anterior_id===LA1).length===2);
  ok('T18c p4 (fora do lote) manteve A1',by(after,4).l===LA1);
});
await run('T19', ADMIN, [itens(1),true,SB,false,null,null], ({after,err})=>ok('T19 so gerencia: localizacao de outra gerencia e limpa (consistencia)',!err&&by(after,1).s===SB&&by(after,1).l===null,err?.message));
await run('T20', ADMIN, [itens(5),true,SB,false,null,null], ({after,err})=>ok('T20 so gerencia: item sem localizacao fica consistente',!err&&by(after,5).s===SB&&by(after,5).l===null,err?.message));
await run('T21', ADMIN, [itens(1),false,null,true,LAX,null], ({err,before,after})=>ok('T21 localizacao inativa rejeitada',err?.code==='P0001'&&/inativa/.test(err.message)&&allUnchanged(before,after),err?.message));
await run('T22', ADMIN, [itens(1),true,ghost,false,null,null], ({err,before,after})=>ok('T22 setor destino inexistente rejeitado',err?.code==='P0001'&&allUnchanged(before,after),err?.message));
await run('T23', ADMIN, [itens(1),false,null,false,null,null], ({err})=>ok('T23 nenhum campo a alterar rejeitado',err?.code==='P0001',err?.message));
await run('T24', ADMIN, [JSON.stringify([{id:P(1),atualizado_em:'2000-01-01T00:00:00Z'},{id:P(2)}]),true,SB,true,LB1,null], ({err,before,after,dAud})=>ok('T24 CONCORRENCIA: versao esperada divergente recusa o lote inteiro',err?.code==='P0001'&&/outra operação/.test(err.message)&&allUnchanged(before,after)&&dAud===0,err?.message));
{ const v=(await q("select atualizado_em::text v from public.patrimonios where id=$1",[P(1)])).rows[0].v;
  await run('T25', ADMIN, [JSON.stringify([{id:P(1),atualizado_em:v},{id:P(2)}]),true,SB,true,LB1,null], ({out,err})=>ok('T25 versao esperada CORRETA e aceita',!err&&out?.alterados===2,err?.message)); }
await run('T26', ADMIN, [itens(3),true,SA,false,null,null], ({after,err})=>ok('T26 p3 B/B1 -> A: localizacao B1 nao pertence a A, fica NULL',!err&&by(after,3).s===SA&&by(after,3).l===null,err?.message));
{ // T27: demais colunas identicas
  await q('begin');
  const cols=(await q(`select column_name from information_schema.columns where table_schema='public' and table_name='patrimonios' and column_name not in ('setor_atual_id','localizacao_atual_id','atualizado_em')`)).rows.map(r=>`"${r.column_name}"`).join(',');
  const b=(await q(`select ${cols} from public.patrimonios where id=$1`,[P(1)])).rows[0];
  await q(`set local role authenticated`); await q(`select set_config('request.jwt.claim.sub',$1,true)`,[ADMIN]);
  let e27=null; try { await q(`select public.ajustar_patrimonios_admin_lote($1::jsonb,true,$2,true,$3,null)`,[itens(1),SB,LB1]); } catch(e){ e27=e; }
  await q('reset role'); const a=e27?null:(await q(`select ${cols} from public.patrimonios where id=$1`,[P(1)])).rows[0];
  ok('T27 demais colunas do patrimonio identicas apos o ajuste',!e27&&JSON.stringify(a)===JSON.stringify(b),e27?.message); await q('rollback'); }
await run('T28', ADMIN, [itens(3,6),true,SB,true,LB1,null], ({out,dAud})=>ok('T28 idempotencia: mesmo destino -> alterados=0 ignorados=2 sem auditoria',out?.alterados===0&&out?.ignorados_ja_iguais===2&&dAud===0,JSON.stringify(out)));
await run('T29', ADMIN, [itens(1,2,4),true,SB,true,LB1,null], ({out,before,after})=>ok('T29 apos um lote, outro lote independente funciona (selecao 3 de 6; p5,p3,p6 intocados)',out?.alterados===3&&unchanged(before,after,3,5,6)));
console.log(res.join('\n')); console.log(`\nRESULTADO: ${pass} passaram, ${fail} falharam`);
await c.end(); process.exit(fail?1:0);
