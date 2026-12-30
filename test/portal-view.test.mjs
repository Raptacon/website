import { test } from "node:test";
import assert from "node:assert/strict";
import {
  membershipLabels,
  rosterTabLabels,
  signedInLine,
  summaryText,
  whyLines,
} from "../src/lib/portal-view.ts";

// Invented people only.
const base = {
  name: "Mia Lund",
  provider: "github",
  matched_kind: "github",
  matched_value: "mia-lund",
  roster_tabs: ["Students_Active"],
  memberships: [{ kind: "student", student: null }],
  roles: ["Manufacturing lead"],
  mentor_ypp_pending: false,
  first_missing: [],
  parent_unlinked: false,
  synced_at: "2026-12-28T22:09:00Z",
};

test("signedInLine: how they signed in and what it matched", () => {
  assert.deepEqual(signedInLine(base), {
    how: "GitHub",
    value: "mia-lund",
    by: "your GitHub username on the roster",
  });
  assert.equal(
    signedInLine({ ...base, provider: "email", matched_kind: "email" }).how,
    "Email link",
  );
});

test("membershipLabels and rosterTabLabels", () => {
  assert.deepEqual(
    membershipLabels({
      ...base,
      memberships: [
        { kind: "parent", student: "Ana Diaz" },
        { kind: "volunteer", student: null },
      ],
      mentor_ypp_pending: true,
    }),
    ["Parent of Ana Diaz", "Volunteer", "Mentor (waiting on FIRST)"],
  );
  assert.deepEqual(
    rosterTabLabels({
      ...base,
      roster_tabs: ["Students_Active", "Parents_Active"],
    }),
    ["Student sign-up", "Parent tab"],
  );
});

test("whyLines: a student lead with nothing odd", () => {
  const lines = whyLines(base, true);
  assert.deepEqual(
    lines.map((l) => [l.title, l.odd]),
    [
      ["Sign off skills", false],
      ["No notices", false],
    ],
  );
  assert.match(lines[0].text, /Manufacturing lead/);
});

test("whyLines: a student with adult notices and adult roster rows is flagged", () => {
  const lines = whyLines(
    {
      ...base,
      roster_tabs: [
        "Students_Active",
        "Parents_Active",
        "MentorsVolunteers_Active",
      ],
      mentor_ypp_pending: true,
      parent_unlinked: true,
    },
    true,
  );
  assert.deepEqual(
    lines.map((l) => [l.title, l.odd]),
    [
      ["Sign off skills", false],
      ["Finish FIRST Youth Protection", true],
      ["We couldn't connect you to your student", true],
      ["On more than one roster tab", true],
    ],
  );
  assert.match(lines[3].text, /Parent tab and Mentor \/ volunteer tab/);
});

test("whyLines: a mentor waiting on FIRST, and a parent", () => {
  const mentor = whyLines(
    {
      ...base,
      roster_tabs: ["MentorsVolunteers_Active"],
      memberships: [],
      roles: [],
      mentor_ypp_pending: true,
      first_missing: ["screening", "training"],
    },
    false,
  );
  assert.deepEqual(
    mentor.map((l) => [l.title, l.odd]),
    [
      ["Finish your FIRST mentor steps", false],
      ["FIRST steps left", false],
    ],
  );
  assert.match(mentor[0].text, /screening vendor not finished\./);
  assert.match(mentor[1].text, /role-specific training not finished\./);
  const waiting = whyLines(
    { ...base, memberships: [], roles: [], mentor_ypp_pending: true },
    false,
  );
  assert.match(waiting[0].text, /youth protection policy not agreed to\./);
  const parent = whyLines(
    {
      ...base,
      roster_tabs: ["Parents_Active"],
      memberships: [{ kind: "parent", student: "Ana Diaz" }],
      roles: [],
    },
    false,
  );
  assert.deepEqual(
    parent.map((l) => l.title),
    ["Your student's progress", "No notices"],
  );
});

test("whyLines: a student without consent", () => {
  const lines = whyLines({ ...base, first_missing: ["consent"] }, false);
  assert.deepEqual(
    lines.map((l) => [l.title, l.text]),
    [
      [
        "FIRST steps left",
        "the roster shows consent & release not on record. Finish them in your FIRST Dashboard, and a lead mentor marks them done.",
      ],
    ],
  );
});

test("whyLines: on the roster with no membership", () => {
  const lines = whyLines({ ...base, memberships: [], roles: [] }, false);
  assert.deepEqual(
    lines.map((l) => [l.title, l.odd]),
    [["Nothing to show yet", true]],
  );
});

test("summaryText: plain text with flagged lines marked, no email", () => {
  const v = {
    ...base,
    provider: "email",
    matched_kind: "email",
    matched_value: "m…@example.com",
    parent_unlinked: true,
  };
  const text = summaryText(v, whyLines(v, false), "3:09 PM");
  assert.match(text, /^Members page for Mia Lund\n/);
  assert.match(
    text,
    /Signed in with: Email link \(m…@example\.com\), matched by your email on the roster/,
  );
  assert.match(text, /CHECK: We couldn't connect you to your student/);
  assert.doesNotMatch(text, /\w@example/);
});
