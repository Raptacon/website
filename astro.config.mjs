// Static site: public pages are prebuilt, and the members portal's pages talk
// to Supabase from the browser, protected by row-level security.
import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://raptacon.com",
  build: {
    // CSS as files, never inline <style>, so the Content-Security-Policy in
    // public/_headers allows styles from the site only.
    inlineStylesheets: "never",
  },
});
