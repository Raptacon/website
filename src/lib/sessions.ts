// The sessions page's choices, from what my_session_catalog and
// session_candidates return (onboarding ADR 0010). No I/O, so it's tested on
// its own (test/sessions.test.mjs). The database decides what's allowed;
// this only offers what it would accept and says why something can't be
// sent yet.

import type { Step } from "./first-steps.ts";

export interface CatalogSession {
  id: string;
  name: string;
  tree_id: string;
  tree_name: string;
  summary: string;
  length_minutes: number | null;
  after: { id: string; name: string }[];
  signs_off: { item: string; part: string; name: string }[];
  ready: number;
  done: number;
  not_ready: number;
  next: { id: string; starts_at: string; state: string } | null;
}

export interface Candidate {
  id: string;
  name: string;
  ccsd: boolean;
  busy: boolean;
  me: boolean;
}

export type Place = "leader" | "subject_mentor" | "second_mentor";

export interface Candidates {
  leader: Candidate[];
  subject_mentor: Candidate[];
  second_mentor: Candidate[];
  fits: {
    ready: string[];
    not_ready: { name: string; missing: string[] }[];
    done: string[];
    counts: { ready: number; not_ready: number; done: number };
  } | null;
  // Listed as mentors who'd fit each mentor place once FIRST clears them.
  waiting?: {
    subject_mentor: { name: string; missing: Step[] }[];
    second_mentor: { name: string; missing: Step[] }[];
  };
}

export interface RequestForm {
  date: string; // yyyy-mm-dd
  start: string; // HH:MM
  end: string; // HH:MM
  place: string;
  atSchool: boolean;
  leader: string;
  subjectMentor: string;
  secondMentor: string;
  // Work sessions only.
  title?: string;
  subteam?: string;
  boardCardUrl?: string;
}

// Catalog sessions grouped by tree, in catalog order.
export function groupByTree(
  sessions: CatalogSession[],
): { id: string; name: string; sessions: CatalogSession[] }[] {
  const groups: { id: string; name: string; sessions: CatalogSession[] }[] = [];
  for (const s of sessions) {
    let g = groups.find((x) => x.id === s.tree_id);
    if (!g) {
      g = { id: s.tree_id, name: s.tree_name || s.tree_id, sessions: [] };
      groups.push(g);
    }
    g.sessions.push(s);
  }
  return groups;
}

// "2 h", "1 h 30 min", "45 min"; "" when the catalog gives no length.
export function lengthLabel(minutes: number | null): string {
  if (!minutes || minutes <= 0) return "";
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  if (!h) return `${m} min`;
  return m ? `${h} h ${m} min` : `${h} h`;
}

// The end time a session of this length starting at start (HH:MM) has, on
// the same day: an hour when the catalog gives no length, never past 23:59.
export function defaultEnd(start: string, minutes: number | null): string {
  const m = start.match(/^(\d{2}):(\d{2})$/);
  if (!m) return "";
  const total = Math.min(
    Number(m[1]) * 60 + Number(m[2]) + (minutes && minutes > 0 ? minutes : 60),
    23 * 60 + 59,
  );
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${pad(Math.floor(total / 60))}:${pad(total % 60)}`;
}

// The form's date and times as instants, read in the browser's time zone.
export function sessionTimes(
  date: string,
  start: string,
  end: string,
): { starts_at: Date; ends_at: Date } | null {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return null;
  if (!/^\d{2}:\d{2}$/.test(start) || !/^\d{2}:\d{2}$/.test(end)) return null;
  const starts_at = new Date(`${date}T${start}`);
  const ends_at = new Date(`${date}T${end}`);
  if (isNaN(starts_at.getTime()) || isNaN(ends_at.getTime())) return null;
  return { starts_at, ends_at };
}

// Whether the place's pick is a CCSD volunteer.
function holdsKeys(list: Candidate[], id: string): boolean {
  return list.some((c) => c.id === id && c.ccsd);
}

// Why the request can't be sent yet, or "" when it can. kind is "skill" or
// "work"; now is the current time.
export function requestProblem(
  form: RequestForm,
  candidates: Candidates | null,
  kind: "skill" | "work",
  now: Date,
): string {
  if (kind === "work") {
    if (!form.title?.trim()) return "Give the work session a title.";
    if (!form.subteam) return "Pick the subteam it's for.";
    const url = form.boardCardUrl?.trim() ?? "";
    if (url && !/^https:\/\/github\.com\/\S+$/.test(url))
      return "The board card link starts with https://github.com/.";
  }
  const t = sessionTimes(form.date, form.start, form.end);
  if (!t) return "Pick the date, and when it starts and ends.";
  if (t.starts_at <= now) return "Pick a time in the future.";
  if (t.ends_at <= t.starts_at) return "It ends after it starts.";
  if (t.ends_at.getTime() - t.starts_at.getTime() > 12 * 60 * 60 * 1000)
    return "A session is at most 12 hours.";
  if (!form.place.trim()) return "Say where it is.";
  if (!form.leader) return "Pick who leads it.";
  if (!form.subjectMentor) return "Pick the subject mentor.";
  if (!form.secondMentor) return "Pick a second mentor.";
  if (form.subjectMentor === form.secondMentor)
    return "The subject mentor and the second mentor are two different people.";
  if (
    form.atSchool &&
    candidates &&
    !holdsKeys(candidates.subject_mentor, form.subjectMentor) &&
    !holdsKeys(candidates.second_mentor, form.secondMentor)
  )
    return "At the school, one of the two mentors must be a CCSD volunteer to unlock and hold the keys.";
  return "";
}

// What a candidate's row says after their name.
export function candidateNote(c: Candidate): string {
  const notes: string[] = [];
  if (c.me) notes.push("you");
  if (c.ccsd) notes.push("CCSD volunteer");
  if (c.busy) notes.push("already has a session then");
  return notes.join(" · ");
}

const STATE_LABELS: Record<string, string> = {
  requested: "Waiting for answers",
  confirmed: "Confirmed",
  needs_leader: "Needs a leader",
  needs_mentor: "Needs a mentor",
  needs_key_holder: "Needs a key holder",
  expired: "Didn't happen",
  cancelled: "Cancelled",
};

export function stateLabel(state: string): string {
  return STATE_LABELS[state] ?? state;
}

// "Ana", "Ana and Ben", "Ana, Ben and Eli".
export function nameList(names: string[]): string {
  if (names.length <= 1) return names.join("");
  return `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`;
}

// What the page says once a request is sent: who was asked (everyone picked
// except the requester, once each), and what happens next.
export function askedLine(
  picked: { id: string; name: string }[],
  meId: string,
): string {
  const asked = picked
    .filter(
      (p, i) => p.id !== meId && picked.findIndex((q) => q.id === p.id) === i,
    )
    .map((p) => p.name);
  if (!asked.length)
    return "You fill every place, so it's confirmed. It goes on the team calendar within 15 minutes.";
  return `Asked ${nameList(asked)}. It goes on the team calendar within 15 minutes of the last yes.`;
}

// A refused request as the person should read it: the database's reason
// without its "session refused (code): " prefix.
export function sessionRefusal(message: string): string {
  const m = message.match(/^session refused \([a-z-]+\): (.*)$/s);
  const text = m ? m[1] : message;
  return text.charAt(0).toUpperCase() + text.slice(1);
}
