// Fixture values are built from pieces so this file passes its own check.
import { test } from "node:test";
import assert from "node:assert/strict";
import { findPersonalData } from "../scripts/check-personal-data.mjs";

const at = "@";

test("flags a personal email address", () => {
  const found = findPersonalData(
    "seed.sql",
    `insert ... 'pat.rivera${at}gmail.com'`,
  );
  assert.equal(found.length, 1);
  assert.match(found[0], /seed\.sql:1: email address/);
});

test("allows role addresses and example domains", () => {
  const text = [
    `admin${at}raptacon.com`,
    `board${at}raptacon.org`,
    `pat${at}example.com`,
    `sam${at}school.test`,
  ].join("\n");
  assert.deepEqual(findPersonalData("README.md", text), []);
});

test("flags a real-looking phone number but not the fictional 555-01xx range", () => {
  assert.equal(findPersonalData("a.md", "call 303-" + "412-7788").length, 1);
  assert.deepEqual(findPersonalData("a.md", "call 303-555-0142"), []);
});

test("flags an 8-digit number", () => {
  assert.equal(
    findPersonalData("a.ts", `const id = '${"1234"}${"5678"}';`).length,
    1,
  );
  assert.deepEqual(findPersonalData("a.ts", "version 1.2345678"), []);
});

test("flags data-export files by name", () => {
  assert.match(
    findPersonalData("roster.csv", "name\nPat")[0],
    /data-export file/,
  );
  assert.match(findPersonalData("backup.xlsx", "")[0], /data-export file/);
});
