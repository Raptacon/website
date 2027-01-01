// Supabase's API runs with safeupdate, which refuses a DELETE or UPDATE
// without a WHERE clause. Local pgTAP tests connect directly and never load
// it, so this checks the SQL instead: in each function's latest definition
// across the migrations, every DELETE and UPDATE has a WHERE.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const dir = join(import.meta.dirname, "..", "supabase", "migrations");

// { "schema.name": { file, body } } for each function's last definition.
function latestFunctions() {
  const out = {};
  const files = readdirSync(dir)
    .filter((f) => f.endsWith(".sql"))
    .sort();
  for (const file of files) {
    const sql = readFileSync(join(dir, file), "utf8");
    const re =
      /create (?:or replace )?function ([\w.]+)\s*\([\s\S]*?\bas \$\$([\s\S]*?)\$\$;/gi;
    for (const m of sql.matchAll(re))
      out[m[1].toLowerCase()] = { file, body: m[2] };
  }
  return out;
}

// DELETE or UPDATE statements in body that have no WHERE.
export function unguardedWrites(body) {
  const code = body.replace(/--[^\n]*/g, "");
  const bad = [];
  for (const m of code.matchAll(
    /\b(delete\s+from|update)\s+([\w.]+)[^;]*;/gi,
  )) {
    if (
      /\bon conflict\b/i.test(code.slice(Math.max(0, m.index - 200), m.index))
    )
      continue; // "do update set" in an upsert
    if (!/\bwhere\b/i.test(m[0])) bad.push(m[0].replace(/\s+/g, " ").trim());
  }
  return bad;
}

test("finds a DELETE or UPDATE without WHERE, and skips upserts", () => {
  assert.deepEqual(unguardedWrites("delete from private.x;"), [
    "delete from private.x;",
  ]);
  assert.deepEqual(unguardedWrites("delete from private.x where true;"), []);
  assert.deepEqual(
    unguardedWrites(
      "insert into t (id) values (1) on conflict (id) do update set id = 2;",
    ),
    [],
  );
});

test("every function's DELETE and UPDATE has a WHERE (safeupdate)", () => {
  const problems = [];
  for (const [name, { file, body }] of Object.entries(latestFunctions())) {
    for (const s of unguardedWrites(body))
      problems.push(`${name} (${file}): ${s}`);
  }
  assert.deepEqual(problems, []);
});
