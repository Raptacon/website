import { test } from "node:test";
import assert from "node:assert/strict";
import { fillHeaders, supabaseOrigin } from "../scripts/write-headers.mjs";

const policy =
  "# {SUPABASE_ORIGIN} is filled in\n/*\n  Content-Security-Policy: connect-src 'self' {SUPABASE_ORIGIN}; frame-ancestors 'none'\n";

test("allows the build's own Supabase project", () => {
  const out = fillHeaders(policy, "https://example-ref.supabase.co");
  assert.match(
    out,
    /connect-src 'self' https:\/\/example-ref\.supabase\.co; frame-ancestors/,
  );
  assert.doesNotMatch(out, /\{SUPABASE_ORIGIN\}/);
});

test("no URL: no outside connections", () => {
  const out = fillHeaders(policy, "");
  assert.match(out, /connect-src 'self'; frame-ancestors/);
});

test("fails when the placeholder is missing", () => {
  assert.throws(() => fillHeaders("connect-src 'self';", "https://x.example"));
});

test("origin drops any path and keeps local http", () => {
  assert.equal(
    supabaseOrigin("https://example-ref.supabase.co/rest/v1"),
    "https://example-ref.supabase.co",
  );
  assert.equal(
    supabaseOrigin("http://127.0.0.1:54321"),
    "http://127.0.0.1:54321",
  );
  assert.equal(supabaseOrigin(""), "");
});

test("refuses plain http outside this machine", () => {
  assert.throws(() => supabaseOrigin("http://example-ref.supabase.co"));
});
