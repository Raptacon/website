// "Coming up" on the members page: confirmed sessions from
// coming_up_sessions(), in words. No I/O, so it's tested on its own
// (test/coming-up.test.mjs).

import { lengthLabel } from "./sessions.ts";

export interface ComingUp {
  id: string;
  title: string;
  kind: "skill" | "work";
  tree_name: string;
  starts_at: string;
  ends_at: string;
  place: string;
  at_school: boolean;
  summary: string;
  note: string;
  board_card_url: string;
  leader: string | null;
  mentors: { name: string; place: string }[];
  plan: { step: string; minutes: number | null }[];
  signs_off: { item: string; name: string }[];
  // Students only.
  fit: { fit: "done" | "ready" | "not_ready"; missing: string[] } | null;
  runs: boolean;
  rsvp: "yes" | "no" | null;
  required: boolean;
  going: number;
  capacity: number | null;
  started: boolean;
}

// The pill beside the title, and whether it's good news.
export function fitPill(s: ComingUp): { text: string; good: boolean } | null {
  if (s.runs) return { text: "You're helping run it", good: true };
  if (!s.fit) return null;
  if (s.fit.fit === "done") return { text: "You've done these", good: true };
  if (s.fit.fit === "ready") return { text: "You're ready", good: true };
  return { text: "Not ready yet", good: false };
}

// What a student not ready yet is missing, and that they can still come.
export function fitNote(s: ComingUp): string {
  if (s.runs || s.fit?.fit !== "not_ready" || !s.fit.missing.length) return "";
  return `Not ready yet: ${s.fit.missing.join(", ")}. You can still come; a mentor there may sign those off first.`;
}

// "Led by Avery Quinn · Mentors: Riley Park (programming), Casey Blake"
export function whoLine(s: ComingUp): string {
  const parts: string[] = [];
  if (s.leader) parts.push(`Led by ${s.leader}`);
  const mentors = s.mentors.map((m) =>
    m.place === "subject_mentor" && s.tree_name
      ? `${m.name} (${s.tree_name.toLowerCase()})`
      : m.name,
  );
  if (mentors.length) parts.push(`Mentors: ${mentors.join(", ")}`);
  return parts.join(" · ");
}

// "Clone and branch (30 min)"
export function planSteps(s: ComingUp): string[] {
  return s.plan.map((p) => {
    const length = lengthLabel(p.minutes);
    return length ? `${p.step} (${length})` : p.step;
  });
}

// "7 people said they're coming", with the limit when there is one.
export function goingLine(s: ComingUp): string {
  if (!s.going && !s.capacity) return "";
  const who =
    s.going === 1
      ? "1 person said they're coming"
      : `${s.going} people said they're coming`;
  return s.capacity ? `${who}, of ${s.capacity} places` : who;
}

// Where their RSVP stands, above the buttons.
export function rsvpLine(s: ComingUp): string {
  if (s.runs) return "";
  if (s.started) return "It has started.";
  if (s.rsvp === "yes") return "You said you're coming.";
  if (s.rsvp === "no") return "You said you can't make it.";
  return s.required ? "You're asked to come." : "";
}
