#!/usr/bin/env node
// Fails if a tracked file looks like it holds personal data. The repo is
// public: real people's data lives in the team roster and in Supabase, never
// here. Seed data, fixtures, screenshots' alt text and docs use invented people.
//
// Flags email addresses (outside the allowed domains), phone numbers (outside
// the fictional 555-0100 to 555-0199 range), 8-digit numbers (school IDs), and
// data-export files (spreadsheets, CSVs, database dumps).
//
// Usage: node scripts/check-personal-data.mjs [file ...]
// With no files, checks every file git tracks or would add.

import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

// Role addresses and reserved example domains (RFC 2606) are fine.
const ALLOWED_EMAIL_DOMAINS = [
  "raptacon.com",
  "raptacon.org",
  "example.com",
  "example.org",
  "example.net",
  "users.noreply.github.com",
];

const EXPORT_FILE = /\.(csv|tsv|xlsx?|ods|numbers|sql\.gz|dump)$/i;

// Files whose contents are generated hashes and versions, not people.
const SKIPPED = [
  /(^|\/)package-lock\.json$/,
  /(^|\/)pnpm-lock\.yaml$/,
  /\.(png|jpe?g|gif|webp|ico|svg|woff2?|ttf|otf|pdf)$/i,
];

const EMAIL = /[\w.+-]+@([\w-]+(?:\.[\w-]+)+)/g;
const PHONE = /\(?\b\d{3}\)?[-. ]\d{3}[-. ]\d{4}\b/g;
const EIGHT_DIGITS = /(?<![\d.])\d{8}(?![\d.])/g;

function emailAllowed(domain) {
  const d = domain.toLowerCase();
  return (
    d.endsWith(".test") ||
    d.endsWith(".example") ||
    ALLOWED_EMAIL_DOMAINS.some((a) => d === a || d.endsWith("." + a))
  );
}

function phoneAllowed(match) {
  const digits = match.replace(/\D/g, "");
  return /^\d{3}55501\d\d$/.test(digits);
}

export function findPersonalData(path, text) {
  const problems = [];
  if (EXPORT_FILE.test(path)) {
    problems.push(
      `${path}: data-export file (spreadsheets and dumps don't belong in the repo)`,
    );
    return problems;
  }
  text.split("\n").forEach((line, i) => {
    const where = `${path}:${i + 1}`;
    for (const m of line.matchAll(EMAIL)) {
      if (!emailAllowed(m[1]))
        problems.push(`${where}: email address '${m[0]}'`);
    }
    for (const m of line.matchAll(PHONE)) {
      if (!phoneAllowed(m[0]))
        problems.push(`${where}: phone number '${m[0]}'`);
    }
    for (const m of line.matchAll(EIGHT_DIGITS)) {
      problems.push(`${where}: 8-digit ID '${m[0]}'`);
    }
  });
  return problems;
}

function trackedFiles() {
  const out = execFileSync(
    "git",
    ["ls-files", "--cached", "--others", "--exclude-standard"],
    { encoding: "utf8" },
  );
  return out.split("\n").filter(Boolean);
}

function main() {
  const args = process.argv.slice(2);
  const files = (args.length ? args : trackedFiles()).filter(
    (f) => !SKIPPED.some((s) => s.test(f)),
  );
  const problems = [];
  for (const f of files) {
    let text;
    try {
      text = readFileSync(f, "utf8");
    } catch {
      continue; // deleted in the working tree
    }
    problems.push(...findPersonalData(f, text));
  }
  for (const p of problems) console.log(p);
  if (problems.length) {
    console.error(
      `${problems.length} possible personal-data finding(s). Use invented people ` +
        "(example.com emails, 555-01xx phones); real data belongs in the roster.",
    );
    process.exit(1);
  }
  console.log(`no personal data found (${files.length} files)`);
}

if (import.meta.url === `file://${process.argv[1]}`) main();
