-- "Ready for you to sign off" (signoff_ready). Starts from the invented seed
-- people (Riley: mentor; Avery, Jordan: students; Casey: mentor and Jordan's
-- parent); results are limited to them and this test's items, since a local
-- seed.local.sql can add people. Everything rolls back at the end.
begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

insert into auth.users (id, email, email_confirmed_at) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'avery@school.test', now()),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'casey@example.com', now()),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'riley@example.com', now());
insert into public.account_links (auth_user_id, person_id) values
  ('bbbbbbbb-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('bbbbbbbb-0000-4000-8000-000000000005', 'aaaaaaaa-0000-4000-8000-000000000005');
insert into public.skill_items (id, name, tree_name, roles, verify_method, verify_by, requires, sort_order) values
  ('t-pre', 'Prerequisite', 'Test', array['student'], 'signoff', '{"role": "mentor"}', '{}', 900),
  ('t-after', 'After the prerequisite', 'Test', array['student'], 'signoff', '{"role": "mentor"}', array['t-pre'], 901),
  ('t-lead', 'Lead mentor only', 'Test', array['student'], 'signoff', '{"role": "lead-mentor"}', '{}', 902);
insert into public.skill_status (person_id, item_id, status) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 't-pre', 'complete');
update public.skill_items set description = 'Talk it through with a mentor.' where id = 't-pre';
update public.skill_items set tree_id = 'test' where id like 't-%';
create temporary view ready_here as
  select g ->> 'id' as id, p ->> 'name' as name
  from jsonb_array_elements(public.signoff_ready()) g, jsonb_array_elements(g -> 'people') p
  where g ->> 'id' like 't-%' and p ->> 'id' like 'aaaaaaaa-%';
grant select on ready_here to authenticated;

set local role anon;
select throws_ok('select public.signoff_ready()', '42501', null, 'signed out: nothing');
reset role;

-- Riley, a mentor.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select results_eq(
  $$select id, name from ready_here order by 1, 2$$,
  $$values ('t-after', 'Avery Quinn'), ('t-pre', 'Jordan Blake')$$,
  'mentor: people with the prerequisites done and the skill not yet; nothing they can''t sign off'
);
select is(
  (select array[g ->> 'tree_id', g ->> 'tree_name'] from jsonb_array_elements(public.signoff_ready()) g where g ->> 'id' = 't-after'),
  array['test', 'Test'],
  'each skill names its tree, with its id for the skill tree link'
);
select results_eq(
  $$select g ->> 'id', g ->> 'description', (g ->> 'open_to_all')::boolean
    from jsonb_array_elements(public.signoff_ready()) with ordinality as x (g, n)
    where g ->> 'id' like 't-%' order by n$$,
  $$values ('t-after', '', false), ('t-pre', 'Talk it through with a mentor.', true)$$,
  'each skill has its description; skills reached through prerequisites come before ones open to all'
);
select is(
  (select (g ->> 'open_to_all')::boolean from jsonb_array_elements(public.signoff_ready()) g where g ->> 'id' = 't-after'),
  false,
  'a skill with a prerequisite is not open to all'
);
reset role;

-- Casey, a mentor and Jordan's parent: never their own child.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000004", "role": "authenticated"}';
select results_eq(
  $$select id, name from ready_here order by 1, 2$$,
  $$values ('t-after', 'Avery Quinn')$$,
  'parent and mentor: their own child is left out'
);
reset role;

-- Avery, a student without a role: nothing, and never themselves.
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000001", "role": "authenticated"}';
select is_empty('select 1 from ready_here', 'student: nothing to sign off');
reset role;

-- Done people drop off.
insert into public.skill_status (person_id, item_id, status) values
  ('aaaaaaaa-0000-4000-8000-000000000002', 't-pre', 'complete');
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select results_eq(
  $$select id, name from ready_here where id = 't-pre'$$,
  $$select null::text, null::text where false$$,
  'someone who has the skill is no longer listed'
);
reset role;

-- Riley as the lead mentor: a skill its rule gives to others (Jordan, the
-- programming lead) is a reminder naming them; a safety skill whose rule
-- doesn't name the lead mentor isn't offered at all.
insert into public.roles (id, name, category, role, tree) values
  ('lead-mentor', 'Lead mentor', 'subteam-mentor', 'lead-mentor', '')
on conflict (id) do nothing;
insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000005', 'lead-mentor');
insert into public.skill_items (id, name, tree_id, tree_name, roles, verify_method, verify_by, safety, sort_order) values
  ('t-prog', 'Programming skill', 'test', 'Test', array['student'], 'signoff', '{"role": "subteam-lead", "tree": "programming"}', false, 903),
  ('t-prog-safe', 'Programming safety skill', 'test', 'Test', array['student'], 'signoff', '{"role": "subteam-lead", "tree": "programming"}', true, 904);
set local role authenticated;
set local request.jwt.claims = '{"sub": "bbbbbbbb-0000-4000-8000-000000000005", "role": "authenticated"}';
select is(
  (select array[(g ->> 'reminder'), (g -> 'signers')::text] from jsonb_array_elements(public.signoff_ready()) g where g ->> 'id' = 't-prog'),
  array['true', '["Jordan Blake"]'],
  'lead mentor: a skill for its own signers is a reminder naming them'
);
select is(
  (select (g ->> 'reminder')::boolean from jsonb_array_elements(public.signoff_ready()) g where g ->> 'id' = 't-after'),
  false,
  'lead mentor: a skill whose rule names them is not a reminder'
);
select is(
  (select count(*)::int from jsonb_array_elements(public.signoff_ready()) g where g ->> 'id' = 't-prog-safe'),
  0,
  'lead mentor: a safety skill whose rule doesn''t name them isn''t offered'
);
reset role;

select * from finish();
rollback;
