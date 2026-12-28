-- Context for whoever signs a skill off: each item's description from the
-- skill tree, on the sign-off page and on "Ready for you to sign off", and
-- which ready skills have no prerequisites at all (anyone they're for can do
-- them, so a mentor can run them as one group session).

alter table public.skill_items add column description text not null default '';

-- As in 20270103000000_prerequisites_gate.sql, also storing each item's
-- description (payload.items[].description, at most 2000 characters).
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
    tier, trees, requires_hours, description)
  select i.id, i.name, coalesce(i.tree_id, ''), coalesce(i.tree_name, ''),
    coalesce(i.sort_order, 0), coalesce(i.baseline, false), coalesce(i.roles, '{}'),
    coalesce(i.parts, 0), coalesce(i.kind, 'check'), coalesce(i.visibility, 'public'),
    coalesce(i.required, true), coalesce(i.side_quest, false),
    coalesce(i.verify_method, ''), nullif(i.verify_by, 'null'::jsonb), coalesce(i.requires, '{}'),
    coalesce(i.safety, false), i.tier, coalesce(i.trees, '{}'), i.requires_hours,
    left(coalesce(i.description, ''), 2000)
  from jsonb_to_recordset(payload -> 'items') as i (id text, name text, tree_id text,
    tree_name text, sort_order integer, baseline boolean, roles text[], parts integer,
    kind text, visibility text, required boolean, side_quest boolean,
    verify_method text, verify_by jsonb, requires text[], safety boolean,
    tier integer, trees text[], requires_hours numeric, description text)
  on conflict (id) do update set
    name = excluded.name, tree_id = excluded.tree_id, tree_name = excluded.tree_name,
    sort_order = excluded.sort_order, baseline = excluded.baseline, roles = excluded.roles,
    parts = excluded.parts, kind = excluded.kind, visibility = excluded.visibility,
    required = excluded.required, side_quest = excluded.side_quest,
    verify_method = excluded.verify_method, verify_by = excluded.verify_by,
    requires = excluded.requires, safety = excluded.safety, tier = excluded.tier,
    trees = excluded.trees, requires_hours = excluded.requires_hours,
    description = excluded.description;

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

-- As in 20270103000000_prerequisites_gate.sql, with each skill's description.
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
        select i.id, i.name, i.tree_name, i.description, i.safety, i.sort_order,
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

-- As in 20270103000000_prerequisites_gate.sql, with each skill's description
-- and open_to_all (the skill has no prerequisites, so everyone it's for is
-- ready). Skills people reached by finishing prerequisites come first.
-- [{ id, name, tree_name, description, open_to_all, people: [{ id, name }] }],
-- at most 12 skills.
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
    select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'tree_name', g.tree_name,
        'description', g.description, 'open_to_all', g.open_to_all, 'people', g.people)
      order by g.open_to_all, g.n desc, g.sort_order, g.name)
    from (
      select i.id, i.name, i.tree_name, i.description, i.sort_order, o.open_to_all, count(*) as n,
        jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name) as people
      from public.skill_items i
      cross join lateral (
        select jsonb_array_length(private.prerequisites(i, null) -> 'missing') = 0 as open_to_all
      ) o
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
      group by i.id, i.name, i.tree_name, i.description, i.sort_order, o.open_to_all
      order by o.open_to_all, count(*) desc, i.sort_order, i.name
      limit 12
    ) g
  ), '[]'::jsonb);
end
$$;
