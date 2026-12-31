// "Asked of you" on the members page: the sessions someone was asked to help
// run or said yes to, from my_session_places(), in words. No I/O, so it's
// tested on its own (test/asked.test.mjs).

export type SessionPlaceName =
  "leader" | "subject_mentor" | "second_mentor" | "joined";

export interface SessionPlace {
  id: string;
  title: string;
  kind: "skill" | "work";
  starts_at: string;
  ends_at: string;
  place: string;
  at_school: boolean;
  note: string;
  state: string;
  requested_by: string;
  requested_by_me: boolean;
  mine: { place: SessionPlaceName; answer: "asked" | "yes" }[];
  people: {
    place: SessionPlaceName;
    name: string;
    answer: "asked" | "yes";
    ccsd: boolean;
    me: boolean;
  }[];
}

const LABEL: Record<SessionPlaceName, string> = {
  leader: "Leader",
  subject_mentor: "Subject mentor",
  second_mentor: "Second mentor",
  joined: "Joined mentor",
};

const ASK: Record<SessionPlaceName, string> = {
  leader: "lead it",
  subject_mentor: "be the subject mentor",
  second_mentor: "be the second mentor",
  joined: "join as a mentor",
};

const MENTOR_PLACES: SessionPlaceName[] = ["subject_mentor", "second_mentor"];

function list(parts: string[]): string {
  if (parts.length <= 1) return parts.join("");
  return `${parts.slice(0, -1).join(", ")} and ${parts[parts.length - 1]}`;
}

// Whether they're asked for something they haven't answered yet.
export function waitingOnMe(s: SessionPlace): boolean {
  return s.mine.some((m) => m.answer === "asked");
}

// Whether they'd unlock the school and hold the keys: at the school, they
// fill a mentor place as a CCSD volunteer, and the other mentor isn't one.
export function holdsKeys(s: SessionPlace): boolean {
  if (!s.at_school) return false;
  const mine = s.people.find((p) => p.me && MENTOR_PLACES.includes(p.place));
  if (!mine?.ccsd) return false;
  return !s.people.some(
    (p) => !p.me && MENTOR_PLACES.includes(p.place) && p.ccsd,
  );
}

// "Second mentor · keys"
export function placeLabel(s: SessionPlace): string {
  const labels = s.mine.map((m) => LABEL[m.place]);
  if (holdsKeys(s)) labels.push("keys");
  return labels.join(" · ");
}

// "Sat, Jan 9 · 1:00 – 3:00 PM", in timeZone (the browser's by default).
export function whenLine(
  s: { starts_at: string; ends_at: string },
  timeZone?: string,
): string {
  const start = new Date(s.starts_at);
  const end = new Date(s.ends_at);
  const day = new Intl.DateTimeFormat("en-US", {
    weekday: "short",
    month: "short",
    day: "numeric",
    timeZone,
  }).format(start);
  const time = new Intl.DateTimeFormat("en-US", {
    hour: "numeric",
    minute: "2-digit",
    timeZone,
  }).formatRange(start, end);
  return `${day} · ${time}`;
}

// "At the school: Shop" or "Shop".
export function whereLine(s: { at_school: boolean; place: string }): string {
  return s.at_school ? `At the school: ${s.place}` : s.place;
}

// "Jordan Blake asked you to be the second mentor and to open the school and
// hold the keys."
export function askedLine(s: SessionPlace): string {
  const asked = s.mine.filter((m) => m.answer === "asked");
  const places = (asked.length ? asked : s.mine).map((m) => ASK[m.place]);
  if (holdsKeys(s)) places.push("open the school and hold the keys");
  const what = list(places);
  if (s.requested_by_me)
    return asked.length
      ? `You requested it, and you're down to ${what}.`
      : `You requested it, and said you'd ${what}.`;
  return asked.length
    ? `${s.requested_by} asked you to ${what}.`
    : `${s.requested_by} asked you, and you said you'd ${what}.`;
}

// Everyone else's places: "Led by Avery Quinn: confirmed. Casey Blake,
// second mentor: waiting."
export function othersLine(s: SessionPlace): string {
  return s.people
    .filter((p) => !p.me)
    .map((p) => {
      const who =
        p.place === "leader"
          ? `Led by ${p.name}`
          : `${p.name}, ${LABEL[p.place].toLowerCase()}`;
      return `${who}: ${p.answer === "yes" ? "confirmed" : "waiting"}.`;
    })
    .join(" ");
}

// What happens next, under the buttons.
export function nextLine(s: SessionPlace): string {
  if (waitingOnMe(s))
    return s.state === "confirmed"
      ? "It's confirmed, and you'd join it."
      : "Once every place says yes, it goes on the team calendar and members can see it.";
  const places = s.mine.map((m) => LABEL[m.place].toLowerCase());
  if (s.mine.every((m) => m.place === "joined"))
    return "You joined as an extra mentor. Dropping out doesn't change whether it happens.";
  return `If you drop out, it needs a new ${list(places)} before it can happen.`;
}
