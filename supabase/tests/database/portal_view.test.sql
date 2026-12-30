-- "How the portal sees you" (my_portal_view): the signed-in person's own
-- sign-in, roster tabs, memberships, roles and flags, and nobody else's.
-- Starts from the invented seed people (Jordan: student and programming lead;
-- Casey: mentor and Jordan's parent); everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000009', 'stranger@example.com', now());
insert into public.account_links (auth_user_id, person_id, matched_kind, matched_value) values
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002', 'github', 'example-jordan'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004', 'email', 'casey@example.com');
update public.people set roster_tabs = array['Students_Active'] where id = 'aaaaaaaa-0000-4000-8000-000000000002';
update public.people set roster_tabs = array['Parents_Active', 'MentorsVolunteers_Active'], parent_unlinked = false
where id = 'aaaaaaaa-0000-4000-8000-000000000004';

set local role anon;
select throws_ok('select public.my_portal_view()', '42501', null, 'signed out: nothing');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000009", "role": "authenticated"}';
select is(public.my_portal_view(), null, 'not linked: nothing');
reset role;

-- Jordan, a student and the programming lead, signed in with GitHub.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated", "app_metadata": {"provider": "github"}}';
select is(
  public.my_portal_view() - 'synced_at',
  '{"name": "Jordan Blake", "provider": "github", "matched_kind": "github", "matched_value": "example-jordan",
    "roster_tabs": ["Students_Active"], "memberships": [{"kind": "student", "student": null}],
    "roles": ["Programming lead"], "mentor_ypp_pending": false, "first_missing": [], "parent_unlinked": false}'::jsonb,
  'student: their own sign-in, roster tab, membership and role'
);
reset role;

-- Casey, a mentor and Jordan's parent, signed in by email.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated", "app_metadata": {"provider": "email"}}';
select is(public.my_portal_view() ->> 'matched_value', 'c…@example.com', 'an email is shown shortened');
select is(
  public.my_portal_view() -> 'memberships',
  '[{"kind": "parent", "student": "Jordan Blake"}, {"kind": "mentor", "student": null}]'::jsonb,
  'parent and mentor: names their student'
);
select is(public.my_portal_view() ->> 'name', 'Casey Blake', 'only ever the signed-in person');
reset role;

select * from finish();
rollback;
