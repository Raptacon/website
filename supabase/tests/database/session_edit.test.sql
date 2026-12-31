-- Correcting a session from its page: who may, who can fill each place, a
-- new time asking everyone again, asking someone else, and cancelling.
-- Starts from the invented seed people plus one invented mentor; everything
-- rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

-- Jordan (programming lead) requests Git day away from the school: Avery
-- (student, passed Git basics) leads, Riley (programming mentor) is the
-- subject mentor, Casey (mentor) the second mentor. Drew is another mentor.
insert into public.people (id, roster_key, display_name) values
  ('aaaaaaaa-0000-4000-8000-000000000007', 'adult:drew-hale', 'Drew Hale');
insert into public.memberships (person_id, kind) values ('aaaaaaaa-0000-4000-8000-000000000007', 'mentor');
insert into public.roles (id, name, category, role, tree) values
  ('subteam-mentor:programming', 'Programming mentor', 'subteam-mentor', 'subteam-mentor', 'programming')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000005', 'subteam-mentor:programming')
on conflict do nothing;
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, roles, verify_method, verify_by) values
  ('t-git-pr', 'Pull requests', array['student'], 'signoff', '{"role": "subteam-mentor", "tree": "programming"}');
insert into public.catalog_sessions (id, name, tree_id, run_by, subject_mentor, signs_off) values
  ('git-day', 'Git day', 'programming',
   '{"any_of": [{"role": "subteam-mentor", "tree": "programming"}, {"passed": ["base-git"], "role": "student"}]}',
   '{"role": "subteam-mentor", "tree": "programming"}', '[{"item": "t-git-pr"}]');

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select set_config('test.session', public.request_session('skill', now() + interval '2 days',
  now() + interval '2 days 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000001',
  'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000004',
  catalog_session_id => 'git-day')::text, true);
select is(public.session_page(current_setting('test.session')::uuid) -> 'manages', 'true'::jsonb,
  'whoever requested it manages it');
select ok(public.session_page(current_setting('test.session')::uuid) -> 'candidates' -> 'subject_mentor'
  @> '[{"name": "Riley Park"}]'::jsonb, 'and sees who may fill each place');
select ok(not public.session_page(current_setting('test.session')::uuid) -> 'candidates' -> 'subject_mentor'
  @> '[{"name": "Drew Hale"}]'::jsonb, 'only those who qualify');
reset role;

-- Riley says yes, but doesn't manage it.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select public.answer_session(current_setting('test.session')::uuid, 'subject_mentor', 'yes');
select is(
  (select jsonb_build_object('manages', p -> 'manages', 'candidates', p -> 'candidates')
   from public.session_page(current_setting('test.session')::uuid) p),
  '{"manages": false, "candidates": null}'::jsonb, 'someone in a place doesn''t manage it');
select throws_like($$select public.cancel_session(current_setting('test.session')::uuid)$$,
  '%session refused (not-allowed)%', 'nor can they cancel it');
reset role;

-- Jordan moves it a day later: Riley is asked again.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select public.change_session(current_setting('test.session')::uuid, now() + interval '3 days',
  now() + interval '3 days 2 hours', 'Shop, programming tables', 'Bring a laptop.', 12);
select is(
  (select jsonb_build_object('place', p ->> 'place', 'note', p ->> 'note', 'capacity', p -> 'capacity',
     'riley', (select e ->> 'answer' from jsonb_array_elements(p -> 'places') e where e ->> 'place' = 'subject_mentor'))
   from public.session_page(current_setting('test.session')::uuid) p),
  '{"place": "Shop, programming tables", "note": "Bring a laptop.", "capacity": 12, "riley": "asked"}'::jsonb,
  'a change shows on the page, and a new time asks everyone again');
-- Casey hasn't answered: Jordan asks Drew instead.
select public.ask_session_person(current_setting('test.session')::uuid, 'second_mentor',
  'aaaaaaaa-0000-4000-8000-000000000007');
select is(
  (select e ->> 'name' from jsonb_array_elements(public.session_page(current_setting('test.session')::uuid) -> 'places') e
   where e ->> 'place' = 'second_mentor'),
  'Drew Hale', 'asking someone else replaces who hasn''t answered');
select public.cancel_session(current_setting('test.session')::uuid);
select is(
  (select jsonb_build_object('cancelled', p -> 'cancelled', 'state', p ->> 'state')
   from public.session_page(current_setting('test.session')::uuid) p),
  '{"cancelled": true, "state": "cancelled"}'::jsonb, 'whoever requested it can cancel it');
select throws_like($$select public.change_session(current_setting('test.session')::uuid, now() + interval '4 days',
  now() + interval '4 days 1 hour', 'Shop')$$, '%session refused (closed)%', 'a cancelled session can''t change');
reset role;

select * from finish();
rollback;
