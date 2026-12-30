-- The team calendar is the source of truth for when and where (onboarding
-- ADR 0010). Each syncAll, the onboarding system reads the sessions that
-- need the calendar (calendar_sessions), creates, updates or deletes their
-- events, reads back what changed in the calendar, and records the outcome
-- (record_calendar). Only the service role may call either.

-- When the calendar's version of a session overrode a change made in the
-- portal since the last sync, so the page can tell the requester.
alter table public.sessions add column calendar_conflict_at timestamptz;

-- Sessions the calendar sync looks at: confirmed ones that haven't ended
-- more than a day ago, and cancelled ones whose event is still there.
-- [{ id, kind, title, purpose, place, at_school, starts_at, ends_at, state,
--    changed_at, cancelled_at, calendar_event_id, calendar_synced_at }]
create function public.calendar_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id, 'kind', s.kind, 'title', s.title, 'purpose', s.purpose, 'place', s.place,
      'at_school', s.at_school, 'starts_at', s.starts_at, 'ends_at', s.ends_at,
      'state', private.session_state(s), 'changed_at', s.changed_at, 'cancelled_at', s.cancelled_at,
      'calendar_event_id', s.calendar_event_id, 'calendar_synced_at', s.calendar_synced_at
    ) order by s.starts_at), '[]'::jsonb)
  from public.sessions s
  where s.confirmed_at is not null
    and (
      (s.cancelled_at is null and s.ends_at > now() - interval '1 day')
      or (s.cancelled_at is not null and s.calendar_event_id is not null)
    )
$$;

-- Records what the calendar sync did, one entry per session:
--   { id, synced_at, event_id }           the session's event (null once
--                                          deleted for a cancelled session)
--   + calendar: { title, place, starts_at, ends_at }
--                                          the event changed in the calendar:
--                                          its values replace the portal's;
--                                          a new time asks every place again
--   + deleted: true                        the event was deleted in the
--                                          calendar: the session is cancelled
-- Returns { recorded, from_calendar, cancelled, conflicts }.
create function public.record_calendar(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  e record;
  s public.sessions;
  recorded integer := 0;
  from_calendar integer := 0;
  cancelled integer := 0;
  conflicts integer := 0;
  new_starts timestamptz;
  new_ends timestamptz;
begin
  if jsonb_typeof(payload) <> 'array' then
    raise exception 'record_calendar takes a list';
  end if;

  for e in
    select * from jsonb_to_recordset(payload) as x (id uuid, synced_at timestamptz, event_id text,
      calendar jsonb, deleted boolean)
  loop
    select * into s from public.sessions where id = e.id for update;
    if not found or e.synced_at is null then
      continue;
    end if;

    if coalesce(e.deleted, false) then
      update public.sessions
      set cancelled_at = coalesce(cancelled_at, now()), calendar_event_id = null, calendar_synced_at = e.synced_at
      where id = s.id;
      cancelled := cancelled + 1;
    elsif e.calendar is not null and jsonb_typeof(e.calendar) = 'object' then
      new_starts := coalesce((e.calendar ->> 'starts_at')::timestamptz, s.starts_at);
      new_ends := coalesce((e.calendar ->> 'ends_at')::timestamptz, s.ends_at);
      if new_ends <= new_starts or new_ends > new_starts + interval '12 hours' then
        new_starts := s.starts_at;
        new_ends := s.ends_at;
      end if;
      if new_starts <> s.starts_at or new_ends <> s.ends_at then
        update public.session_people sp set answer = 'asked', answered_at = null, asked_at = now()
        where sp.session_id = s.id and sp.answer = 'yes' and sp.place <> 'joined';
      end if;
      update public.sessions
      set title = coalesce(nullif(left(trim(e.calendar ->> 'title'), 120), ''), title),
        place = coalesce(nullif(left(trim(e.calendar ->> 'place'), 120), ''), place),
        starts_at = new_starts, ends_at = new_ends,
        calendar_conflict_at = case when s.changed_at > coalesce(s.calendar_synced_at, '-infinity')
          then now() else calendar_conflict_at end,
        calendar_event_id = coalesce(e.event_id, calendar_event_id), calendar_synced_at = e.synced_at
      where id = s.id;
      from_calendar := from_calendar + 1;
      if s.changed_at > coalesce(s.calendar_synced_at, '-infinity') then
        conflicts := conflicts + 1;
      end if;
    else
      update public.sessions
      set calendar_event_id = e.event_id, calendar_synced_at = e.synced_at
      where id = s.id;
    end if;
    recorded := recorded + 1;
  end loop;

  return jsonb_build_object('recorded', recorded, 'from_calendar', from_calendar,
    'cancelled', cancelled, 'conflicts', conflicts);
end
$$;

revoke execute on function public.calendar_sessions(), public.record_calendar(jsonb) from public, anon, authenticated;
grant execute on function public.calendar_sessions(), public.record_calendar(jsonb) to service_role;
