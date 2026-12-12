// Prints "url=<address>" for the Cloudflare Pages deployment that Wrangler
// recorded in its output file (WRANGLER_OUTPUT_FILE_PATH), for CI to link from
// the pull request. The branch alias (<branch>.raptacon-website.pages.dev) is
// preferred over the per-deploy address. Prints nothing if there's none.
import { readFileSync } from "node:fs";

const [file] = process.argv.slice(2);
const lines = readFileSync(file, "utf8").split("\n").filter(Boolean);
const deploy = lines
  .map((line) => JSON.parse(line))
  .findLast((entry) => entry.type === "pages-deploy-detailed");
const url = deploy?.alias || deploy?.url;
if (url && /^https:\/\/[a-z0-9.-]+\/?$/.test(url)) console.log(`url=${url}`);
