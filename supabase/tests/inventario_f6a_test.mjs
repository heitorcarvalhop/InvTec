import pg from 'pg';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' }); await c.connect();
const q = (s,p)=>c.query(s,p);
const U=n=>`00000000-0000-0000-0000-0000000000${n}`; const A=U('a1'),G=U('b1'),O=U('d1'),C=U('c1');
for (const [id,pf] of [[A,'ADMIN'],[G,'GESTOR'],[O,'OPERADOR'],[C,'CONSULTA']]) { await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`,[id,id+'@t.test']); await q(`update public.profiles set nome=$3, perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`,[id,pf,'Nome '+pf]); }
const S='11111111-1111-1111-1111-111111111111'; await q(`insert into public.setores(id,nome) values ($1,'GETEC')`,[S]);
let pass=0,fail=0; const ok=(n,x)=>{x?pass++:fail++;console.log((x?'PASS ':'FAIL ')+n)};
async function call(sub,sql,p=[]){await q('begin');let res=null,err=null;try{await q('set local role authenticated');await q(`select set_config('request.jwt.claim.sub',$1,true)`,[sub]);try{res=(await q(sql,p)).rows}catch(e){err=e}if(!err)await q('reset role')}finally{await q(err?'rollback':'commit')}return{res,err}}
const tipo=(await q(`insert into public.tipos_patrimonio(nome) values ('X') returning id`)).rows[0].id;
await q(`insert into public.patrimonios(tipo_id,setor_atual_id,criado_por,numero_patrimonio) values ($1,$2,$3,'P1')`,[tipo,S,A]);
let r=await call(G,`select public.abrir_inventario('Inventario Teste',2026,'T1','d',$1,'2026-11-01','2026-12-31','2026-11-22','{DISPONIVEL}','OPCIONAIS','OPCIONAL','EXIGE_OUTRO_APROVADOR',$2) r`,[S,JSON.stringify([{user_id:O,funcao:'CONFERENTE'}])]);
const inv=r.res[0].r.inventario_id;
r=await call(G,`select * from public.inventario_candidatos_equipe()`); ok('GESTOR lista candidatos (4 usuários ativos)', !r.err && r.res.length===4);
r=await call(A,`select * from public.inventario_candidatos_equipe()`); ok('ADMIN lista candidatos', !r.err);
r=await call(O,`select * from public.inventario_candidatos_equipe()`); ok('OPERADOR negado', r.err?.code==='42501');
r=await call(C,`select * from public.inventario_candidatos_equipe()`); ok('CONSULTA negado', r.err?.code==='42501');
r=await call(C,`select * from public.inventario_listar_equipe($1)`,[inv]); ok('CONSULTA (view) vê equipe com nomes', !r.err && r.res.length===1 && r.res[0].nome==='Nome OPERADOR' && r.res[0].funcao==='CONFERENTE');
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2)`,[C,A]);
r=await call(C,`select * from public.inventario_listar_equipe($1)`,[inv]); ok('sem inventario.view negado', r.err?.code==='42501');
r=await call(null,`select * from public.inventario_candidatos_equipe()`); ok('sem sessão negado', !!r.err);
console.log(`${pass} PASS / ${fail} FAIL`); await c.end(); process.exit(fail?1:0);
