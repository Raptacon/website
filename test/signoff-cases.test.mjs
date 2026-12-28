import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { CASES_PATH, SQL_PATH, buildSql } from "../scripts/signoff-cases.mjs";

const data = JSON.parse(readFileSync(CASES_PATH, "utf8"));

test("the generated pgTAP file matches signoff-cases.json", () => {
  assert.equal(
    readFileSync(SQL_PATH, "utf8"),
    buildSql(data),
    "run `npm run signoff-cases` and commit the result",
  );
});

test("every case names a known signer, people, item and outcome", () => {
  const reasons = new Set([
    "ok",
    "signer",
    "self",
    "own-child",
    "not-member",
    "not-for-role",
    "not-allowed",
    "not-signoff",
    "unknown-item",
    "unknown-part",
    "part-required",
    "prereq",
    "override",
  ]);
  for (const c of data.cases) {
    assert.ok(data.people[c.signer], `unknown signer ${c.signer}`);
    for (const p of c.people) assert.ok(data.people[p], `unknown person ${p}`);
    assert.ok(reasons.has(c.expect), `unknown outcome ${c.expect}`);
    assert.ok(c.why, "each case says why");
  }
});
