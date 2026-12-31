-- "Asked of you": the upcoming sessions someone was asked for or said yes
-- to, with where every place stands. Starts from the invented seed people;
-- everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

-- Jordan (programming lead) asks Avery (student, passed Git basics) to lead
-- Git day, Riley (programming mentor) to be its subject mentor and Casey
-- (mentor, CCSD volunteer) to be the second mentor, at the school.
insert into public.roles (id, name, category, role, tree) values
  ('subteam-mentor:programming', 'Programming mentor', 'subteam-mentor', 'subteam-mentor', 'programming'),
  ('ccsd-volunteer', 'CCSD volunteer', 'condition', 'ccsd-volunteer', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000005', 'subteam-mentor:programming'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'ccsd-volunteer')
on conflict do nothing;
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, roles, verify_method, verify_by) values
  ('t-git-pr', 'Pull requests', array['student'], 'signoff', '{"role": "subteam-mentor", "tree": "programming"}');
insert into public.catalog_sessions (id, name, tree_id, summary, run_by, subject_mentor, signs_off) values
  ('git-day', 'Git day', 'programming', 'Git from the beginning.',
   '{"any_of": [{"role": "subteam-mentor", "tree": "programming"}, {"passed": ["base-git"], "role": "student"}]}',
   '{"role": "subteam-mentor", "tree": "programming"}', '[{"item": "t-git-pr"}]');

select ok(not has_function_privilege('anon', 'public.my_session_places()', 'execute'),
  'signed out: nothing asked of anyone');

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select public.request_session('skill', now() + interval '2 days', now() + interval '2 days 2 hours', 'Shop', true,
  'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005',
  'aaaaaaaa-0000-4000-8000-000000000004', catalog_session_id => 'git-day');
select is(public.my_session_places(), '[]'::jsonb, 'requesting without a place: nothing asked of you');
reset role;

-- Riley, asked to be the subject mentor.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is(
  (select jsonb_build_object('title', e ->> 'title', 'state', e ->> 'state', 'requested_by', e ->> 'requested_by',
     'requested_by_me', e -> 'requested_by_me', 'at_school', e -> 'at_school', 'mine', e -> 'mine')
   from jsonb_array_elements(public.my_session_places()) e),
  '{"title": "Git day", "state": "requested", "requested_by": "Jordan Blake", "requested_by_me": false,
    "at_school": true, "mine": [{"place": "subject_mentor", "answer": "asked"}]}'::jsonb,
  'a mentor sees what they were asked for, by whom');
select is(
  (select jsonb_agg(p - 'answer') from jsonb_array_elements(public.my_session_places() -> 0 -> 'people') p),
  '[{"place": "leader", "name": "Avery Quinn", "ccsd": false, "me": false},
    {"place": "subject_mentor", "name": "Riley Park", "ccsd": false, "me": true},
    {"place": "second_mentor", "name": "Casey Blake", "ccsd": true, "me": false}]'::jsonb,
  'and every place, with names a lead could not otherwise read and who holds the keys');
select public.answer_session((public.my_session_places() -> 0 ->> 'id')::uuid, 'subject_mentor', 'yes');
select is(public.my_session_places() -> 0 -> 'mine', '[{"place": "subject_mentor", "answer": "yes"}]'::jsonb,
  'after a yes it stays, so they can drop out');
reset role;

-- Casey says no: it leaves their list, and Riley's list no longer names them.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select public.answer_session((public.my_session_places() -> 0 ->> 'id')::uuid, 'second_mentor', 'no');
select is(public.my_session_places(), '[]'::jsonb, 'a no takes it off your list');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select ok(not (public.my_session_places() -> 0 -> 'people') @> '[{"name": "Casey Blake"}]'::jsonb,
  'and someone who said no is no longer listed in a place');
-- Riley drops out.
select public.answer_session((public.my_session_places() -> 0 ->> 'id')::uuid, 'subject_mentor', 'no');
select is(public.my_session_places(), '[]'::jsonb, 'dropping out takes it off your list');
reset role;

-- Morgan, a parent, was asked nothing.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(public.my_session_places(), '[]'::jsonb, 'someone asked nothing sees nothing');
reset role;

select * from finish();
rollback;
