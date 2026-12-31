-- "Coming up": confirmed sessions for every active member, with who runs
-- them, the plan, what they sign off and how that fits a student, and RSVPs.
-- Starts from the invented seed people; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

-- Jordan (programming lead) requests Git day: Avery (student, passed Git
-- basics) leads, Riley (programming mentor) and Casey (mentor, CCSD
-- volunteer) are its mentors, at the school.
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
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, tree_id, tree_name, roles, verify_method, verify_by, requires) values
  ('t-git-pr', 'Pull requests', 'programming', 'Programming', array['student'], 'signoff',
   '{"role": "subteam-mentor", "tree": "programming"}', array['base-git']);
insert into public.catalog_sessions (id, name, tree_id, summary, run_by, subject_mentor, plan, signs_off) values
  ('git-day', 'Git day', 'programming', 'Git from the beginning.',
   '{"any_of": [{"role": "subteam-mentor", "tree": "programming"}, {"passed": ["base-git"], "role": "student"}]}',
   '{"role": "subteam-mentor", "tree": "programming"}',
   '[{"step": "Clone and branch", "minutes": 30, "training": []}, {"step": "Open a pull request", "minutes": 45}]',
   '[{"item": "t-git-pr"}]');

select ok(not has_function_privilege('anon', 'public.coming_up_sessions()', 'execute'),
  'signed out: nothing coming up');

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select public.request_session('skill', now() + interval '2 days', now() + interval '2 days 2 hours', 'Shop', true,
  'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005',
  'aaaaaaaa-0000-4000-8000-000000000004', catalog_session_id => 'git-day');
select is(public.coming_up_sessions(), '[]'::jsonb, 'nothing shows before every place says yes');
reset role;

-- Every place says yes.
select set_config('test.session', (select id::text from public.sessions where catalog_session_id = 'git-day'), true);
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select public.answer_session(current_setting('test.session')::uuid, 'leader', 'yes');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select public.answer_session(current_setting('test.session')::uuid, 'subject_mentor', 'yes');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select public.answer_session(current_setting('test.session')::uuid, 'second_mentor', 'yes');
reset role;

-- Jordan, a student who hasn't passed Git basics.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select is(
  (select jsonb_build_object('title', e ->> 'title', 'tree_name', e ->> 'tree_name', 'summary', e ->> 'summary',
     'leader', e ->> 'leader', 'mentors', e -> 'mentors', 'plan', e -> 'plan', 'signs_off', e -> 'signs_off')
   from jsonb_array_elements(public.coming_up_sessions()) e),
  '{"title": "Git day", "tree_name": "Programming", "summary": "Git from the beginning.", "leader": "Avery Quinn",
    "mentors": [{"name": "Riley Park", "place": "subject_mentor"}, {"name": "Casey Blake", "place": "second_mentor"}],
    "plan": [{"step": "Clone and branch", "minutes": 30}, {"step": "Open a pull request", "minutes": 45}],
    "signs_off": [{"item": "t-git-pr", "name": "Pull requests"}]}'::jsonb,
  'once confirmed, members see who runs it, the plan and what it signs off');
select is(public.coming_up_sessions() -> 0 -> 'fit', '{"fit": "not_ready", "missing": ["Git basics"]}'::jsonb,
  'a student sees how it fits them');
select is(public.coming_up_sessions() -> 0 -> 'runs', 'false'::jsonb, 'and that they are not running it');
select public.rsvp_session(current_setting('test.session')::uuid, 'yes');
select is((select jsonb_build_object('rsvp', e -> 'rsvp', 'going', e -> 'going')
  from jsonb_array_elements(public.coming_up_sessions()) e), '{"rsvp": "yes", "going": 1}'::jsonb,
  'an RSVP shows, and counts');
reset role;

-- Avery, its leader.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select is(public.coming_up_sessions() -> 0 -> 'runs', 'true'::jsonb, 'whoever fills a place runs it');
reset role;

-- Morgan, a parent.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(public.coming_up_sessions() -> 0 -> 'fit', 'null'::jsonb, 'a parent sees it, with no fit of their own');
reset role;

-- Cancelled, or someone inactive: nothing.
update public.sessions set cancelled_at = now() where id = current_setting('test.session')::uuid;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select is(public.coming_up_sessions(), '[]'::jsonb, 'a cancelled session leaves Coming up');
reset role;
update public.sessions set cancelled_at = null where id = current_setting('test.session')::uuid;
update public.people set status = 'inactive' where id = 'aaaaaaaa-0000-4000-8000-000000000003';
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(public.coming_up_sessions(), '[]'::jsonb, 'someone inactive sees nothing');
reset role;

select * from finish();
rollback;
