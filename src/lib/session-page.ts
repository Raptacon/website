// A session's own page and its run screen, from session_page(): who came
// and what to record, in words. No I/O, so it's tested on its own
// (test/session-page.test.mjs).

export interface PageItem {
  item: string;
  part: string;
  name: string;
  can_sign: boolean;
}

export interface PersonItem {
  status: "done" | "ready" | "blocked";
  missing: string[];
  recorded: "passed" | "not_yet" | null;
}

export interface PagePerson {
  id: string;
  name: string;
  rsvp: "yes" | "no" | null;
  required: boolean;
  checked_in_at: string | null;
  here: boolean;
  items: PersonItem[];
}

export interface SessionPage {
  id: string;
  title: string;
  kind: "skill" | "work";
  tree_name: string;
  summary: string;
  note: string;
  board_card_url: string;
  starts_at: string;
  ends_at: string;
  place: string;
  at_school: boolean;
  state: string;
  cancelled: boolean;
  cancel_reason: string | null;
  places: {
    place: string;
    name: string;
    answer: "asked" | "yes";
    checked_in_at: string | null;
  }[];
  plan: { step: string; minutes: number | null }[];
  items: PageItem[];
  runs: boolean;
  // Requested it, or the lead mentor: may change, re-ask and cancel.
  manages: boolean;
  candidates: Record<
    "leader" | "subject_mentor" | "second_mentor",
    { id: string; name: string; ccsd: boolean; busy: boolean }[]
  > | null;
  capacity: number | null;
  open: boolean;
  people: PagePerson[] | null;
  others: { id: string; name: string }[] | null;
}

// A row on the run screen as the person running it leaves it: whether
// they're here, and a tick per skill.
export interface Row {
  person: PagePerson;
  here: boolean;
  ticks: boolean[];
  // Added by hand: where they stand on the skills shows once saved.
  added?: boolean;
}

const PLACE: Record<string, string> = {
  leader: "leading",
  subject_mentor: "subject mentor",
  second_mentor: "second mentor",
  joined: "mentor",
};

const TIME = (timeZone?: string) =>
  new Intl.DateTimeFormat("en-US", {
    hour: "numeric",
    minute: "2-digit",
    timeZone,
  });

// The rows as the page first shows them: here if already confirmed or
// checked in, and each skill they're ready for ticked when they're here
// (or as recorded, once something was).
export function startRows(people: PagePerson[]): Row[] {
  return people.map((person) => {
    const here = person.here || person.checked_in_at !== null;
    return {
      person,
      here,
      ticks: person.items.map((i) =>
        i.recorded ? i.recorded === "passed" : here && i.status === "ready",
      ),
    };
  });
}

// A student added by hand: here, with nothing to sign until saving shows
// where they stand on the skills.
export function addedRow(
  p: { id: string; name: string },
  itemCount: number,
): Row {
  return {
    person: {
      id: p.id,
      name: p.name,
      rsvp: null,
      required: false,
      checked_in_at: null,
      here: false,
      items: [],
    },
    here: true,
    ticks: Array.from({ length: itemCount }, () => false),
    added: true,
  };
}

// Ticks after Here changes: each skill they're ready for follows Here, and
// anything recorded at this session stays as recorded.
export function ticksFor(row: Row): boolean[] {
  return row.person.items.map((i) =>
    i.recorded ? i.recorded === "passed" : row.here && i.status === "ready",
  );
}

// What a row says under the name: "Checked in 12:48", "Said they'd come ·
// not checked in", "Added by hand".
export function rowNote(row: Row, timeZone?: string): string {
  const p = row.person;
  if (row.added) return "Added by hand · save to see their skills";
  if (p.checked_in_at)
    return `Checked in ${TIME(timeZone).format(new Date(p.checked_in_at))}`;
  if (p.here) return "Marked here";
  if (p.rsvp === "yes") return "Said they'd come · not checked in";
  if (p.required) return "Asked to come · not checked in";
  return "Marked here";
}

// "Here: Riley Park, leading (checked in 12:30) · Casey Blake, second mentor"
export function hereLine(page: SessionPage, timeZone?: string): string {
  return page.places
    .filter((p) => p.answer === "yes")
    .map((p) => {
      const when = p.checked_in_at
        ? ` (checked in ${TIME(timeZone).format(new Date(p.checked_in_at))})`
        : "";
      return `${p.name}, ${PLACE[p.place] ?? p.place}${when}`;
    })
    .join(" · ");
}

export interface Recording {
  // Everyone marked here, for confirm_attendance.
  here: string[];
  // Per skill (in page.items order): who passes and who gets "Not yet".
  passed: string[][];
  notYet: string[][];
}

// What saving records: attendance as ticked, and for each skill the
// signed-in person can sign, a pass for each ticked student here who's ready
// and not already passed at this session, and a "Not yet" for each unticked
// one who's here, ready and has nothing recorded yet.
export function recording(rows: Row[], items: PageItem[]): Recording {
  const here = rows.filter((r) => r.here);
  return {
    here: here.map((r) => r.person.id),
    passed: items.map((item, i) =>
      item.can_sign
        ? here
            .filter(
              (r) =>
                r.ticks[i] &&
                r.person.items[i]?.status === "ready" &&
                r.person.items[i]?.recorded !== "passed",
            )
            .map((r) => r.person.id)
        : [],
    ),
    notYet: items.map((item, i) =>
      item.can_sign
        ? here
            .filter(
              (r) =>
                !r.ticks[i] &&
                r.person.items[i]?.status === "ready" &&
                r.person.items[i]?.recorded === null,
            )
            .map((r) => r.person.id)
        : [],
    ),
  };
}

function names(rows: Row[], ids: string[]): string {
  const list = ids.map(
    (id) => rows.find((r) => r.person.id === id)?.person.name ?? "",
  );
  if (list.length <= 1) return list.join("");
  return `${list.slice(0, -1).join(", ")} and ${list[list.length - 1]}`;
}

// The summary above the save button.
export function recordingLine(
  rows: Row[],
  items: PageItem[],
  r: Recording,
): string {
  const parts: string[] = [];
  parts.push(
    r.here.length === 1 ? "1 person here." : `${r.here.length} people here.`,
  );
  items.forEach((item, i) => {
    if (!item.can_sign) return;
    const bits: string[] = [];
    if (r.passed[i].length) bits.push(`${r.passed[i].length} pass`);
    if (r.notYet[i].length)
      bits.push(`${r.notYet[i].length} not yet (${names(rows, r.notYet[i])})`);
    if (bits.length) parts.push(`${item.name}: ${bits.join(", ")}.`);
  });
  const waiting = rows.filter(
    (row) => row.here && row.person.items.some((x) => x.status === "blocked"),
  );
  if (waiting.length)
    parts.push(
      `${names(
        rows,
        waiting.map((w) => w.person.id),
      )} ${waiting.length === 1 ? "isn't" : "aren't"} ready for everything yet, so those skills wait.`,
    );
  const cant = items.filter((i) => !i.can_sign).map((i) => i.name);
  if (cant.length && items.length)
    parts.push(
      `You can't sign ${cant.join(" or ")}: its sign-off rule names someone else running the session.`,
    );
  return parts.join(" ");
}

// The save button's label.
export function saveLabel(r: Recording): string {
  const signed = new Set([...r.passed.flat(), ...r.notYet.flat()]).size;
  if (!signed) return "Confirm who came";
  return signed === 1
    ? "Confirm who came and sign off 1 person"
    : `Confirm who came and sign off ${signed} people`;
}

// A time as the form's date and time fields show it, in the browser's time
// zone: { date: "2027-01-09", time: "13:00" }.
export function localParts(iso: string): { date: string; time: string } {
  const d = new Date(iso);
  const pad = (n: number) => String(n).padStart(2, "0");
  return {
    date: `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`,
    time: `${pad(d.getHours())}:${pad(d.getMinutes())}`,
  };
}

export interface EditForm {
  starts_at: Date | null;
  ends_at: Date | null;
  place: string;
  note: string;
  capacity: string;
}

// Why the change can't be saved yet, or "" when it can.
export function editProblem(f: EditForm, now: Date): string {
  if (!f.starts_at || !f.ends_at)
    return "Pick the date, and when it starts and ends.";
  if (f.starts_at <= now) return "Pick a time in the future.";
  if (f.ends_at <= f.starts_at) return "It ends after it starts.";
  if (f.ends_at.getTime() - f.starts_at.getTime() > 12 * 3600 * 1000)
    return "A session is at most 12 hours long.";
  if (!f.place.trim()) return "Say where it is.";
  if (f.place.trim().length > 120)
    return "Say where in at most 120 characters.";
  if (f.note.trim().length > 500) return "Keep the note under 500 characters.";
  const cap = f.capacity.trim();
  if (cap && !/^\d+$/.test(cap))
    return "The limit is a whole number, or leave it empty.";
  if (cap && (Number(cap) < 1 || Number(cap) > 200))
    return "The limit is between 1 and 200.";
  return "";
}

// Whether the change moves the session, which asks everyone in it again.
export function movesTime(page: SessionPage, f: EditForm): boolean {
  return (
    !!f.starts_at &&
    !!f.ends_at &&
    (f.starts_at.getTime() !== new Date(page.starts_at).getTime() ||
      f.ends_at.getTime() !== new Date(page.ends_at).getTime())
  );
}

// Whether the form differs from the session as saved: the time, the place
// or note (ignoring spaces around them), or the limit.
export function editChanged(page: SessionPage, f: EditForm): boolean {
  const cap = f.capacity.trim();
  return (
    movesTime(page, f) ||
    !f.starts_at ||
    !f.ends_at ||
    f.place.trim() !== page.place ||
    f.note.trim() !== (page.note ?? "") ||
    (cap ? Number(cap) : null) !== (page.capacity ?? null)
  );
}

// The run screen's rows as one string, to tell whether anything changed
// since the page loaded: who's here, each tick, and who was added.
export function rowsKey(rows: Row[]): string {
  return JSON.stringify(
    rows.map((r) => [r.person.id, r.here, r.ticks, !!r.added]),
  );
}

// Whether "Confirm who came" can be pressed: always before attendance is
// first confirmed (saving is what confirms it), then only once something
// changed.
export function runSaveEnabled(
  page: SessionPage,
  rows: Row[],
  loadedKey: string,
): boolean {
  const confirmed = (page.people ?? []).some((p) => p.here);
  return !confirmed || rowsKey(rows) !== loadedKey;
}
