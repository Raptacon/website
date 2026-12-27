-- Turns skill sign-offs on (onboarding ADR 0008): signed-in people may call
-- record_signoffs, which checks every rule itself, and the sign-off page and
-- the members page's "Sign off skills" button appear. Granted after the
-- security review of the whole sign-off path (2026-12-27).
grant execute on function public.record_signoffs(text, uuid[], text, text, text, text, text) to authenticated;
