-- Each skill's home tree id on the sign-off page and "Ready for you to sign
-- off", so they link to the skill's details in the skill tree
-- (skills.raptacon.com/<tree id>_student.html#<skill id>).

-- As in 20270104000000_ready_context.sql, with tree_id.
create or replace function public.my_signoff_skills()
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
    return jsonb_build_object('enabled', false, 'can_override', false, 'skills', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'enabled', has_function_privilege(
      'authenticated', 'public.record_signoffs(text, uuid[], text, text, text, text, text, text)', 'execute'),
    'can_override', private.can_verify('{"role": "lead-mentor"}', signer),
    'skills', coalesce((
      select jsonb_agg(s order by s.sort_order, s.name)
      from (
        select i.id, i.name, i.tree_id, i.tree_name, i.description, i.safety, i.sort_order,
          case when exists (select 1 from public.skill_parts sp where sp.item_id = i.id)
            then exists (
              select 1 from public.skill_parts sp
              where sp.item_id = i.id and private.may_pass(i, sp.id, signer))
            else private.may_pass(i, '', signer)
          end as can_pass,
          private.may_revoke(i, signer) as can_revoke,
          coalesce((
            select jsonb_agg(jsonb_build_object('id', sp.id, 'name', sp.name,
              'can_pass', private.may_pass(i, sp.id, signer)) order by sp.sort_order)
            from public.skill_parts sp where sp.item_id = i.id
          ), '[]'::jsonb) as parts
        from public.skill_items i
        where i.verify_method = 'signoff'
      ) s
      where s.can_pass or s.can_revoke
    ), '[]'::jsonb)
  );
end
$$;

-- As in 20270104000000_ready_context.sql, with tree_id.
create or replace function public.signoff_ready()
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
    select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'tree_id', g.tree_id, 'tree_name', g.tree_name,
        'description', g.description, 'open_to_all', g.open_to_all, 'people', g.people)
      order by g.open_to_all, g.n desc, g.sort_order, g.name)
    from (
      select i.id, i.name, i.tree_id, i.tree_name, i.description, i.sort_order, o.open_to_all, count(*) as n,
        jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name) as people
      from public.skill_items i
      cross join lateral (
        select jsonb_array_length(private.prerequisites(i, null) -> 'missing') = 0 as open_to_all
      ) o
      join public.people p on p.status = 'active' and p.id <> signer
        and private.member_roles(p.id) && i.roles
      where i.verify_method = 'signoff'
        and not exists (select 1 from public.skill_parts sp where sp.item_id = i.id)
        and private.may_pass(i, '', signer)
        and not exists (
          select 1 from public.skill_status s
          where s.person_id = p.id and s.item_id = i.id and s.status = 'complete'
        )
        and jsonb_array_length(private.prerequisites(i, p.id) -> 'missing') = 0
        and not exists (
          select 1 from public.memberships m
          where m.person_id = signer and m.kind = 'parent' and m.student_id = p.id
        )
      group by i.id, i.name, i.tree_id, i.tree_name, i.description, i.sort_order, o.open_to_all
      order by o.open_to_all, count(*) desc, i.sort_order, i.name
      limit 12
    ) g
  ), '[]'::jsonb);
end
$$;
