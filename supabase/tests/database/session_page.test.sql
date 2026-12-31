-- A session's own page and its run screen: who sees what, who came (from
-- check-ins and RSVPs), where each student stands on its skills, and that
-- attendance and sign-offs show once recorded. Starts from the invented seed
-- people; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

-- Riley (programming mentor) leads Git day and is its subject mentor, Casey
-- (mentor, CCSD volunteer) is the second mentor, at the school. Avery
-- (student, passed Git basics) said they'd come; Jordan (student, hasn't)
-- checked in.
insert into public.roles (id, name, category, role, tree) values
  ('subteam-mentor:programming', 'Programming mentor', 'subteam-mentor', 'subteam-mentor', 'programming'),
  ('ccsd-volunteer', 'CCSD volunteer', 'condition', 'ccsd-volunteer', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000005', 'subteam-mentor:programming'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'ccsd-volunteer')
on conflict do nothing;
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, tree_id, tree_name, roles, verify_method, verify_by, requires) values
  ('t-git-pr', 'Pull requests', 'programming', 'Programming', array['student'], 'signoff',
   '{"role": "subteam-mentor", "tree": "programming"}', array['base-git']);
insert into private.skill_catalog (only_row, season, version) values (true, '2026-27', 'test')
on conflict (only_row) do update set season = excluded.season, version = excluded.version;
insert into public.catalog_sessions (id, name, tree_id, summary, run_by, subject_mentor, plan, signs_off) values
  ('git-day', 'Git day', 'programming', 'Git from the beginning.',
   '{"role": "subteam-mentor", "tree": "programming"}', '{"role": "subteam-mentor", "tree": "programming"}',
   '[{"step": "Clone and branch", "minutes": 30}]', '[{"item": "t-git-pr"}]');

select ok(not has_function_privilege('anon', 'public.session_page(uuid)', 'execute'),
  'signed out: no session pages');

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select set_config('test.session', public.request_session('skill', now() + interval '1 day',
  now() + interval '1 day 2 hours', 'Shop', true, 'aaaaaaaa-0000-4000-8000-000000000005',
  'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000004',
  catalog_session_id => 'git-day')::text, true);
reset role;

-- Morgan, a parent: not until it's confirmed.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(public.session_page(current_setting('test.session')::uuid), null, 'nobody else sees a request');
reset role;

-- Casey says yes, Avery RSVPs, and it starts ten minutes ago; Jordan and
-- Riley checked in.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select public.answer_session(current_setting('test.session')::uuid, 'second_mentor', 'yes');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select public.rsvp_session(current_setting('test.session')::uuid, 'yes');
reset role;
update public.sessions set starts_at = now() - interval '10 minutes', ends_at = now() + interval '110 minutes'
where id = current_setting('test.session')::uuid;
insert into public.checkins (person_id, checked_in_at) values
  ('aaaaaaaa-0000-4000-8000-000000000002', now() - interval '15 minutes'),
  ('aaaaaaaa-0000-4000-8000-000000000005', now() - interval '20 minutes');

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(
  (select jsonb_build_object('runs', p -> 'runs', 'people', p -> 'people', 'others', p -> 'others',
     'plan', p -> 'plan') from public.session_page(current_setting('test.session')::uuid) p),
  '{"runs": false, "people": null, "others": null, "plan": [{"step": "Clone and branch", "minutes": 30}]}'::jsonb,
  'once confirmed a member sees what it is, but not who came');
reset role;

-- Riley runs it.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is(
  (select jsonb_build_object('runs', p -> 'runs', 'open', p -> 'open', 'items', p -> 'items')
   from public.session_page(current_setting('test.session')::uuid) p),
  '{"runs": true, "open": true, "items": [{"item": "t-git-pr", "part": "", "name": "Pull requests", "can_sign": true}]}'::jsonb,
  'whoever runs it can record now, and sees which skills they can sign');
select ok(
  (select (e ->> 'checked_in_at') is not null from jsonb_array_elements(
    public.session_page(current_setting('test.session')::uuid) -> 'places') e
   where e ->> 'place' = 'subject_mentor'),
  'a mentor''s check-in shows by their place');
select is(
  (select jsonb_agg(jsonb_build_object('name', e ->> 'name', 'rsvp', e -> 'rsvp',
     'checked_in', (e ->> 'checked_in_at') is not null, 'here', e -> 'here', 'items', e -> 'items'))
   from jsonb_array_elements(public.session_page(current_setting('test.session')::uuid) -> 'people') e),
  '[{"name": "Avery Quinn", "rsvp": "yes", "checked_in": false, "here": false,
     "items": [{"status": "ready", "missing": [], "recorded": null}]},
    {"name": "Jordan Blake", "rsvp": null, "checked_in": true, "here": false,
     "items": [{"status": "blocked", "missing": ["Git basics"], "recorded": null}]}]'::jsonb,
  'students who said they''d come or checked in, with where they stand on each skill');
select is(public.session_page(current_setting('test.session')::uuid) -> 'others', '[]'::jsonb,
  'and the other students, to add someone');
select is(public.confirm_attendance(current_setting('test.session')::uuid,
  array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[]), 1, 'attendance is confirmed');
select public.record_session_signoffs(current_setting('test.session')::uuid, 't-git-pr',
  array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed');
select is(
  (select jsonb_build_object('here', e -> 'here', 'recorded', e -> 'items' -> 0 -> 'recorded')
   from jsonb_array_elements(public.session_page(current_setting('test.session')::uuid) -> 'people') e
   where e ->> 'name' = 'Avery Quinn'),
  '{"here": true, "recorded": "passed"}'::jsonb,
  'the page shows who was marked here and what was recorded at the session');
reset role;

-- Casey, the second mentor, runs it too but can't sign a programming skill.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select is(public.session_page(current_setting('test.session')::uuid) -> 'items' -> 0 -> 'can_sign', 'false'::jsonb,
  'someone running it whose rule doesn''t cover a skill can''t sign it');
select ok(jsonb_array_length(public.session_page(current_setting('test.session')::uuid) -> 'people') = 2,
  'but still sees who came, to confirm attendance');
reset role;

select * from finish();
rollback;
