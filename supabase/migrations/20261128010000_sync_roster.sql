-- The onboarding system's sync: one call per syncAll replaces the read copy of
-- the roster, in a single transaction (all of it applies, or none of it).
--
-- Only the service role (the secret key, held in Apps Script properties) can
-- call it. roster_key values are HMACs of the roster's keys (School ID for
-- students, email for adults), so no ID or email is recoverable from them.
--
-- payload:
--   people:       [{roster_key, display_name, status}]
--   memberships:  [{roster_key, kind, student_roster_key}]  (student_roster_key for parents)
--   roles:        [{id, name, category}]
--   role_holders: [{roster_key, role_id}]
--   sign_in_keys: [{kind, value, roster_key}]
--
-- People missing from the payload become inactive, not deleted, so their
-- account links survive. A sign-in value given for two different people is
-- ambiguous and left out; the result lists those values so the sync can report
-- them.
create function public.sync_roster(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  ambiguous jsonb;
  result jsonb;
begin
  -- People: add or update everyone sent; anyone not sent becomes inactive.
  insert into public.people (roster_key, display_name, status, synced_at)
  select p.roster_key, p.display_name, coalesce(p.status, 'active'), now()
  from jsonb_to_recordset(payload -> 'people') as p (roster_key text, display_name text, status text)
  on conflict (roster_key) do update
    set display_name = excluded.display_name, status = excluded.status, synced_at = excluded.synced_at;

  update public.people
  set status = 'inactive', synced_at = now()
  where status <> 'inactive'
    and roster_key not in (
      select p ->> 'roster_key' from jsonb_array_elements(payload -> 'people') p
    );

  -- Roles: add or update. Roles no longer sent stay, with no holders.
  insert into public.roles (id, name, category)
  select r.id, r.name, r.category
  from jsonb_to_recordset(coalesce(payload -> 'roles', '[]')) as r (id text, name text, category text)
  on conflict (id) do update set name = excluded.name, category = excluded.category;

  -- Memberships, role holders and sign-in keys: replaced as a whole.
  delete from public.memberships where true;
  insert into public.memberships (person_id, kind, student_id)
  select distinct person.id, m.kind::public.membership_kind, student.id
  from jsonb_to_recordset(payload -> 'memberships')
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
    from jsonb_to_recordset(payload -> 'sign_in_keys') as k (kind text, value text, roster_key text)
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
    from jsonb_to_recordset(payload -> 'sign_in_keys') as k (kind text, value text, roster_key text)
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
  ) into result;
  return result;
end
$$;

revoke execute on function public.sync_roster(jsonb) from public, anon, authenticated;
grant execute on function public.sync_roster(jsonb) to service_role;
