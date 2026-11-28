# Contributing

1. Branch from `main`, and open a pull request. CI must pass before merging.
2. Run `make ci` before you push. It runs the tests, the personal-data check and the secret scan.
3. **Invented people only.** Never copy a name, email, phone number, Student ID or username from the roster, a form, a report or a screenshot. Use `example.com` emails and 555-01xx phone numbers.
4. **No secrets.** If you need a key, add its name to `.env.example` and put the value in your own `.env`. If you commit a secret by mistake, tell a mentor straight away: the key has to be replaced, because deleting the commit doesn't remove it from GitHub.
