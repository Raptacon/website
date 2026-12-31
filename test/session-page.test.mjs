import { test } from "node:test";
import assert from "node:assert/strict";
import {
  addedRow,
  editChanged,
  editProblem,
  localParts,
  movesTime,
  hereLine,
  recording,
  recordingLine,
  rowNote,
  rowsKey,
  runSaveEnabled,
  saveLabel,
  startRows,
  ticksFor,
} from "../src/lib/session-page.ts";

// Invented people only.
const ready = { status: "ready", missing: [], recorded: null };
const items = [
  { item: "base-git", part: "", name: "Git basics", can_sign: true },
  { item: "t-git-pr", part: "", name: "Pull requests", can_sign: true },
];
const people = [
  {
    id: "a",
    name: "Ana Diaz",
    rsvp: "yes",
    required: false,
    checked_in_at: "2027-01-09T19:48:00Z",
    here: false,
    items: [ready, ready],
  },
  {
    id: "e",
    name: "Eli Brooks",
    rsvp: null,
    required: false,
    checked_in_at: "2027-01-09T19:51:00Z",
    here: false,
    items: [ready, ready],
  },
  {
    id: "n",
    name: "Nora Quinn",
    rsvp: "yes",
    required: false,
    checked_in_at: null,
    here: false,
    items: [ready, ready],
  },
  {
    id: "s",
    name: "Sam Okafor",
    rsvp: null,
    required: false,
    checked_in_at: "2027-01-09T19:50:00Z",
    here: false,
    items: [
      { status: "done", missing: [], recorded: null },
      { status: "blocked", missing: ["GitHub account linked"], recorded: null },
    ],
  },
];

test("startRows: here from check-ins, ready skills ticked for those here", () => {
  const rows = startRows(people);
  assert.deepEqual(
    rows.map((r) => [r.person.id, r.here, r.ticks]),
    [
      ["a", true, [true, true]],
      ["e", true, [true, true]],
      ["n", false, [false, false]],
      ["s", true, [false, false]],
    ],
  );
  assert.equal(rowNote(rows[0], "America/Denver"), "Checked in 12:48 PM");
  assert.equal(rowNote(rows[2]), "Said they'd come · not checked in");
});

test("recording: passes, not-yets, the summary and the button", () => {
  const rows = startRows(people);
  rows[1].ticks[1] = false; // Eli didn't finish pull requests.
  const r = recording(rows, items);
  assert.deepEqual(r.here, ["a", "e", "s"]);
  assert.deepEqual(r.passed, [["a", "e"], ["a"]]);
  assert.deepEqual(r.notYet, [[], ["e"]]);
  assert.equal(
    recordingLine(rows, items, r),
    "3 people here. Git basics: 2 pass. Pull requests: 1 pass, 1 not yet (Eli Brooks). Sam Okafor isn't ready for everything yet, so those skills wait.",
  );
  assert.equal(saveLabel(r), "Confirm who came and sign off 2 people");
});

test("nothing is recorded twice, and skills someone else signs are left alone", () => {
  const recorded = people.map((p) =>
    p.id === "a"
      ? {
          ...p,
          here: true,
          items: [
            { ...ready, recorded: "passed" },
            { ...ready, recorded: "not_yet" },
          ],
        }
      : p,
  );
  const rows = startRows(recorded);
  assert.deepEqual(rows[0].ticks, [true, false]);
  const onlyFirst = [items[0], { ...items[1], can_sign: false }];
  const r = recording(rows, onlyFirst);
  assert.deepEqual(r.passed, [["e"], []]);
  assert.deepEqual(r.notYet, [[], []]);
  assert.match(
    recordingLine(rows, onlyFirst, r),
    /You can't sign Pull requests: its sign-off rule names someone else running the session\.$/,
  );
});

test("an added student counts as here, with nothing to sign until saved", () => {
  const row = addedRow({ id: "j", name: "Jae Kim" }, 2);
  assert.equal(rowNote(row), "Added by hand · save to see their skills");
  const r = recording([row], items);
  assert.deepEqual(r.here, ["j"]);
  assert.deepEqual(r.passed, [[], []]);
  assert.deepEqual(r.notYet, [[], []]);
  assert.equal(saveLabel(r), "Confirm who came");
});

test("ticksFor: ready skills follow Here; recorded ones stay", () => {
  const [row] = startRows([
    { ...people[0], items: [ready, { ...ready, recorded: "passed" }] },
  ]);
  row.here = false;
  assert.deepEqual(ticksFor(row), [false, true]);
  row.here = true;
  assert.deepEqual(ticksFor(row), [true, true]);
});

test("hereLine: the people running it, with check-in times", () => {
  const page = {
    places: [
      {
        place: "leader",
        name: "Kai Morgan",
        answer: "yes",
        checked_in_at: "2027-01-09T19:40:00Z",
      },
      {
        place: "subject_mentor",
        name: "Lena Fischer",
        answer: "yes",
        checked_in_at: null,
      },
      {
        place: "second_mentor",
        name: "Grace Lee",
        answer: "asked",
        checked_in_at: null,
      },
    ],
  };
  assert.equal(
    hereLine(page, "America/Denver").replace(/\s/g, " "),
    "Kai Morgan, leading (checked in 12:40 PM) · Lena Fischer, subject mentor",
  );
});

test("editProblem and movesTime", () => {
  const now = new Date("2027-01-01T00:00:00Z");
  const f = {
    starts_at: new Date("2027-01-09T20:00:00Z"),
    ends_at: new Date("2027-01-09T22:00:00Z"),
    place: "Shop",
    note: "",
    capacity: "",
  };
  assert.equal(editProblem(f, now), "");
  assert.equal(
    editProblem({ ...f, starts_at: null }, now),
    "Pick the date, and when it starts and ends.",
  );
  assert.equal(
    editProblem({ ...f, ends_at: f.starts_at }, now),
    "It ends after it starts.",
  );
  assert.equal(editProblem({ ...f, place: " " }, now), "Say where it is.");
  assert.equal(
    editProblem({ ...f, capacity: "0" }, now),
    "The limit is between 1 and 200.",
  );
  assert.equal(
    editProblem({ ...f, capacity: "ten" }, now),
    "The limit is a whole number, or leave it empty.",
  );
  assert.equal(
    editProblem(f, new Date("2027-02-01T00:00:00Z")),
    "Pick a time in the future.",
  );
  const page = {
    starts_at: "2027-01-09T20:00:00Z",
    ends_at: "2027-01-09T22:00:00Z",
  };
  assert.equal(movesTime(page, f), false);
  assert.equal(
    movesTime(page, { ...f, ends_at: new Date("2027-01-09T23:00:00Z") }),
    true,
  );
});

test("localParts: the form's date and time fields", () => {
  const p = localParts(new Date(2027, 0, 9, 13, 5).toISOString());
  assert.deepEqual(p, { date: "2027-01-09", time: "13:05" });
});

test("editChanged: only a real change counts, and changing back doesn't", () => {
  const page = {
    starts_at: "2027-01-09T20:00:00Z",
    ends_at: "2027-01-09T22:00:00Z",
    place: "Shop",
    note: "Bring a laptop.",
    capacity: 12,
  };
  const f = {
    starts_at: new Date(page.starts_at),
    ends_at: new Date(page.ends_at),
    place: " Shop ",
    note: "Bring a laptop.",
    capacity: "12",
  };
  assert.equal(editChanged(page, f), false);
  assert.equal(editChanged(page, { ...f, place: "Room 112" }), true);
  assert.equal(editChanged(page, { ...f, note: "" }), true);
  assert.equal(editChanged(page, { ...f, capacity: "" }), true);
  assert.equal(
    editChanged({ ...page, capacity: null }, { ...f, capacity: " " }),
    false,
  );
  assert.equal(
    editChanged(page, { ...f, ends_at: new Date("2027-01-09T23:00:00Z") }),
    true,
  );
  assert.equal(editChanged(page, { ...f, starts_at: null }), true);
});

test("runSaveEnabled: open until attendance is confirmed, then only after a change", () => {
  const page = { people };
  const rows = startRows(people);
  const loaded = rowsKey(rows);
  assert.equal(
    runSaveEnabled(page, rows, loaded),
    true,
    "nothing confirmed yet",
  );
  const confirmed = {
    people: people.map((p) => ({ ...p, here: p.id === "a" })),
  };
  assert.equal(runSaveEnabled(confirmed, rows, loaded), false);
  rows[1].ticks[1] = false;
  assert.equal(runSaveEnabled(confirmed, rows, loaded), true);
  rows[1].ticks[1] = true;
  assert.equal(runSaveEnabled(confirmed, rows, loaded), false, "changed back");
  rows.push(addedRow({ id: "j", name: "Jae Kim" }, 2));
  assert.equal(runSaveEnabled(confirmed, rows, loaded), true);
});
