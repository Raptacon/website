# Contributing

## How a change gets in

1. Branch from `main` in this repo (not a fork, so CI can build a preview), and open a pull request.
2. Run `make ci` before you push. It runs the tests, the personal-data check, the secret scan and the workflow security check.
3. CI must pass: `checks`, `database` and `site`.
4. A mentor approves the preview deploy. The pull request then shows a "View deployment" link to your branch's own copy of the site. Previews use a test database of invented people; to sign in on one, ask a mentor to set you up as one of them.
5. Someone other than you approves the pull request. A change to a file listed in `.github/CODEOWNERS` (CI, packages, the database, security headers) needs a mentor's approval.
6. A new push after an approval needs approving again. Then merge: `main` deploys to `my.raptacon.com`.

## Reviewing someone's pull request

- Open the preview and try the change. Does it do what the description says?
- Read the Files tab, all of it. Ask about anything you don't understand; "what does this line do?" is a good review comment.
- Approve only what you've read. An approval says "I checked this", not "looks fine".
- Look twice at changes under `.github/`, to `package.json` or `package-lock.json`, or any new `<script>` or outside address. Those are where a stolen password or a bad package gets in; leave them to a mentor.

## Rules

1. **Invented people only.** Never copy a name, email, phone number, Student ID or username from the roster, a form, a report or a screenshot. Use `example.com` emails and 555-01xx phone numbers.
2. **No secrets.** If you need a key, add its name to `.env.example` and put the value in your own `.env`. If you commit a secret by mistake, tell a mentor straight away: the key has to be replaced, because deleting the commit doesn't remove it from GitHub.
3. **New packages need a mentor.** Add a package only by its exact name, after checking it on npmjs.com (who publishes it, how many downloads, how long it's existed). AI tools sometimes suggest packages that don't exist, and attackers register those names. `.npmrc` refuses packages less than 14 days old and install scripts, so `npm install` errors are usually that guard working: ask before working around one.
4. **AI tools are welcome; their output is yours.** Read and understand every line before you commit it. Never paste a key, a token or someone's data into an AI chat. AI agents never run inside this repo's workflows, because anything in a pull request (a comment, a file) could instruct them.
5. **Workflows:** actions pinned to a full commit SHA with the version in a comment, `permissions` set per job, `persist-credentials: false` on checkout, and no `${{ }}` of pull request text inside `run:`. `make check-workflows` (zizmor) checks these.
