-- sync_sessions: the catalog's sessions and recent check-ins from the
-- onboarding sync. Starts from the invented seed people; everything rolls
-- back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

select ok(not has_function_privilege('authenticated', 'public.sync_sessions(jsonb)', 'execute'),
  'signed-in users cannot call sync_sessions');
select ok(not has_function_privilege('anon', 'public.sync_sessions(jsonb)', 'execute'),
  'signed-out visitors cannot call sync_sessions');

set local role service_role;
select is((public.sync_sessions($${
  "sessions": [
    {"id": "s-welcome", "name": "Welcome", "tree_id": "baseline", "sort_order": 0,
     "run_by": {"role": "lead-mentor"}, "subject_mentor": {"role": "mentor"},
     "signs_off": [{"item": "base-git", "part": ""}]},
    {"id": "s-drill", "name": "Drill", "tree_id": "programming", "sort_order": 1, "after": ["s-welcome"],
     "subject_mentor": {"role": "subteam-mentor", "tree": "programming"},
     "signs_off": [{"item": "prog-debugging", "part": "step1"}]}
  ]
}$$) ->> 'catalog_sessions')::integer, 2, 'the catalog sessions are stored');
reset role;
select is((select after from public.catalog_sessions where id = 's-drill'), array['s-welcome'],
  'a session keeps what it comes after');
select is((select signs_off -> 0 ->> 'part' from public.catalog_sessions where id = 's-drill'), 'step1',
  'a session keeps the parts it signs off');
select is((select run_by from public.catalog_sessions where id = 's-drill'), null, 'a missing run_by stays null');

-- A scheduled session of a session the catalog later drops is only unlinked.
insert into public.sessions (id, kind, catalog_session_id, title, subject_mentor_rule, starts_at, ends_at, place,
  at_school, requested_by)
values ('cccccccc-0000-4000-8000-000000000001', 'skill', 's-drill', 'Drill', '{"role": "mentor"}',
  now() + interval '1 day', now() + interval '1 day 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005');
set local role service_role;
select is((public.sync_sessions('{"sessions": [{"id": "s-welcome", "name": "Welcome"}]}') ->> 'catalog_sessions')::integer,
  1, 'a session no longer in the catalog goes');
select is((public.sync_sessions('{}') ->> 'catalog_sessions')::integer, 1,
  'a sync without sessions leaves them as they are');
select throws_ok($$select public.sync_sessions('{"sessions": {}}')$$, 'P0001', 'sessions must be a list',
  'sessions must be a list');
reset role;
select is((select catalog_session_id from public.sessions where id = 'cccccccc-0000-4000-8000-000000000001'), null,
  'its scheduled session stays, unlinked');

-- Check-ins: replaced from checkins_since on; older ones stay.
insert into public.checkins (person_id, checked_in_at, checked_out_at) values
  ('aaaaaaaa-0000-4000-8000-000000000001', '2026-11-01T18:00:00Z', '2026-11-01T21:00:00Z'),
  ('aaaaaaaa-0000-4000-8000-000000000001', '2026-12-20T18:00:00Z', null);
set local role service_role;
select is(public.sync_sessions($${
  "checkins_since": "2026-12-15T00:00:00Z",
  "checkins": [
    {"roster_key": "student:avery-quinn", "checked_in_at": "2026-12-21T18:00:00Z", "checked_out_at": "2026-12-21T20:30:00Z"},
    {"roster_key": "student:jordan-blake", "checked_in_at": "2026-12-21T18:05:00Z", "checked_out_at": null},
    {"roster_key": "nobody", "checked_in_at": "2026-12-21T18:10:00Z", "checked_out_at": null}
  ]
}$$) - 'catalog_sessions', '{"checkins": 2, "checkins_skipped": 1}'::jsonb,
  'check-ins of people in the portal are stored; others are skipped');
reset role;
select results_eq(
  $$select checked_in_at from public.checkins
    where person_id = 'aaaaaaaa-0000-4000-8000-000000000001' order by 1$$,
  $$values ('2026-11-01T18:00:00Z'::timestamptz), ('2026-12-21T18:00:00Z'::timestamptz)$$,
  'check-ins since the window start are replaced; older ones stay'
);

select * from finish();
rollback;
