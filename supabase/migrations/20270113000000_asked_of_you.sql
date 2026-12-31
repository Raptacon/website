-- "Asked of you" on the members page (onboarding ADR 0010): the upcoming
-- sessions the signed-in person was asked to fill a place in, or said yes
-- to, with where every place stands. A lead can't see mentors' rows in
-- people, so the names come from here.

-- [{ id, title, kind, starts_at, ends_at, place, at_school, note, state,
--    requested_by (name), requested_by_me,
--    mine: [{ place, answer }] (asked or yes; joined too),
--    people: [{ place, name, answer, ccsd, me }] (leader, subject mentor,
--      second mentor: whoever is asked or said yes) }], soonest first.
create function public.my_session_places()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with me as (select private.current_person_id() as id),
  mine as (
    select s.* from public.sessions s, me
    where s.cancelled_at is null and s.ends_at > now()
      and exists (
        select 1 from public.session_people sp
        where sp.session_id = s.id and sp.person_id = me.id and sp.answer in ('asked', 'yes')
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'title', s.title,
    'kind', s.kind,
    'starts_at', s.starts_at,
    'ends_at', s.ends_at,
    'place', s.place,
    'at_school', s.at_school,
    'note', s.note,
    'state', private.session_state(s),
    'requested_by', (select p.display_name from public.people p where p.id = s.requested_by),
    'requested_by_me', s.requested_by = (select id from me),
    'mine', (
      select jsonb_agg(jsonb_build_object('place', sp.place, 'answer', sp.answer)
        order by array_position(array['leader', 'subject_mentor', 'second_mentor', 'joined'], sp.place))
      from public.session_people sp
      where sp.session_id = s.id and sp.person_id = (select id from me) and sp.answer in ('asked', 'yes')
    ),
    'people', coalesce((
      select jsonb_agg(jsonb_build_object('place', sp.place, 'name', p.display_name, 'answer', sp.answer,
        'ccsd', private.is_ccsd_volunteer(p.id), 'me', p.id = (select id from me))
        order by array_position(array['leader', 'subject_mentor', 'second_mentor'], sp.place))
      from public.session_people sp join public.people p on p.id = sp.person_id
      where sp.session_id = s.id and sp.place <> 'joined' and sp.answer in ('asked', 'yes')
    ), '[]'::jsonb)
  ) order by s.starts_at), '[]'::jsonb)
  from mine s
$$;

revoke execute on function public.my_session_places() from public, anon;
grant execute on function public.my_session_places() to authenticated;
