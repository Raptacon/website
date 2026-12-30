-- Who can see whom, and how a sign-in links to a person. Runs against the
-- invented people in supabase/seed.sql; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(30);

-- Sign-in accounts for the seed people (uuids b...: accounts, a...: people).
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000009', 'stranger@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');

-- Everyone in the database, counted before switching roles (a local
-- seed.local.sql adds people on a developer's machine).
select set_config('test.people', (select count(*)::text from public.people), true);

-- Every table the API exposes has row-level security, including tables added
-- later, and signed-out visitors have no privileges on any of them.
select is_empty(
  $$select relname from pg_class
    where relnamespace = 'public'::regnamespace and relkind in ('r', 'p') and not relrowsecurity$$,
  'every table in public has row-level security'
);
select is_empty(
  $$select table_name from information_schema.role_table_grants
    where table_schema = 'public' and grantee = 'anon'$$,
  'signed out: no privileges on any table in public'
);
-- Signed in: exactly these rights, whatever defaults the project was created
-- with (a new table needs its grants in its migration, and a row here).
select set_eq(
  $$select table_name::text, privilege_type::text from information_schema.role_table_grants
    where table_schema = 'public' and grantee = 'authenticated'$$,
  $$values ('account_links', 'SELECT'), ('memberships', 'SELECT'), ('people', 'SELECT'),
    ('role_holders', 'SELECT'), ('roles', 'SELECT'), ('skill_items', 'SELECT'),
    ('skill_status', 'SELECT'), ('person_hours', 'SELECT'), ('skill_parts', 'SELECT'),
    ('skill_signoffs', 'SELECT'), ('catalog_sessions', 'SELECT'), ('sessions', 'SELECT'),
    ('session_people', 'SELECT'), ('session_rsvps', 'SELECT'), ('session_attendance', 'SELECT'),
    ('checkins', 'SELECT')$$,
  'signed in: select only, on the tables the portal reads'
);

-- Signed out: nothing.
set local role anon;
select throws_ok('select * from public.people', '42501', null, 'signed out: people is off limits');
select throws_ok('select public.link_my_account()', '42501', null, 'signed out: cannot link an account');
reset role;

-- A student sees only themselves.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select results_eq(
  'select display_name from public.people order by 1',
  array['Avery Quinn'],
  'student: sees only themselves'
);
select is_empty(
  $$select 1 from public.memberships where person_id = 'aaaaaaaa-0000-4000-8000-000000000002'$$,
  'student: cannot see another student''s memberships'
);
select is_empty(
  'select 1 from public.role_holders',
  'student without a role: sees no role holders'
);
select results_eq('select count(*)::int from public.roles', array[6], 'student: sees the role list');
select throws_ok('select * from public.sign_in_keys', '42501', null, 'student: cannot read sign-in keys');
select throws_ok(
  $$insert into public.people (roster_key, display_name) values ('student:x', 'X')$$,
  '42501', null, 'student: cannot add people'
);
select throws_ok(
  $$update public.people set display_name = 'Changed'$$,
  '42501', null, 'student: cannot change people'
);
reset role;

-- A parent sees themselves and their student, nobody else.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select results_eq(
  'select display_name from public.people order by 1',
  array['Avery Quinn', 'Morgan Quinn'],
  'parent: sees themselves and their student'
);
reset role;

-- A parent who mentors sees everyone, through the mentor membership.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select results_eq('select count(*)::text from public.people', array[current_setting('test.people')], 'parent and mentor: sees everyone');
select results_eq(
  $$select kind::text from public.memberships where person_id = 'aaaaaaaa-0000-4000-8000-000000000004' order by 1$$,
  array['mentor', 'parent'],
  'parent and mentor: one person, two memberships'
);
reset role;

-- A mentor sees everyone; an inactive mentor doesn't.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select results_eq('select count(*)::text from public.people', array[current_setting('test.people')], 'mentor: sees everyone');
select results_eq('select count(*)::int from public.role_holders', array[2], 'mentor: sees all role holders');
reset role;
update public.people set status = 'inactive' where id = 'aaaaaaaa-0000-4000-8000-000000000005';
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select results_eq(
  'select display_name from public.people',
  array['Riley Park'],
  'inactive mentor: sees only themselves'
);
reset role;

-- Signed in but not on the roster: nothing, and linking finds no one.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000009", "role": "authenticated"}';
select is_empty('select 1 from public.people', 'not on the roster: sees nobody');
select is((public.link_my_account() ->> 'person_id')::uuid, null::uuid, 'not on the roster: link finds no one');
reset role;

-- Linking by GitHub uses the identity GitHub provides, not editable metadata.
insert into auth.users (id, email, raw_user_meta_data) values
  ('bbbbbbbb-0000-4000-8000-000000000010', 'jordan@users.noreply.github.com', '{"user_name": "example-jordan"}'),
  ('bbbbbbbb-0000-4000-8000-000000000011', 'impostor@example.com', '{"user_name": "example-riley"}');
insert into auth.identities (provider_id, user_id, identity_data, provider) values
  ('9001', 'bbbbbbbb-0000-4000-8000-000000000010', '{"user_name": "Example-Jordan", "sub": "9001"}', 'github'),
  ('9002', 'bbbbbbbb-0000-4000-8000-000000000011', '{"user_name": "someone-else", "sub": "9002"}', 'github');
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000010", "role": "authenticated"}';
select is(
  (public.link_my_account() ->> 'person_id')::uuid,
  'aaaaaaaa-0000-4000-8000-000000000002'::uuid,
  'GitHub: links by the GitHub username, ignoring case'
);
select results_eq(
  'select display_name from public.people',
  array['Jordan Blake'],
  'GitHub: after linking, the student sees themselves'
);
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000011", "role": "authenticated"}';
select is(
  (public.link_my_account() ->> 'person_id')::uuid,
  null::uuid,
  'GitHub: a username typed into user_metadata does not link'
);
reset role;

-- Linking by email needs a confirmed email.
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000012', 'sam.ortiz@example.com', null);
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000012", "role": "authenticated"}';
select is((public.link_my_account() ->> 'person_id')::uuid, null::uuid, 'email: an unconfirmed email does not link');
reset role;
update auth.users set email_confirmed_at = now() where id = 'bbbbbbbb-0000-4000-8000-000000000012';
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000012", "role": "authenticated"}';
select is(
  (public.link_my_account() ->> 'person_id')::uuid,
  'aaaaaaaa-0000-4000-8000-000000000006'::uuid,
  'email: a confirmed email links'
);
reset role;

-- A link records what matched, for the #roster-review announcement.
select results_eq(
  $$select matched_kind || ':' || matched_value || ' ' || (announced_at is null)::text
    from public.account_links where auth_user_id = 'bbbbbbbb-0000-4000-8000-000000000010'$$,
  array['github:example-jordan true'],
  'a new link records the matching key and is not yet announced'
);

-- One account per person: a second GitHub account with Jordan's username
-- (a different GitHub account ID) doesn't link.
insert into auth.users (id, email) values
  ('bbbbbbbb-0000-4000-8000-000000000013', 'second@users.noreply.github.com');
insert into auth.identities (provider_id, user_id, identity_data, provider) values
  ('9003', 'bbbbbbbb-0000-4000-8000-000000000013', '{"user_name": "example-jordan", "sub": "9003"}', 'github');
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000013", "role": "authenticated"}';
select is(
  public.link_my_account(),
  '{"person_id": null, "status": "already_linked"}'::jsonb,
  'one account per person: a second account for a linked person is refused'
);
select public.link_my_account();
select is_empty('select 1 from public.people', 'one account per person: the second account sees nobody');
select throws_ok('select * from public.link_refusals', '42501', null, 'signed in: cannot read link refusals');
reset role;
select results_eq(
  $$select matched_kind || ':' || matched_value || ' ' || provider_account_id || ' ' || attempts
    from public.link_refusals where auth_user_id = 'bbbbbbbb-0000-4000-8000-000000000013'$$,
  array['github:example-jordan 9003 2'],
  'a refused account is recorded once, with its GitHub ID and attempt count'
);

select * from finish();
rollback;
