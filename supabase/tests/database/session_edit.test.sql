-- Correcting a session from its page: who may, who can fill each place, a
-- new time asking everyone again, asking someone else, cancelling and
-- restoring.
-- Starts from the invented seed people plus one invented mentor; everything
-- rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(15);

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
select throws_like(format($$select public.cancel_session(%L, %L)$$, current_setting('test.session'), repeat('x', 501)),
  '%session refused (too-long)%', 'a reason is at most 500 characters');
select public.cancel_session(current_setting('test.session')::uuid, '  The shop is closed for snow.  ');
select is(
  (select jsonb_build_object('cancelled', p -> 'cancelled', 'state', p ->> 'state', 'reason', p ->> 'cancel_reason')
   from public.session_page(current_setting('test.session')::uuid) p),
  '{"cancelled": true, "state": "cancelled", "reason": "The shop is closed for snow."}'::jsonb,
  'whoever requested it can cancel it, with a reason the page shows');
select throws_like($$select public.change_session(current_setting('test.session')::uuid, now() + interval '4 days',
  now() + interval '4 days 1 hour', 'Shop')$$, '%session refused (closed)%', 'a cancelled session can''t change');
reset role;

-- Posted to Discord, the cancellation goes to the sync with its reason.
update public.sessions set discord_message_id = 'm-1' where id = current_setting('test.session')::uuid;
set local role service_role;
select is(
  (select e ->> 'cancel_reason' from jsonb_array_elements(public.discord_sessions()) e
   where e ->> 'id' = current_setting('test.session')),
  'The shop is closed for snow.', 'the Discord sync gets the reason');
reset role;

-- Riley had said yes again; only Jordan may restore it, and Riley is asked again.
update public.session_people set answer = 'yes', answered_at = now()
where session_id = current_setting('test.session')::uuid and place = 'subject_mentor';
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select throws_like($$select public.restore_session(current_setting('test.session')::uuid)$$,
  '%session refused (not-allowed)%', 'someone in a place can''t restore it');
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select public.restore_session(current_setting('test.session')::uuid);
select is(
  (select jsonb_build_object('cancelled', p -> 'cancelled', 'reason', p -> 'cancel_reason',
     'riley', (select e ->> 'answer' from jsonb_array_elements(p -> 'places') e where e ->> 'place' = 'subject_mentor'))
   from public.session_page(current_setting('test.session')::uuid) p),
  '{"cancelled": false, "reason": null, "riley": "asked"}'::jsonb,
  'whoever requested it restores it, and whoever said yes is asked again');
select throws_like($$select public.restore_session(current_setting('test.session')::uuid)$$,
  '%session refused (not-cancelled)%', 'only a cancelled session can be restored');
reset role;

-- Once it has started, it stays cancelled.
update public.sessions set cancelled_at = now(), starts_at = now() - interval '1 hour', ends_at = now() + interval '1 hour'
where id = current_setting('test.session')::uuid;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}';
select throws_like($$select public.restore_session(current_setting('test.session')::uuid)$$,
  '%session refused (closed)%', 'a session that has started can''t be restored');
reset role;

select * from finish();
rollback;
