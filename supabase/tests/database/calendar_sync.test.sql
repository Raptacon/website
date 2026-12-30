-- The calendar sync's functions: which sessions it sees, and recording
-- created events, calendar edits (the calendar wins), deletions and
-- cancellations. Starts from the invented seed people; everything rolls back
-- at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(16);

select ok(not has_function_privilege('authenticated', 'public.calendar_sessions()', 'execute'),
  'signed-in users cannot read the calendar sync''s list');
select ok(not has_function_privilege('authenticated', 'public.record_calendar(jsonb)', 'execute'),
  'signed-in users cannot record calendar results');

-- Sessions: confirmed (c1), a request never confirmed (r1), ended long ago
-- (old), cancelled with an event (x1). Riley and Casey are mentors.
insert into public.sessions (id, kind, title, subject_mentor_rule, starts_at, ends_at, place, at_school,
  requested_by, confirmed_at, changed_at, calendar_event_id, calendar_synced_at, cancelled_at) values
  ('cccccccc-0000-4000-8000-0000000000c1', 'work', 'Design the shooter', '{}', now() + interval '1 day',
   now() + interval '1 day 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', now(),
   now() - interval '1 hour', null, null, null),
  ('cccccccc-0000-4000-8000-0000000000a1', 'work', 'Not confirmed', '{}', now() + interval '1 day',
   now() + interval '1 day 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', null,
   now(), null, null, null),
  ('cccccccc-0000-4000-8000-0000000000b1', 'work', 'Long over', '{}', now() - interval '3 days',
   now() - interval '3 days' + interval '2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', now() - interval '5 days',
   now() - interval '5 days', 'ev-old', now() - interval '4 days', null),
  ('cccccccc-0000-4000-8000-0000000000d1', 'work', 'Called off', '{}', now() + interval '2 days',
   now() + interval '2 days 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', now() - interval '1 day',
   now(), 'ev-x1', now() - interval '1 hour', now());
insert into public.session_people (session_id, person_id, place, answer, answered_at) values
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000002', 'leader', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000005', 'subject_mentor', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000004', 'second_mentor', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000006', 'joined', 'yes', now())
on conflict do nothing;

set local role service_role;
select results_eq(
  $$select e ->> 'title' from jsonb_array_elements(public.calendar_sessions()) e$$,
  array['Design the shooter', 'Called off'],
  'the sync sees confirmed upcoming sessions and cancelled ones with an event'
);
select is((select e ->> 'state' from jsonb_array_elements(public.calendar_sessions()) e
  where e ->> 'id' = 'cccccccc-0000-4000-8000-0000000000c1'), 'confirmed', 'with each session''s state');

-- A new event, and the deleted event of a cancelled session.
select is(public.record_calendar($$[
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "synced_at": "2030-01-01T00:00:00Z", "event_id": "ev-c1"},
  {"id": "cccccccc-0000-4000-8000-0000000000d1", "synced_at": "2030-01-01T00:00:00Z", "event_id": null},
  {"id": "cccccccc-0000-4000-8000-00000000ffff", "synced_at": "2030-01-01T00:00:00Z", "event_id": "ev-none"}
]$$), '{"recorded": 2, "from_calendar": 0, "cancelled": 0, "conflicts": 0}'::jsonb,
  'records events; an unknown session is skipped');
reset role;
select is((select calendar_event_id from public.sessions where id = 'cccccccc-0000-4000-8000-0000000000c1'), 'ev-c1',
  'the session keeps its event id');
set local role service_role;
select is(jsonb_array_length(public.calendar_sessions()), 1, 'a cancelled session whose event is gone drops out');

-- Edited in the calendar: a new place keeps the answers.
select is(public.record_calendar($$[
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "synced_at": "2030-01-01T00:05:00Z", "event_id": "ev-c1",
   "calendar": {"title": "Design the shooter", "place": "Library"}}
]$$) ->> 'from_calendar', '1', 'a calendar edit is recorded');
reset role;
select is((select place from public.sessions where id = 'cccccccc-0000-4000-8000-0000000000c1'), 'Library',
  'the calendar''s place replaces the portal''s');
select is((select count(*) from public.session_people where session_id = 'cccccccc-0000-4000-8000-0000000000c1'
  and answer = 'yes')::integer, 4, 'a new place keeps everyone''s yes');

-- A portal change since the last sync, then a new time in the calendar:
-- the calendar wins, the conflict is noted, and every place is asked again.
update public.sessions set changed_at = '2030-01-01T00:06:00Z' where id = 'cccccccc-0000-4000-8000-0000000000c1';
set local role service_role;
select is(public.record_calendar(format($$[
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "synced_at": "2030-01-01T00:10:00Z", "event_id": "ev-c1",
   "calendar": {"starts_at": %s, "ends_at": %s}}
]$$, to_jsonb(now() + interval '3 days'), to_jsonb(now() + interval '3 days 2 hours'))::jsonb) ->> 'conflicts', '1',
  'a calendar edit over a portal change counts as a conflict');
reset role;
select ok((select calendar_conflict_at is not null and starts_at = now() + interval '3 days'
  from public.sessions where id = 'cccccccc-0000-4000-8000-0000000000c1'), 'the calendar''s time stands, with the conflict noted');
select is((select array_agg(place order by place) from public.session_people
  where session_id = 'cccccccc-0000-4000-8000-0000000000c1' and answer = 'asked'),
  array['leader', 'second_mentor', 'subject_mentor'], 'a new time asks every place again; joined mentors stay');

-- A bad time from the calendar is ignored.
set local role service_role;
select lives_ok($$select public.record_calendar('[{"id": "cccccccc-0000-4000-8000-0000000000c1",
  "synced_at": "2030-01-01T00:15:00Z", "calendar": {"starts_at": "2030-01-02T10:00:00Z", "ends_at": "2030-01-02T09:00:00Z"}}]')$$,
  'an event ending before it starts doesn''t throw');
reset role;
select is((select starts_at from public.sessions where id = 'cccccccc-0000-4000-8000-0000000000c1'), now() + interval '3 days',
  'and doesn''t change the session''s time');

-- Deleted in the calendar: the session is cancelled.
set local role service_role;
select is(public.record_calendar($$[
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "synced_at": "2030-01-01T00:20:00Z", "deleted": true}
]$$) ->> 'cancelled', '1', 'an event deleted in the calendar cancels its session');
reset role;

select * from finish();
rollback;
