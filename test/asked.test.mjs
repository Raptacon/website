import { test } from "node:test";
import assert from "node:assert/strict";
import {
  askedLine,
  holdsKeys,
  nextLine,
  othersLine,
  placeLabel,
  waitingOnMe,
  whenLine,
  whereLine,
} from "../src/lib/asked.ts";

// Invented people only.
const base = {
  id: "s1",
  title: "Git day",
  kind: "skill",
  starts_at: "2027-01-09T20:00:00Z",
  ends_at: "2027-01-09T22:00:00Z",
  place: "Shop",
  at_school: true,
  note: "",
  state: "requested",
  requested_by: "Dana Ortiz",
  requested_by_me: false,
  mine: [{ place: "second_mentor", answer: "asked" }],
  people: [
    {
      place: "leader",
      name: "Kai Morgan",
      answer: "yes",
      ccsd: false,
      me: false,
    },
    {
      place: "subject_mentor",
      name: "Lena Fischer",
      answer: "yes",
      ccsd: false,
      me: false,
    },
    {
      place: "second_mentor",
      name: "Grace Lee",
      answer: "asked",
      ccsd: true,
      me: true,
    },
  ],
};

test("asked to be the second mentor and hold the keys", () => {
  assert.equal(waitingOnMe(base), true);
  assert.equal(holdsKeys(base), true);
  assert.equal(placeLabel(base), "Second mentor · keys");
  assert.equal(
    askedLine(base),
    "Dana Ortiz asked you to be the second mentor and open the school and hold the keys.",
  );
  assert.equal(
    othersLine(base),
    "Led by Kai Morgan: confirmed. Lena Fischer, subject mentor: confirmed.",
  );
  assert.match(nextLine(base), /^Once every place says yes/);
});

test("no keys when the other mentor is a CCSD volunteer too, or away from the school", () => {
  const both = {
    ...base,
    people: base.people.map((p) =>
      p.place === "subject_mentor" ? { ...p, ccsd: true } : p,
    ),
  };
  assert.equal(holdsKeys(both), false);
  assert.equal(holdsKeys({ ...base, at_school: false }), false);
  assert.equal(whereLine(base), "At the school: Shop");
  assert.equal(whereLine({ ...base, at_school: false }), "Shop");
});

test("after a yes: drop out, and what it leaves", () => {
  const yes = {
    ...base,
    at_school: false,
    mine: [{ place: "second_mentor", answer: "yes" }],
  };
  assert.equal(waitingOnMe(yes), false);
  assert.equal(
    askedLine(yes),
    "Dana Ortiz asked you, and you said you'd be the second mentor.",
  );
  assert.equal(
    nextLine(yes),
    "If you drop out, it needs a new second mentor before it can happen.",
  );
});

test("a requester who fills two places", () => {
  const mine = {
    ...base,
    at_school: false,
    requested_by_me: true,
    mine: [
      { place: "leader", answer: "yes" },
      { place: "subject_mentor", answer: "yes" },
    ],
  };
  assert.equal(placeLabel(mine), "Leader · Subject mentor");
  assert.equal(
    askedLine(mine),
    "You requested it, and said you'd lead it and be the subject mentor.",
  );
  assert.equal(
    nextLine(mine),
    "If you drop out, it needs a new leader and subject mentor before it can happen.",
  );
});

test("a joined mentor", () => {
  const joined = { ...base, mine: [{ place: "joined", answer: "yes" }] };
  assert.match(nextLine(joined), /doesn't change whether it happens/);
});

test("whenLine: day and time range in the given time zone", () => {
  // Intl uses thin and no-break spaces around the dash and before PM.
  assert.equal(
    whenLine(base, "America/Denver").replace(/\s/g, " "),
    "Sat, Jan 9 · 1:00 – 3:00 PM",
  );
});
