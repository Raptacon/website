-- Onboarding ADR 0008 amendment (2026-12-28):
-- 1. The lead mentor may pass any item or part, except items flagged safety
--    (only the people their rule names) and items whose rule names only
--    board or committee roles. The catalog's own signers stay the default:
--    on "Ready for you to sign off", skills the lead mentor can pass only
--    through this rule are reminders that name who should sign them.
-- 2. Prerequisites follow the whole chain: a prerequisite counts once it was
--    ever passed and its own prerequisites (its requires and its home tree's)
--    count in turn.

-- Whether rule names only board or committee roles (board-*, food
-- coordinator), or names no role at all.
create function private.board_only_rule(rule jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(bool_and(r #>> '{}' like 'board-%' or r #>> '{}' = 'food-coordinator'), true)
  from jsonb_path_query(coalesce(rule, 'null'::jsonb), 'strict $.**.role') r
$$;

-- Whether signer may pass item (or the part governed by rule) as the lead
-- mentor, beyond what rule itself allows.
create function private.lead_mentor_may(item public.skill_items, rule jsonb, signer uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select not item.safety
    and not private.board_only_rule(rule)
    and private.can_verify('{"role": "lead-mentor"}', signer)
$$;

revoke execute on function private.board_only_rule(jsonb) from public, anon, authenticated;
revoke execute on function private.lead_mentor_may(public.skill_items, jsonb, uuid) from public, anon, authenticated;

-- As in 20261229000000_signoff_screen.sql, with the lead mentor's rule.
create or replace function private.may_pass(item public.skill_items, part text, signer uuid)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  rule jsonb;
begin
  if part <> '' then
    select sp.verify_by into rule from public.skill_parts sp where sp.item_id = item.id and sp.id = part;
    if not found then
      return false;
    end if;
  else
    rule := item.verify_by;
  end if;
  return private.can_verify(rule, signer) or private.lead_mentor_may(item, rule, signer);
end
$$;

-- As in 20270103000000_prerequisites_gate.sql, with the lead mentor's rule.
create or replace function public.record_signoffs(
  item_id text,
  people uuid[],
  result text,
  part text default '',
  value text default '',
  note text default '',
  evidence_url text default '',
  override_reason text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  signer uuid := private.current_person_id();
  signer_name text;
  signer_roles text[];
  item public.skill_items;
  catalog private.skill_catalog;
  the_part text := trim(coalesce(record_signoffs.part, ''));
  the_value text := trim(coalesce(record_signoffs.value, ''));
  the_note text := trim(coalesce(record_signoffs.note, ''));
  the_evidence text := trim(coalesce(record_signoffs.evidence_url, ''));
  the_override text := trim(coalesce(record_signoffs.override_reason, ''));
  prereq jsonb;
  notes text;
  rule jsonb;
  act text;
  target uuid;
  target_name text;
  missing text;
  ids uuid[] := '{}';
  new_id uuid;
begin
  if signer is null then
    raise exception 'signoff refused (signer): sign in with an account linked to the roster';
  end if;
  select p.display_name into signer_name from public.people p where p.id = signer and p.status = 'active';
  if signer_name is null then
    raise exception 'signoff refused (signer): only active team members can sign off skills';
  end if;
  signer_roles := private.member_roles(signer);

  act := case record_signoffs.result
    when 'passed' then 'complete' when 'not_yet' then 'progress' when 'revoke' then 'revoke' end;
  if act is null then
    raise exception 'signoff refused (result): the result must be passed, not_yet or revoke';
  end if;

  if record_signoffs.people is null or cardinality(record_signoffs.people) = 0 then
    raise exception 'signoff refused (people): choose who to sign off';
  end if;
  if cardinality(record_signoffs.people) > 60 then
    raise exception 'signoff refused (people): at most 60 people at a time';
  end if;
  if (select count(distinct x) from unnest(record_signoffs.people) x) <> cardinality(record_signoffs.people) then
    raise exception 'signoff refused (people): someone is listed twice';
  end if;

  if length(the_value) > 40 or length(the_note) > 500 or length(the_evidence) > 500 or length(the_override) > 500 then
    raise exception 'signoff refused (input): the value, note or evidence link is too long';
  end if;
  if the_evidence <> '' and the_evidence !~ '^https://[^\s]+$' then
    raise exception 'signoff refused (input): the evidence link must start with https://';
  end if;

  select * into catalog from private.skill_catalog;
  if not found then
    raise exception 'signoff refused (catalog): the skill catalog has not been synced yet';
  end if;

  select * into item from public.skill_items i where i.id = record_signoffs.item_id;
  if not found then
    raise exception 'signoff refused (unknown-item): % is not in the skill tree', record_signoffs.item_id;
  end if;
  if item.verify_method <> 'signoff' then
    raise exception 'signoff refused (not-signoff): % isn''t signed off by someone else', item.name;
  end if;

  if exists (select 1 from public.skill_parts sp where sp.item_id = item.id) then
    if the_part = '' then
      raise exception 'signoff refused (part-required): % has parts; choose which part', item.name;
    end if;
    select sp.verify_by into rule from public.skill_parts sp where sp.item_id = item.id and sp.id = the_part;
    if not found then
      raise exception 'signoff refused (unknown-part): % has no part %', item.name, the_part;
    end if;
  elsif the_part <> '' then
    raise exception 'signoff refused (unknown-part): % has no parts', item.name;
  else
    rule := item.verify_by;
  end if;

  foreach target in array record_signoffs.people loop
    if target = signer then
      raise exception 'signoff refused (self): you can''t sign off your own skills';
    end if;
    if exists (
      select 1 from public.memberships m
      where m.person_id = signer and m.kind = 'parent' and m.student_id = target
    ) then
      raise exception 'signoff refused (own-child): another mentor signs off your own child';
    end if;
    select p.display_name into target_name from public.people p where p.id = target and p.status = 'active';
    if target_name is null then
      raise exception 'signoff refused (not-member): someone chosen isn''t an active team member';
    end if;
    if not private.member_roles(target) && item.roles then
      raise exception 'signoff refused (not-for-role): % isn''t for %', item.name, target_name;
    end if;
  end loop;

  if not (
    private.can_verify(rule, signer)
    or private.lead_mentor_may(item, rule, signer)
    or (act = 'revoke' and (
      private.can_verify('{"role": "lead-mentor"}', signer)
      or (item.safety and (
        'mentor' = any (signer_roles) or private.can_verify('{"role": "safety-captain"}', signer)
      ))
    ))
  ) then
    raise exception 'signoff refused (not-allowed): you can''t % %',
      case act when 'revoke' then 'revoke' else 'sign off' end,
      item.name || case when the_part <> '' then ' (' || the_part || ')' else '' end;
  end if;

  if the_override <> '' and not private.can_verify('{"role": "lead-mentor"}', signer) then
    raise exception 'signoff refused (override): only a lead mentor can pass someone whose prerequisites aren''t met';
  end if;

  -- A pass needs its prerequisites (ADR 0008), unless a lead mentor
  -- overrides with a reason. Checked for everyone first: all or none.
  if act = 'complete' then
    foreach target in array record_signoffs.people loop
      prereq := private.prerequisites(item, target);
      if jsonb_array_length(prereq -> 'missing') > 0 and the_override = '' then
        select p.display_name into target_name from public.people p where p.id = target;
        raise exception 'signoff refused (prereq): % hasn''t finished %', target_name,
          (select string_agg(m, ', ') from jsonb_array_elements_text(prereq -> 'missing') m);
      end if;
    end loop;
  end if;

  foreach target in array record_signoffs.people loop
    missing := null;
    if act = 'complete' and the_override <> '' then
      select string_agg(m, ', ') into missing
      from jsonb_array_elements_text(private.prerequisites(item, target) -> 'missing') m;
    end if;
    insert into public.skill_signoffs (season, catalog_version, person_id, item_id, item_name, part,
      action, value, note, evidence_url, verifier_id, verifier_name)
    values (catalog.season, catalog.version, target, item.id, item.name, the_part, act, the_value,
      concat_ws(' | ', nullif(the_note, ''),
        case when missing is not null then 'Override (' || missing || '): ' || the_override end), the_evidence,
      signer, signer_name)
    returning id into new_id;
    ids := ids || new_id;
  end loop;

  return jsonb_build_object('recorded', cardinality(ids), 'ids', to_jsonb(ids));
end
$$;

revoke execute on function public.record_signoffs(text, uuid[], text, text, text, text, text, text) from public, anon;
grant execute on function public.record_signoffs(text, uuid[], text, text, text, text, text, text) to authenticated;

-- As in 20270103000000_prerequisites_gate.sql, following the whole chain:
-- what person still needs before passing item, nearest first.
-- { missing: [names], hours_warning: text or null }.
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
    where c.req <> item.id and not (c.req = any (c.path[2:])) and not private.ever_done(person, c.req)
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

-- As in 20270105000000_skill_detail_links.sql, with reminders: a skill the
-- signed-in person may pass only as the lead mentor has reminder = true and
-- signers, the active people its own rule allows (at most 6), so the lead
-- mentor can ask them first. Skills reached through prerequisites, then ones
-- open to all, then reminders; at most 12 of each.
-- [{ id, name, tree_id, tree_name, description, open_to_all, reminder,
--    signers: [names], people: [{ id, name }] }]
create or replace function public.signoff_ready()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  signer uuid := private.current_person_id();
begin
  if signer is null or not exists (select 1 from public.people p where p.id = signer and p.status = 'active') then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'tree_id', g.tree_id,
        'tree_name', g.tree_name, 'description', g.description, 'open_to_all', g.open_to_all,
        'reminder', g.reminder, 'signers', g.signers, 'people', g.people)
      order by g.reminder, g.open_to_all, g.n desc, g.sort_order, g.name)
    from (
      select r.*, row_number() over (partition by r.reminder order by r.open_to_all, r.n desc, r.sort_order, r.name) as rank
      from (
        select i.id, i.name, i.tree_id, i.tree_name, i.description, i.sort_order, o.open_to_all,
          f.reminder, count(*) as n,
          case when f.reminder then coalesce((
            select jsonb_agg(v.display_name order by v.display_name)
            from (
              select v.display_name from public.people v
              where v.status = 'active' and v.id <> signer and private.can_verify(i.verify_by, v.id)
              order by v.display_name limit 6
            ) v
          ), '[]'::jsonb) else '[]'::jsonb end as signers,
          jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name) as people
        from public.skill_items i
        cross join lateral (
          select jsonb_array_length(private.prerequisites(i, null) -> 'missing') = 0 as open_to_all
        ) o
        cross join lateral (
          select not private.can_verify(i.verify_by, signer) as reminder
        ) f
        join public.people p on p.status = 'active' and p.id <> signer
          and private.member_roles(p.id) && i.roles
        where i.verify_method = 'signoff'
          and not exists (select 1 from public.skill_parts sp where sp.item_id = i.id)
          and private.may_pass(i, '', signer)
          and not exists (
            select 1 from public.skill_status s
            where s.person_id = p.id and s.item_id = i.id and s.status = 'complete'
          )
          and jsonb_array_length(private.prerequisites(i, p.id) -> 'missing') = 0
          and not exists (
            select 1 from public.memberships m
            where m.person_id = signer and m.kind = 'parent' and m.student_id = p.id
          )
        group by i.id, i.name, i.tree_id, i.tree_name, i.description, i.sort_order, i.verify_by,
          o.open_to_all, f.reminder
      ) r
    ) g
    where g.rank <= 12
  ), '[]'::jsonb);
end
$$;
