// "How the portal sees you" on the members page: the signed-in person's own
// view from my_portal_view(), in words, with a line for each thing the page
// shows them and why. No I/O, so it's tested on its own
// (test/portal-view.test.mjs).

import { STEP_SHORT, type Step } from "./first-steps.ts";

export interface PortalView {
  name: string;
  provider: string;
  matched_kind: string;
  // A GitHub username, or an email shortened to a…@domain.
  matched_value: string;
  roster_tabs: string[];
  memberships: { kind: string; student: string | null }[];
  roles: string[];
  mentor_ypp_pending: boolean;
  // FIRST steps left (first-steps.ts).
  first_missing: Step[];
  parent_unlinked: boolean;
  synced_at: string | null;
}

export interface WhyLine {
  title: string;
  text: string;
  // Looks like a roster mistake: shown highlighted.
  odd: boolean;
}

export const TAB_LABELS: Record<string, string> = {
  Students_Active: "Student sign-up",
  Parents_Active: "Parent tab",
  MentorsVolunteers_Active: "Mentor / volunteer tab",
};

const ADULT_TABS = ["Parents_Active", "MentorsVolunteers_Active"];

export function rosterTabLabels(v: PortalView): string[] {
  return v.roster_tabs.map((t) => TAB_LABELS[t] ?? t);
}

// How they signed in, and what on the roster it matched.
export function signedInLine(v: PortalView): {
  how: string;
  value: string;
  by: string;
} {
  const how =
    v.provider === "github"
      ? "GitHub"
      : v.provider === "email"
        ? "Email link"
        : v.provider || "Unknown";
  const by =
    v.matched_kind === "github"
      ? "your GitHub username on the roster"
      : v.matched_kind === "email"
        ? "your email on the roster"
        : "";
  return { how, value: v.matched_value, by };
}

export function membershipLabels(v: PortalView): string[] {
  const labels = v.memberships.map((m) => {
    if (m.kind === "parent") return `Parent of ${m.student ?? "a student"}`;
    return m.kind.charAt(0).toUpperCase() + m.kind.slice(1);
  });
  if (v.mentor_ypp_pending) labels.push("Mentor (waiting on FIRST)");
  return labels;
}

const ASK = "Ask a lead mentor to check the roster.";

// The mentor steps: everything but registering and training.
function required(steps: Step[]): Step[] {
  const r = steps.filter((m) => m !== "register" && m !== "training");
  return r.length ? r : ["ypp"];
}

function stepList(steps: Step[]): string {
  return steps.map((m) => STEP_SHORT[m].toLowerCase()).join(", ");
}

// One line for each thing the page shows (or doesn't), and why.
export function whyLines(v: PortalView, canSignOff: boolean): WhyLine[] {
  const kinds = v.memberships.map((m) => m.kind);
  const isStudent = kinds.includes("student");
  const lines: WhyLine[] = [];

  if (canSignOff) {
    lines.push({
      title: "Sign off skills",
      text: v.roles.length
        ? `you hold ${v.roles.join(", ")} this season, and the skill tree lets that role sign off some skills.`
        : "you're a mentor, and some skills can be signed off by any mentor.",
      odd: false,
    });
  }
  if (v.mentor_ypp_pending) {
    lines.push(
      isStudent
        ? {
            title: "Finish FIRST Youth Protection",
            text: `the roster lists you as a mentor too, but you're a student. ${ASK}`,
            odd: true,
          }
        : {
            title: "Finish your FIRST mentor steps",
            text: `you're on the roster as a mentor, and the roster shows ${stepList(required(v.first_missing))}. Mentor access starts once a lead mentor marks them done.`,
            odd: false,
          },
    );
  }
  const others = v.mentor_ypp_pending
    ? v.first_missing.filter((m) => m === "register" || m === "training")
    : v.first_missing;
  if (others.length) {
    lines.push({
      title: "FIRST steps left",
      text: `the roster shows ${stepList(others)}. Finish them in your FIRST Dashboard, and a lead mentor marks them done.`,
      odd: false,
    });
  }
  if (v.parent_unlinked) {
    lines.push(
      isStudent
        ? {
            title: "We couldn't connect you to your student",
            text: `the roster has a parent row for you, but you're a student. ${ASK}`,
            odd: true,
          }
        : {
            title: "We couldn't connect you to your student",
            text: "you signed up as a parent, but no student's sign-up names your email.",
            odd: false,
          },
    );
  }
  const children = v.memberships
    .filter((m) => m.kind === "parent" && m.student)
    .map((m) => m.student as string);
  if (children.length) {
    lines.push({
      title: "Your student's progress",
      text: `${children.join(" and ")}'s sign-up names your email as a parent.`,
      odd: false,
    });
  }
  const adultTabs = v.roster_tabs.filter((t) => ADULT_TABS.includes(t));
  if (isStudent && adultTabs.length) {
    lines.push({
      title: "On more than one roster tab",
      text: `you have a student row and a row on the ${adultTabs.map((t) => TAB_LABELS[t]).join(" and ")}. A student should only be on the student sign-up. ${ASK}`,
      odd: true,
    });
  }
  if (!v.memberships.length && !v.mentor_ypp_pending) {
    lines.push({
      title: "Nothing to show yet",
      text: "you're on the roster, but not as a student, parent, mentor or volunteer.",
      odd: true,
    });
  }
  if (
    !v.mentor_ypp_pending &&
    !v.first_missing.length &&
    !v.parent_unlinked &&
    !lines.some((l) => l.odd)
  ) {
    lines.push({
      title: "No notices",
      text: "nothing on the roster needs your attention.",
      odd: false,
    });
  }
  return lines;
}

// Plain text for a member to send a lead mentor: no full email address or
// School ID.
export function summaryText(
  v: PortalView,
  lines: WhyLine[],
  synced: string,
): string {
  const s = signedInLine(v);
  return [
    `Members page for ${v.name}`,
    `Signed in with: ${s.how}${s.value ? ` (${s.value})` : ""}${s.by ? `, matched by ${s.by}` : ""}`,
    `On the roster: ${rosterTabLabels(v).join(", ") || "none"}`,
    `Member as: ${membershipLabels(v).join(", ") || "none"}`,
    `Roles this season: ${v.roles.join(", ") || "none"}`,
    ...lines.map((l) => `${l.odd ? "CHECK: " : ""}${l.title}: ${l.text}`),
    `Roster last synced: ${synced || "unknown"}`,
  ].join("\n");
}
