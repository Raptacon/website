import { test } from "node:test";
import assert from "node:assert/strict";
import {
  buildProgress,
  hoursLine,
  linkedSkill,
  memberRoles,
  nextUp,
  notices,
  parseDate,
  skillIdFromHash,
  withPendingReports,
} from "../src/lib/progress.ts";

const item = (id, tree_id, extra = {}) => ({
  id,
  name: id,
  tree_id,
  tree_name: tree_id,
  sort_order: 0,
  baseline: false,
  roles: [],
  required: true,
  side_quest: false,
  ...extra,
});
const done = (item_id, extra = {}) => ({
  item_id,
  status: "complete",
  completed_at: "2026-10-01",
  parts_done: 0,
  parts_total: 0,
  value: "",
  verified_by: "",
  ...extra,
});

const items = [
  item("onb-handbook", "onboarding", {
    roles: ["student", "mentor"],
    sort_order: 1,
  }),
  item("onb-glasses", "onboarding", { roles: ["student"], sort_order: 2 }),
  item("onb-ypp", "onboarding", { roles: ["mentor"], sort_order: 3 }),
  item("onb-optional", "onboarding", {
    roles: ["student"],
    required: false,
    sort_order: 4,
  }),
  item("base-git", "baseline", { baseline: true, sort_order: 5 }),
  item("base-cad", "baseline", { baseline: true, sort_order: 6 }),
  item("prog-python", "programming", { sort_order: 7 }),
  item("prog-sim", "programming", { sort_order: 8 }),
  item("design-intro", "design", { sort_order: 9 }),
];

test("onboarding lists the required items for the person's roles", () => {
  const p = buildProgress(items, [done("onb-handbook")], ["student"]);
  assert.deepEqual(
    p.onboarding.map((i) => [i.id, i.status]),
    [
      ["onb-handbook", "complete"],
      ["onb-glasses", "todo"],
    ],
  );
});

test("an optional onboarding item shows once it's done", () => {
  const p = buildProgress(items, [done("onb-optional")], ["student"]);
  assert.ok(p.onboarding.some((i) => i.id === "onb-optional"));
});

test("a mentor gets the mentor checklist and no Baseline", () => {
  const p = buildProgress(items, [], ["mentor"]);
  assert.deepEqual(
    p.onboarding.map((i) => i.id),
    ["onb-handbook", "onb-ypp"],
  );
  assert.equal(p.baseline, null);
});

test("Baseline counts done and lists what's next", () => {
  const p = buildProgress(items, [done("base-git")], ["student"]);
  assert.equal(p.baseline.done, 1);
  assert.equal(p.baseline.total, 2);
  assert.deepEqual(
    p.baseline.next.map((i) => i.id),
    ["base-cad"],
  );
});

test("trees show only what the person has started, with counts", () => {
  const p = buildProgress(
    items,
    [
      done("prog-python", { verified_by: "Riley Park" }),
      done("prog-sim", {
        status: "in_progress",
        completed_at: null,
        parts_done: 1,
        parts_total: 3,
      }),
      done("base-git"),
    ],
    ["student"],
  );
  assert.deepEqual(
    p.trees.map((t) => [t.id, t.done, t.inProgress]),
    [["programming", 1, 1]],
  );
  assert.equal(p.trees[0].items[0].verifiedBy, "Riley Park");
  assert.equal(p.trees[0].items[1].partsTotal, 3);
});

test("conditions held count as roles for conditional items", () => {
  assert.deepEqual(memberRoles(["mentor"], false, ["ccsd-volunteer"]).sort(), [
    "ccsd-volunteer",
    "mentor",
  ]);
});

test("board role is added for board role holders", () => {
  assert.deepEqual(memberRoles(["parent"], true).sort(), ["board", "parent"]);
  assert.deepEqual(memberRoles(["student", "student"], false), ["student"]);
});

test("hours read naturally", () => {
  assert.equal(hoursLine(38.5, 112), "38.5 hours this season · 112 all time");
  assert.equal(hoursLine(0, 0), "0 hours this season · 0 all time");
});

test("a plain date is that calendar day, wherever the reader is", () => {
  const d = parseDate("2026-12-12");
  assert.deepEqual(
    [d.getFullYear(), d.getMonth(), d.getDate()],
    [2026, 11, 12],
  );
});

test("timestamps parse as is; empty or bad values are null", () => {
  assert.equal(
    parseDate("2026-10-15T18:00:00Z").toISOString(),
    "2026-10-15T18:00:00.000Z",
  );
  assert.equal(parseDate(""), null);
  assert.equal(parseDate(null), null);
  assert.equal(parseDate("not a date"), null);
});

test("a skill link names one skill id; anything else is ignored", () => {
  assert.equal(skillIdFromHash("#skill-prog-python"), "prog-python");
  assert.equal(skillIdFromHash("#skill-"), null);
  assert.equal(skillIdFromHash("#skill-Prog"), null);
  assert.equal(skillIdFromHash('#skill-x"]'), null);
  assert.equal(skillIdFromHash("#other"), null);
  assert.equal(skillIdFromHash(""), null);
});

test("a linked skill has the person's status, listed or not", () => {
  const statuses = [done("base-git", { verified_by: "Riley Park" })];
  const git = linkedSkill(items, statuses, ["student"], "base-git");
  assert.deepEqual(
    [git.item.status, git.item.verifiedBy, git.treeName, git.forRoles],
    ["complete", "Riley Park", "baseline", true],
  );
  const sim = linkedSkill(items, statuses, ["student"], "prog-sim");
  assert.equal(sim.item.status, "todo");
});

test("a linked skill for other roles says so; an unknown one is null", () => {
  assert.equal(linkedSkill(items, [], ["student"], "onb-ypp").forRoles, false);
  assert.equal(linkedSkill(items, [], ["student"], "retired-skill"), null);
});

test("notices: unfinished dues and safety items that apply, in a fixed order", () => {
  const items = [
    item("onb-shop-orientation", "onboarding", {
      roles: ["student", "mentor"],
    }),
    item("onb-safety-test", "onboarding", { roles: ["student", "mentor"] }),
    item("onb-dues", "onboarding", { roles: ["student"] }),
    item("onb-handbook", "onboarding", { roles: ["student"] }),
    item("onb-photo-release", "onboarding", { roles: ["student"] }),
  ];
  const done = [
    { item_id: "onb-safety-test", status: "complete" },
    { item_id: "onb-handbook", status: "complete" },
  ];
  assert.deepEqual(
    notices(items, done, ["student"]).map((n) => n.id),
    ["onb-dues", "onb-shop-orientation"],
  );
  assert.deepEqual(
    notices(items, [], ["mentor"]).map((n) => n.id),
    ["onb-safety-test", "onb-shop-orientation"],
  );
  assert.deepEqual(notices(items, [], ["parent"]), []);
});

test("notices: an item missing from the catalog gives no notice", () => {
  assert.deepEqual(notices([], [], ["student"]), []);
});

test("self-reports not yet in the roster show over its statuses", () => {
  const roster = [
    {
      item_id: "onb-discord",
      status: "complete",
      completed_at: "2026-12-01",
      parts_done: 0,
      parts_total: 0,
      value: "",
      verified_by: "",
    },
    {
      item_id: "base-git",
      status: "complete",
      completed_at: "2026-12-02",
      parts_done: 0,
      parts_total: 0,
      value: "",
      verified_by: "Riley Park",
    },
  ];
  const pending = [
    {
      item_id: "onb-remind",
      action: "complete",
      recorded_at: "2026-12-27T20:00:00Z",
    },
    {
      item_id: "onb-discord",
      action: "complete",
      recorded_at: "2026-12-27T20:01:00Z",
    },
    {
      item_id: "onb-discord",
      action: "revoke",
      recorded_at: "2026-12-27T20:02:00Z",
    },
  ];
  const out = withPendingReports(roster, pending);
  assert.deepEqual(out.map((s) => s.item_id).sort(), [
    "base-git",
    "onb-remind",
  ]);
  assert.equal(out.find((s) => s.item_id === "onb-remind").status, "complete");
});

test("an item marked self can be reported by its person", () => {
  const items = [
    item("onb-remind", "onboarding", {
      roles: ["student"],
      verify_method: "self",
    }),
  ];
  const p = buildProgress(items, [], ["student"]);
  assert.equal(p.onboarding[0].selfReport, true);
  assert.equal(p.onboarding[0].treeId, "onboarding");
});

test("next up: a blocker, the next Baseline item, then an unlocked skill", () => {
  const items = [
    item("onb-safety-test", "onboarding", {
      roles: ["student"],
      sort_order: 1,
    }),
    item("onb-handbook", "onboarding", { roles: ["student"], sort_order: 2 }),
    item("base-git", "baseline", {
      baseline: true,
      roles: ["student"],
      sort_order: 3,
    }),
    item("base-robot", "baseline", {
      baseline: true,
      roles: ["student"],
      sort_order: 4,
    }),
    item("prog-python", "programming", {
      roles: ["student"],
      sort_order: 5,
      tree_name: "Programming",
    }),
    item("prog-cli", "programming", {
      roles: ["student"],
      sort_order: 6,
      requires: ["prog-python"],
      tree_name: "Programming",
    }),
    item("prog-mapping", "programming", {
      roles: ["student"],
      sort_order: 7,
      requires: ["prog-cli"],
      tree_name: "Programming",
    }),
  ];
  const statuses = [
    done("onb-handbook"),
    done("base-git"),
    done("prog-python"),
  ];
  const steps = nextUp(items, statuses, ["student"]);
  assert.deepEqual(
    steps.map((s) => s.id),
    ["onb-safety-test", "base-robot", "prog-cli"],
  );
  assert.equal(steps[0].hold, true);
  assert.deepEqual(
    steps.map((s) => s.treeId),
    ["onboarding", "baseline", "programming"],
  );
  assert.equal(steps[0].why, "Onboarding · 1 of 2 done");
  assert.equal(steps[1].why, "Next in Baseline · 1 of 2 done");
  assert.equal(
    steps[2].why,
    "Open now: you finished prog-python · Programming, 1 done",
  );
});

test("next up: a mentor with nothing started gets their onboarding, at most three", () => {
  const items = ["a", "b", "c", "d"].map((x, i) =>
    item(`onb-${x}`, "onboarding", { roles: ["mentor"], sort_order: i }),
  );
  assert.deepEqual(
    nextUp(items, [], ["mentor"]).map((s) => s.id),
    ["onb-a", "onb-b", "onb-c"],
  );
});

test("next up: nothing left gives nothing", () => {
  const items = [item("onb-a", "onboarding", { roles: ["mentor"] })];
  assert.deepEqual(nextUp(items, [done("onb-a")], ["mentor"]), []);
});
