-- Invented people for local development. Never real roster data.
--
-- Avery Quinn and Jordan Blake: students.
-- Morgan Quinn: Avery's parent.
-- Casey Blake: Jordan's parent and a mentor (one person, two memberships).
-- Riley Park: mentor.
-- Sam Ortiz: volunteer, board treasurer.
-- Skill progress and hours (end of file): Avery, Jordan and Riley.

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

insert into public.roles (id, name, category, role, tree) values
  ('board-president', 'Board president', 'board', 'board-president', ''),
  ('board-treasurer', 'Board treasurer', 'board', 'board-treasurer', ''),
  ('board-secretary', 'Board secretary', 'board', 'board-secretary', ''),
  ('board-at-large', 'Board member at large', 'board', 'board-at-large', ''),
  ('committee-food', 'Food committee', 'committee', 'committee-food', ''),
  ('lead-programming', 'Programming lead', 'lead', 'subteam-lead', 'programming');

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

-- Skill progress: items from the public skill-tree catalog, progress invented.
insert into public.skill_items (id, name, tree_id, tree_name, sort_order, baseline, roles, parts, kind, visibility, required, side_quest) values
  ('base-first-aid', 'First aid basics', 'baseline', 'Baseline', 1, true, '{student,mentor}', 0, 'check', 'team', true, false),
  ('base-git', 'Git basics', 'baseline', 'Baseline', 2, true, '{student}', 0, 'check', 'public', true, false),
  ('base-shadow-subteams', 'Shadow every subteam', 'baseline', 'Baseline', 3, true, '{student}', 6, 'check', 'public', true, false),
  ('hours-25', '25 hours', 'commitment', 'Commitment', 4, false, '{student,parent,mentor,volunteer,board}', 0, 'hours', 'public', true, false),
  ('hours-50', '50 hours', 'commitment', 'Commitment', 5, false, '{student,parent,mentor,volunteer,board}', 0, 'hours', 'public', true, false),
  ('onb-discord', 'Join the team Discord', 'onboarding', 'Onboarding', 6, false, '{student,parent,mentor,volunteer,board}', 0, 'check', 'team', true, false),
  ('onb-emergency-info', 'Emergency contact and medical info on file', 'onboarding', 'Onboarding', 7, false, '{student,mentor,volunteer,parent}', 0, 'check', 'mentors', true, false),
  ('onb-first-ypp', 'FIRST Youth Protection screening', 'onboarding', 'Onboarding', 8, false, '{mentor}', 0, 'external', 'mentors', true, false),
  ('onb-handbook', 'Read and sign the team handbook', 'onboarding', 'Onboarding', 9, false, '{student,parent,mentor,volunteer,board}', 0, 'signature', 'team', true, false),
  ('onb-safety-glasses', 'Your safety glasses', 'onboarding', 'Onboarding', 10, false, '{student}', 0, 'check', 'team', true, false),
  ('prog-python-basics', 'Python basics', 'programming', 'Programming', 11, false, '{student}', 0, 'check', 'public', true, false),
  ('prog-debugging', 'Debugging and the robot sim', 'programming', 'Programming', 12, false, '{student}', 0, 'check', 'public', true, false);

insert into public.skill_status (person_id, item_id, status, completed_at, parts_done, parts_total, verified_by) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'onb-handbook', 'complete', '2026-09-02T18:00:00Z', 0, 0, ''),
  ('aaaaaaaa-0000-4000-8000-000000000001', 'onb-discord', 'complete', '2026-09-02T18:00:00Z', 0, 0, ''),
  ('aaaaaaaa-0000-4000-8000-000000000001', 'base-git', 'complete', '2026-09-20T18:00:00Z', 0, 0, 'Riley Park'),
  ('aaaaaaaa-0000-4000-8000-000000000001', 'base-shadow-subteams', 'in_progress', null, 2, 6, ''),
  ('aaaaaaaa-0000-4000-8000-000000000001', 'prog-python-basics', 'complete', '2026-10-15T18:00:00Z', 0, 0, 'Riley Park'),
  ('aaaaaaaa-0000-4000-8000-000000000001', 'hours-25', 'complete', '2026-10-30T18:00:00Z', 0, 0, ''),
  ('aaaaaaaa-0000-4000-8000-000000000002', 'onb-handbook', 'complete', '2026-09-05T18:00:00Z', 0, 0, ''),
  ('aaaaaaaa-0000-4000-8000-000000000002', 'base-first-aid', 'complete', '2026-09-12T18:00:00Z', 0, 0, 'Casey Blake'),
  ('aaaaaaaa-0000-4000-8000-000000000005', 'onb-handbook', 'complete', '2026-08-20T18:00:00Z', 0, 0, ''),
  ('aaaaaaaa-0000-4000-8000-000000000005', 'onb-first-ypp', 'complete', '2026-08-25T18:00:00Z', 0, 0, ''),
  ('aaaaaaaa-0000-4000-8000-000000000005', 'onb-discord', 'complete', '2026-08-20T18:00:00Z', 0, 0, '');

insert into public.person_hours (person_id, season_hours, all_time_hours, last_checkin) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 38.5, 112, '2026-12-11T01:40:00Z'),
  ('aaaaaaaa-0000-4000-8000-000000000002', 12, 12, '2026-12-06T22:15:00Z'),
  ('aaaaaaaa-0000-4000-8000-000000000005', 64, 410.5, '2026-12-13T00:05:00Z');
