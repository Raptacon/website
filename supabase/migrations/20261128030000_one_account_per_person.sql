-- Who the portal trusts (ADR 0003 in Raptacon/raptacon-onboarding-system):
--   - one sign-in account per person; a second account matching the same
--     person isn't linked;
--   - every new link is reported once, so the onboarding sync can announce it
--     in #roster-review;
--   - the sync refuses a payload with no people instead of marking everyone
--     inactive.
--
-- A link is to a Supabase account, and the account belongs to the sign-in
-- provider's permanent account ID (auth.identities.provider_id: GitHub's
-- numeric user ID). A GitHub username freed and registered by someone else
-- signs in as a different account, which can't take over a linked person.
-- More providers (Discord, Google) are added to the same account.

-- Keep each person's first link.
delete from public.account_links a
using public.account_links b
where a.person_id = b.person_id
  and (a.linked_at, a.auth_user_id) > (b.linked_at, b.auth_user_id);

drop index public.account_links_person_id;
alter table public.account_links
  add constraint account_links_one_account_per_person unique (person_id),
  -- How the link was made: the sign-in key kind and value that matched.
  add column matched_kind text check (matched_kind in ('email', 'github')),
  add column matched_value text,
  -- When sync_roster reported the link; null until then.
  add column announced_at timestamptz;

comment on table public.account_links is
  'A sign-in account linked to its person: one account per person. Removing a link is a lead-mentor action.';

-- Links the signed-in account to its person. Raises 'already linked' when the
-- matching person is linked to another account.
create or replace function private.link_account()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  found uuid;
  via_kind text;
  via_value text;
begin
  if uid is null then
    raise exception 'not signed in';
  end if;

  select person_id into found from public.account_links where auth_user_id = uid;
  if found is not null then
    return found;
  end if;

  -- GitHub: the username in auth.identities, which comes from GitHub. Never
  -- user_metadata, which the user can edit through the API.
  select k.person_id, k.kind, k.value into found, via_kind, via_value
  from auth.identities i
  join public.sign_in_keys k
    on k.kind = 'github' and k.value = lower(i.identity_data ->> 'user_name')
  where i.user_id = uid and i.provider = 'github';

  -- Email: the account's email once it's confirmed.
  if found is null then
    select k.person_id, k.kind, k.value into found, via_kind, via_value
    from auth.users u
    join public.sign_in_keys k
      on k.kind = 'email' and k.value = lower(u.email)
    where u.id = uid and u.email_confirmed_at is not null;
  end if;

  if found is null then
    return null;
  end if;

  begin
    insert into public.account_links (auth_user_id, person_id, matched_kind, matched_value)
    values (uid, found, via_kind, via_value);
  exception when unique_violation then
    raise exception 'already linked'
      using hint = 'This person is linked to another account. A lead mentor can remove that link.';
  end;
  return found;
end
$$;

-- The roster sync, as in 20261128010000_sync_roster.sql, plus:
--   - raises 'no people sent' for a payload without people;
--   - returns new_links: links made since the last sync
--     ([{roster_key, kind, value}]), and marks them announced.
create or replace function public.sync_roster(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  ambiguous jsonb;
  new_links jsonb;
  result jsonb;
begin
  if jsonb_typeof(payload -> 'people') is distinct from 'array'
    or jsonb_array_length(payload -> 'people') = 0 then
    raise exception 'no people sent';
  end if;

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

  -- Links not yet reported: returned once, then marked announced.
  with reported as (
    update public.account_links l
    set announced_at = now()
    from public.people p
    where p.id = l.person_id and l.announced_at is null
    returning p.roster_key, l.matched_kind, l.matched_value, l.linked_at
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object('roster_key', roster_key, 'kind', matched_kind, 'value', matched_value)
      order by linked_at
    ),
    '[]'
  )
  into new_links
  from reported;

  select jsonb_build_object(
    'people_active', (select count(*) from public.people where status = 'active'),
    'people_inactive', (select count(*) from public.people where status = 'inactive'),
    'memberships', (select count(*) from public.memberships),
    'role_holders', (select count(*) from public.role_holders),
    'sign_in_keys', (select count(*) from public.sign_in_keys),
    'ambiguous_sign_in_keys', ambiguous,
    'new_links', new_links
  ) into result;
  return result;
end
$$;
