-- Which roles a sign-off rule may name (sign-off security review, ADR 0008).
-- The skill-tree catalog decides who may sign off what, so a catalog change
-- naming a broad member role ({"role": "student"}) would make everyone with
-- it a signer. A rule may name only the member roles mentor and board, or a
-- position held through the Roles tab (subteam lead, captain, lead mentor,
-- board offices); conditions (ccsd-volunteer) aren't sign-off roles either.

-- As in 20261227000000_skill_signoffs.sql, with those limits.
create or replace function private.can_verify(rule jsonb, person uuid)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  sub jsonb;
  want_tree text;
begin
  if rule is null or jsonb_typeof(rule) <> 'object' then
    return false;
  end if;

  if rule ? 'any_of' or rule ? 'all_of' then
    if (select count(*) from jsonb_object_keys(rule)) <> 1 then
      return false;
    end if;
    if jsonb_typeof(coalesce(rule -> 'any_of', rule -> 'all_of')) <> 'array'
      or jsonb_array_length(coalesce(rule -> 'any_of', rule -> 'all_of')) = 0 then
      return false;
    end if;
    for sub in select value from jsonb_array_elements(coalesce(rule -> 'any_of', rule -> 'all_of')) loop
      if rule ? 'any_of' and private.can_verify(sub, person) then
        return true;
      end if;
      if rule ? 'all_of' and not private.can_verify(sub, person) then
        return false;
      end if;
    end loop;
    return rule ? 'all_of';
  end if;

  if not rule ? 'role'
    or jsonb_typeof(rule -> 'role') <> 'string'
    or exists (select 1 from jsonb_object_keys(rule) k where k not in ('role', 'tree'))
    or (rule ? 'tree' and jsonb_typeof(rule -> 'tree') <> 'string') then
    return false;
  end if;
  want_tree := coalesce(rule ->> 'tree', '');

  -- Member roles: only mentor (a mentor membership, so FIRST YPP is done)
  -- and board (holding a board office).
  if want_tree = '' and (
    (rule ->> 'role' = 'mentor' and exists (
      select 1 from public.memberships m
      where m.person_id = person and m.kind = 'mentor'
    ))
    or (rule ->> 'role' = 'board' and exists (
      select 1 from public.role_holders h join public.roles r on r.id = h.role_id
      where h.person_id = person and r.category = 'board'
    ))
  ) then
    return true;
  end if;

  -- Positions from the Roles tab, never conditions.
  return exists (
    select 1 from public.role_holders h join public.roles r on r.id = h.role_id
    where h.person_id = person and r.category <> 'condition'
      and r.role = rule ->> 'role' and (want_tree = '' or r.tree = want_tree)
  );
end
$$;

revoke execute on function private.can_verify(jsonb, uuid) from public, anon, authenticated;
