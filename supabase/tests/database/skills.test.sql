-- Skill progress: who sees whose progress and hours, and what sync_skills
-- replaces. Starts from the invented seed people and progress; everything
-- rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(18);

insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000009', 'stranger@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');

-- Signed out: nothing.
set local role anon;
select throws_ok('select * from public.skill_status', '42501', null, 'signed out: progress is off limits');
select throws_ok('select * from public.skill_items', '42501', null, 'signed out: catalog is off limits');
reset role;

-- A student sees their own progress and hours, and the whole catalog.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select results_eq(
  'select distinct person_id from public.skill_status',
  $$values ('aaaaaaaa-0000-4000-8000-000000000001'::uuid)$$,
  'student: sees only their own progress'
);
select results_eq(
  'select season_hours from public.person_hours',
  array[38.5::numeric],
  'student: sees only their own hours'
);
select results_eq('select count(*)::int from public.skill_items', array[12], 'student: sees the catalog');
select results_eq(
  $$select verified_by from public.skill_status where item_id = 'prog-python-basics'$$,
  array['Riley Park'],
  'student: sees who signed them off'
);
reset role;

-- A parent sees their student's progress, and nobody else's.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select results_eq(
  'select distinct person_id from public.skill_status',
  $$values ('aaaaaaaa-0000-4000-8000-000000000001'::uuid)$$,
  'parent: sees their student''s progress'
);
select results_eq('select count(*)::int from public.person_hours', array[1], 'parent: sees their student''s hours only');
reset role;

-- An active mentor sees everyone's.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select results_eq('select count(distinct person_id)::int from public.skill_status', array[3], 'mentor: sees everyone''s progress');
reset role;

-- Signed in but not linked: nothing but the catalog.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000009", "role": "authenticated"}';
select is_empty('select 1 from public.skill_status', 'unlinked: sees no progress');
select is_empty('select 1 from public.person_hours', 'unlinked: sees no hours');
select throws_ok(
  $$select public.sync_skills('{"items": [{"id": "x", "name": "x"}]}'::jsonb)$$,
  '42501', null, 'signed in: cannot sync skills'
);
reset role;

-- The sync replaces the catalog, progress and hours; unknown people and
-- items are skipped and counted.
set local role service_role;
select is(
  public.sync_skills($${
    "items": [
      {"id": "onb-handbook", "name": "Read and sign the handbook", "tree_id": "onboarding", "tree_name": "Onboarding", "sort_order": 1, "roles": ["student", "parent"]},
      {"id": "base-git", "name": "Git basics", "tree_id": "baseline", "tree_name": "Baseline", "sort_order": 2, "baseline": true}
    ],
    "status": [
      {"roster_key": "student:avery-quinn", "item_id": "base-git", "status": "complete", "completed_at": "2026-12-01T18:00:00Z", "verified_by": "Riley Park"},
      {"roster_key": "student:avery-quinn", "item_id": "retired-item", "status": "complete"},
      {"roster_key": "student:nobody", "item_id": "base-git", "status": "complete"}
    ],
    "hours": [
      {"roster_key": "student:avery-quinn", "season_hours": 40, "all_time_hours": 113.5, "last_checkin": "2026-12-13T01:40:00Z"},
      {"roster_key": "student:nobody", "season_hours": 1}
    ]
  }$$::jsonb),
  '{"skill_items": 2, "skill_status": 1, "skill_status_skipped": 2, "person_hours": 1, "person_hours_skipped": 1}'::jsonb,
  'sync: counts what it kept and skipped'
);
select results_eq('select count(*)::int from public.skill_items', array[2], 'sync: items not sent are removed');
select results_eq(
  'select item_id, verified_by from public.skill_status',
  $$values ('base-git', 'Riley Park')$$,
  'sync: progress is replaced'
);
select results_eq(
  'select all_time_hours from public.person_hours',
  array[113.5::numeric],
  'sync: hours are replaced'
);
select results_eq(
  'select last_checkin from public.person_hours',
  array['2026-12-13T01:40:00Z'::timestamptz],
  'sync: the last check-in is kept as a moment'
);
select throws_ok(
  $$select public.sync_skills('{"items": []}'::jsonb)$$,
  'P0001', 'no skill items sent', 'sync: an empty catalog is refused'
);
reset role;

select * from finish();
rollback;
