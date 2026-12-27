-- What the sign-off screen reads (onboarding ADR 0008). Signed-in people,
-- including student subteam leads who can't otherwise see other students,
-- get only what they need to sign off: the skills they may pass or revoke,
-- and for one of those skills, who it's for. Both apply record_signoffs'
-- rules, so the screen offers nothing record_signoffs would refuse for that
-- reason.

-- Whether the signed-in person may pass (or "not yet") item, or one part of
-- it ('' for an item without parts).
create function private.may_pass(item public.skill_items, part text, signer uuid)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
begin
  if part <> '' then
    return private.can_verify(
      (select sp.verify_by from public.skill_parts sp where sp.item_id = item.id and sp.id = part),
      signer
    );
  end if;
  return private.can_verify(item.verify_by, signer);
end
$$;

-- Whether the signed-in person may revoke item: whoever may pass it (or a
-- part of it), the lead mentor, and for safety items any mentor or the safety
-- captain.
create function private.may_revoke(item public.skill_items, signer uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select private.can_verify(item.verify_by, signer)
    or exists (
      select 1 from public.skill_parts sp
      where sp.item_id = item.id and private.can_verify(sp.verify_by, signer)
    )
    or private.can_verify('{"role": "lead-mentor"}', signer)
    or (item.safety and (
      'mentor' = any (private.member_roles(signer))
      or private.can_verify('{"role": "safety-captain"}', signer)
    ))
$$;

revoke execute on function private.may_pass(public.skill_items, text, uuid) from public, anon, authenticated;
revoke execute on function private.may_revoke(public.skill_items, uuid) from public, anon, authenticated;

-- The skills the signed-in person may sign off, in catalog order:
-- { enabled, skills: [{ id, name, tree_name, safety, can_pass, can_revoke,
-- parts: [{ id, name, can_pass }] }] }. enabled is whether signed-in users
-- may call record_signoffs yet; the screen stays hidden until they can.
create function public.my_signoff_skills()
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
    return jsonb_build_object('enabled', false, 'skills', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'enabled', has_function_privilege(
      'authenticated', 'public.record_signoffs(text, uuid[], text, text, text, text, text)', 'execute'),
    'skills', coalesce((
      select jsonb_agg(s order by s.sort_order, s.name)
      from (
        select i.id, i.name, i.tree_name, i.safety, i.sort_order,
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

-- For one skill the signed-in person may sign off: everyone it's for, by
-- name: [{ id, name, status (complete | in_progress | todo), parts_done,
-- parts_total, missing: [prerequisite names], own_child }]. The signer isn't
-- listed. Refuses a skill they may neither pass nor revoke.
create function public.signoff_people(item_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  signer uuid := private.current_person_id();
  item public.skill_items;
begin
  if signer is null or not exists (select 1 from public.people p where p.id = signer and p.status = 'active') then
    raise exception 'signoff refused (signer): only active team members can sign off skills';
  end if;
  select * into item from public.skill_items i where i.id = signoff_people.item_id and i.verify_method = 'signoff';
  if not found then
    raise exception 'signoff refused (unknown-item): % is not a skill that is signed off', signoff_people.item_id;
  end if;
  if not (
    private.may_revoke(item, signer)
    or exists (select 1 from public.skill_parts sp where sp.item_id = item.id and private.may_pass(item, sp.id, signer))
    or private.may_pass(item, '', signer)
  ) then
    raise exception 'signoff refused (not-allowed): you can''t sign off %', item.name;
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id,
      'name', p.display_name,
      'status', coalesce(s.status, 'todo'),
      'parts_done', coalesce(s.parts_done, 0),
      'parts_total', coalesce(s.parts_total, 0),
      'missing', coalesce((
        select jsonb_agg(coalesce(ri.name, r.req) order by r.ord)
        from unnest(item.requires) with ordinality as r (req, ord)
        left join public.skill_items ri on ri.id = r.req
        where not exists (
          select 1 from public.skill_status rs
          where rs.person_id = p.id and rs.item_id = r.req and rs.status = 'complete'
        )
      ), '[]'::jsonb),
      'own_child', exists (
        select 1 from public.memberships m
        where m.person_id = signer and m.kind = 'parent' and m.student_id = p.id
      )
    ) order by p.display_name)
    from public.people p
    left join public.skill_status s on s.person_id = p.id and s.item_id = item.id
    where p.status = 'active'
      and p.id <> signer
      and private.member_roles(p.id) && item.roles
  ), '[]'::jsonb);
end
$$;

revoke execute on function public.my_signoff_skills() from public, anon;
revoke execute on function public.signoff_people(text) from public, anon;
grant execute on function public.my_signoff_skills() to authenticated;
grant execute on function public.signoff_people(text) to authenticated;
