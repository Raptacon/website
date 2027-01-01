-- Supabase's API runs with safeupdate, which refuses a DELETE without a
-- WHERE clause; refresh_skill_chains runs inside sync_skills through the
-- API, so its delete says where true, like the sync's own.

-- As in 20270120000000_prerequisites_speed.sql, with where true.
create or replace function private.refresh_skill_chains()
returns void
language sql
security definer
set search_path = ''
as $$
  delete from private.skill_chains where true;
  insert into private.skill_chains (item_id, req_id, depth, grp, ord)
  with recursive seeds (item_id, req, grp, ord) as (
    select it.id, q.req, 1, q.ord
    from public.skill_items it
    left join private.skill_trees tree on tree.id = it.tree_id
    cross join unnest(it.requires || coalesce(tree.requires, '{}')) with ordinality as q (req, ord)
    union all
    select it.id, i.id, 2, i.sort_order
    from public.skill_items it
    join private.skill_tiers st on it.tier is not null and st.id <= it.tier
    cross join unnest(st.requires_trees) as rt (tree_id)
    join public.skill_items i on rt.tree_id = any (i.trees)
  ),
  chain (item_id, req, depth, grp, ord, path) as (
    select s.item_id, s.req, 1, s.grp, s.ord::bigint, array[s.item_id]
    from seeds s
    union all
    select c.item_id, r.req, c.depth + 1, c.grp, c.ord, c.path || c.req
    from chain c
    join public.skill_items ci on ci.id = c.req
    left join private.skill_trees ct on ct.id = ci.tree_id
    cross join lateral unnest(ci.requires || coalesce(ct.requires, '{}')) as r (req)
    where not (c.req = any (c.path)) and c.depth < 25
  )
  select c.item_id, c.req, min(c.depth), min(c.grp), min(c.ord)
  from chain c
  where c.req <> c.item_id and not (c.req = any (c.path[2:]))
  group by c.item_id, c.req
$$;
