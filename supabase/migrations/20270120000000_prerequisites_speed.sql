-- Faster prerequisite checks for the sessions page. A function with its own
-- search_path is never inlined, so ever_done in a query's filter is a full
-- call per row: session_fit called it for every skill in the catalog, and
-- my_session_catalog ran session_fit once per count (three times per
-- student and session), about 840,000 calls and 11 seconds per page load.
-- done_items reads what a person has passed once; prerequisites and
-- session_fit check against that list, and the catalog computes each fit
-- once.

-- Every item person counts as having passed, the same test as ever_done:
-- passed before (skill_ever), complete in the roster's status, or their
-- latest whole-item sign-off not yet copied to the roster is a pass.
create function private.done_items(person uuid)
returns text[]
language sql
stable
set search_path = ''
as $$
  select coalesce(array_agg(distinct d.item_id), '{}')
  from (
    select e.item_id from private.skill_ever e where e.person_id = person
    union all
    select s.item_id from public.skill_status s where s.person_id = person and s.status = 'complete'
    union all
    select l.item_id from (
      select distinct on (s.item_id) s.item_id, s.action
      from public.skill_signoffs s
      where s.person_id = person and s.copied_at is null and s.part = ''
      order by s.item_id, s.recorded_at desc
    ) l
    where l.action = 'complete'
  ) d
$$;

revoke execute on function private.done_items(uuid) from public, anon, authenticated;

-- As in 20270106000000_lead_mentor_and_chain.sql, checking the chain against
-- done_items.
create or replace function private.prerequisites(item public.skill_items, person uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  tree private.skill_trees;
  missing text[] := '{}';
  hours numeric;
  need numeric;
  warning text;
  done text[] := private.done_items(person);
begin
  select * into tree from private.skill_trees t where t.id = item.tree_id;

  -- The item's own and its home tree's prerequisites, the tier's
  -- requirements for this tier and the ones below it, and below each of
  -- those, its own and its home tree's prerequisites, down the chain.
  missing := array(
    with recursive seeds (req, grp, ord) as (
      select q.req, 1, q.ord
      from unnest(item.requires || coalesce(tree.requires, '{}')) with ordinality as q (req, ord)
      union all
      select i.id, 2, i.sort_order
      from private.skill_tiers st
      cross join unnest(st.requires_trees) as rt (tree_id)
      join public.skill_items i on rt.tree_id = any (i.trees)
      where item.tier is not null and st.id <= item.tier
    ),
    chain (req, depth, grp, ord, path) as (
      select s.req, 1, s.grp, s.ord::bigint, array[item.id]
      from seeds s
      union all
      select r.req, c.depth + 1, c.grp, c.ord, c.path || c.req
      from chain c
      join public.skill_items ci on ci.id = c.req
      left join private.skill_trees ct on ct.id = ci.tree_id
      cross join lateral unnest(ci.requires || coalesce(ct.requires, '{}')) as r (req)
      where not (c.req = any (c.path)) and c.depth < 25
    )
    select coalesce(i.name, c.req)
    from chain c
    left join public.skill_items i on i.id = c.req
    where c.req <> item.id and not (c.req = any (c.path[2:])) and not (c.req = any (done))
    group by c.req, i.name
    order by min(c.depth), min(c.grp), min(c.ord), c.req
  );

  select coalesce(h.all_time_hours, 0) into hours from public.person_hours h where h.person_id = person;
  hours := coalesce(hours, 0);
  if item.requires_hours is not null and hours < item.requires_hours then
    missing := missing || format('%s check-in hours (has %s)', item.requires_hours, hours);
  end if;
  if item.tier is not null then
    need := (coalesce(tree.tier_hours, '{}') ->> item.tier::text)::numeric;
    if need is not null then
      if hours < need then
        missing := missing || format('%s check-in hours for this tier (has %s)', need, hours);
      end if;
    else
      select st.min_hours into need from private.skill_tiers st where st.id = item.tier;
      if need is not null and hours < need then
        warning := format('Usually %s check-in hours by this tier (has %s)', need, hours);
      end if;
    end if;
  end if;

  -- Each name once, first mention first.
  return jsonb_build_object(
    'missing', coalesce((
      select jsonb_agg(m order by o)
      from (select m, min(o) as o from unnest(missing) with ordinality as u (m, o) group by m) d
    ), '[]'::jsonb),
    'hours_warning', warning
  );
end
$$;

-- The chain is a few dozen rows: follow each link by index. A hash join
-- would hash every skill on each call, half of its cost on the sessions
-- page.
alter function private.prerequisites(public.skill_items, uuid) set enable_hashjoin = off;
alter function private.prerequisites(public.skill_items, uuid) set enable_mergejoin = off;

-- As in 20270111000000_session_screens.sql, checking against done_items.
create or replace function private.session_fit(signs_off jsonb, person uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  todo public.skill_items[];
  missing text[] := '{}';
  item public.skill_items;
  done text[] := private.done_items(person);
begin
  select coalesce(array_agg(i order by i.sort_order), '{}') into todo
  from public.skill_items i
  where i.id in (select e ->> 'item' from jsonb_array_elements(coalesce(signs_off, '[]')) e)
    and not (i.id = any (done));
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

-- As in 20270111000000_session_screens.sql, computing each student's fit
-- once (offset 0 keeps it from being recomputed for each count).
create or replace function public.my_session_catalog()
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
          offset 0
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
