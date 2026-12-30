-- What the sessions page reads (onboarding ADR 0010): the catalog's sessions
-- with who they fit, and who may fill each place of a session being
-- requested. Writes stay in 20270108000000_sessions.sql.

-- How a session's skills fit person: done (has them all), ready (every
-- prerequisite of the ones still to do is met) or not_ready, with what's
-- missing, nearest first. A part signed off at a session counts as done
-- once its whole item is.
-- { fit, missing: [names] }
create function private.session_fit(signs_off jsonb, person uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  todo public.skill_items[];
  missing text[] := '{}';
  item public.skill_items;
begin
  select coalesce(array_agg(i order by i.sort_order), '{}') into todo
  from public.skill_items i
  where i.id in (select e ->> 'item' from jsonb_array_elements(coalesce(signs_off, '[]')) e)
    and not private.ever_done(person, i.id);
  if cardinality(todo) = 0 then
    return jsonb_build_object('fit', 'done', 'missing', '[]'::jsonb);
  end if;
  foreach item in array todo loop
    missing := missing || array(select jsonb_array_elements_text(private.prerequisites(item, person) -> 'missing'));
  end loop;
  -- Skills the session itself signs off aren't missing prerequisites.
  missing := array(
    select m from unnest(missing) with ordinality as u (m, o)
    where m not in (select t.name from unnest(todo) t)
    group by m order by min(o)
  );
  return jsonb_build_object('fit', case when cardinality(missing) = 0 then 'ready' else 'not_ready' end,
    'missing', to_jsonb(missing));
end
$$;

-- The sessions page: whether the signed-in person may request sessions, the
-- catalog's sessions in order with how many active students each fits, the
-- next visible scheduled session of each, and the subteams a work session
-- can be for. Nothing for people who can't request sessions.
-- { can_request, is_lead_mentor,
--   sessions: [{ id, name, tree_id, tree_name, summary, length_minutes,
--     after: [{ id, name }], signs_off: [{ item, part, name }],
--     ready, done, not_ready, next: { id, starts_at, state } | null }],
--   subteams: [{ id, name }] }
create function public.my_session_catalog()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me uuid := private.current_person_id();
begin
  if me is null or not private.may_request_sessions(me) then
    return jsonb_build_object('can_request', false, 'is_lead_mentor', false,
      'sessions', '[]'::jsonb, 'subteams', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'can_request', true,
    'is_lead_mentor', private.can_verify('{"role": "lead-mentor"}', me),
    'sessions', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', c.id, 'name', c.name, 'tree_id', c.tree_id,
          'tree_name', coalesce((select i.tree_name from public.skill_items i
            where i.tree_id = c.tree_id and i.tree_name <> '' limit 1), c.tree_id),
          'summary', c.summary, 'length_minutes', c.length_minutes,
          'after', coalesce((
            select jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name) order by a.sort_order)
            from public.catalog_sessions a where a.id = any (c.after)
          ), '[]'::jsonb),
          'signs_off', coalesce((
            select jsonb_agg(jsonb_build_object('item', e ->> 'item', 'part', coalesce(e ->> 'part', ''),
              'name', coalesce(i.name, e ->> 'item')) order by o)
            from jsonb_array_elements(c.signs_off) with ordinality as x (e, o)
            left join public.skill_items i on i.id = e ->> 'item'
          ), '[]'::jsonb),
          'ready', f.ready, 'done', f.done, 'not_ready', f.not_ready,
          'next', (
            select jsonb_build_object('id', s.id, 'starts_at', s.starts_at, 'state', private.session_state(s))
            from public.sessions s
            where s.catalog_session_id = c.id and s.cancelled_at is null and s.ends_at > now()
              and private.can_see_session(s.id)
            order by s.starts_at limit 1
          )
        ) order by c.sort_order, c.name)
      from public.catalog_sessions c
      cross join lateral (
        select count(*) filter (where fit = 'ready') as ready,
          count(*) filter (where fit = 'done') as done,
          count(*) filter (where fit = 'not_ready') as not_ready
        from (
          select private.session_fit(c.signs_off, p.id) ->> 'fit' as fit
          from public.people p
          join public.memberships m on m.person_id = p.id and m.kind = 'student'
          where p.status = 'active'
        ) per_student
      ) f
    ), '[]'::jsonb),
    'subteams', coalesce((
      select jsonb_agg(jsonb_build_object('id', t.tree, 'name', t.name) order by t.name)
      from (
        select distinct r.tree, coalesce((select i.tree_name from public.skill_items i
          where i.tree_id = r.tree and i.tree_name <> '' limit 1), initcap(r.tree)) as name
        from public.roles r where r.role = 'subteam-mentor' and r.tree <> ''
      ) t
    ), '[]'::jsonb)
  );
end
$$;

-- Who may fill each place of a session the signed-in person is about to
-- request: a catalog session (catalog_session_id) or a work session for
-- subteam, from starts_at to ends_at. Each person: id, name, whether they
-- hold the school keys (ccsd), whether they already said yes to another
-- session then (busy), and whether it's the signed-in person (me). For a
-- skill session, also who it fits among active students: names for mentors,
-- counts only for leads, who can't otherwise see other students.
-- { leader: [...], subject_mentor: [...], second_mentor: [...],
--   fits: { ready: [names], not_ready: [{ name, missing }], done: [names],
--           counts: { ready, not_ready, done } } | null }
create function public.session_candidates(
  catalog_session_id text default null,
  subteam text default '',
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  cat public.catalog_sessions;
  s public.sessions;
  shows_names boolean;
  fits jsonb := null;
begin
  if me is null or not private.may_request_sessions(me) then
    raise exception 'session refused (requester): only mentors and leads can request sessions';
  end if;
  shows_names := private.is_mentor(me);

  if session_candidates.catalog_session_id is not null then
    select * into cat from public.catalog_sessions c where c.id = session_candidates.catalog_session_id;
    if not found then
      raise exception 'session refused (unknown-session): % is not in the skill tree', session_candidates.catalog_session_id;
    end if;
    s.kind := 'skill';
    s.leader_rule := coalesce(cat.run_by, '{"role": "mentor"}');
    s.subject_mentor_rule := coalesce(cat.subject_mentor, 'null'::jsonb);
    with per_student as (
      select p.display_name as name, private.session_fit(cat.signs_off, p.id) as f
      from public.people p
      join public.memberships m on m.person_id = p.id and m.kind = 'student'
      where p.status = 'active'
    )
    select jsonb_build_object(
      'ready', case when shows_names then coalesce(jsonb_agg(name order by name) filter (where f ->> 'fit' = 'ready'), '[]') else '[]' end,
      'not_ready', case when shows_names then coalesce(jsonb_agg(jsonb_build_object('name', name, 'missing', f -> 'missing') order by name)
        filter (where f ->> 'fit' = 'not_ready'), '[]') else '[]' end,
      'done', case when shows_names then coalesce(jsonb_agg(name order by name) filter (where f ->> 'fit' = 'done'), '[]') else '[]' end,
      'counts', jsonb_build_object(
        'ready', count(*) filter (where f ->> 'fit' = 'ready'),
        'not_ready', count(*) filter (where f ->> 'fit' = 'not_ready'),
        'done', count(*) filter (where f ->> 'fit' = 'done'))
    ) into fits
    from per_student;
  else
    s.kind := 'work';
    s.leader_rule := null;
    s.subject_mentor_rule := jsonb_build_object('role', 'subteam-mentor', 'tree', coalesce(session_candidates.subteam, ''));
  end if;

  return (
    with people as (
      select p.id, p.display_name as name,
        private.is_ccsd_volunteer(p.id) as ccsd,
        coalesce(session_candidates.starts_at is not null and session_candidates.ends_at is not null and exists (
          select 1 from public.session_people sp join public.sessions x on x.id = sp.session_id
          where sp.person_id = p.id and sp.answer = 'yes' and x.cancelled_at is null
            and x.starts_at < session_candidates.ends_at and x.ends_at > session_candidates.starts_at
        ), false) as busy,
        p.id = me as is_me,
        private.qualifies(s, 'leader', p.id) as leader,
        private.qualifies(s, 'subject_mentor', p.id) as subject,
        private.qualifies(s, 'second_mentor', p.id) as second
      from public.people p
      where p.status = 'active'
    ),
    pick as (
      select *, jsonb_build_object('id', id, 'name', name, 'ccsd', ccsd, 'busy', busy, 'me', is_me) as j from people
    )
    select jsonb_build_object(
      'leader', coalesce((select jsonb_agg(j order by busy, name) from pick where leader), '[]'),
      'subject_mentor', coalesce((select jsonb_agg(j order by busy, name) from pick where subject), '[]'),
      'second_mentor', coalesce((select jsonb_agg(j order by busy, not ccsd, name) from pick where second), '[]'),
      'fits', fits
    )
  );
end
$$;

-- Whether the signed-in person may request sessions, for the members page's
-- link to the sessions page.
create function public.can_request_sessions()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(private.may_request_sessions(private.current_person_id()), false)
$$;

revoke execute on function private.session_fit(jsonb, uuid) from public, anon, authenticated;
revoke execute on function public.my_session_catalog(), public.session_candidates(text, text, timestamptz, timestamptz),
  public.can_request_sessions() from public, anon;
grant execute on function public.my_session_catalog(), public.session_candidates(text, text, timestamptz, timestamptz),
  public.can_request_sessions() to authenticated;
