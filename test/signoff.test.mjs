import { test } from "node:test";
import assert from "node:assert/strict";
import {
  allowedResults,
  askLine,
  blockedReason,
  doneHeading,
  namesPreview,
  prerequisiteWarning,
  refusalText,
  skillIdFromHash,
  skillTreeUrl,
  splitReady,
  submitLabel,
  summary,
  visiblePeople,
} from "../src/lib/signoff.ts";

const skill = (extra = {}) => ({
  id: "prog-git",
  name: "Git basics",
  tree_name: "Programming",
  safety: false,
  can_pass: true,
  can_revoke: true,
  parts: [],
  ...extra,
});
const person = (name, extra = {}) => ({
  id: name,
  name,
  status: "todo",
  parts_done: 0,
  parts_total: 0,
  missing: [],
  hours_warning: null,
  own_child: false,
  ...extra,
});

test("results: pass and not yet when allowed, revoke when allowed", () => {
  assert.deepEqual(allowedResults(skill(), ""), [
    "passed",
    "not_yet",
    "revoke",
  ]);
  assert.deepEqual(
    allowedResults(skill({ can_pass: false, safety: true }), ""),
    ["revoke"],
  );
});

test("results: an item with parts follows the chosen part", () => {
  const s = skill({
    parts: [
      { id: "a", name: "A", can_pass: true },
      { id: "b", name: "B", can_pass: false },
    ],
  });
  assert.deepEqual(allowedResults(s, "a"), ["passed", "not_yet", "revoke"]);
  assert.deepEqual(allowedResults(s, "b"), ["revoke"]);
  assert.deepEqual(allowedResults(s, ""), ["revoke"]);
});

test("people: done hidden until asked; revoke lists only people with it", () => {
  const people = [
    person("Ana Diaz"),
    person("Ben Cole", { status: "complete" }),
    person("Mia Lund", {
      parts_done: 1,
      parts_total: 2,
      status: "in_progress",
    }),
  ];
  const names = (r) => r.shown.map((p) => p.name);
  assert.deepEqual(names(visiblePeople(people, "passed", false, "")), [
    "Ana Diaz",
    "Mia Lund",
  ]);
  assert.equal(visiblePeople(people, "passed", false, "").doneCount, 1);
  assert.deepEqual(names(visiblePeople(people, "passed", true, "")), [
    "Ana Diaz",
    "Ben Cole",
    "Mia Lund",
  ]);
  assert.deepEqual(names(visiblePeople(people, "revoke", false, "")), [
    "Ben Cole",
    "Mia Lund",
  ]);
  assert.deepEqual(names(visiblePeople(people, "passed", true, "ben")), [
    "Ben Cole",
  ]);
});

test("a child of the signer can't be ticked; missing prerequisites block a pass", () => {
  assert.match(
    blockedReason(person("Jordan Hale", { own_child: true })),
    /Your child/,
  );
  assert.equal(blockedReason(person("Ana Diaz")), "");
  const p = person("Ana Diaz", { missing: ["Python basics"] });
  assert.equal(blockedReason(p, "passed"), "Needs first: Python basics");
  assert.equal(blockedReason(p, "not_yet"), "");
  assert.equal(blockedReason(p, "passed", true), "");
  assert.equal(
    prerequisiteWarning(p, "passed", true),
    "Passing without: Python basics",
  );
  assert.equal(prerequisiteWarning(p, "not_yet"), "");
  const late = person("Ben Cole", {
    hours_warning: "Usually 60 check-in hours by this tier (has 20)",
  });
  assert.match(prerequisiteWarning(late, "passed"), /Usually 60/);
});

test("labels read naturally", () => {
  assert.equal(submitLabel("passed", 0), "Sign off");
  assert.equal(submitLabel("passed", 1), "Sign off · 1 person");
  assert.equal(submitLabel("revoke", 3), "Revoke · 3 people");
  assert.equal(
    doneHeading("not_yet", "Git basics"),
    "Recorded “not yet” for Git basics",
  );
});

test("refusals lose their reason code", () => {
  assert.equal(
    refusalText("signoff refused (self): you can't sign off your own skills"),
    "You can't sign off your own skills",
  );
  assert.equal(refusalText("network down"), "Network down");
});

test("a link names a skill, with or without signoff-", () => {
  assert.equal(skillIdFromHash("#prog-git"), "prog-git");
  assert.equal(skillIdFromHash("#signoff-prog-git"), "prog-git");
  assert.equal(skillIdFromHash("#<script>"), null);
  assert.equal(skillIdFromHash(""), null);
  assert.equal(skillIdFromHash("#%E0"), null);
});

test("skillTreeUrl: the skill's details on its home tree's page", () => {
  assert.equal(
    skillTreeUrl("baseline", "base-git"),
    "https://skills.raptacon.com/baseline_student.html#base-git",
  );
  // An unknown or odd tree id gives the skill tree's front page.
  assert.equal(skillTreeUrl("", "base-git"), "https://skills.raptacon.com/");
  assert.equal(
    skillTreeUrl("../x", "base-git"),
    "https://skills.raptacon.com/",
  );
});

test("summary: the first sentence, cut at a word when long", () => {
  assert.equal(
    summary("Clone and push.  Then open a pull request."),
    "Clone and push.",
  );
  assert.equal(summary("  No full stop here "), "No full stop here");
  assert.equal(summary(""), "");
  assert.equal(
    summary(
      "Kindness and respect; tidy tools; ask a mentor before you leave.",
      30,
    ),
    "Kindness and respect; tidy…",
  );
  assert.equal(
    summary("Version 2.0 of the rules.", 140),
    "Version 2.0 of the rules.",
  );
});

test("namesPreview: the first few, then how many more", () => {
  assert.equal(namesPreview(["Ana", "Ben"]), "Ana, Ben");
  assert.equal(
    namesPreview(["Ana", "Ben", "Cy", "Di", "Eli", "Fay"]),
    "Ana, Ben, Cy, Di +2 more",
  );
});

test("splitReady: reached through prerequisites, open to all, and reminders", () => {
  const s = (id, open_to_all, reminder = false) => ({
    id,
    name: id,
    tree_id: "t",
    tree_name: "T",
    description: "",
    open_to_all,
    reminder,
    signers: [],
    people: [],
  });
  const { earned, open, reminders } = splitReady([
    s("a", false),
    s("b", true),
    s("c", false),
    s("d", false, true),
    s("e", true, true),
  ]);
  assert.deepEqual(
    earned.map((x) => x.id),
    ["a", "c"],
  );
  assert.deepEqual(
    open.map((x) => x.id),
    ["b"],
  );
  assert.deepEqual(
    reminders.map((x) => x.id),
    ["d", "e"],
  );
});

test("askLine: who to ask, or that nobody holds the role", () => {
  assert.equal(askLine(["Ana", "Ben"]), "Ask Ana, Ben");
  assert.equal(askLine(["A", "B", "C", "D"]), "Ask A, B, C +1 more");
  assert.match(askLine([]), /Nobody holds the role/);
});
