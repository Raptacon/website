-- A reason for cancelling a session (onboarding ADR 0010): whoever cancels
-- may say why. The session page shows it, and the Discord sync adds it to
-- the struck-through message and the cancellation in the thread.

alter table public.sessions
  add column cancel_reason text check (char_length(cancel_reason) <= 500);

-- Cancels a session, with an optional reason (blank means none). Whoever
-- requested it, or the lead mentor.
drop function public.cancel_session(uuid);
create function public.cancel_session(session_id uuid, reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
  why text := nullif(btrim(coalesce(reason, '')), '');
begin
  select * into s from public.sessions x where x.id = cancel_session.session_id for update;
  if not found or me is null or not private.manages_session(s, me) then
    raise exception 'session refused (not-allowed): only whoever requested the session, or the lead mentor, can cancel it';
  end if;
  if char_length(why) > 500 then
    raise exception 'session refused (too-long): keep the reason to 500 characters';
  end if;
  update public.sessions x set cancelled_at = now(), cancel_reason = why, changed_at = now()
  where x.id = s.id and x.cancelled_at is null;
end
$$;

revoke execute on function public.cancel_session(uuid, text) from public, anon;
grant execute on function public.cancel_session(uuid, text) to authenticated;

-- As in 20270116000000_session_edit.sql, plus cancel_reason (null unless
-- cancelled with a reason).
create or replace function public.session_page(session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
  c public.catalog_sessions;
  runs boolean;
  manages boolean;
  candidates jsonb := null;
  items jsonb;
  people jsonb := null;
  others jsonb := null;
begin
  select * into s from public.sessions x where x.id = session_page.session_id;
  if not found or me is null or not private.can_see_session(s.id) then
    return null;
  end if;
  select * into c from public.catalog_sessions x where x.id = s.catalog_session_id;
  runs := private.runs_session(s.id);
  manages := private.manages_session(s, me);

  if manages then
    with picks as (
      select p.id, p.display_name as name,
        private.is_ccsd_volunteer(p.id) as ccsd,
        exists (
          select 1 from public.session_people sp join public.sessions x on x.id = sp.session_id
          where sp.person_id = p.id and sp.answer = 'yes' and x.cancelled_at is null and x.id <> s.id
            and x.starts_at < s.ends_at and x.ends_at > s.starts_at
        ) as busy,
        private.qualifies(s, 'leader', p.id) as leader,
        private.qualifies(s, 'subject_mentor', p.id) as subject,
        private.qualifies(s, 'second_mentor', p.id) as second
      from public.people p
      where p.status = 'active'
    ),
    j as (
      select *, jsonb_build_object('id', id, 'name', name, 'ccsd', ccsd, 'busy', busy) as one from picks
    )
    select jsonb_build_object(
      'leader', coalesce((select jsonb_agg(one order by busy, name) from j where leader), '[]'),
      'subject_mentor', coalesce((select jsonb_agg(one order by busy, name) from j where subject), '[]'),
      'second_mentor', coalesce((select jsonb_agg(one order by busy, not ccsd, name) from j where second), '[]'))
    into candidates;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('item', i.id, 'part', coalesce(e ->> 'part', ''),
      'name', case when coalesce(e ->> 'part', '') = '' then i.name else i.name || ': ' || (e ->> 'part') end,
      'can_sign', private.may_pass(i, coalesce(e ->> 'part', ''), me)) order by o), '[]'::jsonb)
  into items
  from jsonb_array_elements(s.signs_off) with ordinality as x (e, o)
  join public.skill_items i on i.id = e ->> 'item';

  if runs then
    with candidates as (
      select p.id, p.display_name as name
      from public.people p
      join public.memberships m on m.person_id = p.id and m.kind = 'student'
      where p.status = 'active' and (
        exists (select 1 from public.session_rsvps r
          where r.session_id = s.id and r.person_id = p.id and (r.answer = 'yes' or r.required))
        or exists (select 1 from public.checkins k
          where k.person_id = p.id and k.checked_in_at between s.starts_at - interval '2 hours' and s.ends_at)
        or exists (select 1 from public.session_attendance a where a.session_id = s.id and a.person_id = p.id)
      )
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', cd.id,
        'name', cd.name,
        'rsvp', (select r.answer from public.session_rsvps r where r.session_id = s.id and r.person_id = cd.id),
        'required', coalesce((select r.required from public.session_rsvps r
          where r.session_id = s.id and r.person_id = cd.id), false),
        'checked_in_at', (select min(k.checked_in_at) from public.checkins k
          where k.person_id = cd.id and k.checked_in_at between s.starts_at - interval '2 hours' and s.ends_at),
        'here', exists (select 1 from public.session_attendance a where a.session_id = s.id and a.person_id = cd.id),
        'items', coalesce((
          select jsonb_agg(jsonb_build_object(
            'status', case
              when private.ever_done(cd.id, i.id) then 'done'
              when jsonb_array_length(private.prerequisites(i, cd.id) -> 'missing') > 0 then 'blocked'
              else 'ready' end,
            'missing', private.prerequisites(i, cd.id) -> 'missing',
            'recorded', (select case g.action when 'complete' then 'passed' when 'progress' then 'not_yet' end
              from public.skill_signoffs g
              where g.session_id = s.id and g.person_id = cd.id and g.item_id = i.id
                and g.part = coalesce(e ->> 'part', '')
              order by g.recorded_at desc limit 1)
          ) order by o)
          from jsonb_array_elements(s.signs_off) with ordinality as x (e, o)
          join public.skill_items i on i.id = e ->> 'item'
        ), '[]'::jsonb)
      ) order by cd.name), '[]'::jsonb)
    into people
    from candidates cd;

    select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name), '[]'::jsonb)
    into others
    from public.people p
    join public.memberships m on m.person_id = p.id and m.kind = 'student'
    where p.status = 'active'
      and not exists (select 1 from jsonb_array_elements(people) x where (x ->> 'id')::uuid = p.id);
  end if;

  return jsonb_build_object(
    'id', s.id,
    'title', s.title,
    'kind', s.kind,
    'tree_name', coalesce((select i.tree_name from public.skill_items i
      where i.tree_id = s.subteam and i.tree_name <> '' limit 1), initcap(s.subteam)),
    'summary', coalesce(nullif(c.summary, ''), s.purpose),
    'note', s.note,
    'board_card_url', s.board_card_url,
    'starts_at', s.starts_at,
    'ends_at', s.ends_at,
    'place', s.place,
    'at_school', s.at_school,
    'state', private.session_state(s),
    'cancelled', s.cancelled_at is not null,
    'cancel_reason', s.cancel_reason,
    'places', coalesce((
      select jsonb_agg(jsonb_build_object('place', sp.place, 'name', p.display_name, 'answer', sp.answer,
        'checked_in_at', (select min(k.checked_in_at) from public.checkins k
          where k.person_id = p.id and k.checked_in_at between s.starts_at - interval '2 hours' and s.ends_at))
        order by array_position(array['leader', 'subject_mentor', 'second_mentor', 'joined'], sp.place), p.display_name)
      from public.session_people sp join public.people p on p.id = sp.person_id
      where sp.session_id = s.id and sp.answer in ('asked', 'yes')
    ), '[]'::jsonb),
    'plan', coalesce((
      select jsonb_agg(jsonb_build_object('step', e ->> 'step', 'minutes', (e ->> 'minutes')::int) order by o)
      from jsonb_array_elements(coalesce(c.plan, '[]'::jsonb)) with ordinality as x (e, o)
      where coalesce(e ->> 'step', '') <> ''
    ), '[]'::jsonb),
    'items', items,
    'runs', runs,
    'manages', manages,
    'candidates', candidates,
    'capacity', s.capacity,
    'open', private.session_state(s) = 'confirmed'
      and now() between s.starts_at - interval '30 minutes' and s.ends_at + interval '1 day',
    'people', people,
    'others', others
  );
end
$$;

-- As in 20270117000000_discord_posts.sql, plus cancel_reason.
create or replace function public.discord_sessions()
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
      'cancel_reason', s.cancel_reason,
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
