-- Skill sign-offs: what only the portal does (who can call what, limits on
-- input, who reads which sign-offs, the copy to the roster). The rules
-- themselves are in signoff_cases.test.sql. Starts from the invented seed
-- people; everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

-- Signed-in users can't call record_signoffs until it's released (ADR 0008).
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select throws_ok(
  $$select public.record_signoffs('x', array[gen_random_uuid()], 'passed')$$,
  '42501', null, 'before release: signed-in users cannot call record_signoffs'
);
reset role;
grant execute on function public.record_signoffs(text, uuid[], text, text, text, text, text) to authenticated;

insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'jordan@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'morgan.quinn@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000009', 'stranger@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('bbbbbbbb-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, roles, verify_method, verify_by) values
  ('t-any-mentor', 'Any mentor item', array['student'], 'signoff', '{"role": "mentor"}');
insert into private.skill_catalog (only_row, season, version) values (true, '2026-27', 'test')
on conflict (only_row) do update set season = excluded.season, version = excluded.version;

-- Signed out: nothing.
set local role anon;
select throws_ok(
  $$select public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed')$$,
  '42501', null, 'signed out: cannot sign off'
);
select throws_ok('select * from public.skill_signoffs', '42501', null, 'signed out: sign-offs are off limits');
reset role;

-- Signed in but not linked to the roster.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000009", "role": "authenticated"}';
select throws_like(
  $$select public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed')$$,
  '%signoff refused (signer)%', 'unlinked: cannot sign off'
);
reset role;

-- Riley, a mentor: the only way in is record_signoffs.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select throws_ok(
  $$insert into public.skill_signoffs (season, person_id, item_id, item_name, action, verifier_id, verifier_name)
    values ('2026-27', 'aaaaaaaa-0000-4000-8000-000000000001', 't-any-mentor', 'x', 'complete',
      'aaaaaaaa-0000-4000-8000-000000000005', 'x')$$,
  '42501', null, 'mentor: cannot write the table directly'
);
select throws_like(
  $$select public.record_signoffs('t-any-mentor', array(select gen_random_uuid() from generate_series(1, 61)), 'passed')$$,
  '%signoff refused (people)%', 'at most 60 people at a time'
);
select throws_like(
  $$select public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed')$$,
  '%signoff refused (people)%', 'someone listed twice is refused'
);
select throws_like(
  $$select public.record_signoffs('t-any-mentor', '{}'::uuid[], 'passed')$$,
  '%signoff refused (people)%', 'nobody chosen is refused'
);
select throws_like(
  $$select public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'done')$$,
  '%signoff refused (result)%', 'an unknown result is refused'
);
select throws_like(
  $$select public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed',
    evidence_url => 'javascript:alert(1)')$$,
  '%signoff refused (input)%', 'an evidence link must be https'
);
select throws_like(
  $$select public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed',
    note => repeat('x', 501))$$,
  '%signoff refused (input)%', 'a note over 500 characters is refused'
);
select is(
  (public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000001']::uuid[], 'passed',
    value => ' 12.5 ', note => ' Great work ', evidence_url => 'https://example.com/photo') ->> 'recorded')::int,
  1, 'mentor: signs off a student'
);
select results_eq(
  $$select action, value, note, evidence_url, verifier_name, season, catalog_version, item_name
    from public.skill_signoffs$$,
  $$values ('complete', '12.5', 'Great work', 'https://example.com/photo', 'Riley Park', '2026-27', 'test', 'Any mentor item')$$,
  'the sign-off keeps what was recorded, trimmed, with the signer''s name and the catalog''s season'
);
select throws_ok(
  $$update public.skill_signoffs set action = 'revoke'$$,
  '42501', null, 'mentor: cannot change a sign-off'
);
select throws_ok(
  $$delete from public.skill_signoffs$$,
  '42501', null, 'mentor: cannot delete a sign-off'
);
select is(
  (public.record_signoffs('t-any-mentor', array['aaaaaaaa-0000-4000-8000-000000000002']::uuid[], 'not_yet') ->> 'recorded')::int,
  1, 'mentor: records a "not yet" for another student'
);
select results_eq('select count(*)::int from public.skill_signoffs', array[2], 'mentor: sees every sign-off');
reset role;

-- Avery sees their own sign-off, not Jordan's.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select results_eq(
  'select person_id from public.skill_signoffs',
  $$values ('aaaaaaaa-0000-4000-8000-000000000001'::uuid)$$,
  'student: sees only their own sign-offs'
);
reset role;

-- Morgan, Avery's parent, sees Avery's.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000003", "role": "authenticated"}';
select results_eq(
  'select person_id from public.skill_signoffs',
  $$values ('aaaaaaaa-0000-4000-8000-000000000001'::uuid)$$,
  'parent: sees their student''s sign-offs only'
);
select throws_ok('select public.take_signoffs()', '42501', null, 'signed in: cannot take sign-offs for the roster');
select throws_ok(
  $$select public.confirm_signoffs(array[gen_random_uuid()])$$,
  '42501', null, 'signed in: cannot mark sign-offs copied'
);
reset role;

-- The copy to the roster: uncopied sign-offs, oldest first, with roster keys.
set local role service_role;
select results_eq(
  $$select s ->> 'person_roster_key', s ->> 'verifier_roster_key', s ->> 'action'
    from jsonb_array_elements(public.take_signoffs()) s$$,
  $$values ('student:avery-quinn', 'adult:riley-park', 'complete'), ('student:jordan-blake', 'adult:riley-park', 'progress')$$,
  'take_signoffs: uncopied sign-offs with roster keys'
);
select is(
  public.confirm_signoffs(array(select (s ->> 'id')::uuid from jsonb_array_elements(public.take_signoffs()) s limit 1)),
  1, 'confirm_signoffs: marks what was copied'
);
select is(jsonb_array_length(public.take_signoffs()), 1, 'take_signoffs: copied sign-offs are not sent again');
select is(
  public.confirm_signoffs(array(select id from public.skill_signoffs)),
  1, 'confirm_signoffs: already-copied sign-offs are not counted again'
);
reset role;

select * from finish();
rollback;
