-- Invented people for local development. Never real roster data.
--
-- Avery Quinn and Jordan Blake: students.
-- Morgan Quinn: Avery's parent.
-- Casey Blake: Jordan's parent and a mentor (one person, two memberships).
-- Riley Park: mentor.
-- Sam Ortiz: volunteer, board treasurer.

insert into public.people (id, roster_key, display_name) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'student:avery-quinn', 'Avery Quinn'),
  ('aaaaaaaa-0000-4000-8000-000000000002', 'student:jordan-blake', 'Jordan Blake'),
  ('aaaaaaaa-0000-4000-8000-000000000003', 'adult:morgan-quinn', 'Morgan Quinn'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'adult:casey-blake', 'Casey Blake'),
  ('aaaaaaaa-0000-4000-8000-000000000005', 'adult:riley-park', 'Riley Park'),
  ('aaaaaaaa-0000-4000-8000-000000000006', 'adult:sam-ortiz', 'Sam Ortiz');

insert into public.memberships (person_id, kind, student_id) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'student', null),
  ('aaaaaaaa-0000-4000-8000-000000000002', 'student', null),
  ('aaaaaaaa-0000-4000-8000-000000000003', 'parent', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'parent', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('aaaaaaaa-0000-4000-8000-000000000004', 'mentor', null),
  ('aaaaaaaa-0000-4000-8000-000000000005', 'mentor', null),
  ('aaaaaaaa-0000-4000-8000-000000000006', 'volunteer', null);

insert into public.roles (id, name, category) values
  ('board-president', 'Board president', 'board'),
  ('board-treasurer', 'Board treasurer', 'board'),
  ('board-secretary', 'Board secretary', 'board'),
  ('board-at-large', 'Board member at large', 'board'),
  ('committee-food', 'Food committee', 'committee'),
  ('lead-programming', 'Programming lead', 'lead');

insert into public.role_holders (person_id, role_id) values
  ('aaaaaaaa-0000-4000-8000-000000000006', 'board-treasurer'),
  ('aaaaaaaa-0000-4000-8000-000000000002', 'lead-programming');

insert into public.sign_in_keys (kind, value, person_id) values
  ('github', 'example-avery', 'aaaaaaaa-0000-4000-8000-000000000001'),
  ('github', 'example-jordan', 'aaaaaaaa-0000-4000-8000-000000000002'),
  ('github', 'example-casey', 'aaaaaaaa-0000-4000-8000-000000000004'),
  ('github', 'example-riley', 'aaaaaaaa-0000-4000-8000-000000000005'),
  ('email', 'morgan.quinn@example.com', 'aaaaaaaa-0000-4000-8000-000000000003'),
  ('email', 'sam.ortiz@example.com', 'aaaaaaaa-0000-4000-8000-000000000006');
