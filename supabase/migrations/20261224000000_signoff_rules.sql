-- What the portal's skill sign-off checks read (onboarding ADR 0008): each
-- item's verify method, rule and prerequisites, its parts and their rules,
-- each role's role and subteam, and the catalog's season and version. Nothing
-- here lets anyone sign anything off.

-- The catalog's verify block for each item. verify_by is the skill tree's
-- verify.by rule as sent ({role, tree}, any_of, all_of), or null.
alter table public.skill_items
  add column verify_method text not null default '',
  add column verify_by jsonb,
  add column requires text[] not null default '{}';

-- Items with parts are signed off one part at a time, each under its own rule.
create table public.skill_parts (
  item_id text not null references public.skill_items (id) on delete cascade,
  id text not null,
  name text not null,
  sort_order integer not null default 0,
  verify_by jsonb,
  primary key (item_id, id)
);

alter table public.skill_parts enable row level security;
create policy "signed-in users see the skill catalog's parts" on public.skill_parts
  for select to authenticated
  using (true);
revoke all on public.skill_parts from anon, authenticated;
grant select on public.skill_parts to authenticated;

-- The synced catalog's season and version (its skill-tree commit), recorded
-- with each sign-off. One row; not reachable through the API.
create table private.skill_catalog (
  only_row boolean primary key default true check (only_row),
  season text not null,
  version text not null default '',
  synced_at timestamptz not null default now()
);
revoke all on private.skill_catalog from public, anon, authenticated;

-- A role's Roles-tab role and subteam (the skill tree's tree id), so a rule
-- like {"role": "subteam-lead", "tree": "programming"} reads columns instead
-- of parsing ids. Rows synced before this column existed get theirs from the
-- id ("subteam-lead:programming"); each sync sets them from then on.
alter table public.roles
  add column role text not null default '',
  add column tree text not null default '';
update public.roles set role = split_part(id, ':', 1), tree = split_part(id, ':', 2);

-- The skills sync, as in 20261214000000_checkin_timestamp.sql, also storing
-- each item's verify method, rule, prerequisites and parts, and the catalog's
-- season and version.
--   payload.items[]: also {verify_method, verify_by, requires,
--                    part_rules: [{id, name, by}]}
--   payload.catalog: {season, version}
create or replace function public.sync_skills(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  sent_status integer;
  sent_hours integer;
begin
  -- A sync with no catalog would wipe everyone's progress; refuse it.
  if jsonb_array_length(coalesce(payload -> 'items', '[]')) = 0 then
    raise exception 'no skill items sent';
  end if;

  insert into public.skill_items (id, name, tree_id, tree_name, sort_order, baseline, roles,
    parts, kind, visibility, required, side_quest, verify_method, verify_by, requires)
  select i.id, i.name, coalesce(i.tree_id, ''), coalesce(i.tree_name, ''),
    coalesce(i.sort_order, 0), coalesce(i.baseline, false), coalesce(i.roles, '{}'),
    coalesce(i.parts, 0), coalesce(i.kind, 'check'), coalesce(i.visibility, 'public'),
    coalesce(i.required, true), coalesce(i.side_quest, false),
    coalesce(i.verify_method, ''), nullif(i.verify_by, 'null'::jsonb), coalesce(i.requires, '{}')
  from jsonb_to_recordset(payload -> 'items') as i (id text, name text, tree_id text,
    tree_name text, sort_order integer, baseline boolean, roles text[], parts integer,
    kind text, visibility text, required boolean, side_quest boolean,
    verify_method text, verify_by jsonb, requires text[])
  on conflict (id) do update set
    name = excluded.name, tree_id = excluded.tree_id, tree_name = excluded.tree_name,
    sort_order = excluded.sort_order, baseline = excluded.baseline, roles = excluded.roles,
    parts = excluded.parts, kind = excluded.kind, visibility = excluded.visibility,
    required = excluded.required, side_quest = excluded.side_quest,
    verify_method = excluded.verify_method, verify_by = excluded.verify_by,
    requires = excluded.requires;

  -- Items no longer in the catalog go, with any status and parts for them.
  delete from public.skill_items
  where id not in (select i ->> 'id' from jsonb_array_elements(payload -> 'items') i);

  delete from public.skill_parts where true;
  insert into public.skill_parts (item_id, id, name, sort_order, verify_by)
  select i ->> 'id', p.value ->> 'id', coalesce(p.value ->> 'name', p.value ->> 'id'),
    p.ordinality - 1, nullif(p.value -> 'by', 'null'::jsonb)
  from jsonb_array_elements(payload -> 'items') i
  cross join lateral jsonb_array_elements(coalesce(i -> 'part_rules', '[]')) with ordinality as p (value, ordinality)
  where coalesce(p.value ->> 'id', '') <> ''
  on conflict (item_id, id) do nothing;

  if coalesce(payload #>> '{catalog,season}', '') <> '' then
    insert into private.skill_catalog (only_row, season, version, synced_at)
    values (true, payload #>> '{catalog,season}', coalesce(payload #>> '{catalog,version}', ''), now())
    on conflict (only_row) do update
      set season = excluded.season, version = excluded.version, synced_at = excluded.synced_at;
  end if;

  delete from public.skill_status where true;
  insert into public.skill_status (person_id, item_id, status, completed_at, parts_done,
    parts_total, value, verified_by)
  select distinct on (person.id, s.item_id)
    person.id, s.item_id, s.status, s.completed_at, coalesce(s.parts_done, 0),
    coalesce(s.parts_total, 0), coalesce(s.value, ''), coalesce(s.verified_by, '')
  from jsonb_to_recordset(coalesce(payload -> 'status', '[]')) as s (roster_key text,
    item_id text, status text, completed_at timestamptz, parts_done integer,
    parts_total integer, value text, verified_by text)
  join public.people person on person.roster_key = s.roster_key
  join public.skill_items item on item.id = s.item_id
  order by person.id, s.item_id;
  get diagnostics sent_status = row_count;

  delete from public.person_hours where true;
  insert into public.person_hours (person_id, season_hours, all_time_hours, last_checkin)
  select distinct on (person.id)
    person.id, coalesce(h.season_hours, 0), coalesce(h.all_time_hours, 0), h.last_checkin
  from jsonb_to_recordset(coalesce(payload -> 'hours', '[]')) as h (roster_key text,
    season_hours numeric, all_time_hours numeric, last_checkin timestamptz)
  join public.people person on person.roster_key = h.roster_key
  order by person.id;
  get diagnostics sent_hours = row_count;

  return jsonb_build_object(
    'skill_items', (select count(*) from public.skill_items),
    'skill_parts', (select count(*) from public.skill_parts),
    'skill_status', sent_status,
    'skill_status_skipped', jsonb_array_length(coalesce(payload -> 'status', '[]')) - sent_status,
    'person_hours', sent_hours,
    'person_hours_skipped', jsonb_array_length(coalesce(payload -> 'hours', '[]')) - sent_hours
  );
end
$$;

revoke execute on function public.sync_skills(jsonb) from public, anon, authenticated;
grant execute on function public.sync_skills(jsonb) to service_role;

-- The roster sync, as in 20261128040000_link_refusals.sql, also storing each
-- role's role and subteam (payload.roles[]: also {role, tree}).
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
