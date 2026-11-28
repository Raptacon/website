-- Adds you to the local database so you can sign in with your own GitHub
-- account. Copy to supabase/seed.local.sql (gitignored, never committed), put in
-- your name and GitHub username (lowercase), then run make db-reset.
insert into public.people (id, roster_key, display_name) values
  ('cccccccc-0000-4000-8000-000000000001', 'adult:local-me', 'Your Name');
insert into public.memberships (person_id, kind) values
  ('cccccccc-0000-4000-8000-000000000001', 'mentor');
insert into public.sign_in_keys (kind, value, person_id) values
  ('github', 'your-github-username', 'cccccccc-0000-4000-8000-000000000001');
