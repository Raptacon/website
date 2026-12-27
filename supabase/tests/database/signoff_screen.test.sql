-- What the sign-off screen reads: my_signoff_skills and signoff_people.
-- Starts from the invented seed people (Riley: mentor; Avery: student;
-- Jordan: student, programming lead; Casey: mentor and Jordan's parent);
-- lists are limited to them, since a local seed.local.sql can add people.
-- Everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000009', 'stranger@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, tree_name, roles, verify_method, verify_by, requires, safety, sort_order, parts) values
  ('t-prereq', 'Prerequisite', 'Test', array['student'], 'signoff', '{"role": "mentor"}', '{}', false, 900, 0),
  ('t-any-mentor', 'Any mentor item', 'Test', array['student'], 'signoff', '{"role": "mentor"}', array['t-prereq'], false, 901, 0),
  ('t-lead-safety', 'Lead mentor safety item', 'Test', array['student'], 'signoff', '{"role": "lead-mentor"}', '{}', true, 902, 0),
  ('t-lead-only', 'Lead mentor item', 'Test', array['student'], 'signoff', '{"role": "lead-mentor"}', '{}', false, 903, 0),
  ('t-parts', 'Item with parts', 'Test', array['student'], 'signoff', null, '{}', false, 904, 2),
  ('t-mentors', 'Mentor-only item', 'Test', array['mentor'], 'signoff', '{"role": "mentor"}', '{}', false, 905, 0);
insert into public.skill_parts (item_id, id, name, sort_order, verify_by) values
  ('t-parts', 'a', 'Part A', 0, '{"role": "subteam-lead", "tree": "programming"}'),
  ('t-parts', 'b', 'Part B', 1, '{"role": "lead-mentor"}');
insert into public.skill_status (person_id, item_id, status) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 't-prereq', 'complete'),
  ('aaaaaaaa-0000-4000-8000-000000000001', 't-any-mentor', 'complete');
-- Only this test's items, so seed items don't shift the results.
create temporary view my_test_skills as
  select s from jsonb_array_elements(public.my_signoff_skills() -> 'skills') s
  where s ->> 'id' like 't-%';
grant select on my_test_skills to authenticated;

-- Signed out: nothing.
set local role anon;
select throws_ok('select public.my_signoff_skills()', '42501', null, 'signed out: cannot list sign-off skills');
select throws_ok($$select public.signoff_people('t-any-mentor')$$, '42501', null, 'signed out: cannot list people');
reset role;

-- Signed in but not linked: an empty, disabled list.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000009", "role": "authenticated"}';
select is(public.my_signoff_skills(), '{"enabled": false, "skills": []}'::jsonb, 'unlinked: nothing to sign off');
reset role;

-- Riley, a mentor.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is((public.my_signoff_skills() ->> 'enabled')::boolean, false, 'before release: the screen is off');
select results_eq(
  $$select s ->> 'id', (s ->> 'can_pass')::boolean, (s ->> 'can_revoke')::boolean from my_test_skills order by 1$$,
  $$values ('t-any-mentor', true, true), ('t-lead-safety', false, true), ('t-mentors', true, true), ('t-prereq', true, true)$$,
  'mentor: any-mentor items to pass, a safety item to revoke, not lead-mentor-only items'
);
select results_eq(
  $$select p ->> 'name', p ->> 'status', p -> 'missing' from jsonb_array_elements(public.signoff_people('t-any-mentor')) p
    where p ->> 'id' like 'aaaaaaaa-%'$$,
  $$values ('Avery Quinn', 'complete', '[]'::jsonb), ('Jordan Blake', 'todo', '["Prerequisite"]'::jsonb)$$,
  'mentor: the students the item is for, with status and missing prerequisites'
);
select results_eq(
  $$select p ->> 'name' from jsonb_array_elements(public.signoff_people('t-mentors')) p
    where p ->> 'id' like 'aaaaaaaa-%'$$,
  $$values ('Casey Blake')$$,
  'mentor: a mentor-only item lists other mentors, not themselves'
);
select throws_like(
  $$select public.signoff_people('t-lead-only')$$,
  '%signoff refused (not-allowed)%', 'mentor: cannot list people for a skill they cannot sign off'
);
reset role;

-- Casey, a mentor and Jordan's parent: Jordan is marked as their child.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select results_eq(
  $$select p ->> 'name', (p ->> 'own_child')::boolean from jsonb_array_elements(public.signoff_people('t-any-mentor')) p
    where p ->> 'id' like 'aaaaaaaa-%'$$,
  $$values ('Avery Quinn', false), ('Jordan Blake', true)$$,
  'parent and mentor: their own child is marked'
);
reset role;

-- Jordan, a student programming lead: only the part a programming lead may pass.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select results_eq(
  $$select s ->> 'id', s -> 'parts' from my_test_skills$$,
  $$values ('t-parts', '[{"id": "a", "name": "Part A", "can_pass": true}, {"id": "b", "name": "Part B", "can_pass": false}]'::jsonb)$$,
  'student lead: the item with a part they may pass, each part marked'
);
select results_eq(
  $$select p ->> 'name' from jsonb_array_elements(public.signoff_people('t-parts')) p
    where p ->> 'id' like 'aaaaaaaa-%'$$,
  $$values ('Avery Quinn')$$,
  'student lead: can list the students for a skill they may sign off'
);
reset role;

-- Avery, a student without a role: nothing.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select is_empty('select 1 from my_test_skills', 'student: nothing to sign off');
select throws_like(
  $$select public.signoff_people('t-any-mentor')$$,
  '%signoff refused (not-allowed)%', 'student: cannot list people'
);
reset role;

-- Once signed-in users may record sign-offs, the screen turns on.
grant execute on function public.record_signoffs(text, uuid[], text, text, text, text, text) to authenticated;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is((public.my_signoff_skills() ->> 'enabled')::boolean, true, 'after release: the screen is on');
reset role;

select * from finish();
rollback;
