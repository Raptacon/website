// Fills {SUPABASE_ORIGIN} in dist/_headers with the origin of the Supabase
// project this build talks to (PUBLIC_SUPABASE_URL: production, staging for
// previews, or local), so the Content-Security-Policy allows that project and
// no other. Runs after `astro build`. With no URL set, the policy allows no
// outside connections at all.
import { existsSync, readFileSync, writeFileSync } from "node:fs";

const PLACEHOLDER = "{SUPABASE_ORIGIN}";

export function supabaseOrigin(url) {
  if (!url) return "";
  const u = new URL(url);
  const local = u.hostname === "127.0.0.1" || u.hostname === "localhost";
  if (u.protocol !== "https:" && !(local && u.protocol === "http:")) {
    throw new Error(`PUBLIC_SUPABASE_URL must be https (got ${u.protocol})`);
  }
  return u.origin;
}

export function fillHeaders(text, origin) {
  if (!text.includes(PLACEHOLDER)) {
    throw new Error(`${PLACEHOLDER} not found in _headers`);
  }
  return text
    .replaceAll(` ${PLACEHOLDER};`, origin ? ` ${origin};` : ";")
    .replaceAll(PLACEHOLDER, origin || "(none)");
}

function main() {
  if (!process.env.PUBLIC_SUPABASE_URL && existsSync(".env")) {
    process.loadEnvFile(".env");
  }
  const origin = supabaseOrigin(process.env.PUBLIC_SUPABASE_URL);
  const file = "dist/_headers";
  writeFileSync(file, fillHeaders(readFileSync(file, "utf8"), origin));
  console.log(
    origin
      ? `${file}: connections allowed to ${origin}`
      : `${file}: PUBLIC_SUPABASE_URL not set, no outside connections allowed`,
  );
}

if (import.meta.url === `file://${process.argv[1]}`) main();
