-- Prerequisites must be met for a pass (onboarding ADR 0008, 2026-12-28).
-- A pass of an item or one of its parts, and a self-report, needs the item's
-- own requires, its home tree's requires, the tier's tree requirements
-- (Journeyman: every core-knowledge item) and any {hours: N} in all-time
-- hours. A prerequisite counts once ever passed, in any season. Tier minimum
-- hours block only where a tree sets its own (tier_hours); the defaults warn.
-- A lead mentor may pass anyway with a written reason, recorded on the
-- sign-off. "Not yet" and revoke are always allowed.

-- What the catalog sync now also sends.
alter table public.skill_items
  add column tier integer,
  -- Every tree the item appears in (the skill tree's trees list).
  add column trees text[] not null default '{}',
  -- An {hours: N} prerequisite, in all-time check-in hours.
  add column requires_hours numeric;

create table private.skill_trees (
  id text primary key,
  requires text[] not null default '{}',
  -- {"<tier>": hours} a tree sets for itself; blocks when set.
  tier_hours jsonb not null default '{}'
);

create table private.skill_tiers (
  id integer primary key,
  -- Trees whose every item a tier needs ({tree: core-knowledge}).
  requires_trees text[] not null default '{}',
  -- The skill tree's illustrative default hours; warns only.
  min_hours numeric
);

-- Skills each person has ever passed, any season (the roster's events with
-- renewals ignored), so a prerequisite passed last season still counts.
create table private.skill_ever (
  person_id uuid not null references public.people (id) on delete cascade,
  item_id text not null,
  primary key (person_id, item_id)
);

revoke all on private.skill_trees, private.skill_tiers, private.skill_ever from public, anon, authenticated;

-- Whether person has ever passed item: the roster's history, its current
-- status, or a pass recorded in the portal and not yet copied (so passing a
-- prerequisite opens the next skill at once).
create function private.ever_done(person uuid, item text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from private.skill_ever e where e.person_id = person and e.item_id = item)
    or exists (
      select 1 from public.skill_status s
      where s.person_id = person and s.item_id = item and s.status = 'complete'
    )
    or coalesce((
      select s.action = 'complete' from public.skill_signoffs s
      where s.person_id = person and s.item_id = item and s.copied_at is null and s.part = ''
      order by s.recorded_at desc limit 1
    ), false)
$$;

-- What person still needs before passing item: { missing: [names, in
-- order], hours_warning: text or null }.
create function private.prerequisites(item public.skill_items, person uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  tree private.skill_trees;
  missing text[] := '{}';
  hours numeric;
  need numeric;
  warning text;
begin
  select * into tree from private.skill_trees t where t.id = item.tree_id;

  -- The item's own and its home tree's prerequisites.
  missing := array(
    select coalesce(i.name, q.req)
    from unnest(item.requires || coalesce(tree.requires, '{}')) with ordinality as q (req, ord)
    left join public.skill_items i on i.id = q.req
    where q.req <> item.id and not private.ever_done(person, q.req)
    order by q.ord
  );

  -- Tier requirements, for this tier and the ones below it.
  if item.tier is not null then
    missing := missing || array(
      select i.name
      from private.skill_tiers st
      cross join unnest(st.requires_trees) as rt (tree_id)
      join public.skill_items i on rt.tree_id = any (i.trees)
      where st.id <= item.tier and i.id <> item.id and not private.ever_done(person, i.id)
      group by i.id, i.name, i.sort_order
      order by i.sort_order, i.name
    );
  end if;

  select coalesce(h.all_time_hours, 0) into hours from public.person_hours h where h.person_id = person;
  hours := coalesce(hours, 0);
  if item.requires_hours is not null and hours < item.requires_hours then
    missing := missing || format('%s check-in hours (has %s)', item.requires_hours, hours);
  end if;
  if item.tier is not null then
    need := (coalesce(tree.tier_hours, '{}') ->> item.tier::text)::numeric;
    if need is not null then
      if hours < need then
        missing := missing || format('%s check-in hours for this tier (has %s)', need, hours);
      end if;
    else
      select st.min_hours into need from private.skill_tiers st where st.id = item.tier;
      if need is not null and hours < need then
        warning := format('Usually %s check-in hours by this tier (has %s)', need, hours);
      end if;
    end if;
  end if;

  -- Each name once, first mention first.
  return jsonb_build_object(
    'missing', coalesce((
      select jsonb_agg(m order by o)
      from (select m, min(o) as o from unnest(missing) with ordinality as u (m, o) group by m) d
    ), '[]'::jsonb),
    'hours_warning', warning
  );
end
$$;

revoke execute on function private.ever_done(uuid, text) from public, anon, authenticated;
revoke execute on function private.prerequisites(public.skill_items, uuid) from public, anon, authenticated;

-- The skills sync, as in 20261227000000_skill_signoffs.sql, also storing each
-- item's tier, trees and hours prerequisite, the trees' prerequisites and
-- hours, the tiers' requirements, and what each person has ever passed.
--   payload.items[]: also {tier, trees, requires_hours}
--   payload.trees[]: {id, requires, tier_hours}
--   payload.tiers[]: {id, requires_trees, min_hours}
--   payload.ever[]:  {roster_key, item_id}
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
    parts, kind, visibility, required, side_quest, verify_method, verify_by, requires, safety,
    tier, trees, requires_hours)
  select i.id, i.name, coalesce(i.tree_id, ''), coalesce(i.tree_name, ''),
    coalesce(i.sort_order, 0), coalesce(i.baseline, false), coalesce(i.roles, '{}'),
    coalesce(i.parts, 0), coalesce(i.kind, 'check'), coalesce(i.visibility, 'public'),
    coalesce(i.required, true), coalesce(i.side_quest, false),
    coalesce(i.verify_method, ''), nullif(i.verify_by, 'null'::jsonb), coalesce(i.requires, '{}'),
    coalesce(i.safety, false), i.tier, coalesce(i.trees, '{}'), i.requires_hours
  from jsonb_to_recordset(payload -> 'items') as i (id text, name text, tree_id text,
    tree_name text, sort_order integer, baseline boolean, roles text[], parts integer,
    kind text, visibility text, required boolean, side_quest boolean,
    verify_method text, verify_by jsonb, requires text[], safety boolean,
    tier integer, trees text[], requires_hours numeric)
  on conflict (id) do update set
    name = excluded.name, tree_id = excluded.tree_id, tree_name = excluded.tree_name,
    sort_order = excluded.sort_order, baseline = excluded.baseline, roles = excluded.roles,
    parts = excluded.parts, kind = excluded.kind, visibility = excluded.visibility,
    required = excluded.required, side_quest = excluded.side_quest,
    verify_method = excluded.verify_method, verify_by = excluded.verify_by,
    requires = excluded.requires, safety = excluded.safety, tier = excluded.tier,
    trees = excluded.trees, requires_hours = excluded.requires_hours;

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

  delete from private.skill_trees where true;
  insert into private.skill_trees (id, requires, tier_hours)
  select t.id, coalesce(t.requires, '{}'), coalesce(t.tier_hours, '{}')
  from jsonb_to_recordset(coalesce(payload -> 'trees', '[]')) as t (id text, requires text[], tier_hours jsonb)
  where coalesce(t.id, '') <> ''
  on conflict (id) do nothing;

  delete from private.skill_tiers where true;
  insert into private.skill_tiers (id, requires_trees, min_hours)
  select t.id, coalesce(t.requires_trees, '{}'), t.min_hours
  from jsonb_to_recordset(coalesce(payload -> 'tiers', '[]')) as t (id integer, requires_trees text[], min_hours numeric)
  where t.id is not null
  on conflict (id) do nothing;

  delete from private.skill_ever where true;
  insert into private.skill_ever (person_id, item_id)
  select distinct person.id, e.item_id
  from jsonb_to_recordset(coalesce(payload -> 'ever', '[]')) as e (roster_key text, item_id text)
  join public.people person on person.roster_key = e.roster_key
  where coalesce(e.item_id, '') <> '';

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

-- record_signoffs, as in 20261227000000_skill_signoffs.sql, with prerequisites
-- checked for a pass and the lead-mentor override (override_reason). The old
-- signature goes so the API has one record_signoffs.
drop function public.record_signoffs(text, uuid[], text, text, text, text, text);
create function public.record_signoffs(
  item_id text,
  people uuid[],
  result text,
  part text default '',
  value text default '',
  note text default '',
  evidence_url text default '',
  override_reason text default ''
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
  the_override text := trim(coalesce(record_signoffs.override_reason, ''));
  prereq jsonb;
  notes text;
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

  if length(the_value) > 40 or length(the_note) > 500 or length(the_evidence) > 500 or length(the_override) > 500 then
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

  if the_override <> '' and not private.can_verify('{"role": "lead-mentor"}', signer) then
    raise exception 'signoff refused (override): only a lead mentor can pass someone whose prerequisites aren''t met';
  end if;

  -- A pass needs its prerequisites (ADR 0008), unless a lead mentor
  -- overrides with a reason. Checked for everyone first: all or none.
  if act = 'complete' then
    foreach target in array record_signoffs.people loop
      prereq := private.prerequisites(item, target);
      if jsonb_array_length(prereq -> 'missing') > 0 and the_override = '' then
        select p.display_name into target_name from public.people p where p.id = target;
        raise exception 'signoff refused (prereq): % hasn''t finished %', target_name,
          (select string_agg(m, ', ') from jsonb_array_elements_text(prereq -> 'missing') m);
      end if;
    end loop;
  end if;

  foreach target in array record_signoffs.people loop
    missing := null;
    if act = 'complete' and the_override <> '' then
      select string_agg(m, ', ') into missing
      from jsonb_array_elements_text(private.prerequisites(item, target) -> 'missing') m;
    end if;
    insert into public.skill_signoffs (season, catalog_version, person_id, item_id, item_name, part,
      action, value, note, evidence_url, verifier_id, verifier_name)
    values (catalog.season, catalog.version, target, item.id, item.name, the_part, act, the_value,
      concat_ws(' | ', nullif(the_note, ''),
        case when missing is not null then 'Override (' || missing || '): ' || the_override end), the_evidence,
      signer, signer_name)
    returning id into new_id;
    ids := ids || new_id;
  end loop;

  return jsonb_build_object('recorded', cardinality(ids), 'ids', to_jsonb(ids));
end
$$;

-- Nobody can call it yet. Signed-in users get it once the sign-off path has
-- had its security review (ADR 0008), in a migration of its own.
revoke execute on function public.record_signoffs(text, uuid[], text, text, text, text, text, text) from public, anon;
grant execute on function public.record_signoffs(text, uuid[], text, text, text, text, text, text) to authenticated;

-- As in 20261229000000_signoff_screen.sql: the new record_signoffs signature,
-- and can_override (the signed-in person is a lead mentor).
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

-- As in 20261229000000_signoff_screen.sql, with missing prerequisites by the
-- full rule and the tier hours warning.
create or replace function public.signoff_people(item_id text)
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
      'missing', private.prerequisites(item, p.id) -> 'missing',
      'hours_warning', private.prerequisites(item, p.id) ->> 'hours_warning',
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

-- As in 20270101000000_self_report.sql: reporting done needs prerequisites.
create or replace function public.record_self_report(item_id text, done boolean, note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  my_name text;
  item public.skill_items;
  catalog private.skill_catalog;
  the_note text := trim(coalesce(record_self_report.note, ''));
  latest text;
  now_done boolean;
begin
  if me is null then
    raise exception 'signoff refused (signer): sign in with an account linked to the roster';
  end if;
  select p.display_name into my_name from public.people p where p.id = me and p.status = 'active';
  if my_name is null then
    raise exception 'signoff refused (signer): only active team members can report skills';
  end if;
  if record_self_report.done is null then
    raise exception 'signoff refused (result): say whether it''s done';
  end if;
  if length(the_note) > 500 then
    raise exception 'signoff refused (input): the note is too long';
  end if;

  select * into item from public.skill_items i where i.id = record_self_report.item_id;
  if not found then
    raise exception 'signoff refused (unknown-item): % is not in the skill tree', record_self_report.item_id;
  end if;
  if item.verify_method <> 'self' then
    raise exception 'signoff refused (not-self): % isn''t one you report yourself', item.name;
  end if;
  if not private.member_roles(me) && item.roles then
    raise exception 'signoff refused (not-for-role): % isn''t for you', item.name;
  end if;
  select * into catalog from private.skill_catalog;
  if not found then
    raise exception 'signoff refused (catalog): the skill catalog has not been synced yet';
  end if;

  -- Where it stands now: their latest report not yet in the roster, else the
  -- roster's status.
  select s.action into latest from public.skill_signoffs s
  where s.person_id = me and s.verifier_id = me and s.item_id = item.id and s.copied_at is null
  order by s.recorded_at desc limit 1;
  now_done := coalesce(latest = 'complete', exists (
    select 1 from public.skill_status st
    where st.person_id = me and st.item_id = item.id and st.status = 'complete'
  ));
  if record_self_report.done and jsonb_array_length(private.prerequisites(item, me) -> 'missing') > 0 then
    raise exception 'signoff refused (prereq): finish % first',
      (select string_agg(m, ', ') from jsonb_array_elements_text(private.prerequisites(item, me) -> 'missing') m);
  end if;
  if now_done = record_self_report.done then
    return jsonb_build_object('recorded', 0, 'status', case when now_done then 'complete' else 'todo' end);
  end if;

  insert into public.skill_signoffs (season, catalog_version, person_id, item_id, item_name, action,
    note, verifier_id, verifier_name)
  values (catalog.season, catalog.version, me, item.id, item.name,
    case when record_self_report.done then 'complete' else 'revoke' end,
    the_note, me, my_name);
  return jsonb_build_object('recorded', 1,
    'status', case when record_self_report.done then 'complete' else 'todo' end);
end
$$;

-- As in 20270102000000_signoff_ready.sql, with prerequisites by the full rule.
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
    select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'tree_name', g.tree_name, 'people', g.people)
      order by g.n desc, g.sort_order, g.name)
    from (
      select i.id, i.name, i.tree_name, i.sort_order, count(*) as n,
        jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name) as people
      from public.skill_items i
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
      group by i.id, i.name, i.tree_name, i.sort_order
      order by count(*) desc, i.sort_order, i.name
      limit 12
    ) g
  ), '[]'::jsonb);
end
$$;
