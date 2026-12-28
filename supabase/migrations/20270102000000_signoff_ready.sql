-- "Ready for you to sign off" on the members page: for each skill the
-- signed-in person may pass, the people it's for who've finished its
-- prerequisites and don't have it yet. The same rules as signoff_people
-- (onboarding ADR 0008): never themselves or their own child, active people
-- the item is for, and only skills they may pass.

-- [{ id, name, tree_name, people: [{ id, name }] }], most ready first, at
-- most 12 skills. Empty for someone who can't sign anything off.
create function public.signoff_ready()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  signer uuid := private.current_person_id();
begin
  if signer is null or not exists (select 1 from public.people p where p.id = signer and p.status = 'active') then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'tree_name', g.tree_name, 'people', g.people)
      order by g.n desc, g.sort_order, g.name)
    from (
      select i.id, i.name, i.tree_name, i.sort_order, count(*) as n,
        jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name) as people
      from public.skill_items i
      join public.people p on p.status = 'active' and p.id <> signer
        and private.member_roles(p.id) && i.roles
      where i.verify_method = 'signoff'
        and not exists (select 1 from public.skill_parts sp where sp.item_id = i.id)
        and private.may_pass(i, '', signer)
        and not exists (
          select 1 from public.skill_status s
          where s.person_id = p.id and s.item_id = i.id and s.status = 'complete'
        )
        and not exists (
          select 1 from unnest(i.requires) r (req)
          where not exists (
            select 1 from public.skill_status rs
            where rs.person_id = p.id and rs.item_id = r.req and rs.status = 'complete'
          )
        )
        and not exists (
          select 1 from public.memberships m
          where m.person_id = signer and m.kind = 'parent' and m.student_id = p.id
        )
      group by i.id, i.name, i.tree_name, i.sort_order
      order by count(*) desc, i.sort_order, i.name
      limit 12
    ) g
  ), '[]'::jsonb);
end
$$;

revoke execute on function public.signoff_ready() from public, anon;
grant execute on function public.signoff_ready() to authenticated;
