# Raptacon 3200 website

The team website for FRC Team 3200 Raptacon, at raptacon.com.

- **Public site:** about, robots, join, sponsors, the competition page.
- **Members portal** (`raptacon.com/members`, also `my.raptacon.com`): students, mentors and parents sign in to see their skills, hours, onboarding and orders. Mentors sign off skills there.
- **Backend:** Supabase (Postgres, sign-in, row-level security). The schema and access rules are migrations in `supabase/`. Diagrams of the system, schema, sign-in and access: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Built with Astro on Cloudflare Pages: CI deploys `main` to `my.raptacon.com` after every check passes. Setup and settings: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md). The skill catalog is a separate site, skills.raptacon.com.

## This repo is public

- **No real people's data.** Seed data, test fixtures, examples and screenshots use invented people: `example.com` emails, phone numbers in the 555-0100 to 555-0199 range, no Student IDs. Real data lives in the team roster and in Supabase.
- **No secrets.** Keys, tokens and passwords go in `.env` (gitignored), Cloudflare and Supabase settings, and the team password manager. `.env.example` lists the names.
- CI fails on either. Run the same checks locally before you push.

## Checks

```bash
make ci   # tests, personal-data check, secret scan (needs: brew install gitleaks)
```

See CONTRIBUTING.md.
