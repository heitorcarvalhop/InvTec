-- InvTec — Módulo de Inventário, FASE 6A (apoio à interface): leitura de equipe.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Aditiva.
--
-- MOTIVO: `profiles` só é legível pelo próprio usuário e por ADMIN. O Flutter
-- precisa (a) mostrar o NOME dos integrantes da campanha a quem tem
-- `inventario.view` e (b) oferecer candidatos à equipe a ADMIN/GESTOR (que
-- abrem campanha), mas GESTOR não lê `profiles`. Em vez de abrir `profiles`,
-- duas RPCs SECURITY DEFINER devolvem apenas id, nome e perfil.

create or replace function public.inventario_listar_equipe(p_inventario_id uuid)
returns table (
  id uuid, user_id uuid, nome text, perfil public.perfil_usuario, funcao text,
  ativo boolean, adicionado_em timestamptz, removido_em timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  return query
  select e.id, e.user_id, pr.nome, pr.perfil, e.funcao, e.ativo, e.adicionado_em, e.removido_em
    from public.inventario_equipe e
    join public.profiles pr on pr.id = e.user_id
   where e.inventario_id = p_inventario_id
   order by e.ativo desc, e.funcao, pr.nome;
end;
$$;

create or replace function public.inventario_candidatos_equipe()
returns table (user_id uuid, nome text, perfil public.perfil_usuario)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para configurar equipe de inventário' using errcode = '42501';
  end if;
  return query
  select pr.id, pr.nome, pr.perfil from public.profiles pr
   where pr.ativo is true and pr.access_status = 'ACTIVE'
   order by pr.nome;
end;
$$;

revoke all on function public.inventario_listar_equipe(uuid) from public, anon;
grant execute on function public.inventario_listar_equipe(uuid) to authenticated;
revoke all on function public.inventario_candidatos_equipe() from public, anon;
grant execute on function public.inventario_candidatos_equipe() to authenticated;
