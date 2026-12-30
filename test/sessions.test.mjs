import { test } from "node:test";
import assert from "node:assert/strict";
import {
  askedLine,
  candidateNote,
  defaultEnd,
  groupByTree,
  lengthLabel,
  nameList,
  requestProblem,
  sessionRefusal,
  sessionTimes,
  stateLabel,
} from "../src/lib/sessions.ts";

const NOW = new Date("2027-01-02T12:00:00");
const person = (id, extra = {}) => ({
  id,
  name: id,
  ccsd: false,
  busy: false,
  me: false,
  ...extra,
});
const candidates = {
  leader: [person("kai")],
  subject_mentor: [person("lena"), person("omar")],
  second_mentor: [person("grace", { ccsd: true }), person("omar")],
  fits: null,
};
const form = (extra = {}) => ({
  date: "2027-01-09",
  start: "13:00",
  end: "15:00",
  place: "Shop",
  atSchool: true,
  leader: "kai",
  subjectMentor: "lena",
  secondMentor: "grace",
  ...extra,
});

test("groupByTree keeps catalog order within and across trees", () => {
  const s = (id, tree_id) => ({
    id,
    tree_id,
    tree_name: tree_id.toUpperCase(),
  });
  assert.deepEqual(
    groupByTree([
      s("a", "baseline"),
      s("b", "programming"),
      s("c", "baseline"),
    ]).map((g) => [g.name, g.sessions.map((x) => x.id)]),
    [
      ["BASELINE", ["a", "c"]],
      ["PROGRAMMING", ["b"]],
    ],
  );
});

test("lengthLabel", () => {
  assert.equal(lengthLabel(120), "2 h");
  assert.equal(lengthLabel(90), "1 h 30 min");
  assert.equal(lengthLabel(45), "45 min");
  assert.equal(lengthLabel(null), "");
});

test("defaultEnd adds the session's length, an hour without one, never past midnight", () => {
  assert.equal(defaultEnd("13:00", 120), "15:00");
  assert.equal(defaultEnd("13:15", null), "14:15");
  assert.equal(defaultEnd("23:00", 120), "23:59");
  assert.equal(defaultEnd("", 60), "");
});

test("sessionTimes reads the form in local time", () => {
  const t = sessionTimes("2027-01-09", "13:00", "15:00");
  assert.equal(t.starts_at.getHours(), 13);
  assert.equal(t.ends_at.getTime() - t.starts_at.getTime(), 2 * 60 * 60 * 1000);
  assert.equal(sessionTimes("2027-1-9", "13:00", "15:00"), null);
});

test("requestProblem: a complete skill request can be sent", () => {
  assert.equal(requestProblem(form(), candidates, "skill", NOW), "");
});

test("requestProblem: times", () => {
  assert.match(
    requestProblem(form({ date: "" }), candidates, "skill", NOW),
    /Pick the date/,
  );
  assert.match(
    requestProblem(form({ date: "2027-01-01" }), candidates, "skill", NOW),
    /future/,
  );
  assert.match(
    requestProblem(form({ end: "12:00" }), candidates, "skill", NOW),
    /ends after it starts/,
  );
});

test("requestProblem: places, and the same person as both mentors", () => {
  assert.match(
    requestProblem(form({ place: " " }), candidates, "skill", NOW),
    /Say where/,
  );
  assert.match(
    requestProblem(form({ leader: "" }), candidates, "skill", NOW),
    /who leads/,
  );
  assert.match(
    requestProblem(
      form({ subjectMentor: "omar", secondMentor: "omar" }),
      candidates,
      "skill",
      NOW,
    ),
    /two different people/,
  );
});

test("requestProblem: at the school, one of the two mentors holds the keys", () => {
  assert.match(
    requestProblem(form({ secondMentor: "omar" }), candidates, "skill", NOW),
    /CCSD volunteer/,
  );
  assert.equal(
    requestProblem(
      form({ secondMentor: "omar", atSchool: false }),
      candidates,
      "skill",
      NOW,
    ),
    "",
  );
});

test("requestProblem: a work session needs a title, a subteam and a GitHub card link", () => {
  assert.match(requestProblem(form(), candidates, "work", NOW), /title/);
  assert.match(
    requestProblem(
      form({ title: "Design the shooter" }),
      candidates,
      "work",
      NOW,
    ),
    /subteam/,
  );
  assert.equal(
    requestProblem(
      form({
        title: "Design the shooter",
        subteam: "programming",
        boardCardUrl: "http://example.com",
      }),
      candidates,
      "work",
      NOW,
    ),
    "The board card link starts with https://github.com/.",
  );
  assert.equal(
    requestProblem(
      form({ title: "Design the shooter", subteam: "programming" }),
      candidates,
      "work",
      NOW,
    ),
    "",
  );
});

test("candidateNote", () => {
  assert.equal(
    candidateNote(person("x", { me: true, ccsd: true })),
    "you · CCSD volunteer",
  );
  assert.equal(
    candidateNote(person("x", { busy: true })),
    "already has a session then",
  );
  assert.equal(candidateNote(person("x")), "");
});

test("stateLabel names each state, and passes an unknown one through", () => {
  assert.equal(stateLabel("needs_key_holder"), "Needs a key holder");
  assert.equal(stateLabel("something-new"), "something-new");
});

test("nameList and askedLine: who was asked, once each, without the requester", () => {
  assert.equal(nameList(["Ana", "Ben", "Eli"]), "Ana, Ben and Eli");
  assert.equal(
    askedLine(
      [
        { id: "kai", name: "Kai Morgan" },
        { id: "lena", name: "Lena Fischer" },
        { id: "me", name: "Dana Ortiz" },
        { id: "lena", name: "Lena Fischer" },
      ],
      "me",
    ),
    "Asked Kai Morgan and Lena Fischer. It goes on the team calendar within 15 minutes of the last yes.",
  );
  assert.match(
    askedLine([{ id: "me", name: "Dana Ortiz" }], "me"),
    /confirmed/,
  );
});

test("sessionRefusal drops the database's prefix", () => {
  assert.equal(
    sessionRefusal(
      "session refused (key-holder): at the school, one of the two mentors must be a CCSD volunteer",
    ),
    "At the school, one of the two mentors must be a CCSD volunteer",
  );
  assert.equal(sessionRefusal("network down"), "Network down");
});
