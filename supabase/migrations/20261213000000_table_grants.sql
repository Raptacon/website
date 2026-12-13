-- Table rights for the API roles, stated outright. A hosted project can be
-- created without Supabase's default grants (signed-in users then can't read
-- any table, and row-level security never runs), while local Supabase still
-- has them; listing the rights here makes both the same.

revoke all on public.people, public.memberships, public.roles, public.role_holders,
  public.sign_in_keys, public.account_links, public.link_refusals
  from anon, authenticated;

-- Signed-in users read; row-level security decides which rows. The sync
-- writes through sync_roster(), and the portal links accounts through
-- link_my_account(); neither needs table rights for the API roles.
grant select on public.people, public.memberships, public.roles, public.role_holders,
  public.account_links
  to authenticated;
