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

// The portal's API: SECURITY DEFINER functions in public that signed-in users
// call on purpose. Each checks who is calling and what they may do; the tables
// they write stay read-only to signed-in users. The advisor flags every such
// function (authenticated_security_definer_function_executable), so each one
// is listed here by name with what it does, and a new one fails until it is.
const API_FUNCTIONS = {
  my_portal_view: "the members page: how the portal sees you",
  my_signoff_skills: "skills the signed-in person may sign off",
  signoff_people: "who may be signed off for a skill",
  signoff_ready: "people ready for the signed-in person's sign-off",
  record_signoffs: "signs people off, under ADR 0008's rules",
  record_self_report: "a self-reported skill",
  request_session: "requests a session (ADR 0010)",
  answer_session: "yes or no to a place you were asked for",
  ask_session_person: "the requester asks someone for a place",
  join_session: "a mentor joins a session",
  rsvp_session: "I'll be there / Can't make it",
  set_session_required: "the requester marks people required",
  change_session: "the requester changes time, place or note",
  cancel_session: "the requester cancels",
  restore_session: "the requester restores a cancelled session",
  confirm_attendance: "whoever runs the session confirms who came",
  record_session_signoffs: "sign-offs at a session, through record_signoffs",
  session_state: "what a visible session is waiting for",
  my_session_catalog: "the sessions page: catalog sessions and who they fit",
  session_candidates: "who may fill each place of a session being requested",
  can_request_sessions: "whether to link the sessions page",
  first_steps:
    "the members page: your FIRST steps left, and who asked a lead mentor to check",
  ask_first_check: "ask a lead mentor to check a FIRST step you've done",
  my_session_places:
    "the members page: sessions asked of you, with where each place stands",
  coming_up_sessions:
    "the members page: confirmed sessions with how they fit you and RSVPs",
  session_page: "a session's own page, and its run screen for whoever runs it",
};
const isApiFunction = (f) =>
  f.name === "authenticated_security_definer_function_executable" &&
  f.metadata?.schema === "public" &&
  Object.hasOwn(API_FUNCTIONS, f.metadata?.name ?? "");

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
  if (isApiFunction(f)) {
    console.log(`api ${f.metadata.name}: ${API_FUNCTIONS[f.metadata.name]}`);
    continue;
  }
  console.log(`${f.level} ${f.name}: ${f.title}\n  ${f.remediation ?? ""}`);
  if (f.level === "WARN" || f.level === "ERROR") failed += 1;
}
console.log(
  failed ? `${failed} advisor finding(s) to fix` : "no advisor findings to fix",
);
process.exit(failed ? 1 : 0);
