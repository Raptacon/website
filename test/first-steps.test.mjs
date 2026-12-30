import { test } from "node:test";
import assert from "node:assert/strict";
import {
  askedText,
  banners,
  notClearedLine,
  studentLine,
  waitingLine,
} from "../src/lib/first-steps.ts";

// Invented people only.
const none = {
  missing: [],
  mentor_pending: false,
  student: false,
  asked: {},
  students: [],
  waiting: [],
};

test("banners: a student without consent, asked a lead mentor", () => {
  const b = banners({
    ...none,
    student: true,
    missing: ["register", "consent"],
    asked: { consent: "2026-12-30T18:00:00Z" },
  });
  assert.deepEqual(
    b.map((x) => [x.step, x.title, x.required]),
    [
      ["register", "Not registered with the team", true],
      ["consent", "Consent & Release not on record", true],
    ],
  );
  assert.equal(b[0].asked, "");
  assert.match(b[1].text, /A parent or guardian completes it/);
  assert.match(b[1].asked, /^You asked a lead mentor to check on Dec 30\./);
});

test("banners: a mentor not cleared, training last and not required", () => {
  const b = banners({
    ...none,
    missing: ["training", "screening"],
    mentor_pending: true,
  });
  assert.deepEqual(
    b.map((x) => [x.step, x.required]),
    [
      ["screening", true],
      ["training", false],
    ],
  );
  assert.equal(
    b[0].text,
    "You need to log into your FIRST Dashboard and proceed to the screening vendor. Mentor access, like seeing students' progress and signing off skills, starts once your Consent & Release, Youth Protection and screening are all marked.",
  );
  assert.doesNotMatch(b[1].text, /Mentor access/);
});

test("banners: a parent registers by claiming their student", () => {
  const [reg, consent] = banners({ ...none, missing: ["register", "consent"] });
  assert.match(
    reg.text,
    /create your account if you don't have one, and claim your student/,
  );
  assert.doesNotMatch(consent.text, /parent or guardian/);
});

test("askedText: nothing until asked", () => {
  assert.equal(askedText(undefined), "");
});

test("studentLine, waitingLine and notClearedLine", () => {
  assert.equal(
    studentLine({ name: "Ana Diaz", missing: ["register", "consent"] }),
    "Ana Diaz: Not registered with the team · Consent & Release not on record",
  );
  assert.equal(
    waitingLine({
      name: "Lee Moss",
      step: "screening",
      asked_at: "2026-12-29T18:00:00Z",
    }),
    "Lee Moss: Screening vendor not finished (asked Dec 29)",
  );
  assert.equal(notClearedLine([]), "");
  assert.equal(
    notClearedLine([
      { name: "Lee Moss", missing: ["screening"] },
      { name: "Kai Fox", missing: ["consent", "ypp"] },
    ]),
    "Not cleared by FIRST yet: Lee Moss (screening vendor not finished); Kai Fox (consent & release not on record, youth protection policy not agreed to). Nudge them to finish in their FIRST Dashboard.",
  );
});
