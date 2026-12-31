-- Restoring a cancelled session (onboarding ADR 0010): whoever requested it,
-- or the lead mentor, may undo a cancel before the session starts. Everyone
-- who had said yes is asked again (except whoever restores it), RSVPs stay,
-- the calendar sync gives it a new event, and the Discord sync posts that
-- it's back on.

-- Restores a cancelled session; returns its state. Only its manager, before
-- it starts.
create function public.restore_session(session_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = restore_session.session_id for update;
  if not found or me is null or not private.manages_session(s, me) then
    raise exception 'session refused (not-allowed): only whoever requested the session, or the lead mentor, can restore it';
  end if;
  if s.cancelled_at is null then
    raise exception 'session refused (not-cancelled): the session isn''t cancelled';
  end if;
  if s.starts_at <= now() then
    raise exception 'session refused (closed): a session can be restored only before it starts';
  end if;

  update public.session_people sp set answer = 'asked', answered_at = null, asked_at = now()
  where sp.session_id = s.id and sp.answer = 'yes' and sp.person_id <> me and sp.place <> 'joined';
  update public.sessions x set cancelled_at = null, cancel_reason = null, changed_at = now()
  where x.id = s.id
  returning * into s;
  return private.session_state(s);
end
$$;

revoke execute on function public.restore_session(uuid) from public, anon;
grant execute on function public.restore_session(uuid) to authenticated;
