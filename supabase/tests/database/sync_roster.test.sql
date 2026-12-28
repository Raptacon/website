-- The roster sync: who may call it, what it replaces, and what survives.
-- Starts from the invented seed people; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(23);

-- Only the service role may sync.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select throws_ok($$select public.sync_roster('{}'::jsonb)$$, '42501', null, 'signed in: cannot sync');
reset role;
set local role anon;
select throws_ok($$select public.sync_roster('{}'::jsonb)$$, '42501', null, 'signed out: cannot sync');
reset role;

-- Avery has a sign-in account linked before the sync.
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001');

-- A sync that keeps Avery and Morgan, drops everyone else, and adds Drew, a
-- new adult who is a parent and a mentor. The same email is sent for Avery
-- and Drew (a shared family address).
set local role service_role;
select is(
  public.sync_roster($${
    "people": [
      {"roster_key": "student:avery-quinn", "display_name": "Avery Q.", "status": "active", "roster_tabs": ["Students_Active", "Somewhere_Else"]},
      {"roster_key": "adult:morgan-quinn", "display_name": "Morgan Quinn", "status": "active", "mentor_ypp_pending": true},
      {"roster_key": "adult:drew-lee", "display_name": "Drew Lee", "status": "active", "parent_unlinked": true, "roster_tabs": ["Parents_Active", "MentorsVolunteers_Active"]}
    ],
    "memberships": [
      {"roster_key": "student:avery-quinn", "kind": "student"},
      {"roster_key": "adult:morgan-quinn", "kind": "parent", "student_roster_key": "student:avery-quinn"},
      {"roster_key": "adult:drew-lee", "kind": "parent", "student_roster_key": "student:avery-quinn"},
      {"roster_key": "adult:drew-lee", "kind": "mentor"}
    ],
    "roles": [
      {"id": "committee-safety", "name": "Safety committee", "category": "committee"},
      {"id": "subteam-lead:programming", "name": "Programming subteam lead", "category": "lead", "role": "subteam-lead", "tree": "programming"}
    ],
    "role_holders": [{"roster_key": "adult:drew-lee", "role_id": "committee-safety"}],
    "sign_in_keys": [
      {"kind": "github", "value": "Example-Avery", "roster_key": "student:avery-quinn"},
      {"kind": "email", "value": "morgan.quinn@example.com", "roster_key": "adult:morgan-quinn"},
      {"kind": "email", "value": "family@example.com", "roster_key": "student:avery-quinn"},
      {"kind": "email", "value": "family@example.com", "roster_key": "adult:drew-lee"}
    ]
  }$$::jsonb) -> 'ambiguous_sign_in_keys',
  '[{"kind": "email", "value": "family@example.com"}]'::jsonb,
  'reports a sign-in value sent for two people'
);
reset role;

select results_eq(
  $$select display_name from public.people where status = 'active' order by 1$$,
  array['Avery Q.', 'Drew Lee', 'Morgan Quinn'],
  'people sent are active, with updated names'
);
select results_eq(
  $$select roster_key, mentor_ypp_pending, parent_unlinked from public.people where status = 'active' order by 1$$,
  $$values ('adult:drew-lee', false, true), ('adult:morgan-quinn', true, false), ('student:avery-quinn', false, false)$$,
  'onboarding flags are kept as sent, false when not sent'
);
select results_eq(
  $$select roster_key, roster_tabs from public.people where status = 'active' order by 1$$,
  $$values ('adult:drew-lee', array['Parents_Active', 'MentorsVolunteers_Active']), ('adult:morgan-quinn', '{}'::text[]),
    ('student:avery-quinn', array['Students_Active'])$$,
  'roster tabs are kept as sent, only the three roster tabs'
);
select results_eq(
  $$select status from public.people where roster_key = 'adult:riley-park'$$,
  array['inactive'],
  'people not sent become inactive, not deleted'
);
select results_eq(
  $$select person_id from public.account_links where auth_user_id = 'bbbbbbbb-0000-4000-8000-000000000001'$$,
  array['aaaaaaaa-0000-4000-8000-000000000001'::uuid],
  'an existing account link survives the sync'
);
select results_eq(
  $$select m.kind::text from public.memberships m join public.people p on p.id = m.person_id
    where p.roster_key = 'adult:drew-lee' order by 1$$,
  array['mentor', 'parent'],
  'a parent who mentors is one person with two memberships'
);
select results_eq(
  $$select s.display_name from public.memberships m
    join public.people p on p.id = m.person_id join public.people s on s.id = m.student_id
    where p.roster_key = 'adult:drew-lee'$$,
  array['Avery Q.'],
  'a parent membership points at their student'
);
select results_eq(
  $$select count(*)::int from public.memberships m join public.people p on p.id = m.person_id
    where p.status = 'inactive'$$,
  array[0],
  'memberships are replaced: inactive people have none'
);
select results_eq(
  $$select role_id from public.role_holders$$,
  array['committee-safety'],
  'role holders are replaced by what was sent'
);
select results_eq(
  $$select id, role, tree from public.roles where id in ('committee-safety', 'subteam-lead:programming') order by id$$,
  $$values ('committee-safety', 'committee-safety', ''), ('subteam-lead:programming', 'subteam-lead', 'programming')$$,
  'roles keep their role and subteam, from the id when not sent'
);
select results_eq(
  $$select kind || ':' || value from public.sign_in_keys order by 1$$,
  array['email:morgan.quinn@example.com', 'github:example-avery'],
  'sign-in keys are lowercased, and ambiguous ones are left out'
);

-- New links are reported once. Avery's was reported by the sync above;
-- Morgan links now.
insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now());
insert into public.account_links (auth_user_id, person_id, matched_kind, matched_value) values
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003', 'email', 'morgan.quinn@example.com');
-- A second GitHub account was refused for Avery.
insert into auth.users (id, email) values
  ('bbbbbbbb-0000-4000-8000-000000000013', 'second@users.noreply.github.com');
insert into public.link_refusals (auth_user_id, person_id, matched_kind, matched_value, provider_account_id, attempts) values
  ('bbbbbbbb-0000-4000-8000-000000000013', 'aaaaaaaa-0000-4000-8000-000000000001', 'github', 'example-avery', '9003', 2);
select set_config('test.payload', $${
  "people": [
    {"roster_key": "student:avery-quinn", "display_name": "Avery Q.", "status": "active"},
    {"roster_key": "adult:morgan-quinn", "display_name": "Morgan Quinn", "status": "active", "mentor_ypp_pending": true},
    {"roster_key": "adult:drew-lee", "display_name": "Drew Lee", "status": "active"}
  ]
}$$, true);
set local role service_role;
select set_config('test.first', public.sync_roster(current_setting('test.payload')::jsonb)::text, true);
select set_config('test.second', public.sync_roster(current_setting('test.payload')::jsonb)::text, true);
select is(
  current_setting('test.first')::jsonb -> 'new_links',
  '[{"roster_key": "adult:morgan-quinn", "kind": "email", "value": "morgan.quinn@example.com"}]'::jsonb,
  'reports a link made since the last sync'
);
select is(
  current_setting('test.first')::jsonb -> 'refused_links',
  '[{"roster_key": "student:avery-quinn", "kind": "github", "value": "example-avery", "provider_account_id": "9003", "attempts": 2}]'::jsonb,
  'reports a refused second account'
);
select is(
  current_setting('test.second')::jsonb -> 'new_links',
  '[]'::jsonb,
  'reports each link only once'
);
select is(
  current_setting('test.second')::jsonb -> 'refused_links',
  '[]'::jsonb,
  'reports each refusal only once'
);

-- A payload with no people would mark everyone inactive; it's refused.
select throws_ok(
  $$select public.sync_roster('{"people": []}'::jsonb)$$,
  'P0001', 'no people sent',
  'refuses a payload with no people'
);
select throws_ok(
  $$select public.sync_roster('{}'::jsonb)$$,
  'P0001', 'no people sent',
  'refuses a payload without a people list'
);

-- A broken payload changes nothing.
select throws_ok(
  $$select public.sync_roster('{"people": [{"roster_key": "adult:morgan-quinn", "display_name": "Morgan Quinn"}], "memberships": [{"roster_key": "adult:morgan-quinn", "kind": "captain"}]}'::jsonb)$$,
  '22P02', null,
  'an unknown membership kind fails the whole sync'
);
reset role;
select results_eq(
  $$select count(*)::int from public.people where status = 'active'$$,
  array[3],
  'after a failed sync, nothing changed'
);

-- Morgan reads their own flag.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select results_eq(
  $$select mentor_ypp_pending from public.people where roster_key = 'adult:morgan-quinn'$$,
  array[true],
  'a person reads their own FIRST YPP flag'
);
reset role;

select * from finish();
rollback;
