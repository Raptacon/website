import { test } from "node:test";
import assert from "node:assert/strict";
import {
  fitNote,
  fitPill,
  goingLine,
  planSteps,
  rsvpLine,
  whoLine,
} from "../src/lib/coming-up.ts";

// Invented people only.
const base = {
  id: "s1",
  title: "Git day",
  kind: "skill",
  tree_name: "Programming",
  starts_at: "2027-01-09T20:00:00Z",
  ends_at: "2027-01-09T22:00:00Z",
  place: "Shop",
  at_school: true,
  summary: "Git from the beginning.",
  note: "",
  board_card_url: "",
  leader: "Kai Morgan",
  mentors: [
    { name: "Lena Fischer", place: "subject_mentor" },
    { name: "Grace Lee", place: "second_mentor" },
  ],
  plan: [
    { step: "Clone and branch", minutes: 30 },
    { step: "Open a pull request", minutes: 90 },
    { step: "Wrap up", minutes: null },
  ],
  signs_off: [{ item: "t-git-pr", name: "Pull requests" }],
  fit: { fit: "ready", missing: [] },
  runs: false,
  rsvp: null,
  required: false,
  going: 7,
  capacity: null,
  started: false,
};

test("who runs it, the plan and how many are coming", () => {
  assert.equal(
    whoLine(base),
    "Led by Kai Morgan · Mentors: Lena Fischer (programming), Grace Lee",
  );
  assert.deepEqual(planSteps(base), [
    "Clone and branch (30 min)",
    "Open a pull request (1 h 30 min)",
    "Wrap up",
  ]);
  assert.equal(goingLine(base), "7 people said they're coming");
  assert.equal(
    goingLine({ ...base, going: 1, capacity: 12 }),
    "1 person said they're coming, of 12 places",
  );
  assert.equal(goingLine({ ...base, going: 0 }), "");
});

test("fit: ready, done, not ready with what's missing, or running it", () => {
  assert.deepEqual(fitPill(base), { text: "You're ready", good: true });
  assert.equal(fitNote(base), "");
  const notReady = {
    ...base,
    fit: { fit: "not_ready", missing: ["Git basics"] },
  };
  assert.deepEqual(fitPill(notReady), { text: "Not ready yet", good: false });
  assert.equal(
    fitNote(notReady),
    "Not ready yet: Git basics. You can still come; a mentor there may sign those off first.",
  );
  assert.deepEqual(fitPill({ ...base, fit: { fit: "done", missing: [] } }), {
    text: "You've done these",
    good: true,
  });
  assert.deepEqual(fitPill({ ...notReady, runs: true }), {
    text: "You're helping run it",
    good: true,
  });
  assert.equal(fitNote({ ...notReady, runs: true }), "");
  assert.equal(fitPill({ ...base, fit: null }), null);
});

test("rsvpLine: answered, asked to come, started, or running it", () => {
  assert.equal(rsvpLine(base), "");
  assert.equal(rsvpLine({ ...base, rsvp: "yes" }), "You said you're coming.");
  assert.equal(
    rsvpLine({ ...base, rsvp: "no" }),
    "You said you can't make it.",
  );
  assert.equal(rsvpLine({ ...base, required: true }), "You're asked to come.");
  assert.equal(rsvpLine({ ...base, started: true }), "It has started.");
  assert.equal(rsvpLine({ ...base, runs: true }), "");
});

test("a work session with no leader and no plan", () => {
  const work = { ...base, kind: "work", leader: null, plan: [], fit: null };
  assert.equal(whoLine(work), "Mentors: Lena Fischer (programming), Grace Lee");
  assert.deepEqual(planSteps(work), []);
});
