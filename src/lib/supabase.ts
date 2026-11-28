// The browser's Supabase client. It holds only the publishable key; what a
// signed-in person can read is decided by row-level security in the database.
import { createClient } from "@supabase/supabase-js";

const url = import.meta.env.PUBLIC_SUPABASE_URL;
const key = import.meta.env.PUBLIC_SUPABASE_PUBLISHABLE_KEY;

if (!url || !key) {
  throw new Error(
    "PUBLIC_SUPABASE_URL and PUBLIC_SUPABASE_PUBLISHABLE_KEY must be set (see .env.example)",
  );
}

export const supabase = createClient(url, key);
