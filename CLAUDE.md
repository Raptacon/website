# Raptacon 3200 website

Public repo: the team site at raptacon.com and the members portal at
raptacon.com/members (Astro on Cloudflare Pages, Supabase backend; schema and
row-level security as migrations in supabase/).

## Rules

- Public repo: never commit real people's data (names, emails, phones,
  Student IDs, usernames from the roster, forms or reports) or secrets.
  Fixtures and seeds use invented people: example.com emails, 555-01xx phones.
- Access control lives in row-level security, not in page code. Every new
  table gets RLS policies in the same migration.
- The browser only ever gets the Supabase anon key. The service-role key is
  never used in this repo's front end.
- `make ci` before every push: tests, the personal-data check, the secret scan.
