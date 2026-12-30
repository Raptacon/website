-- Sessions (onboarding ADR 0010): requesting, the three places and the key
-- holder, who sees what, RSVPs, attendance and sign-offs at a session.
-- Starts from the invented seed people plus one invented mentor; everything
-- rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(44);

-- Avery (student, passed Git basics), Jordan (student, programming lead),
-- Morgan (parent), Casey (mentor, CCSD volunteer), Riley (programming
-- mentor), Drew (mentor).
insert into public.people (id, roster_key, display_name) values
  ('aaaaaaaa-0000-4000-8000-000000000007', 'adult:drew-hale', 'Drew Hale');
insert into public.memberships (person_id, kind) values
  ('aaaaaaaa-0000-4000-8000-000000000007', 'mentor');
insert into public.roles (id, name, category, role, tree) values
  ('subteam-mentor:programming', 'Programming mentor', 'subteam-mentor', 'subteam-mentor', 'programming'),
  ('ccsd-volunteer', 'CCSD volunteer', 'condition', 'ccsd-volunteer', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000005', 'subteam-mentor:programming'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'ccsd-volunteer');
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000007', 'drew@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005'),
  ('bbbbbbbb-0000-4000-8000-000000000007', 'aaaaaaaa-0000-4000-8000-000000000007');
insert into public.skill_items (id, name, roles, verify_method, verify_by) values
  ('t-git-pr', 'Pull requests', array['student'], 'signoff', '{"role": "subteam-mentor", "tree": "programming"}'),
  ('t-other', 'Something else', array['student'], 'signoff', '{"role": "mentor"}');
insert into private.skill_catalog (only_row, season, version) values (true, '2026-27', 'test')
on conflict (only_row) do update set season = excluded.season, version = excluded.version;
insert into public.catalog_sessions (id, name, tree_id, summary, run_by, subject_mentor, signs_off) values
  ('git-day', 'Git day', 'programming', 'Git from the beginning.',
   '{"any_of": [{"role": "subteam-mentor", "tree": "programming"}, {"passed": ["base-git"], "role": "student"}]}',
   '{"role": "subteam-mentor", "tree": "programming"}',
   '[{"item": "t-git-pr"}]');

-- Session rules: a passed leaf, and what it refuses.
select ok(private.meets_session_rule('{"passed": ["base-git"], "role": "student"}', 'aaaaaaaa-0000-4000-8000-000000000001'),
  'a student who passed the listed item meets a passed rule');
select ok(not private.meets_session_rule('{"passed": ["base-git"], "role": "student"}', 'aaaaaaaa-0000-4000-8000-000000000002'),
  'a student who has not passed it does not');
select ok(not private.meets_session_rule('{"role": "student"}', 'aaaaaaaa-0000-4000-8000-000000000001'),
  'a bare student role is still refused');
select ok(not private.meets_session_rule('{"passed": [], "role": "student"}', 'aaaaaaaa-0000-4000-8000-000000000001'),
  'an empty passed list meets nothing');
select ok(not private.meets_session_rule('{"passed": ["base-git"], "who": "x"}', 'aaaaaaaa-0000-4000-8000-000000000001'),
  'an unknown key in a passed leaf meets nothing');

-- Signed out: nothing.
set local role anon;
select throws_ok('select * from public.sessions', '42501', null, 'signed out: sessions are off limits');
select throws_ok(
  $$select public.request_session('work', now() + interval '1 day', now() + interval '25 hours', 'Shop', false,
    'aaaaaaaa-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000007',
    title => 'x', subteam => 'programming')$$,
  '42501', null, 'signed out: cannot request a session');
reset role;

-- Morgan, a parent: can't request.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select throws_like(
  $$select public.request_session('skill', now() + interval '1 minute', now() + interval '2 hours', 'Shop', true,
    'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000004',
    catalog_session_id => 'git-day')$$,
  '%session refused (requester)%', 'a parent cannot request sessions');
reset role;

-- Jordan, the programming lead, requests Git day.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select throws_like(
  $$select public.request_session('skill', now() + interval '1 minute', now() + interval '2 hours', 'Shop', true,
    'aaaaaaaa-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000004',
    catalog_session_id => 'git-day')$$,
  '%session refused (place)%', 'a leader must meet run_by: Jordan has not passed Git basics');
select throws_like(
  $$select public.request_session('skill', now() + interval '1 minute', now() + interval '2 hours', 'Shop', true,
    'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000005',
    catalog_session_id => 'git-day')$$,
  '%session refused (place)%', 'the subject mentor must meet subject_mentor: Casey is no programming mentor');
select throws_like(
  $$select public.request_session('skill', now() + interval '1 minute', now() + interval '2 hours', 'Shop', true,
    'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005',
    catalog_session_id => 'git-day')$$,
  '%session refused (place)%', 'the two mentors are different people');
select throws_like(
  $$select public.request_session('skill', now() + interval '1 minute', now() + interval '2 hours', 'Shop', true,
    'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000007',
    catalog_session_id => 'git-day')$$,
  '%session refused (key-holder)%', 'at the school, one mentor must be a CCSD volunteer');
select throws_like(
  $$select public.request_session('skill', now() - interval '1 hour', now() + interval '1 hour', 'Shop', true,
    'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000004',
    catalog_session_id => 'git-day')$$,
  '%session refused (time)%', 'a session starts in the future');
select isnt(
  set_config('test.git_day', public.request_session('skill', now() + interval '1 minute', now() + interval '2 hours',
    'Shop, programming tables', true,
    'aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000004',
    catalog_session_id => 'git-day')::text, true),
  null, 'Jordan requests Git day led by Avery, with Riley and Casey');
select is(public.session_state(current_setting('test.git_day')::uuid), 'requested', 'it waits for everyone asked');
select throws_ok(
  $$insert into public.sessions (kind, title, subject_mentor_rule, starts_at, ends_at, place, at_school, requested_by)
    values ('work', 'x', '{}', now() + interval '1 day', now() + interval '25 hours', 'x', false,
      'aaaaaaaa-0000-4000-8000-000000000002')$$,
  '42501', null, 'nobody writes the sessions table directly');
reset role;

-- Morgan, not asked: doesn't see a request.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is((select count(*) from public.sessions)::integer, 0, 'someone not asked does not see a request');
select throws_like(
  format($$select public.rsvp_session(%L, 'yes')$$, current_setting('test.git_day')),
  '%session refused (not-open)%', 'nobody RSVPs to a request');
reset role;

-- Each place says yes.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select is((select count(*) from public.sessions)::integer, 1, 'the leader sees the request');
select is(public.answer_session(current_setting('test.git_day')::uuid, 'leader', 'yes'), 'requested', 'Avery says yes');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is(public.answer_session(current_setting('test.git_day')::uuid, 'subject_mentor', 'yes'), 'requested', 'Riley says yes');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select is(public.answer_session(current_setting('test.git_day')::uuid, 'second_mentor', 'yes'), 'confirmed',
  'Casey says yes: confirmed');
reset role;

-- Confirmed: every active member sees it and may RSVP.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select is((select count(*) from public.sessions)::integer, 1, 'a confirmed session is visible to members');
select lives_ok(format($$select public.rsvp_session(%L, 'yes')$$, current_setting('test.git_day')), 'Morgan RSVPs');
select throws_like(
  format($$select public.answer_session(%L, 'leader', 'yes')$$, current_setting('test.git_day')),
  '%session refused (not-asked)%', 'only the person asked answers for a place');
select throws_like(
  format($$select public.cancel_session(%L)$$, current_setting('test.git_day')),
  '%session refused (not-allowed)%', 'only the requester or lead mentor cancels');
reset role;

-- Casey drops out; Drew can't replace them without a key holder; Casey comes back.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select is(public.answer_session(current_setting('test.git_day')::uuid, 'second_mentor', 'no'), 'needs_mentor',
  'a mentor dropping out leaves it needing a mentor');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select throws_like(
  format($$select public.ask_session_person(%L, 'second_mentor', 'aaaaaaaa-0000-4000-8000-000000000007')$$,
    current_setting('test.git_day')),
  '%session refused (key-holder)%', 'a replacement still needs a key holder at the school');
select is(public.ask_session_person(current_setting('test.git_day')::uuid, 'second_mentor',
  'aaaaaaaa-0000-4000-8000-000000000004'), 'needs_mentor', 'Jordan asks Casey again');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select is(public.answer_session(current_setting('test.git_day')::uuid, 'second_mentor', 'yes'), 'confirmed',
  'Casey says yes again');
reset role;

-- Riley runs it: attendance, then sign-offs recorded with the session.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is(public.confirm_attendance(current_setting('test.git_day')::uuid,
  array['aaaaaaaa-0000-4000-8000-000000000002']::uuid[]), 1, 'Riley confirms Jordan came');
select throws_like(
  format($$select public.record_session_signoffs(%L, 't-git-pr', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed')$$,
    current_setting('test.git_day')),
  '%confirm who came%', 'only people who came are signed off at the session');
select throws_like(
  format($$select public.record_session_signoffs(%L, 't-other', array['aaaaaaaa-0000-4000-8000-000000000002']::uuid[], 'passed')$$,
    current_setting('test.git_day')),
  '%isn''t signed off at Git day%', 'only the session''s skills');
select is((public.record_session_signoffs(current_setting('test.git_day')::uuid, 't-git-pr',
  array['aaaaaaaa-0000-4000-8000-000000000002']::uuid[], 'passed') ->> 'recorded')::integer, 1,
  'Riley signs Jordan off at Git day');
reset role;
select is((select count(*) from public.skill_signoffs
  where session_id = current_setting('test.git_day')::uuid and item_id = 't-git-pr')::integer, 1,
  'the sign-off records the session');

-- The leader confirms attendance but signs only what their rule allows.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select throws_like(
  format($$select public.record_session_signoffs(%L, 't-git-pr', array['aaaaaaaa-0000-4000-8000-000000000002']::uuid[], 'not_yet')$$,
    current_setting('test.git_day')),
  '%signoff refused (not-allowed)%', 'the student leader cannot sign a mentor-only skill');
reset role;

-- Drew joins; a new time asks everyone again; Jordan cancels.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000007", "role": "authenticated"}';
select lives_ok(format($$select public.join_session(%L)$$, current_setting('test.git_day')), 'another mentor joins');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select is(public.change_session(current_setting('test.git_day')::uuid, now() + interval '2 days',
  now() + interval '2 days 2 hours', 'Shop'), 'needs_leader', 'a new time asks every place again');
select lives_ok(format($$select public.cancel_session(%L)$$, current_setting('test.git_day')), 'Jordan cancels');
select is(public.session_state(current_setting('test.git_day')::uuid), 'cancelled', 'it is cancelled');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select throws_like(
  format($$select public.rsvp_session(%L, 'no')$$, current_setting('test.git_day')),
  '%session refused (closed)%', 'no RSVPs to a cancelled session');
reset role;

-- A work session, away from the school.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select set_config('test.shooter', public.request_session('work', now() + interval '1 day',
  now() + interval '1 day 3 hours', 'Library', false, 'aaaaaaaa-0000-4000-8000-000000000002',
  'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000007', title => 'Design the shooter',
  subteam => 'programming', board_card_url => 'https://github.com/orgs/example/projects/1')::text, true);
select is(public.session_state(current_setting('test.shooter')::uuid), 'requested', 'Riley requests a work session');
select is((select answer from public.session_people
  where session_id = current_setting('test.shooter')::uuid and place = 'subject_mentor'), 'yes',
  'the requester''s own place is already a yes');
select throws_like(
  $$select public.request_session('work', now() + interval '1 day', now() + interval '1 day 3 hours', 'Library', false,
    'aaaaaaaa-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000007',
    title => 'Build the submarine', subteam => 'underwater')$$,
  '%session refused (subteam)%', 'a work session needs a subteam with subteam mentors');
reset role;

select * from finish();
rollback;
