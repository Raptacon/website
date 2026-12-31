-- Correcting a session from its own page (onboarding ADR 0010): whoever
-- requested it, or the lead mentor, changes its time, place, note and limit
-- (change_session), asks someone else for a place (ask_session_person) or
-- cancels it (cancel_session). The page needs who may fill each place.

-- As in 20270115000000_session_page.sql, plus for whoever manages the
-- session (requested it, or the lead mentor):
--   manages: true,
--   candidates: { leader, subject_mentor, second_mentor: [{ id, name, ccsd,
--     busy }] } (who may fill each place; busy: said yes to another session
--     then), null for everyone else,
--   capacity.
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

