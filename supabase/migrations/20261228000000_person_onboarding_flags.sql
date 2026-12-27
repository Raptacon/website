-- Two things the roster knows about a person that their memberships can't
-- show, so the members page can tell them what to do. People read their own
-- flags, as they read their own row.
--   mentor_ypp_pending  listed as a mentor, but a mentor (a mentor membership)
--                       only once a lead mentor has marked their FIRST YPP as
--                       meeting requirements (onboarding ADR 0008)
--   parent_unlinked     signed up as a parent, but no student's sign-up names
--                       their email, so they have no parent membership
alter table public.people
  add column mentor_ypp_pending boolean not null default false,
  add column parent_unlinked boolean not null default false;

-- Conditions (the skill tree's `conditions`, like ccsd-volunteer: registered
-- as a school district volunteer) are Roles-tab rows too. Holding one makes
-- the items conditioned on it ({role, when: ccsd-volunteer}) apply, so the
-- sync sends them as roles in their own category.
alter table public.roles drop constraint roles_category_check;
alter table public.roles add constraint roles_category_check
  check (category in ('board', 'lead', 'committee', 'subteam-mentor', 'condition'));

-- A person's member roles as the catalog names them, as in
-- 20261227000000_skill_signoffs.sql, plus the conditions they hold.
create or replace function private.member_roles(person uuid)
returns text[]
language sql
stable
set search_path = ''
as $$
  select coalesce(array_agg(distinct kind), '{}')
  from (
    select m.kind::text as kind from public.memberships m where m.person_id = person
    union
    select 'board' from public.role_holders h join public.roles r on r.id = h.role_id
    where h.person_id = person and r.category = 'board'
    union
    select r.role from public.role_holders h join public.roles r on r.id = h.role_id
    where h.person_id = person and r.category = 'condition'
  ) k
$$;
revoke execute on function private.member_roles(uuid) from public, anon, authenticated;

-- The roster sync, as in 20261224000000_signoff_rules.sql, also storing each
-- person's mentor_ypp_pending and parent_unlinked (payload.people[]: also
-- {mentor_ypp_pending, parent_unlinked}).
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
  insert into public.people (roster_key, display_name, status, mentor_ypp_pending, parent_unlinked, synced_at)
  select p.roster_key, p.display_name, coalesce(p.status, 'active'), coalesce(p.mentor_ypp_pending, false),
    coalesce(p.parent_unlinked, false), now()
  from jsonb_to_recordset(payload -> 'people')
    as p (roster_key text, display_name text, status text, mentor_ypp_pending boolean, parent_unlinked boolean)
  on conflict (roster_key) do update
    set display_name = excluded.display_name, status = excluded.status,
      mentor_ypp_pending = excluded.mentor_ypp_pending, parent_unlinked = excluded.parent_unlinked,
      synced_at = excluded.synced_at;

  update public.people
  set status = 'inactive', mentor_ypp_pending = false, parent_unlinked = false, synced_at = now()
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
