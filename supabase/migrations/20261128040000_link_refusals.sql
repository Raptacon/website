-- A second account that matches a linked person is refused (ADR 0003), and
-- the refusal is recorded so the onboarding sync can alert #admin-alerts: a
-- second account for someone already linked may be a takeover attempt.
--
-- link_my_account() returns {person_id, status} so the members page can tell
-- the three outcomes apart without an error, which would discard the record:
--   linked          person_id is the person;
--   not_on_roster   nothing on the roster matches;
--   already_linked  the matching person is linked to another account.

-- One row per refused account, never readable through the API.
create table public.link_refusals (
  auth_user_id uuid primary key references auth.users (id) on delete cascade,
  person_id uuid not null references public.people (id) on delete cascade,
  matched_kind text not null check (matched_kind in ('email', 'github')),
  matched_value text not null,
  -- The provider's permanent account ID (GitHub's numeric user ID).
  provider_account_id text,
  first_attempt_at timestamptz not null default now(),
  last_attempt_at timestamptz not null default now(),
  attempts integer not null default 1,
  -- When sync_roster reported the refusal; null until then.
  announced_at timestamptz
);
create index link_refusals_person_id on public.link_refusals (person_id);
alter table public.link_refusals enable row level security;
revoke all on public.link_refusals from anon, authenticated;

drop function public.link_my_account();
drop function private.link_account();

create function private.link_account()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  found uuid;
  via_kind text;
  via_value text;
  account_id text;
  linked integer;
begin
  if uid is null then
    raise exception 'not signed in';
  end if;

  select person_id into found from public.account_links where auth_user_id = uid;
  if found is not null then
    return jsonb_build_object('person_id', found, 'status', 'linked');
  end if;

  -- GitHub: the username in auth.identities, which comes from GitHub. Never
  -- user_metadata, which the user can edit through the API.
  select k.person_id, k.kind, k.value, i.provider_id into found, via_kind, via_value, account_id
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
    return jsonb_build_object('person_id', null, 'status', 'not_on_roster');
  end if;

  insert into public.account_links (auth_user_id, person_id, matched_kind, matched_value)
  values (uid, found, via_kind, via_value)
  on conflict (person_id) do nothing;
  get diagnostics linked = row_count;
  if linked > 0 then
    return jsonb_build_object('person_id', found, 'status', 'linked');
  end if;

  insert into public.link_refusals (auth_user_id, person_id, matched_kind, matched_value, provider_account_id)
  values (uid, found, via_kind, via_value, account_id)
  on conflict (auth_user_id) do update
    set person_id = excluded.person_id,
        matched_kind = excluded.matched_kind,
        matched_value = excluded.matched_value,
        last_attempt_at = now(),
        attempts = public.link_refusals.attempts + 1;
  return jsonb_build_object('person_id', null, 'status', 'already_linked');
end
$$;

revoke execute on function private.link_account() from public, anon;
grant execute on function private.link_account() to authenticated;

create function public.link_my_account()
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.link_account()
$$;

revoke execute on function public.link_my_account() from public, anon;
grant execute on function public.link_my_account() to authenticated;

-- Links and refusals not yet reported, as {new_links, refused_links}; each is
-- returned once and marked announced. Called by sync_roster.
create function private.take_link_reports()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_links jsonb;
  refused_links jsonb;
begin
  with reported as (
    update public.account_links l
    set announced_at = now()
    from public.people p
    where p.id = l.person_id and l.announced_at is null
    returning p.roster_key, l.matched_kind, l.matched_value, l.linked_at
  )
  select coalesce(jsonb_agg(
    jsonb_build_object('roster_key', roster_key, 'kind', matched_kind, 'value', matched_value)
    order by linked_at), '[]')
  into new_links
  from reported;

  with reported as (
    update public.link_refusals r
    set announced_at = now()
    from public.people p
    where p.id = r.person_id and r.announced_at is null
    returning p.roster_key, r.matched_kind, r.matched_value, r.provider_account_id,
      r.attempts, r.first_attempt_at
  )
  select coalesce(jsonb_agg(
    jsonb_build_object('roster_key', roster_key, 'kind', matched_kind, 'value', matched_value,
      'provider_account_id', provider_account_id, 'attempts', attempts)
    order by first_attempt_at), '[]')
  into refused_links
  from reported;

  return jsonb_build_object('new_links', new_links, 'refused_links', refused_links);
end
$$;

revoke execute on function private.take_link_reports() from public, anon, authenticated;

-- The roster sync, as in 20261128030000_one_account_per_person.sql, with the
-- link reports from private.take_link_reports() in its result.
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
