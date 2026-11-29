.PHONY: all install audit dev dev-stop stop clean realclean build format format-check test check-personal-data check-secrets db-start db-start-database db-stop db-reset db-test db-advisors db-link db-push-dry-run db-push db-advisors-remote db-counts-remote ci-db ci

# The production Supabase project (raptacon-website, org Raptacon). Not a
# secret: it's part of the project's public URL.
SUPABASE_PROJECT_REF = npvxwlngdhhfvwcnxqpm

# No usage data sent to Astro from local runs or CI.
export ASTRO_TELEMETRY_DISABLED = 1

# Local: format, then everything CI runs.
all: format ci

install:
	npm ci

# Registry signatures and provenance for every installed package, then known
# vulnerabilities.
audit:
	npm run --silent audit

# Dev server on http://localhost:4321; it keeps running in the background.
dev:
	npm run dev

dev-stop:
	-npm run --silent dev:stop

# Stop everything running locally: the dev server and local Supabase.
stop: dev-stop db-stop

# Stop everything, then remove build output. Keeps node_modules.
clean: stop
	rm -rf dist .astro

# Back to a fresh clone: also deletes node_modules, the local Supabase
# database (its Docker volumes) and CLI state. Keeps .env, which isn't in git.
# Run make install afterwards.
realclean: clean
	-npm run --silent db:wipe
	rm -rf node_modules supabase/.temp supabase/.branches

build:
	npm run build

format:
	npm run format

format-check:
	npm run format:check

test:
	npm test

# Local Supabase in Docker (database, sign-in, Studio on http://127.0.0.1:54323).
db-start:
	npm run db:start

# Only the database container: enough for db-reset, db-test and db-advisors,
# and far fewer image downloads (CI uses this).
db-start-database:
	npm run db:start:database

db-stop:
	-npm run --silent db:stop

# Rebuild the local database from supabase/migrations and supabase/seed.sql.
db-reset:
	npm run db:reset

# Database tests (supabase/tests): who can see whom. Needs make db-start.
db-test:
	npm run db:test

# Supabase's security and performance checks; fails on any warning.
db-advisors:
	npm run --silent db:advisors

# Production database. db-link once per machine (after npx supabase login; asks
# for the database password from 1Password). db-push-dry-run lists the
# migrations a push would apply; db-push applies them to production (it asks
# first; PUSH_FLAGS=--yes skips the question).
db-link:
	npx supabase link --project-ref $(SUPABASE_PROJECT_REF)

db-push-dry-run:
	npx supabase db push --remote --dry-run

db-push:
	npx supabase db push --remote $(PUSH_FLAGS)

# Supabase's security and performance checks on production (run after db-push).
db-advisors-remote:
	npm run --silent db:advisors:remote

# Row counts on production, for checking a sync (read-only; no names or keys).
db-counts-remote:
	npm run --silent db:counts:remote

# CI's database job: apply migrations and seed to a fresh local database, then
# the tests and advisors. Needs Docker.
ci-db: db-reset db-test db-advisors

# Real people's data never goes in this public repo.
check-personal-data:
	npm run --silent check:personal-data

# Scans the whole git history and the working tree for keys, tokens and
# passwords. Needs gitleaks (brew install gitleaks).
check-secrets:
	@command -v gitleaks >/dev/null || { echo "gitleaks not found: brew install gitleaks"; exit 1; }
	gitleaks git --redact --no-banner .
	gitleaks dir --redact --no-banner .

ci: audit format-check test check-personal-data check-secrets build
