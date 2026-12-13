-- Skill progress: a read copy of the roster's SkillCatalog, SkillStatus and
-- check-in hours, replaced by each sync (sync_skills). The skill tree's
-- catalog is public; a person's progress is readable by whoever can see that
-- person (themselves, their parents, active mentors).

create table public.skill_items (
  id text primary key,
  name text not null,
  tree_id text not null default '',
  tree_name text not null default '',
  -- Catalog tree order, then name, as the roster's SkillCatalog tab.
  sort_order integer not null default 0,
  baseline boolean not null default false,
  -- Member roles the item applies to: student, parent, mentor, volunteer, board.
  roles text[] not null default '{}',
  parts integer not null default 0,
  kind text not null default 'check',
  -- public | team | mentors | self (skill-tree ADR-0004). Every level is
  -- readable by the person, their parents and mentors; the field is kept
  -- for team-wide views.
  visibility text not null default 'public',
  required boolean not null default true,
  side_quest boolean not null default false
);

create table public.skill_status (
  person_id uuid not null references public.people (id) on delete cascade,
  item_id text not null references public.skill_items (id) on delete cascade,
  status text not null check (status in ('complete', 'in_progress')),
  completed_at timestamptz,
  parts_done integer not null default 0,
  parts_total integer not null default 0,
  -- A time or score, as recorded (timed and scored items).
  value text not null default '',
  -- Display name of who signed it off; blank for automatic completions.
  verified_by text not null default '',
  primary key (person_id, item_id)
);

create table public.person_hours (
  person_id uuid primary key references public.people (id) on delete cascade,
  season_hours numeric(7, 1) not null default 0,
  all_time_hours numeric(7, 1) not null default 0,
  last_checkin date
);

alter table public.skill_items enable row level security;
alter table public.skill_status enable row level security;
alter table public.person_hours enable row level security;

create policy "signed-in users see the skill catalog" on public.skill_items
  for select to authenticated
  using (true);
create policy "see progress of people you can see" on public.skill_status
  for select to authenticated
  using (private.can_see_person(person_id));
create policy "see hours of people you can see" on public.person_hours
  for select to authenticated
  using (private.can_see_person(person_id));

revoke all on public.skill_items, public.skill_status, public.person_hours from anon, authenticated;
grant select on public.skill_items, public.skill_status, public.person_hours to authenticated;

-- The onboarding system's skills sync: one call per syncAll, after
-- sync_roster, replaces the catalog, everyone's status and hours in one
-- transaction. Only the service role may call it. roster_key is the same
-- HMAC as in sync_roster; rows for people or items not in the portal are
-- skipped and counted.
--
-- payload:
--   items:  [{id, name, tree_id, tree_name, sort_order, baseline, roles, parts,
--             kind, visibility, required, side_quest}]
--   status: [{roster_key, item_id, status, completed_at, parts_done,
--             parts_total, value, verified_by}]
--   hours:  [{roster_key, season_hours, all_time_hours, last_checkin}]
create function public.sync_skills(payload jsonb)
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
    season_hours numeric, all_time_hours numeric, last_checkin date)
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
