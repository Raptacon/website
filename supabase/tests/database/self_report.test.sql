-- Self-reported items: only your own, only items marked self, and undo.
-- Starts from the invented seed people (Avery: student; Riley: mentor);
-- everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000009', 'stranger@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001');
insert into public.skill_items (id, name, roles, verify_method, verify_by) values
  ('t-self', 'Join the team Discord', array['student', 'mentor'], 'self', null),
  ('t-self-mentors', 'CCSD annual training', array['ccsd-volunteer'], 'self', null),
  ('t-signoff', 'Git basics', array['student'], 'signoff', '{"role": "mentor"}'),
  ('t-self-gated', 'Needs Git basics first', array['student'], 'self', null);
update public.skill_items set requires = array['t-signoff'] where id = 't-self-gated';
insert into private.skill_catalog (only_row, season, version) values (true, '2026-27', 'test')
on conflict (only_row) do update set season = excluded.season, version = excluded.version;

set local role anon;
select throws_ok($$select public.record_self_report('t-self', true)$$, '42501', null, 'signed out: cannot report');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000009", "role": "authenticated"}';
select throws_like($$select public.record_self_report('t-self', true)$$, '%signoff refused (signer)%', 'unlinked: cannot report');
reset role;

-- Avery reports, repeats, undoes.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select is(public.record_self_report('t-self', true, ' Joined today '), '{"recorded": 1, "status": "complete"}'::jsonb, 'reports their own self item');
select is(public.record_self_report('t-self', true), '{"recorded": 0, "status": "complete"}'::jsonb, 'reporting it again changes nothing');
select is(public.record_self_report('t-self', false), '{"recorded": 1, "status": "todo"}'::jsonb, 'undoes it');
select results_eq(
  $$select action, note, person_id = verifier_id from public.skill_signoffs where item_id = 't-self' order by recorded_at$$,
  $$values ('complete', 'Joined today', true), ('revoke', '', true)$$,
  'recorded with themselves as signer, note trimmed, undo as a revoke'
);
select throws_like($$select public.record_self_report('t-signoff', true)$$, '%signoff refused (not-self)%', 'a signed-off skill can''t be self-reported');
select throws_like($$select public.record_self_report('t-self-gated', true)$$, '%signoff refused (prereq)%', 'a self-report needs its prerequisites too');
select throws_like($$select public.record_self_report('t-self-mentors', true)$$, '%signoff refused (not-for-role)%', 'an item not for them is refused');
select throws_like($$select public.record_self_report('t-nope', true)$$, '%signoff refused (unknown-item)%', 'an unknown item is refused');
select throws_like($$select public.record_self_report('t-self', true, repeat('x', 501))$$, '%signoff refused (input)%', 'a long note is refused');
-- There's no parameter naming whose item it is: only the signer's own.
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'record_self_report' and p.proargnames && array['person', 'person_id', 'people']),
  0,
  'the function takes no person: only the signed-in person''s own items'
);
reset role;

select * from finish();
rollback;
