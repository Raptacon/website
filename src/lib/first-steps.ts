// FIRST steps: what the FIRST Dashboard still needs from someone, from
// first_steps() and session_candidates(). The banners on the members page,
// a parent's line for each student, the lead mentors' list of check
// requests, and the sessions page's mentors who aren't cleared yet. No I/O,
// so it's tested on its own (test/first-steps.test.mjs).

export type Step = "register" | "consent" | "ypp" | "screening" | "training";

export interface FirstSteps {
  missing: Step[];
  // Listed as a mentor on the roster, and not cleared yet.
  mentor_pending: boolean;
  student: boolean;
  asked: Partial<Record<Step, string>>;
  students: { name: string; missing: Step[] }[];
  // Lead mentors only.
  waiting: { name: string; step: Step; asked_at: string }[];
}

export interface Banner {
  step: Step;
  title: string;
  text: string;
  // Training is shown, but nobody needs it to take part.
  required: boolean;
  // "You asked a lead mentor to check on ...", or "".
  asked: string;
}

export const DASHBOARD_URL = "https://my.firstinspires.org/Dashboard/";

// What the step's FIRST Dashboard banner says, in a few words.
export const STEP_SHORT: Record<Step, string> = {
  register: "Not registered with the team",
  consent: "Consent & Release not on record",
  ypp: "Youth Protection Policy not agreed to",
  screening: "Screening vendor not finished",
  training: "Role-specific training not finished",
};

const STEP_TEXT: Record<Step, string> = {
  register:
    "You aren't registered with team 3200 in the FIRST Dashboard yet. Log into your FIRST Dashboard and register with the team.",
  consent:
    "FIRST doesn't have your Consent & Release on record. Log into your FIRST Dashboard and complete it.",
  ypp: "You haven't agreed to the Youth Protection Policy for the current season. Log into your FIRST Dashboard and agree to it.",
  screening:
    "You need to log into your FIRST Dashboard and proceed to the screening vendor.",
  training:
    "Log into your FIRST Dashboard and finish the role-specific training. It isn't required to mentor, but FIRST asks for it.",
};

// A parent registers by creating their FIRST account and claiming their
// student.
const PARENT_REGISTER =
  "You haven't finished registering in the FIRST Dashboard. Log into your FIRST Dashboard, create your account if you don't have one, and claim your student on team 3200.";

const MENTOR_ACCESS =
  " Mentor access, like seeing students' progress and signing off skills, starts once your Consent & Release, Youth Protection and screening are all marked.";

const STUDENT_CONSENT =
  " A parent or guardian completes it for a student under 18.";

const DATE = new Intl.DateTimeFormat("en-US", {
  month: "short",
  day: "numeric",
});

export function askedText(at: string | undefined): string {
  if (!at) return "";
  return `You asked a lead mentor to check on ${DATE.format(new Date(at))}. This goes away once they mark it on the roster.`;
}

// One banner for each step the signed-in person has left, required steps
// first.
export function banners(s: FirstSteps): Banner[] {
  return s.missing
    .map((step) => {
      let text =
        step === "register" && !s.student ? PARENT_REGISTER : STEP_TEXT[step];
      if (step === "consent" && s.student) text += STUDENT_CONSENT;
      if (s.mentor_pending && ["consent", "ypp", "screening"].includes(step))
        text += MENTOR_ACCESS;
      return {
        step,
        title: STEP_SHORT[step],
        text,
        required: step !== "training",
        asked: askedText(s.asked[step]),
      };
    })
    .sort((a, b) => Number(b.required) - Number(a.required));
}

// "Avery Quinn: Consent & Release not on record", for a parent.
export function studentLine(s: { name: string; missing: Step[] }): string {
  return `${s.name}: ${s.missing.map((m) => STEP_SHORT[m]).join(" · ")}`;
}

// A lead mentor's line for one check request.
export function waitingLine(w: {
  name: string;
  step: Step;
  asked_at: string;
}): string {
  return `${w.name}: ${STEP_SHORT[w.step]} (asked ${DATE.format(new Date(w.asked_at))})`;
}

// The sessions page's line under a mentor place for the people who'd fit
// once cleared, or "" when there's nobody.
export function notClearedLine(
  waiting: { name: string; missing: Step[] }[],
): string {
  if (!waiting.length) return "";
  const who = waiting
    .map(
      (w) =>
        `${w.name} (${w.missing.map((m) => STEP_SHORT[m].toLowerCase()).join(", ")})`,
    )
    .join("; ");
  return `Not cleared by FIRST yet: ${who}. Nudge them to finish in their FIRST Dashboard.`;
}
