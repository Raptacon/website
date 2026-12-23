# Deployment

The site is a Cloudflare Pages project, `raptacon-website`, served at `my.raptacon.com`. The decision and its alternatives are ADR 0004 in [Raptacon/raptacon-onboarding-system](https://github.com/Raptacon/raptacon-onboarding-system) (`docs/adr/0004-website-hosting-cloudflare-pages.md`).

## How a change ships

```mermaid
flowchart LR
  PR["Pull request<br/>(branch in this repo)"] --> J["checks, database, site<br/>(branch code, no secrets)"]
  J -->|pass| A{"Mentor approves<br/>the preview environment"}
  A --> PV["deploy (main's code + the built site)<br/>&lt;branch&gt;.raptacon-website.pages.dev"]
  M["Merge to main"] --> J2["checks, database, site"]
  J2 -->|pass| PROD["deploy: production<br/>my.raptacon.com"]
```

- The pull request shows the preview link ("View deployment") once it's deployed. Nothing deploys from a laptop.
- Pull requests from forks and Dependabot get no secrets, so they get no preview.
- Previews use the staging Supabase project, which holds invented people only; production uses production ([Staging](#staging), ADR 0005 in the onboarding repo).
- Rolling back: Cloudflare dashboard, Workers & Pages, `raptacon-website`, Deployments, then "Rollback" on an earlier production deployment. Then revert the change on `main` with a pull request.

## Keeping the token safe

The Cloudflare API token is the one secret in the pipeline. A branch's code, and every npm package it installs, is untrusted: a malicious package, a compromised account, or an AI coding agent that followed injected instructions could all try to read it. So:

- **Branch code never runs next to the token.** The `site` job builds the branch with no secrets and hands `dist/` on as an artifact. The `deploy` job checks out `main`, installs Wrangler from `main`'s lockfile, and uploads that artifact. A change to the deploy itself (`Makefile`, `package.json`, `scripts/deploy-url.mjs`) takes effect only once it's merged.
- **The token is an environment secret, not a repository secret.** Only jobs that name the `preview` or `production` environment can read it, and GitHub enforces that outside the workflow file. `preview` waits for a mentor's approval; `production` accepts only `main`.
- **Before approving a preview,** check the pull request's Files tab: a change under `.github/` can change what the deploy job runs. If it touches `.github/`, review that first, or don't approve.
- **Actions are pinned to commit SHAs** (a moved tag can't swap in new code); Dependabot proposes updates after 14 days. Every job's `permissions` is set, and checkout doesn't keep the GitHub token.
- **`make check-workflows`** (zizmor) lints the workflows for injection, broad permissions and unpinned actions; CodeQL scans the code and the workflows.
- **npm:** `.npmrc` refuses packages newer than 14 days, install scripts not listed in `package.json` `allowScripts`, and git or tarball dependencies; `make audit` checks registry signatures and known vulnerabilities. `overrides` moves svgo (pulled in by Astro) to css-select 7 and css-what 8, whose css-what and domutils releases fix denial-of-service advisories; svgo 4.1.0 asks for the older majors.
- **Secrets in commits:** gitleaks over the full history in CI, and GitHub secret scanning with push protection.

## Security headers

`public/_headers` sets them on every response. The Content-Security-Policy allows scripts and styles from the site only and connections to the build's own Supabase project only (production, or staging for previews: `scripts/write-headers.mjs` fills it in after the build), and blocks framing. Astro writes CSS to files (`build.inlineStylesheets: "never"` in `astro.config.mjs`), because the policy allows no inline styles or scripts. A page that needs another host (fonts, an API) needs that host added to the policy.

Check production: `curl -sI https://my.raptacon.com/members/`.

## Staging

`raptacon-website-staging` (ref `jvstqzwzbwwtauyoudbw`) is a second Supabase project for previews (ADR 0005 in the onboarding repo). It holds the invented people in `supabase/seed.sql` and nothing else: never a roster sync, never real data.

- **Migrations:** after every merge to `main`, the `staging-migrations` job runs `make db-push-staging`. Production stays a manual `make db-push`, after staging has taken the migration.
- **Reset:** Actions, `staging-reset`, Run workflow. It wipes staging and rebuilds it from the migrations and `seed.sql`. Only CI resets staging: `make db-reset-staging` refuses where `supabase/seed.local.sql` exists.
- **Testers:** to sign in on a preview as an invented person, a mentor adds the tester's GitHub username in staging's dashboard: Table Editor, `sign_in_keys`, a row with kind `github`, the username in lowercase, and that person's id. Never in the repo. A reset removes these rows.
- **Paused:** free projects pause after a week without use, and previews then can't load data. Resume it in the dashboard.

### Staging setup (once)

1. **Supabase, staging project:**
   - Authentication, Sign In / Providers: Email off; GitHub on, with the staging OAuth app below.
   - Authentication, URL Configuration: Site URL `https://raptacon-website.pages.dev`; Redirect URLs `https://*.raptacon-website.pages.dev/**`.
   - Database, Settings: enforce SSL.
2. **GitHub OAuth app for staging** (Raptacon org, Developer settings, OAuth Apps): name `Raptacon members portal (staging)`, homepage `https://raptacon-website.pages.dev`, callback `https://jvstqzwzbwwtauyoudbw.supabase.co/auth/v1/callback`. Client ID and secret into staging's GitHub provider and 1Password.
3. **Connection string:** staging, Connect, **Session pooler** (GitHub's runners have no IPv6, which the direct connection needs), with the database password filled in. Save it in 1Password, then:

```bash
gh secret set STAGING_DB_URL -R Raptacon/website --env staging
gh variable set STAGING_SUPABASE_URL -R Raptacon/website --body https://jvstqzwzbwwtauyoudbw.supabase.co
gh variable set STAGING_SUPABASE_PUBLISHABLE_KEY -R Raptacon/website
```

4. **First fill:** Actions, `staging-reset`, Run workflow.

## Settings

GitHub, Settings:

| Where                                     | Name                               | Value                                                  |
| ----------------------------------------- | ---------------------------------- | ------------------------------------------------------ |
| Environments, `preview`, secret           | `CLOUDFLARE_API_TOKEN`             | API token, Cloudflare Pages Edit only (1Password)      |
| Environments, `production`, secret        | `CLOUDFLARE_API_TOKEN`             | The same token                                         |
| Secrets and variables, Actions, Variables | `CLOUDFLARE_ACCOUNT_ID`            | The Cloudflare account ID                              |
|                                           | `PUBLIC_SUPABASE_URL`              | `https://npvxwlngdhhfvwcnxqpm.supabase.co`             |
|                                           | `PUBLIC_SUPABASE_PUBLISHABLE_KEY`  | Supabase, Project Settings, API Keys, publishable key  |
|                                           | `STAGING_SUPABASE_URL`             | `https://jvstqzwzbwwtauyoudbw.supabase.co`             |
|                                           | `STAGING_SUPABASE_PUBLISHABLE_KEY` | Staging's publishable key                              |
| Environments, `staging`, secret           | `STAGING_DB_URL`                   | Staging's session pooler connection string (1Password) |

The publishable key and account ID aren't secrets (the key is in every page the browser loads); the API token is. Environments: `preview` has Chris as required reviewer; `production` and `staging` allow `main` only.

## One-time setup

### 1. Cloudflare Pages project

Cloudflare dashboard (the account in ADR 0004), Workers & Pages, Create, Pages, "Upload assets" (direct upload, no Git connection). Name it `raptacon-website` and create it; the first deploy from CI fills it. Its production branch is `main`.

### 2. API token

My Profile, API Tokens, Create Token, Custom token:

- Permissions: Account, Cloudflare Pages, Edit.
- Account resources: Include, the one account.
- Save it in 1Password, then add it to GitHub from your own terminal (it prompts for the value):

```bash
gh secret set CLOUDFLARE_API_TOKEN -R Raptacon/website --env preview
gh secret set CLOUDFLARE_API_TOKEN -R Raptacon/website --env production
gh variable set CLOUDFLARE_ACCOUNT_ID -R Raptacon/website
gh variable set PUBLIC_SUPABASE_URL -R Raptacon/website --body https://npvxwlngdhhfvwcnxqpm.supabase.co
gh variable set PUBLIC_SUPABASE_PUBLISHABLE_KEY -R Raptacon/website
```

### 3. GitHub sign-in (OAuth app)

GitHub, the Raptacon organization, Settings, Developer settings, OAuth Apps, New OAuth App:

- Application name: `Raptacon members portal`
- Homepage URL: `https://my.raptacon.com`
- Authorization callback URL: `https://npvxwlngdhhfvwcnxqpm.supabase.co/auth/v1/callback`

Generate a client secret. Put the client ID and secret in Supabase (Authentication, Sign In / Providers, GitHub) and in 1Password.

### 4. Supabase sign-in

Supabase, Authentication, URL Configuration:

- Site URL: `https://my.raptacon.com`
- Redirect URLs: `https://my.raptacon.com/members/`

### 5. Domain

1. Pages project, Custom domains, Set up a domain: `my.raptacon.com`. Cloudflare shows the CNAME target, `raptacon-website.pages.dev`.
2. GoDaddy DNS for raptacon.com: add a CNAME record, name `my`, value `raptacon-website.pages.dev`.
3. Wait for the custom domain to show Active (Cloudflare issues the certificate).

### 6. Check

- `curl -sI https://my.raptacon.com/members/` shows the Content-Security-Policy.
- Sign in with GitHub at `https://my.raptacon.com/members/`: a linked roster person sees their own row.
- The next roster sync posts the new link in `#roster-review`, and `make db-counts-remote` shows it.
