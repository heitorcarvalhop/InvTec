// Compara o esquema LOCAL (base + migrations) com o fingerprint LEITURA do Supabase atual (colado abaixo).
import pg from 'pg';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const prod = {
  localizacoes: 'ativo:bool:NO,atualizado_em:timestamptz:NO,criado_em:timestamptz:NO,id:uuid:NO,nome:text:NO,setor_id:uuid:NO,sigla:text:YES',
  movimentacoes: 'criado_em:timestamptz:NO,data_movimentacao:timestamptz:NO,destino_id:uuid:YES,id:uuid:NO,localizacao_destino_id:uuid:YES,localizacao_origem_id:uuid:YES,motivo:text:YES,numero_chamado:text:YES,numero_documento:text:YES,observacao:text:YES,origem_id:uuid:YES,patrimonio_id:uuid:NO,realizado_por:uuid:NO,responsavel_destino:text:YES,responsavel_origem:text:YES,tipo:movimentacao_tipo:NO',
  patrimonio_historico_posse: 'id:uuid:NO,numero_patrimonio_snapshot:text:YES,patrimonio_id:uuid:NO,posse_anterior_nome:text:YES,posse_nova_nome:text:YES,realizado_em:timestamptz:NO,realizado_por:uuid:NO,tipo_operacao:text:NO',
  patrimonios: 'atualizado_em:timestamptz:NO,criado_por:uuid:NO,data_aquisicao:date:YES,data_cadastro:timestamptz:NO,descricao:text:YES,id:uuid:NO,localizacao_atual_id:uuid:YES,marca:text:YES,modelo:text:YES,numero_patrimonio:text:YES,numero_serie:text:YES,observacao:text:YES,posse_atual_nome:text:YES,responsavel_atual:text:YES,setor_atual_id:uuid:NO,status:patrimonio_status:NO,tipo_id:uuid:NO,tombamento_observacao_solicitada:text:YES,tombamento_origem_solicitada:text:YES',
  permissions: 'criado_em:timestamptz:NO,descricao:text:NO,modulo:text:NO,permission_key:text:NO',
  profiles: 'access_status:profile_access_status:NO,approved_at:timestamptz:YES,approved_by:uuid:YES,ativo:bool:NO,atualizado_em:timestamptz:NO,blocked_reason:text:YES,cpf:text:YES,criado_em:timestamptz:NO,email:text:YES,id:uuid:NO,nome:text:NO,perfil:perfil_usuario:NO,rejected_reason:text:YES,rejection_count:int4:NO',
  role_permissions: 'perfil:perfil_usuario:NO,permission_key:text:NO',
  setores: 'ativo:bool:NO,criado_em:timestamptz:NO,descricao:text:YES,id:uuid:NO,nome:text:NO,sigla:text:YES',
  tipos_patrimonio: 'ativo:bool:NO,criado_em:timestamptz:NO,descricao:text:YES,id:uuid:NO,nome:text:NO',
  user_permissions: 'atualizado_em:timestamptz:NO,concedido_por:uuid:NO,criado_em:timestamptz:NO,granted:bool:NO,permission_key:text:NO,user_id:uuid:NO',
};
let dif = 0;
for (const [t, p] of Object.entries(prod)) {
  const r = (await c.query(`select string_agg(column_name||':'||udt_name||':'||is_nullable, ',' order by column_name) cols from information_schema.columns where table_schema='public' and table_name=$1`, [t])).rows[0].cols;
  if (r !== p) { dif++; const a = new Set(p.split(',')), b = new Set((r ?? '').split(','));
    console.log(`DIFERE ${t}: só_no_prod=[${[...a].filter(x => !b.has(x))}] só_no_local=[${[...b].filter(x => !a.has(x))}]`); }
}
const en = (await c.query(`select t.typname k, string_agg(e.enumlabel, ',' order by e.enumsortorder) v from pg_type t join pg_enum e on e.enumtypid=t.oid join pg_namespace n on n.oid=t.typnamespace where n.nspname='public' group by t.typname`)).rows;
const enProd = { movimentacao_tipo: 'ENTRADA,SAIDA,TRANSFERENCIA,EMPRESTIMO,DEVOLUCAO,MANUTENCAO,RETORNO_MANUTENCAO,BAIXA,AJUSTE_INVENTARIO,ALTERACAO_RESPONSAVEL', patrimonio_status: 'DISPONIVEL,EM_USO,EMPRESTADO,EM_MANUTENCAO,BAIXADO', perfil_usuario: 'ADMIN,GESTOR,OPERADOR,CONSULTA', profile_access_status: 'PENDING,ACTIVE,REJECTED,BLOCKED' };
for (const [k, v] of Object.entries(enProd)) { const l = en.find(e => e.k === k)?.v; if (l !== v) { dif++; console.log(`DIFERE enum ${k}: local=${l} prod=${v}`); } }
const tg = (await c.query(`select string_agg(tgname, ',' order by tgname) v from pg_trigger where tgrelid='public.patrimonios'::regclass and not tgisinternal and tgname not like '%inventario%'`)).rows[0].v;
const tgProd = 'trg_patrimonios_normalize,trg_patrimonios_protect_columns,trg_patrimonios_protect_posse,trg_patrimonios_set_updated_at,trg_patrimonios_track_numero_patrimonio_historico,trg_patrimonios_validar_tombamento_historico_insert,trg_patrimonios_validate_localizacao,trg_patrimonios_validate_tipo'.split(',').sort().join(',');
if (tg !== tgProd) { dif++; console.log('DIFERE triggers patrimonios\n local=' + tg + '\n prod =' + tgProd); }
const perm = (await c.query(`select string_agg(permission_key, ',' order by permission_key) v from public.permissions where permission_key not like 'inventario.%'`)).rows[0].v;
const permProd = 'localizacao.manage,localizacao.view,movimentacao.create,movimentacao.view,patrimonio.ajuste_direto,patrimonio.alterar_posse,patrimonio.compare_update,patrimonio.create,patrimonio.edit,patrimonio.import_historico,patrimonio.view,sei.manage,sei.view,setor.manage,setor.view,tipo_patrimonio.manage,tipo_patrimonio.view';
if (perm !== permProd) { dif++; console.log('DIFERE catálogo\n local=' + perm + '\n prod =' + permProd); }
console.log(dif === 0 ? 'ESQUEMA COMPATÍVEL nos pontos comparados (colunas, enums, triggers de patrimonios, catálogo de permissões)' : `${dif} diferença(s)`);
await c.end();
