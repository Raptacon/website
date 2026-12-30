-- FIRST steps: each person's steps left as the members page shows them,
-- asking a lead mentor to check, the lead mentors' list, the sessions page's
-- mentors who aren't cleared yet, and the roster sync. Starts from the
-- invented seed people plus one invented mentor; everything rolls back at
-- the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

-- Avery (student) and Morgan (Avery's parent) have no Consent and Release
-- on record. Drew is listed as a programming mentor and hasn't finished the
-- screening vendor or training. Riley is a lead mentor.
insert into public.people (id, roster_key, display_name, mentor_ypp_pending, first_missing) values
  ('aaaaaaaa-0000-4000-8000-000000000007', 'adult:drew-hale', 'Drew Hale', true, '{screening,training}');
update public.people set first_missing = '{consent}'
where id in ('aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000003');
insert into public.roles (id, name, category, role, tree) values
  ('subteam-mentor:programming', 'Programming mentor', 'subteam-mentor', 'subteam-mentor', 'programming'),
  ('lead-mentor', 'Lead mentor', 'subteam-mentor', 'lead-mentor', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000007', 'subteam-mentor:programming'),
  ('aaaaaaaa-0000-4000-8000-000000000005', 'lead-mentor');
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000007', 'drew@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005'),
  ('bbbbbbbb-0000-4000-8000-000000000007', 'aaaaaaaa-0000-4000-8000-000000000007');

select ok(not has_function_privilege('anon', 'public.first_steps()', 'execute'),
  'signed out: no FIRST steps');

-- Avery, a student.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select is(public.first_steps() - 'asked',
  '{"missing": ["consent"], "mentor_pending": false, "student": true, "students": [], "waiting": []}'::jsonb,
  'a student sees their consent missing');
select is(public.ask_first_check('consent') ->> 'step', 'consent', 'and can ask a lead mentor to check it');
select ok(public.first_steps() -> 'asked' ? 'consent', 'which their steps then show as asked');
select throws_like($$select public.ask_first_check('ypp')$$, '%check refused (step)%',
  'but not a step the roster doesn''t list for them');
reset role;

-- Morgan, Avery's parent.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is(public.first_steps() - 'asked',
  '{"missing": ["consent"], "mentor_pending": false, "student": false, "students": [{"name": "Avery Quinn", "missing": ["consent"]}], "waiting": []}'::jsonb,
  'a parent sees their own consent and their student''s; not who asked a lead mentor');
reset role;

-- Drew, listed as a mentor, not cleared.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000007", "role": "authenticated"}';
select is(public.first_steps() -> 'missing', '["screening", "training"]'::jsonb,
  'a mentor not cleared sees the steps left, training last');
select ok((public.first_steps() ->> 'mentor_pending')::boolean, 'and that they are not cleared');
select is(public.my_portal_view() -> 'first_missing', '["screening", "training"]'::jsonb,
  'how the portal sees them lists the same steps');
reset role;
update public.people set first_missing = '{}' where id = 'aaaaaaaa-0000-4000-8000-000000000007';
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000007", "role": "authenticated"}';
select is(public.first_steps() -> 'missing', '["ypp"]'::jsonb,
  'a mentor not cleared with no steps from the roster sees YPP');
reset role;
update public.people set first_missing = '{screening,training}' where id = 'aaaaaaaa-0000-4000-8000-000000000007';

-- Riley, a lead mentor.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is((select jsonb_agg(e - 'asked_at') from jsonb_array_elements(public.first_steps() -> 'waiting') e),
  '[{"name": "Avery Quinn", "step": "consent"}]'::jsonb,
  'a lead mentor sees who asked for a check');
select is(public.session_candidates(null, 'programming') -> 'waiting' -> 'subject_mentor',
  '[{"name": "Drew Hale", "missing": ["screening"]}]'::jsonb,
  'a work session lists the subteam''s mentors not cleared, with the required steps left');
select ok(public.session_candidates(null, 'programming') -> 'waiting' -> 'second_mentor'
  @> '[{"name": "Drew Hale"}]'::jsonb, 'and as a second mentor');
select ok(not public.session_candidates(null, 'programming') -> 'subject_mentor' @> '[{"name": "Drew Hale"}]'::jsonb,
  'but not as someone to pick');
reset role;

-- Jordan, a programming lead, sees the same names.
insert into public.roles (id, name, category, role, tree) values
  ('lead-programming', 'Programming lead', 'lead', 'lead-programming', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000002', 'lead-programming') on conflict do nothing;
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002');
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select is(public.session_candidates(null, 'programming') -> 'waiting' -> 'subject_mentor' -> 0 ->> 'name',
  'Drew Hale', 'a lead requesting a session sees who to nudge');
reset role;

-- The roster sync: steps it doesn't know are dropped, and a request for a
-- step now done goes away.
select public.sync_roster('{"people": [
  {"roster_key": "student:avery-quinn", "display_name": "Avery Quinn", "status": "active", "first_missing": []},
  {"roster_key": "adult:drew-hale", "display_name": "Drew Hale", "status": "active", "mentor_ypp_pending": true,
   "first_missing": ["screening", "dashboard"]}
]}'::jsonb);
select is((select first_missing from public.people where roster_key = 'adult:drew-hale'), '{screening}'::text[],
  'the sync keeps the steps it knows');
select is((select count(*)::int from public.first_check_requests), 0,
  'a check request goes away once the roster shows the step done');

select * from finish();
rollback;
