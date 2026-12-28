-- "How the portal sees you" on the members page: the signed-in person's own
-- view of their sign-in, roster rows, memberships, roles and notices, so a
-- member can see (and show a lead mentor) why the page looks the way it does.

-- Which roster tabs a person has a row on (Students_Active, Parents_Active,
-- MentorsVolunteers_Active), from the roster sync.
alter table public.people add column roster_tabs text[] not null default '{}';

-- As in 20261228000000_person_onboarding_flags.sql, also storing each
-- person's roster tabs (payload.people[]: also {roster_tabs}; other values
-- are dropped).
create or replace function public.sync_roster(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  ambiguous jsonb;
  result jsonb;
begin
  if jsonb_typeof(payload -> 'people') is distinct from 'array'
    or jsonb_array_length(payload -> 'people') = 0 then
    raise exception 'no people sent';
  end if;

  -- People: add or update everyone sent; anyone not sent becomes inactive.
  insert into public.people (roster_key, display_name, status, mentor_ypp_pending, parent_unlinked,
    roster_tabs, synced_at)
  select p.roster_key, p.display_name, coalesce(p.status, 'active'), coalesce(p.mentor_ypp_pending, false),
    coalesce(p.parent_unlinked, false),
    array(select t from unnest(coalesce(p.roster_tabs, '{}')) t
      where t in ('Students_Active', 'Parents_Active', 'MentorsVolunteers_Active')), now()
  from jsonb_to_recordset(payload -> 'people')
    as p (roster_key text, display_name text, status text, mentor_ypp_pending boolean, parent_unlinked boolean,
      roster_tabs text[])
  on conflict (roster_key) do update
    set display_name = excluded.display_name, status = excluded.status,
      mentor_ypp_pending = excluded.mentor_ypp_pending, parent_unlinked = excluded.parent_unlinked,
      roster_tabs = excluded.roster_tabs, synced_at = excluded.synced_at;

  update public.people
  set status = 'inactive', mentor_ypp_pending = false, parent_unlinked = false, roster_tabs = '{}', synced_at = now()
  where status <> 'inactive'
    and roster_key not in (
      select p ->> 'roster_key' from jsonb_array_elements(payload -> 'people') p
    );

  -- Roles: add or update. Roles no longer sent stay, with no holders.
  insert into public.roles (id, name, category, role, tree)
  select r.id, r.name, r.category, coalesce(r.role, split_part(r.id, ':', 1)),
    coalesce(r.tree, split_part(r.id, ':', 2))
  from jsonb_to_recordset(coalesce(payload -> 'roles', '[]'))
    as r (id text, name text, category text, role text, tree text)
  on conflict (id) do update
    set name = excluded.name, category = excluded.category, role = excluded.role, tree = excluded.tree;

  -- Memberships, role holders and sign-in keys: replaced as a whole.
  delete from public.memberships where true;
  insert into public.memberships (person_id, kind, student_id)
  select distinct person.id, m.kind::public.membership_kind, student.id
  from jsonb_to_recordset(coalesce(payload -> 'memberships', '[]'))
    as m (roster_key text, kind text, student_roster_key text)
  join public.people person on person.roster_key = m.roster_key
  left join public.people student on student.roster_key = m.student_roster_key;

  delete from public.role_holders where true;
  insert into public.role_holders (person_id, role_id)
  select distinct person.id, h.role_id
  from jsonb_to_recordset(coalesce(payload -> 'role_holders', '[]')) as h (roster_key text, role_id text)
  join public.people person on person.roster_key = h.roster_key;

  with sent as (
    select distinct k.kind, lower(trim(k.value)) as value, k.roster_key
    from jsonb_to_recordset(coalesce(payload -> 'sign_in_keys', '[]')) as k (kind text, value text, roster_key text)
    where trim(coalesce(k.value, '')) <> ''
  ),
  dupes as (
    select kind, value from sent group by kind, value having count(distinct roster_key) > 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'value', value)), '[]')
  into ambiguous
  from dupes;

  delete from public.sign_in_keys where true;
  insert into public.sign_in_keys (kind, value, person_id)
  select s.kind, s.value, person.id
  from (
    select distinct k.kind, lower(trim(k.value)) as value, k.roster_key
    from jsonb_to_recordset(coalesce(payload -> 'sign_in_keys', '[]')) as k (kind text, value text, roster_key text)
    where trim(coalesce(k.value, '')) <> ''
  ) s
  join public.people person on person.roster_key = s.roster_key
  where not exists (
    select 1 from jsonb_to_recordset(ambiguous) as a (kind text, value text)
    where a.kind = s.kind and a.value = s.value
  );

  select jsonb_build_object(
    'people_active', (select count(*) from public.people where status = 'active'),
    'people_inactive', (select count(*) from public.people where status = 'inactive'),
    'memberships', (select count(*) from public.memberships),
    'role_holders', (select count(*) from public.role_holders),
    'sign_in_keys', (select count(*) from public.sign_in_keys),
    'ambiguous_sign_in_keys', ambiguous
  ) || private.take_link_reports()
  into result;
  return result;
end
$$;

-- The signed-in person's own view, or null when they aren't linked:
-- { name, provider, matched_kind, matched_value (an email shown as a…@domain),
--   roster_tabs, memberships: [{ kind, student }], roles: [names],
--   mentor_ypp_pending, parent_unlinked, synced_at }
create function public.my_portal_view()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'name', p.display_name,
    'provider', coalesce(auth.jwt() -> 'app_metadata' ->> 'provider', ''),
    'matched_kind', coalesce(a.matched_kind, ''),
    'matched_value', case
      when a.matched_kind = 'email' and position('@' in a.matched_value) > 1
        then left(a.matched_value, 1) || '…' || substr(a.matched_value, position('@' in a.matched_value))
      else coalesce(a.matched_value, '') end,
    'roster_tabs', to_jsonb(p.roster_tabs),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object('kind', m.kind, 'student', s.display_name) order by m.kind, s.display_name)
      from public.memberships m left join public.people s on s.id = m.student_id
      where m.person_id = p.id
    ), '[]'::jsonb),
    'roles', coalesce((
      select jsonb_agg(r.name order by r.name)
      from public.role_holders rh join public.roles r on r.id = rh.role_id
      where rh.person_id = p.id
    ), '[]'::jsonb),
    'mentor_ypp_pending', p.mentor_ypp_pending,
    'parent_unlinked', p.parent_unlinked,
    'synced_at', p.synced_at
  )
  from public.people p
  left join public.account_links a on a.person_id = p.id and a.auth_user_id = auth.uid()
  where p.id = private.current_person_id()
$$;

revoke execute on function public.my_portal_view() from public, anon;
grant execute on function public.my_portal_view() to authenticated;
