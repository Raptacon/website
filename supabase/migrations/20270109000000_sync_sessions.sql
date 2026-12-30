-- The onboarding sync's sessions step (onboarding ADR 0010): the skill tree's
-- catalog sessions, and recent check-ins for pre-ticking attendance. One call
-- per syncAll, after sync_skills, in one transaction. Only the service role
-- may call it. roster_key is the same HMAC as in sync_roster; check-ins of
-- people not in the portal are skipped and counted.
--
-- payload:
--   sessions:       [{id, name, tree_id, summary, length_minutes, sort_order,
--                     after, run_by, subject_mentor, prepare, plan,
--                     signs_off: [{item, part}]}]
--                   replaces the catalog sessions; left out, they stay as
--                   they are. Scheduled sessions keep their own copy of the
--                   rules, so removing a catalog session only unlinks them.
--   checkins_since: ISO timestamp; check-ins from then on are replaced by
--   checkins:       [{roster_key, checked_in_at, checked_out_at}]
create function public.sync_sessions(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  since timestamptz := (payload ->> 'checkins_since')::timestamptz;
  sent_checkins integer := 0;
begin
  if payload ? 'sessions' then
    if jsonb_typeof(payload -> 'sessions') <> 'array' then
      raise exception 'sessions must be a list';
    end if;
    insert into public.catalog_sessions (id, name, tree_id, summary, length_minutes, sort_order, after,
      run_by, subject_mentor, prepare, plan, signs_off)
    select s.id, s.name, coalesce(s.tree_id, ''), coalesce(s.summary, ''), s.length_minutes,
      coalesce(s.sort_order, 0), coalesce(s.after, '{}'), nullif(s.run_by, 'null'::jsonb),
      nullif(s.subject_mentor, 'null'::jsonb), coalesce(s.prepare, '[]'), coalesce(s.plan, '[]'),
      coalesce(s.signs_off, '[]')
    from jsonb_to_recordset(payload -> 'sessions') as s (id text, name text, tree_id text, summary text,
      length_minutes integer, sort_order integer, after text[], run_by jsonb, subject_mentor jsonb,
      prepare jsonb, plan jsonb, signs_off jsonb)
    on conflict (id) do update set
      name = excluded.name, tree_id = excluded.tree_id, summary = excluded.summary,
      length_minutes = excluded.length_minutes, sort_order = excluded.sort_order, after = excluded.after,
      run_by = excluded.run_by, subject_mentor = excluded.subject_mentor, prepare = excluded.prepare,
      plan = excluded.plan, signs_off = excluded.signs_off;
    delete from public.catalog_sessions
    where id not in (select s ->> 'id' from jsonb_array_elements(payload -> 'sessions') s);
  end if;

  if since is not null then
    delete from public.checkins where checked_in_at >= since;
    insert into public.checkins (person_id, checked_in_at, checked_out_at)
    select distinct on (person.id, c.checked_in_at)
      person.id, c.checked_in_at, c.checked_out_at
    from jsonb_to_recordset(coalesce(payload -> 'checkins', '[]')) as c (roster_key text,
      checked_in_at timestamptz, checked_out_at timestamptz)
    join public.people person on person.roster_key = c.roster_key
    where c.checked_in_at >= since
    order by person.id, c.checked_in_at, c.checked_out_at desc nulls last;
    get diagnostics sent_checkins = row_count;
  end if;

  return jsonb_build_object(
    'catalog_sessions', (select count(*) from public.catalog_sessions),
    'checkins', sent_checkins,
    'checkins_skipped', jsonb_array_length(coalesce(payload -> 'checkins', '[]')) - sent_checkins
  );
end
$$;

revoke execute on function public.sync_sessions(jsonb) from public, anon, authenticated;
grant execute on function public.sync_sessions(jsonb) to service_role;
