-- "Coming up" on the members page (onboarding ADR 0010): the confirmed
-- sessions that haven't ended, for every active member, with who runs each,
-- what happens there, what it signs off and how that fits the signed-in
-- person, their RSVP and how many are coming.

-- [{ id, title, kind, tree_name, starts_at, ends_at, place, at_school,
--    summary (the catalog's, or a work session's purpose), note,
--    board_card_url, leader (name), mentors: [{ name, place }],
--    plan: [{ step, minutes }], signs_off: [{ item, name }],
--    fit: { fit, missing } (students only; null otherwise),
--    runs (they fill a place), rsvp ('yes' | 'no' | null), required,
--    going (yes RSVPs), capacity, started }], soonest first, at most 20.
create function public.coming_up_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with me as (
    select p.id,
      exists (select 1 from public.memberships m where m.person_id = p.id and m.kind = 'student') as student
    from public.people p
    where p.id = private.current_person_id() and p.status = 'active'
  ),
  upcoming as (
    select s.* from public.sessions s
    where s.confirmed_at is not null and s.cancelled_at is null and s.ends_at > now()
      and exists (select 1 from me)
    order by s.starts_at
    limit 20
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'title', s.title,
    'kind', s.kind,
    'tree_name', coalesce((select i.tree_name from public.skill_items i
      where i.tree_id = s.subteam and i.tree_name <> '' limit 1), initcap(s.subteam)),
    'starts_at', s.starts_at,
    'ends_at', s.ends_at,
    'place', s.place,
    'at_school', s.at_school,
    'summary', coalesce(nullif(c.summary, ''), s.purpose),
    'note', s.note,
    'board_card_url', s.board_card_url,
    'leader', (select p.display_name from public.session_people sp join public.people p on p.id = sp.person_id
      where sp.session_id = s.id and sp.place = 'leader' and sp.answer = 'yes' limit 1),
    'mentors', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.display_name, 'place', sp.place)
        order by array_position(array['subject_mentor', 'second_mentor', 'joined'], sp.place), p.display_name)
      from public.session_people sp join public.people p on p.id = sp.person_id
      where sp.session_id = s.id and sp.place <> 'leader' and sp.answer = 'yes'
    ), '[]'::jsonb),
    'plan', coalesce((
      select jsonb_agg(jsonb_build_object('step', e ->> 'step', 'minutes', (e ->> 'minutes')::int) order by o)
      from jsonb_array_elements(c.plan) with ordinality as x (e, o)
      where coalesce(e ->> 'step', '') <> ''
    ), '[]'::jsonb),
    'signs_off', coalesce((
      select jsonb_agg(jsonb_build_object('item', i.id, 'name', i.name) order by o)
      from jsonb_array_elements(s.signs_off) with ordinality as x (e, o)
      join public.skill_items i on i.id = e ->> 'item'
    ), '[]'::jsonb),
    'fit', case when (select student from me) and jsonb_array_length(s.signs_off) > 0
      then private.session_fit(s.signs_off, (select id from me)) end,
    'runs', exists (select 1 from public.session_people sp
      where sp.session_id = s.id and sp.person_id = (select id from me) and sp.answer = 'yes'),
    'rsvp', (select r.answer from public.session_rsvps r where r.session_id = s.id and r.person_id = (select id from me)),
    'required', coalesce((select r.required from public.session_rsvps r
      where r.session_id = s.id and r.person_id = (select id from me)), false),
    'going', (select count(*) from public.session_rsvps r where r.session_id = s.id and r.answer = 'yes'),
    'capacity', s.capacity,
    'started', s.starts_at <= now()
  ) order by s.starts_at), '[]'::jsonb)
  from upcoming s
  left join public.catalog_sessions c on c.id = s.catalog_session_id
$$;

revoke execute on function public.coming_up_sessions() from public, anon;
grant execute on function public.coming_up_sessions() to authenticated;
