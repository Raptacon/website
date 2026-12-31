-- Discord posts for sessions (onboarding ADR 0010, point 7). Each syncAll,
-- the onboarding system reads the sessions that may need a post
-- (discord_sessions), posts through Clutch, and records the message IDs and
-- what it last posted (record_discord). Requests go to the mentors' channel;
-- a confirmed session gets a message and a thread in its subteam's channel,
-- and later changes go in the thread. Only the service role may call either.

-- The request message in the mentors' channel, the session's message and
-- thread in its subteam's channel, and what was last posted: { asked:
-- [roster_key], state, starts_at, ends_at, place, cancelled }, or null
-- before anything is posted. The sync compares a session with it to decide
-- what to post next.
alter table public.sessions
  add column discord_request_message_id text,
  add column discord_message_id text,
  add column discord_thread_id text,
  add column discord_posted jsonb;

-- Sessions the Discord sync looks at: those not cancelled that haven't ended
-- more than a day ago, and cancelled ones with a post whose cancellation
-- isn't posted yet.
-- [{ id, kind, title, purpose, subteam, catalog_session_id, place, at_school,
--    starts_at, ends_at, state, confirmed, cancelled,
--    places: [{ place, name, roster_key, answer }],  asked or yes, not no
--    rsvps: [roster_key],                            said they'd come
--    discord_request_message_id, discord_message_id, discord_thread_id,
--    discord_posted }]
-- roster_key is the hashed key the sync already sends; the sync maps it to a
-- Discord account through the roster.
create function public.discord_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id, 'kind', s.kind, 'title', s.title, 'purpose', s.purpose, 'subteam', s.subteam,
      'catalog_session_id', coalesce(s.catalog_session_id, ''), 'place', s.place, 'at_school', s.at_school,
      'starts_at', s.starts_at, 'ends_at', s.ends_at, 'state', private.session_state(s),
      'confirmed', s.confirmed_at is not null, 'cancelled', s.cancelled_at is not null,
      'places', (
        select coalesce(jsonb_agg(jsonb_build_object('place', sp.place, 'name', p.display_name,
            'roster_key', p.roster_key, 'answer', sp.answer) order by sp.place, p.display_name), '[]'::jsonb)
        from public.session_people sp join public.people p on p.id = sp.person_id
        where sp.session_id = s.id and sp.answer <> 'no'
      ),
      'rsvps', (
        select coalesce(jsonb_agg(p.roster_key order by p.roster_key), '[]'::jsonb)
        from public.session_rsvps r join public.people p on p.id = r.person_id
        where r.session_id = s.id and r.answer = 'yes'
      ),
      'discord_request_message_id', s.discord_request_message_id,
      'discord_message_id', s.discord_message_id,
      'discord_thread_id', s.discord_thread_id,
      'discord_posted', coalesce(s.discord_posted, '{}'::jsonb)
    ) order by s.starts_at), '[]'::jsonb)
  from public.sessions s
  where (s.cancelled_at is null and s.ends_at > now() - interval '1 day')
    or (s.cancelled_at is not null
      and (s.discord_message_id is not null or s.discord_request_message_id is not null)
      and not coalesce((s.discord_posted ->> 'cancelled')::boolean, false))
$$;

-- Records what the Discord sync posted, one entry per session:
--   { id, request_message_id?, message_id?, thread_id?, posted }
-- A message or thread ID, once set, is kept; posted replaces the last
-- snapshot. Returns { recorded }.
create function public.record_discord(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  e record;
  recorded integer := 0;
begin
  if jsonb_typeof(payload) <> 'array' then
    raise exception 'record_discord takes a list';
  end if;

  for e in
    select * from jsonb_to_recordset(payload) as x (id uuid, request_message_id text, message_id text,
      thread_id text, posted jsonb)
  loop
    if e.posted is null or jsonb_typeof(e.posted) <> 'object' then
      continue;
    end if;
    update public.sessions
    set discord_request_message_id = coalesce(discord_request_message_id, nullif(e.request_message_id, '')),
      discord_message_id = coalesce(discord_message_id, nullif(e.message_id, '')),
      discord_thread_id = coalesce(discord_thread_id, nullif(e.thread_id, '')),
      discord_posted = e.posted
    where id = e.id;
    if found then
      recorded := recorded + 1;
    end if;
  end loop;

  return jsonb_build_object('recorded', recorded);
end
$$;

revoke execute on function public.discord_sessions(), public.record_discord(jsonb) from public, anon, authenticated;
grant execute on function public.discord_sessions(), public.record_discord(jsonb) to service_role;
