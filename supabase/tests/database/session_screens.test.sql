-- The sessions page's reads: the catalog with who it fits, and who may fill
-- each place. Starts from the invented seed people plus one invented
-- mentor; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(16);

-- Avery (student, passed Git basics), Jordan (student, programming lead),
-- Morgan (parent), Casey (mentor, CCSD volunteer), Riley (programming
-- mentor), Drew (mentor).
insert into public.people (id, roster_key, display_name) values
  ('aaaaaaaa-0000-4000-8000-000000000007', 'adult:drew-hale', 'Drew Hale');
insert into public.memberships (person_id, kind) values ('aaaaaaaa-0000-4000-8000-000000000007', 'mentor');
insert into public.roles (id, name, category, role, tree) values
  ('subteam-mentor:programming', 'Programming mentor', 'subteam-mentor', 'subteam-mentor', 'programming'),
  ('ccsd-volunteer', 'CCSD volunteer', 'condition', 'ccsd-volunteer', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000005', 'subteam-mentor:programming'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'ccsd-volunteer');
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, tree_id, tree_name, roles, verify_method, verify_by, requires, sort_order) values
  ('t-git-pr', 'Pull requests', 'programming', 'Programming', array['student'], 'signoff',
   '{"role": "subteam-mentor", "tree": "programming"}', array['base-git'], 900);
insert into public.catalog_sessions (id, name, tree_id, sort_order, after, run_by, subject_mentor, signs_off) values
  ('s-welcome', 'Welcome', 'baseline', 0, '{}', '{"role": "lead-mentor"}', '{"role": "mentor"}', '[{"item": "onb-handbook"}]'),
  ('s-git-day', 'Git day', 'programming', 1, array['s-welcome'],
   '{"any_of": [{"role": "subteam-mentor", "tree": "programming"}, {"passed": ["base-git"], "role": "student"}]}',
   '{"role": "subteam-mentor", "tree": "programming"}', '[{"item": "t-git-pr"}]');

select ok(not has_function_privilege('anon', 'public.my_session_catalog()', 'execute'),
  'signed out: no session catalog');

-- Morgan, a parent: nothing.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(public.my_session_catalog(), '{"can_request": false, "is_lead_mentor": false, "sessions": [], "subteams": []}'::jsonb,
  'someone who cannot request sessions gets nothing');
select throws_like($$select public.session_candidates('s-git-day')$$, '%session refused (requester)%',
  'nor the people for a session');
select ok(not public.can_request_sessions(), 'and no link to the sessions page');
reset role;

-- Riley, a programming mentor.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select ok(public.can_request_sessions(), 'a mentor gets the link to the sessions page');
select is((select jsonb_agg(e ->> 'id') from jsonb_array_elements(public.my_session_catalog() -> 'sessions') e),
  '["s-welcome", "s-git-day"]'::jsonb, 'the catalog''s sessions, in order');
select is((select jsonb_build_object('ready', e -> 'ready', 'not_ready', e -> 'not_ready', 'done', e -> 'done',
    'after', e -> 'after' -> 0 ->> 'name', 'signs', e -> 'signs_off' -> 0 ->> 'name')
  from jsonb_array_elements(public.my_session_catalog() -> 'sessions') e where e ->> 'id' = 's-git-day'),
  '{"ready": 1, "not_ready": 1, "done": 0, "after": "Welcome", "signs": "Pull requests"}'::jsonb,
  'Git day fits Avery (ready) and Jordan (not ready), comes after Welcome');
select is((select e -> 'done' from jsonb_array_elements(public.my_session_catalog() -> 'sessions') e
  where e ->> 'id' = 's-welcome'), '2'::jsonb, 'both students already have Welcome''s skill');
select ok(public.my_session_catalog() -> 'subteams' @> '[{"id": "programming"}]', 'programming is a subteam for work sessions');

select is((select jsonb_agg(e ->> 'name' order by e ->> 'name') from jsonb_array_elements(public.session_candidates('s-git-day') -> 'leader') e),
  '["Avery Quinn", "Riley Park"]'::jsonb, 'leaders: the student who passed Git basics, and the programming mentor');
select is((select jsonb_agg(e ->> 'name') from jsonb_array_elements(public.session_candidates('s-git-day') -> 'subject_mentor') e),
  '["Riley Park"]'::jsonb, 'subject mentor: the programming mentor only');
select is((select e -> 'ccsd' from jsonb_array_elements(public.session_candidates('s-git-day') -> 'second_mentor') e
  where e ->> 'name' = 'Casey Blake'), 'true'::jsonb, 'a second mentor shows whether they hold the keys');
select is((public.session_candidates('s-git-day') -> 'fits') - 'counts',
  '{"ready": ["Avery Quinn"], "not_ready": [{"name": "Jordan Blake", "missing": ["Git basics"]}], "done": []}'::jsonb,
  'a mentor sees who it fits, and what they''re missing');
reset role;

-- Riley already said yes to a session that overlaps.
insert into public.sessions (id, kind, title, subject_mentor_rule, starts_at, ends_at, place, at_school, requested_by, confirmed_at)
values ('cccccccc-0000-4000-8000-0000000000c1', 'skill', 'Git day', '{}', now() + interval '1 day',
  now() + interval '1 day 2 hours', 'Shop', false, 'aaaaaaaa-0000-4000-8000-000000000005', now());
update public.sessions set catalog_session_id = 's-git-day' where id = 'cccccccc-0000-4000-8000-0000000000c1';
insert into public.session_people (session_id, person_id, place, answer) values
  ('cccccccc-0000-4000-8000-0000000000c1', 'aaaaaaaa-0000-4000-8000-000000000005', 'subject_mentor', 'yes');
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is((select e -> 'busy' from jsonb_array_elements(public.session_candidates('s-git-day', '',
    now() + interval '1 day 1 hour', now() + interval '1 day 3 hours') -> 'subject_mentor') e),
  'true'::jsonb, 'someone with a confirmed session at that time is marked busy');
select isnt((select e -> 'next' from jsonb_array_elements(public.my_session_catalog() -> 'sessions') e
  where e ->> 'id' = 's-git-day'), 'null'::jsonb, 'the catalog shows the next scheduled Git day');
reset role;

-- Jordan, a student lead: counts only, no other students' names.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select is(public.session_candidates('s-git-day') -> 'fits',
  '{"ready": [], "not_ready": [], "done": [], "counts": {"ready": 1, "not_ready": 1, "done": 0}}'::jsonb,
  'a student lead sees how many it fits, not who');
reset role;

select * from finish();
rollback;
