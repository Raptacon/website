-- FIRST steps: what the FIRST Dashboard still needs from someone, marked on
-- the roster by a lead mentor and sent by the roster sync.
--   register   a student isn't registered on the team yet, or a parent hasn't
--              created their account and claimed their student
--   consent    Consent and Release isn't on record (students, parents, mentors)
--   ypp        a mentor hasn't agreed to the Youth Protection Policy this season
--   screening  a mentor hasn't finished the screening vendor
--   training   a mentor hasn't finished role-specific training (not required)
-- A mentor needs consent, ypp and screening (onboarding ADR 0003). Everyone
-- sees their own steps as banners on the members page, parents also see
-- their students', and anyone can ask a lead mentor to check a step once
-- they've done it. Leads requesting a session see which mentors aren't
-- cleared yet.

alter table public.people add column first_missing text[] not null default '{}'
  constraint people_first_missing_check
  check (first_missing <@ array['register', 'consent', 'ypp', 'screening', 'training']);

-- "I've done this: ask a lead mentor to check": one per person and step,
-- kept until the roster shows the step done.
create table public.first_check_requests (
  person_id uuid not null references public.people (id) on delete cascade,
  step text not null check (step in ('register', 'consent', 'ypp', 'screening', 'training')),
  asked_at timestamptz not null default now(),
  primary key (person_id, step)
);

-- Read and written only through the functions below.
alter table public.first_check_requests enable row level security;
revoke all on public.first_check_requests from anon, authenticated;

-- The required mentor steps person has left, when they're listed as a mentor
-- and not cleared: consent, ypp and screening from the roster, or ypp when
-- the roster sync hasn't sent steps.
create function private.mentor_steps_missing(person uuid)
returns text[]
language sql
stable
set search_path = ''
as $$
  select case
    when not p.mentor_ypp_pending then '{}'::text[]
    when p.first_missing && array['consent', 'ypp', 'screening'] then
      array(select t from unnest(array['consent', 'ypp', 'screening']) t where t = any (p.first_missing))
    else '{ypp}'::text[]
  end
  from public.people p
  where p.id = person
$$;

-- Every FIRST step person has left, in the order above.
create function private.first_steps_left(person uuid)
returns text[]
language sql
stable
set search_path = ''
as $$
  select array(
    select t from unnest(array['register', 'consent', 'ypp', 'screening', 'training']) t
    where t = any (p.first_missing || private.mentor_steps_missing(p.id))
  )
  from public.people p
  where p.id = person and p.status = 'active'
$$;

-- As in 20270107000000_how_the_portal_sees_you.sql, also storing each
-- person's first_missing (payload.people[]: also {first_missing}; unknown
-- steps are dropped) and dropping check requests for steps now done.
create or replace function public.sync_roster(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  ambiguous jsonb;
  result jsonb;
begin
  if jsonb_typeof(payload -> 'people') is distinct from 'array'
    or jsonb_array_length(payload -> 'people') = 0 then
    raise exception 'no people sent';
  end if;

  -- People: add or update everyone sent; anyone not sent becomes inactive.
  insert into public.people (roster_key, display_name, status, mentor_ypp_pending, first_missing,
    parent_unlinked, roster_tabs, synced_at)
  select p.roster_key, p.display_name, coalesce(p.status, 'active'), coalesce(p.mentor_ypp_pending, false),
    array(select distinct t from unnest(coalesce(p.first_missing, '{}')) t
      where t in ('register', 'consent', 'ypp', 'screening', 'training') order by t),
    coalesce(p.parent_unlinked, false),
    array(select t from unnest(coalesce(p.roster_tabs, '{}')) t
      where t in ('Students_Active', 'Parents_Active', 'MentorsVolunteers_Active')), now()
  from jsonb_to_recordset(payload -> 'people')
    as p (roster_key text, display_name text, status text, mentor_ypp_pending boolean, first_missing text[],
      parent_unlinked boolean, roster_tabs text[])
  on conflict (roster_key) do update
    set display_name = excluded.display_name, status = excluded.status,
      mentor_ypp_pending = excluded.mentor_ypp_pending, first_missing = excluded.first_missing,
      parent_unlinked = excluded.parent_unlinked, roster_tabs = excluded.roster_tabs,
      synced_at = excluded.synced_at;

  update public.people
  set status = 'inactive', mentor_ypp_pending = false, first_missing = '{}', parent_unlinked = false,
    roster_tabs = '{}', synced_at = now()
  where status <> 'inactive'
    and roster_key not in (
      select p ->> 'roster_key' from jsonb_array_elements(payload -> 'people') p
    );

  -- Check requests for steps the roster now shows done.
  delete from public.first_check_requests r
  where not r.step = any (coalesce(private.first_steps_left(r.person_id), '{}'));

  -- Roles: add or update. Roles no longer sent stay, with no holders.
  insert into public.roles (id, name, category, role, tree)
  select r.id, r.name, r.category, coalesce(r.role, split_part(r.id, ':', 1)),
    coalesce(r.tree, split_part(r.id, ':', 2))
  from jsonb_to_recordset(coalesce(payload -> 'roles', '[]'))
    as r (id text, name text, category text, role text, tree text)
  on conflict (id) do update
    set name = excluded.name, category = excluded.category, role = excluded.role, tree = excluded.tree;

  -- Memberships, role holders and sign-in keys: replaced as a whole.
  delete from public.memberships where true;
  insert into public.memberships (person_id, kind, student_id)
  select distinct person.id, m.kind::public.membership_kind, student.id
  from jsonb_to_recordset(coalesce(payload -> 'memberships', '[]'))
    as m (roster_key text, kind text, student_roster_key text)
  join public.people person on person.roster_key = m.roster_key
  left join public.people student on student.roster_key = m.student_roster_key;

  delete from public.role_holders where true;
  insert into public.role_holders (person_id, role_id)
  select distinct person.id, h.role_id
  from jsonb_to_recordset(coalesce(payload -> 'role_holders', '[]')) as h (roster_key text, role_id text)
  join public.people person on person.roster_key = h.roster_key;

  with sent as (
    select distinct k.kind, lower(trim(k.value)) as value, k.roster_key
    from jsonb_to_recordset(coalesce(payload -> 'sign_in_keys', '[]')) as k (kind text, value text, roster_key text)
    where trim(coalesce(k.value, '')) <> ''
  ),
  dupes as (
    select kind, value from sent group by kind, value having count(distinct roster_key) > 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'value', value)), '[]')
  into ambiguous
  from dupes;

  delete from public.sign_in_keys where true;
  insert into public.sign_in_keys (kind, value, person_id)
  select s.kind, s.value, person.id
  from (
    select distinct k.kind, lower(trim(k.value)) as value, k.roster_key
    from jsonb_to_recordset(coalesce(payload -> 'sign_in_keys', '[]')) as k (kind text, value text, roster_key text)
    where trim(coalesce(k.value, '')) <> ''
  ) s
  join public.people person on person.roster_key = s.roster_key
  where not exists (
    select 1 from jsonb_to_recordset(ambiguous) as a (kind text, value text)
    where a.kind = s.kind and a.value = s.value
  );

  select jsonb_build_object(
    'people_active', (select count(*) from public.people where status = 'active'),
    'people_inactive', (select count(*) from public.people where status = 'inactive'),
    'memberships', (select count(*) from public.memberships),
    'role_holders', (select count(*) from public.role_holders),
    'sign_in_keys', (select count(*) from public.sign_in_keys),
    'ambiguous_sign_in_keys', ambiguous
  ) || private.take_link_reports()
  into result;
  return result;
end
$$;

-- As in 20270107000000_how_the_portal_sees_you.sql, plus first_missing: the
-- FIRST steps the signed-in person has left.
create or replace function public.my_portal_view()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'name', p.display_name,
    'provider', coalesce(auth.jwt() -> 'app_metadata' ->> 'provider', ''),
    'matched_kind', coalesce(a.matched_kind, ''),
    'matched_value', case
      when a.matched_kind = 'email' and position('@' in a.matched_value) > 1
        then left(a.matched_value, 1) || '…' || substr(a.matched_value, position('@' in a.matched_value))
      else coalesce(a.matched_value, '') end,
    'roster_tabs', to_jsonb(p.roster_tabs),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object('kind', m.kind, 'student', s.display_name) order by m.kind, s.display_name)
      from public.memberships m left join public.people s on s.id = m.student_id
      where m.person_id = p.id
    ), '[]'::jsonb),
    'roles', coalesce((
      select jsonb_agg(r.name order by r.name)
      from public.role_holders rh join public.roles r on r.id = rh.role_id
      where rh.person_id = p.id
    ), '[]'::jsonb),
    'mentor_ypp_pending', p.mentor_ypp_pending,
    'first_missing', to_jsonb(coalesce(private.first_steps_left(p.id), '{}')),
    'parent_unlinked', p.parent_unlinked,
    'synced_at', p.synced_at
  )
  from public.people p
  left join public.account_links a on a.person_id = p.id and a.auth_user_id = auth.uid()
  where p.id = private.current_person_id()
$$;

-- The members page's FIRST steps for the signed-in person:
-- { missing: [their steps left], mentor_pending: bool (listed as a mentor,
--     not cleared yet), student: bool,
--   asked: { step: asked_at },
--   students: [{ name, missing }] (a parent's linked students with steps left),
--   waiting: [{ name, step, asked_at }] (lead mentors only: who asked a lead
--     mentor to check, oldest first) }
create function public.first_steps()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'missing', to_jsonb(coalesce(private.first_steps_left(p.id), '{}')),
    'mentor_pending', p.status = 'active' and p.mentor_ypp_pending,
    'student', exists (select 1 from public.memberships m where m.person_id = p.id and m.kind = 'student'),
    'asked', coalesce((
      select jsonb_object_agg(r.step, r.asked_at) from public.first_check_requests r where r.person_id = p.id
    ), '{}'::jsonb),
    'students', coalesce((
      select jsonb_agg(jsonb_build_object('name', s.display_name, 'missing', to_jsonb(private.first_steps_left(s.id)))
        order by s.display_name)
      from public.memberships m join public.people s on s.id = m.student_id
      where m.person_id = p.id and m.kind = 'parent' and private.first_steps_left(s.id) <> '{}'
    ), '[]'::jsonb),
    'waiting', case when private.can_verify('{"role": "lead-mentor"}', p.id) then coalesce((
      select jsonb_agg(jsonb_build_object('name', o.display_name, 'step', r.step, 'asked_at', r.asked_at)
        order by r.asked_at, o.display_name)
      from public.first_check_requests r join public.people o on o.id = r.person_id
      where o.status = 'active' and r.person_id <> p.id
    ), '[]'::jsonb) else '[]'::jsonb end
  )
  from public.people p
  where p.id = private.current_person_id()
$$;

-- "I've done this: ask a lead mentor to check" for one of the signed-in
-- person's FIRST steps left. Asking again moves the request's time.
create function public.ask_first_check(step text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  asked timestamptz;
begin
  if me is null or not coalesce(ask_first_check.step = any (private.first_steps_left(me)), false) then
    raise exception 'check refused (step): the roster doesn''t list % as a FIRST step you have left',
      coalesce(ask_first_check.step, 'that');
  end if;
  insert into public.first_check_requests (person_id, step) values (me, ask_first_check.step)
  on conflict (person_id, step) do update set asked_at = now()
  returning asked_at into asked;
  return jsonb_build_object('step', ask_first_check.step, 'asked_at', asked);
end
$$;

-- As in 20270111000000_session_screens.sql, plus waiting: for each mentor
-- place, the people listed as mentors who would fit it once their required
-- FIRST steps are done, with the steps they have left, so whoever is
-- requesting can nudge them.
-- { ..., waiting: { subject_mentor: [{ name, missing }], second_mentor: [...] } }
create or replace function public.session_candidates(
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
    ),
    -- Listed as a mentor, not cleared yet. "Would fit" the subject place:
    -- meets its rule already (a Roles-tab position), or the rule asks only
    -- for a mentor.
    waiting as (
      select p.display_name as name, private.mentor_steps_missing(p.id) as missing,
        private.meets_session_rule(s.subject_mentor_rule, p.id)
          or s.subject_mentor_rule = '{"role": "mentor"}'::jsonb as subject
      from public.people p
      where p.status = 'active' and p.mentor_ypp_pending
    )
    select jsonb_build_object(
      'leader', coalesce((select jsonb_agg(j order by busy, name) from pick where leader), '[]'),
      'subject_mentor', coalesce((select jsonb_agg(j order by busy, name) from pick where subject), '[]'),
      'second_mentor', coalesce((select jsonb_agg(j order by busy, not ccsd, name) from pick where second), '[]'),
      'fits', fits,
      'waiting', jsonb_build_object(
        'subject_mentor', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'missing', to_jsonb(missing))
          order by name) from waiting where subject), '[]'),
        'second_mentor', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'missing', to_jsonb(missing))
          order by name) from waiting), '[]'))
    )
  );
end
$$;

revoke execute on function private.mentor_steps_missing(uuid), private.first_steps_left(uuid)
  from public, anon, authenticated;
revoke execute on function public.first_steps(), public.ask_first_check(text) from public, anon;
grant execute on function public.first_steps(), public.ask_first_check(text) to authenticated;
