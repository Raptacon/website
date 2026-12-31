-- The Discord sync's functions: which sessions it sees, with whom to name
-- and ping, and recording what it posted. Starts from the invented seed
-- people; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

select ok(not has_function_privilege('authenticated', 'public.discord_sessions()', 'execute'),
  'signed-in users cannot read the Discord sync''s list');
select ok(not has_function_privilege('authenticated', 'public.record_discord(jsonb)', 'execute'),
  'signed-in users cannot record Discord posts');

-- Sessions: confirmed (c1), a request (a1), ended long ago (b1), cancelled
-- with a post (d1), cancelled before anything was posted (e1).
insert into public.sessions (id, kind, title, subteam, subject_mentor_rule, starts_at, ends_at, place, at_school,
  requested_by, confirmed_at, cancelled_at, discord_message_id) values
  ('cccccccc-0000-4000-8000-0000000000c1', 'work', 'Design the shooter', 'design', '{}', now() + interval '1 day',
   now() + interval '1 day 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', now(), null, null),
  ('cccccccc-0000-4000-8000-0000000000a1', 'work', 'Wire the panel', 'electronics', '{}', now() + interval '1 day',
   now() + interval '1 day 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', null, null, null),
  ('cccccccc-0000-4000-8000-0000000000b1', 'work', 'Long over', 'design', '{}', now() - interval '3 days',
   now() - interval '3 days' + interval '2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005',
   now() - interval '5 days', null, 'm-old'),
  ('cccccccc-0000-4000-8000-0000000000d1', 'work', 'Called off', 'design', '{}', now() + interval '2 days',
   now() + interval '2 days 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', now(), now(), 'm-d1'),
  ('cccccccc-0000-4000-8000-0000000000e1', 'work', 'Never posted', 'design', '{}', now() + interval '2 days',
   now() + interval '2 days 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', null, now(), null);
insert into public.session_people (session_id, person_id, place, answer, answered_at) values
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000002', 'leader', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000005', 'subject_mentor', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000004', 'second_mentor', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000a1', 'aaaaaaaa-0000-4000-8000-000000000005', 'subject_mentor', 'asked', null),
  ('cccccccc-0000-4000-8000-0000000000a1', 'aaaaaaaa-0000-4000-8000-000000000004', 'second_mentor', 'no', now())
on conflict do nothing;
insert into public.session_rsvps (session_id, person_id, answer, answered_at) values
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000001', 'yes', now()),
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000003', 'no', now());

set local role service_role;
select set_eq(
  $$select e ->> 'title' from jsonb_array_elements(public.discord_sessions()) e$$,
  array['Wire the panel', 'Design the shooter', 'Called off'],
  'the sync sees upcoming sessions, requests included, and cancelled ones with a post'
);
select is(
  (select jsonb_build_object('state', e ->> 'state', 'confirmed', e -> 'confirmed', 'subteam', e ->> 'subteam')
   from jsonb_array_elements(public.discord_sessions()) e where e ->> 'id' = 'cccccccc-0000-4000-8000-0000000000a1'),
  '{"state": "requested", "confirmed": false, "subteam": "electronics"}'::jsonb,
  'with its state and subteam'
);
select is(
  (select jsonb_agg(p ->> 'place') from jsonb_array_elements(public.discord_sessions()) e,
     jsonb_array_elements(e -> 'places') p where e ->> 'id' = 'cccccccc-0000-4000-8000-0000000000a1'),
  '["subject_mentor"]'::jsonb, 'a place someone said no to isn''t named'
);
select is(
  (select e -> 'rsvps' from jsonb_array_elements(public.discord_sessions()) e
   where e ->> 'id' = 'cccccccc-0000-4000-8000-0000000000c1'),
  (select jsonb_build_array(roster_key) from public.people where id = 'aaaaaaaa-0000-4000-8000-000000000001'),
  'RSVPs are those who said yes, by roster key'
);

-- Posting the request, then the confirmed session with its thread.
select is(public.record_discord($$[
  {"id": "cccccccc-0000-4000-8000-0000000000a1", "request_message_id": "m-a1", "posted": {"asked": ["k5"]}},
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "message_id": "m-c1", "thread_id": "t-c1",
   "posted": {"state": "confirmed", "place": "Shop"}},
  {"id": "cccccccc-0000-4000-8000-0000000000ee", "message_id": "m-none", "posted": {}},
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "posted": null}
]$$), '{"recorded": 2}'::jsonb, 'records posts; an unknown session or a missing snapshot is skipped');
reset role;
select is(
  (select jsonb_build_object('m', discord_message_id, 't', discord_thread_id, 'posted', discord_posted)
   from public.sessions where id = 'cccccccc-0000-4000-8000-0000000000c1'),
  '{"m": "m-c1", "t": "t-c1", "posted": {"state": "confirmed", "place": "Shop"}}'::jsonb,
  'the session keeps its message, thread and what was posted'
);

-- A later post keeps the IDs and replaces the snapshot.
set local role service_role;
select public.record_discord($$[
  {"id": "cccccccc-0000-4000-8000-0000000000c1", "message_id": "m-other", "posted": {"state": "confirmed", "place": "Room 112"}}
]$$);
reset role;
select is(
  (select jsonb_build_object('m', discord_message_id, 'place', discord_posted ->> 'place')
   from public.sessions where id = 'cccccccc-0000-4000-8000-0000000000c1'),
  '{"m": "m-c1", "place": "Room 112"}'::jsonb, 'a message ID once set is kept'
);

-- Once its cancellation is posted, a cancelled session drops out.
set local role service_role;
select public.record_discord($$[
  {"id": "cccccccc-0000-4000-8000-0000000000d1", "posted": {"cancelled": true}}
]$$);
select ok(not exists (select 1 from jsonb_array_elements(public.discord_sessions()) e
  where e ->> 'id' = 'cccccccc-0000-4000-8000-0000000000d1'), 'a posted cancellation drops out');
select throws_like($$select public.record_discord('{}')$$, '%record_discord takes a list%', 'the payload is a list');
reset role;

select * from finish();
rollback;
