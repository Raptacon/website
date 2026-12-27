-- Skill sign-offs recorded in the portal (onboarding ADR 0008). Signed-in
-- people sign off skills through record_signoffs(), which checks the
-- catalog's rules; the onboarding system copies new sign-offs to the roster's
-- SkillEvents (take_signoffs, confirm_signoffs). supabase/tests/signoff-cases.json
-- holds the cases both systems are tested against.

-- Safety items (the skill tree's `safety: true`) can also be revoked by any
-- mentor and the safety captain.
alter table public.skill_items add column safety boolean not null default false;

-- Every sign-off, pass, "not yet" and revoke, as recorded. Append-only:
-- nobody can change or delete a row through the API. item_id has no foreign
-- key, so a sign-off outlives its item leaving the catalog; item_name and
-- verifier_name keep what was shown at the time.
create table public.skill_signoffs (
  id uuid primary key default gen_random_uuid(),
  recorded_at timestamptz not null default clock_timestamp(),
  season text not null,
  catalog_version text not null default '',
  person_id uuid not null references public.people (id) on delete restrict,
  item_id text not null,
  item_name text not null,
  part text not null default '',
  action text not null check (action in ('complete', 'progress', 'revoke')),
  value text not null default '',
  note text not null default '',
  evidence_url text not null default '',
  verifier_id uuid not null references public.people (id) on delete restrict,
  verifier_name text not null,
  -- Set once the onboarding system has copied the row to SkillEvents.
  copied_at timestamptz
);
create index skill_signoffs_person_id on public.skill_signoffs (person_id);
create index skill_signoffs_verifier_id on public.skill_signoffs (verifier_id);
create index skill_signoffs_not_copied on public.skill_signoffs (recorded_at) where copied_at is null;

alter table public.skill_signoffs enable row level security;
-- Whoever can see the person (themselves, their parents, mentors), and the
-- person who signed it.
create policy "see sign-offs of people you can see, and your own" on public.skill_signoffs
  for select to authenticated
  using (private.can_see_person(person_id) or verifier_id = private.current_person_id());
revoke all on public.skill_signoffs from anon, authenticated;
grant select on public.skill_signoffs to authenticated;

-- Whether person meets a catalog verify.by rule:
--   {"role": r}             a member role (student, parent, mentor, volunteer,
--                           board) or a Roles-tab role they hold this season
--   {"role": r, "tree": t}  a Roles-tab role held for subteam t
--   {"any_of": [rules]}     at least one; {"all_of": [rules]} every one
-- Anything else (a null rule, {"person": ...}, an unknown or extra key) is
-- false, so a new rule shape is refused until this function learns it.
create function private.can_verify(rule jsonb, person uuid)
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

  if want_tree = '' and (
    exists (
      select 1 from public.memberships m
      where m.person_id = person and m.kind::text = rule ->> 'role'
    )
    or (rule ->> 'role' = 'board' and exists (
      select 1 from public.role_holders h join public.roles r on r.id = h.role_id
      where h.person_id = person and r.category = 'board'
    ))
  ) then
    return true;
  end if;

  return exists (
    select 1 from public.role_holders h join public.roles r on r.id = h.role_id
    where h.person_id = person and r.role = rule ->> 'role' and (want_tree = '' or r.tree = want_tree)
  );
end
$$;

-- The member roles a person holds, as the catalog names them: their
-- memberships, plus board for a board role.
create function private.member_roles(person uuid)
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
  ) k
$$;

revoke execute on function private.can_verify(jsonb, uuid) from public, anon, authenticated;
revoke execute on function private.member_roles(uuid) from public, anon, authenticated;

-- Signs off one item (or one part) for up to 60 people, as the signed-in
-- person. result: passed | not_yet | revoke. Records everyone or no one: the
-- first problem raises "signoff refused (<reason>): ...", where reason is one
-- of the codes in supabase/tests/signoff-cases.json. Returns
-- {recorded, ids}.
create function public.record_signoffs(
  item_id text,
  people uuid[],
  result text,
  part text default '',
  value text default '',
  note text default '',
  evidence_url text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  signer uuid := private.current_person_id();
  signer_name text;
  signer_roles text[];
  item public.skill_items;
  catalog private.skill_catalog;
  the_part text := trim(coalesce(record_signoffs.part, ''));
  the_value text := trim(coalesce(record_signoffs.value, ''));
  the_note text := trim(coalesce(record_signoffs.note, ''));
  the_evidence text := trim(coalesce(record_signoffs.evidence_url, ''));
  rule jsonb;
  act text;
  target uuid;
  target_name text;
  missing text;
  ids uuid[] := '{}';
  new_id uuid;
begin
  if signer is null then
    raise exception 'signoff refused (signer): sign in with an account linked to the roster';
  end if;
  select p.display_name into signer_name from public.people p where p.id = signer and p.status = 'active';
  if signer_name is null then
    raise exception 'signoff refused (signer): only active team members can sign off skills';
  end if;
  signer_roles := private.member_roles(signer);

  act := case record_signoffs.result
    when 'passed' then 'complete' when 'not_yet' then 'progress' when 'revoke' then 'revoke' end;
  if act is null then
    raise exception 'signoff refused (result): the result must be passed, not_yet or revoke';
  end if;

  if record_signoffs.people is null or cardinality(record_signoffs.people) = 0 then
    raise exception 'signoff refused (people): choose who to sign off';
  end if;
  if cardinality(record_signoffs.people) > 60 then
    raise exception 'signoff refused (people): at most 60 people at a time';
  end if;
  if (select count(distinct x) from unnest(record_signoffs.people) x) <> cardinality(record_signoffs.people) then
    raise exception 'signoff refused (people): someone is listed twice';
  end if;

  if length(the_value) > 40 or length(the_note) > 500 or length(the_evidence) > 500 then
    raise exception 'signoff refused (input): the value, note or evidence link is too long';
  end if;
  if the_evidence <> '' and the_evidence !~ '^https://[^\s]+$' then
    raise exception 'signoff refused (input): the evidence link must start with https://';
  end if;

  select * into catalog from private.skill_catalog;
  if not found then
    raise exception 'signoff refused (catalog): the skill catalog has not been synced yet';
  end if;

  select * into item from public.skill_items i where i.id = record_signoffs.item_id;
  if not found then
    raise exception 'signoff refused (unknown-item): % is not in the skill tree', record_signoffs.item_id;
  end if;
  if item.verify_method <> 'signoff' then
    raise exception 'signoff refused (not-signoff): % isn''t signed off by someone else', item.name;
  end if;

  if exists (select 1 from public.skill_parts sp where sp.item_id = item.id) then
    if the_part = '' then
      raise exception 'signoff refused (part-required): % has parts; choose which part', item.name;
    end if;
    select sp.verify_by into rule from public.skill_parts sp where sp.item_id = item.id and sp.id = the_part;
    if not found then
      raise exception 'signoff refused (unknown-part): % has no part %', item.name, the_part;
    end if;
  elsif the_part <> '' then
    raise exception 'signoff refused (unknown-part): % has no parts', item.name;
  else
    rule := item.verify_by;
  end if;

  foreach target in array record_signoffs.people loop
    if target = signer then
      raise exception 'signoff refused (self): you can''t sign off your own skills';
    end if;
    if exists (
      select 1 from public.memberships m
      where m.person_id = signer and m.kind = 'parent' and m.student_id = target
    ) then
      raise exception 'signoff refused (own-child): another mentor signs off your own child';
    end if;
    select p.display_name into target_name from public.people p where p.id = target and p.status = 'active';
    if target_name is null then
      raise exception 'signoff refused (not-member): someone chosen isn''t an active team member';
    end if;
    if not private.member_roles(target) && item.roles then
      raise exception 'signoff refused (not-for-role): % isn''t for %', item.name, target_name;
    end if;
  end loop;

  if not (
    private.can_verify(rule, signer)
    or (act = 'revoke' and (
      private.can_verify('{"role": "lead-mentor"}', signer)
      or (item.safety and (
        'mentor' = any (signer_roles) or private.can_verify('{"role": "safety-captain"}', signer)
      ))
    ))
  ) then
    raise exception 'signoff refused (not-allowed): you can''t % %',
      case act when 'revoke' then 'revoke' else 'sign off' end,
      item.name || case when the_part <> '' then ' (' || the_part || ')' else '' end;
  end if;

  foreach target in array record_signoffs.people loop
    missing := null;
    if act = 'complete' then
      select string_agg(r.req, ', ' order by r.ord) into missing
      from unnest(item.requires) with ordinality as r (req, ord)
      where not exists (
        select 1 from public.skill_status s
        where s.person_id = target and s.item_id = r.req and s.status = 'complete'
      );
    end if;
    insert into public.skill_signoffs (season, catalog_version, person_id, item_id, item_name, part,
      action, value, note, evidence_url, verifier_id, verifier_name)
    values (catalog.season, catalog.version, target, item.id, item.name, the_part, act, the_value,
      concat_ws(' | ', nullif(the_note, ''), 'Not yet complete: ' || missing), the_evidence,
      signer, signer_name)
    returning id into new_id;
    ids := ids || new_id;
  end loop;

  return jsonb_build_object('recorded', cardinality(ids), 'ids', to_jsonb(ids));
end
$$;

-- Nobody can call it yet. Signed-in users get it once the sign-off path has
-- had its security review (ADR 0008), in a migration of its own.
revoke execute on function public.record_signoffs(text, uuid[], text, text, text, text, text)
  from public, anon, authenticated;

-- For the onboarding system's copy to SkillEvents: sign-offs not yet copied,
-- oldest first, with the people as roster keys. confirm_signoffs marks the
-- ones it has copied; a copy that fails before confirming gets the same rows
-- again (SkillEvents skips ids it already has).
create function public.take_signoffs(max_rows integer default 500)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_to_json(t) order by t.recorded_at, t.id), '[]')
  from (
    select s.id, s.recorded_at, s.season, s.catalog_version, person.roster_key as person_roster_key,
      s.item_id, s.part, s.action, s.value, s.note, s.evidence_url,
      verifier.roster_key as verifier_roster_key
    from public.skill_signoffs s
    join public.people person on person.id = s.person_id
    join public.people verifier on verifier.id = s.verifier_id
    where s.copied_at is null
    order by s.recorded_at, s.id
    limit greatest(1, least(coalesce(max_rows, 500), 1000))
  ) t
$$;

create function public.confirm_signoffs(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with done as (
    update public.skill_signoffs set copied_at = now()
    where id = any (ids) and copied_at is null
    returning 1
  )
  select count(*)::integer from done
$$;

revoke execute on function public.take_signoffs(integer) from public, anon, authenticated;
revoke execute on function public.confirm_signoffs(uuid[]) from public, anon, authenticated;
grant execute on function public.take_signoffs(integer) to service_role;
grant execute on function public.confirm_signoffs(uuid[]) to service_role;

-- The skills sync, as in 20261224000000_signoff_rules.sql, also storing each
-- item's safety flag (payload.items[]: also {safety}).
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
    parts, kind, visibility, required, side_quest, verify_method, verify_by, requires, safety)
  select i.id, i.name, coalesce(i.tree_id, ''), coalesce(i.tree_name, ''),
    coalesce(i.sort_order, 0), coalesce(i.baseline, false), coalesce(i.roles, '{}'),
    coalesce(i.parts, 0), coalesce(i.kind, 'check'), coalesce(i.visibility, 'public'),
    coalesce(i.required, true), coalesce(i.side_quest, false),
    coalesce(i.verify_method, ''), nullif(i.verify_by, 'null'::jsonb), coalesce(i.requires, '{}'),
    coalesce(i.safety, false)
  from jsonb_to_recordset(payload -> 'items') as i (id text, name text, tree_id text,
    tree_name text, sort_order integer, baseline boolean, roles text[], parts integer,
    kind text, visibility text, required boolean, side_quest boolean,
    verify_method text, verify_by jsonb, requires text[], safety boolean)
  on conflict (id) do update set
    name = excluded.name, tree_id = excluded.tree_id, tree_name = excluded.tree_name,
    sort_order = excluded.sort_order, baseline = excluded.baseline, roles = excluded.roles,
    parts = excluded.parts, kind = excluded.kind, visibility = excluded.visibility,
    required = excluded.required, side_quest = excluded.side_quest,
    verify_method = excluded.verify_method, verify_by = excluded.verify_by,
    requires = excluded.requires, safety = excluded.safety;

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
