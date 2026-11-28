// Static site: public pages are prebuilt, and the members portal's pages talk
// to Supabase from the browser, protected by row-level security.
import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://raptacon.com",
});
