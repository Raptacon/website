-- last_checkin is the moment of the latest check-in (UTC, shown in the
-- reader's time zone), not its calendar day. The next sync replaces the
-- converted values.
alter table public.person_hours
  alter column last_checkin type timestamptz using last_checkin::timestamptz;

-- sync_skills reads last_checkin as a timestamp (hours: [{roster_key,
-- season_hours, all_time_hours, last_checkin: ISO timestamp}]).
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
    parts, kind, visibility, required, side_quest)
  select i.id, i.name, coalesce(i.tree_id, ''), coalesce(i.tree_name, ''),
    coalesce(i.sort_order, 0), coalesce(i.baseline, false), coalesce(i.roles, '{}'),
    coalesce(i.parts, 0), coalesce(i.kind, 'check'), coalesce(i.visibility, 'public'),
    coalesce(i.required, true), coalesce(i.side_quest, false)
  from jsonb_to_recordset(payload -> 'items') as i (id text, name text, tree_id text,
    tree_name text, sort_order integer, baseline boolean, roles text[], parts integer,
    kind text, visibility text, required boolean, side_quest boolean)
  on conflict (id) do update set
    name = excluded.name, tree_id = excluded.tree_id, tree_name = excluded.tree_name,
    sort_order = excluded.sort_order, baseline = excluded.baseline, roles = excluded.roles,
    parts = excluded.parts, kind = excluded.kind, visibility = excluded.visibility,
    required = excluded.required, side_quest = excluded.side_quest;

  -- Items no longer in the catalog go, with any status for them.
  delete from public.skill_items
  where id not in (select i ->> 'id' from jsonb_array_elements(payload -> 'items') i);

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
    'skill_status', sent_status,
    'skill_status_skipped', jsonb_array_length(coalesce(payload -> 'status', '[]')) - sent_status,
    'person_hours', sent_hours,
    'person_hours_skipped', jsonb_array_length(coalesce(payload -> 'hours', '[]')) - sent_hours
  );
end
$$;

revoke execute on function public.sync_skills(jsonb) from public, anon, authenticated;
grant execute on function public.sync_skills(jsonb) to service_role;
