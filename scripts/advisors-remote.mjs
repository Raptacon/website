// Supabase's security and performance advisors on the production project,
// failing on any warning or error except the ones listed in IGNORED (each
// with its reason). Used by `make db-advisors-remote`.
import { spawnSync } from "node:child_process";

const IGNORED = {
  // Checks passwords against HaveIBeenPwned. The portal has no password
  // sign-in (email sign-in is off; GitHub only), and the check needs a paid
  // plan.
  auth_leaked_password_protection: "no password sign-in",
};

const run = spawnSync(
  "supabase",
  [
    "db",
    "advisors",
    "--remote",
    "--output-format",
    "json",
    "--fail-on",
    "none",
  ],
  { encoding: "utf8", stdio: ["inherit", "pipe", "inherit"] },
);
if (run.status !== 0) {
  process.stdout.write(run.stdout ?? "");
  process.exit(run.status ?? 1);
}

const start = run.stdout.indexOf("{");
const report = JSON.parse(run.stdout.slice(start));
const findings = report.results ?? [];
let failed = 0;
for (const f of findings) {
  const key = f.cacheKey ?? f.name;
  if (IGNORED[key]) {
    console.log(`ignored ${f.level} ${f.name}: ${IGNORED[key]}`);
    continue;
  }
  console.log(`${f.level} ${f.name}: ${f.title}\n  ${f.remediation ?? ""}`);
  if (f.level === "WARN" || f.level === "ERROR") failed += 1;
}
console.log(
  failed ? `${failed} advisor finding(s) to fix` : "no advisor findings to fix",
);
process.exit(failed ? 1 : 0);
