-- Sessions (onboarding ADR 0010): group sessions a lead or mentor requests,
-- of two kinds. A skill session is one of the skill tree's catalog sessions;
-- a work session has a title, a purpose, a subteam and maybe a board card.
--
-- Each session names who fills three places, and each of them confirms:
--   leader          teaches it: meets the session's leader rule (the
--                   catalog's run_by, which may name students through a
--                   {passed: [...]} leaf); for a work session, any active
--                   student or mentor;
--   subject mentor  accountable for the subject: a mentor who meets the
--                   session's subject_mentor rule;
--   second mentor   any mentor, not the subject mentor.
-- A mentor membership means FIRST YPP is done. At the school, one of the two
-- mentors holds ccsd-volunteer (the keys). Other mentors may join.
--
-- Students and the calendar see a session once every place has said yes.
-- Everything is written through the functions below; nobody writes the
-- tables directly.

-- The skill tree's catalog sessions, filled by the onboarding sync.
create table public.catalog_sessions (
  id text primary key,
  name text not null,
  tree_id text not null default '',
  summary text not null default '',
  length_minutes integer,
  sort_order integer not null default 0,
  -- Sessions this one comes after.
  after text[] not null default '{}',
  -- Who may lead it and who is accountable: the skill tree's rules, in the
  -- shape of verify.by.
  run_by jsonb,
  subject_mentor jsonb,
  prepare jsonb not null default '[]',
  -- [{step, minutes, training}]
  plan jsonb not null default '[]',
  -- [{item, part}]
  signs_off jsonb not null default '[]'
);

create table public.sessions (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('skill', 'work')),
  catalog_session_id text references public.catalog_sessions (id) on delete set null,
  check (kind = 'skill' or catalog_session_id is null),
  title text not null check (length(title) between 1 and 120),
  purpose text not null default '' check (length(purpose) <= 500),
  -- The skill tree's tree id: the catalog session's tree, or the subteam a
  -- work session's requester picks.
  subteam text not null default '',
  -- Copied from the catalog when requested, so a later catalog change doesn't
  -- change who may fill a place. A null leader rule: any active student or
  -- mentor.
  leader_rule jsonb,
  subject_mentor_rule jsonb not null,
  signs_off jsonb not null default '[]',
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  check (ends_at > starts_at and ends_at <= starts_at + interval '12 hours'),
  place text not null check (length(place) between 1 and 120),
  at_school boolean not null,
  note text not null default '' check (length(note) <= 500),
  capacity integer check (capacity between 1 and 200),
  board_card_url text not null default ''
    check (board_card_url = '' or board_card_url ~ '^https://github\.com/\S+$'),
  requested_by uuid not null references public.people (id) on delete restrict,
  requested_at timestamptz not null default now(),
  -- The first time every place said yes.
  confirmed_at timestamptz,
  cancelled_at timestamptz,
  -- The last change made in the portal (time, place, note, cancellation),
  -- for the calendar sync.
  changed_at timestamptz not null default now(),
  calendar_event_id text,
  calendar_synced_at timestamptz
);
create index sessions_starts_at on public.sessions (starts_at);
create index sessions_requested_by on public.sessions (requested_by);
create index sessions_catalog_session_id on public.sessions (catalog_session_id);

create table public.session_people (
  session_id uuid not null references public.sessions (id) on delete cascade,
  person_id uuid not null references public.people (id) on delete cascade,
  place text not null check (place in ('leader', 'subject_mentor', 'second_mentor', 'joined')),
  answer text not null check (answer in ('asked', 'yes', 'no')),
  asked_at timestamptz not null default now(),
  answered_at timestamptz,
  primary key (session_id, place, person_id)
);
-- One person asked or confirmed per place; declines stay as history.
create unique index session_people_one_per_place on public.session_people (session_id, place)
  where place <> 'joined' and answer <> 'no';
create index session_people_person_id on public.session_people (person_id);

create table public.session_rsvps (
  session_id uuid not null references public.sessions (id) on delete cascade,
  person_id uuid not null references public.people (id) on delete cascade,
  -- Null until they answer (someone marked required who hasn't yet).
  answer text check (answer in ('yes', 'no')),
  required boolean not null default false,
  answered_at timestamptz,
  primary key (session_id, person_id)
);
create index session_rsvps_person_id on public.session_rsvps (person_id);

create table public.session_attendance (
  session_id uuid not null references public.sessions (id) on delete cascade,
  person_id uuid not null references public.people (id) on delete cascade,
  confirmed_by uuid not null references public.people (id) on delete restrict,
  confirmed_at timestamptz not null default now(),
  primary key (session_id, person_id)
);
create index session_attendance_person_id on public.session_attendance (person_id);
create index session_attendance_confirmed_by on public.session_attendance (confirmed_by);

-- A read copy of the roster's check-ins on session days, filled by the
-- onboarding sync, for pre-ticking attendance.
create table public.checkins (
  person_id uuid not null references public.people (id) on delete cascade,
  checked_in_at timestamptz not null,
  checked_out_at timestamptz,
  primary key (person_id, checked_in_at)
);

-- Which session a sign-off was given at.
alter table public.skill_signoffs
  add column session_id uuid references public.sessions (id) on delete set null;
create index skill_signoffs_session_id on public.skill_signoffs (session_id);

-- Helpers.

create function private.is_mentor(person uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from public.memberships m join public.people p on p.id = m.person_id
    where m.person_id = person and m.kind = 'mentor' and p.status = 'active'
  )
$$;

create function private.is_ccsd_volunteer(person uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from public.role_holders h join public.roles r on r.id = h.role_id
    where h.person_id = person and r.role = 'ccsd-volunteer'
  )
$$;

-- Whether person meets a session rule: a sign-off rule (private.can_verify)
-- that may also hold {passed: [item ids], role?, tree?} leaves, met by
-- someone who has passed every listed item (and, when given, holds the role:
-- a member role such as student, or a Roles-tab position).
create function private.meets_session_rule(rule jsonb, person uuid)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  sub jsonb;
  list jsonb;
begin
  if rule is null or jsonb_typeof(rule) <> 'object' then
    return false;
  end if;

  if rule ? 'any_of' or rule ? 'all_of' then
    list := coalesce(rule -> 'any_of', rule -> 'all_of');
    if (select count(*) from jsonb_object_keys(rule)) <> 1
      or jsonb_typeof(list) <> 'array' or jsonb_array_length(list) = 0 then
      return false;
    end if;
    for sub in select value from jsonb_array_elements(list) loop
      if rule ? 'any_of' and private.meets_session_rule(sub, person) then
        return true;
      end if;
      if rule ? 'all_of' and not private.meets_session_rule(sub, person) then
        return false;
      end if;
    end loop;
    return rule ? 'all_of';
  end if;

  if rule ? 'passed' then
    list := rule -> 'passed';
    if exists (select 1 from jsonb_object_keys(rule) k where k not in ('passed', 'role', 'tree'))
      or jsonb_typeof(list) <> 'array' or jsonb_array_length(list) = 0
      or exists (select 1 from jsonb_array_elements(list) e where jsonb_typeof(e) <> 'string')
      or (rule ? 'role' and jsonb_typeof(rule -> 'role') <> 'string')
      or (rule ? 'tree' and (not rule ? 'role' or jsonb_typeof(rule -> 'tree') <> 'string')) then
      return false;
    end if;
    if exists (
      select 1 from jsonb_array_elements_text(list) item where not private.ever_done(person, item)
    ) then
      return false;
    end if;
    return not rule ? 'role'
      or (not rule ? 'tree' and rule ->> 'role' = any (private.member_roles(person)))
      or private.can_verify(rule - 'passed', person);
  end if;

  return private.can_verify(rule, person);
end
$$;

-- Whether person may request sessions: an active mentor, or anyone holding a
-- lead position (captain, subteam lead, safety captain).
create function private.may_request_sessions(person uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select private.is_mentor(person) or exists (
    select 1 from public.role_holders h
    join public.roles r on r.id = h.role_id
    join public.people p on p.id = h.person_id
    where h.person_id = person and r.category = 'lead' and p.status = 'active'
  )
$$;

-- Whether person qualifies for place on s.
create function private.qualifies(s public.sessions, place text, person uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from public.people p where p.id = person and p.status = 'active')
    and case place
      when 'leader' then
        case when s.leader_rule is null then
          private.is_mentor(person) or exists (
            select 1 from public.memberships m where m.person_id = person and m.kind = 'student'
          )
        else private.meets_session_rule(s.leader_rule, person) end
      when 'subject_mentor' then
        private.is_mentor(person) and private.meets_session_rule(s.subject_mentor_rule, person)
      when 'second_mentor' then private.is_mentor(person)
      when 'joined' then private.is_mentor(person)
      else false
    end
$$;

-- Whether at least one of the asked or confirmed mentors holds the keys.
create function private.has_key_holder(session uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from public.session_people sp
    where sp.session_id = session and sp.place in ('subject_mentor', 'second_mentor')
      and sp.answer <> 'no' and private.is_ccsd_volunteer(sp.person_id)
  )
$$;

-- requested, confirmed, needs_leader, needs_mentor, needs_key_holder,
-- expired (ended without every place confirmed) or cancelled.
create function private.session_state(s public.sessions)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  yes_places text[];
  keys boolean;
begin
  if s.cancelled_at is not null then
    return 'cancelled';
  end if;
  select coalesce(array_agg(sp.place), '{}') into yes_places
  from public.session_people sp
  where sp.session_id = s.id and sp.answer = 'yes' and sp.place <> 'joined';
  keys := not s.at_school or exists (
    select 1 from public.session_people sp
    where sp.session_id = s.id and sp.place in ('subject_mentor', 'second_mentor')
      and sp.answer = 'yes' and private.is_ccsd_volunteer(sp.person_id)
  );
  if yes_places @> array['leader', 'subject_mentor', 'second_mentor'] and keys then
    return 'confirmed';
  end if;
  if s.ends_at < now() then
    return 'expired';
  end if;
  if s.confirmed_at is null then
    return 'requested';
  end if;
  if not 'leader' = any (yes_places) then
    return 'needs_leader';
  end if;
  if not yes_places @> array['subject_mentor', 'second_mentor'] then
    return 'needs_mentor';
  end if;
  return 'needs_key_holder';
end
$$;

-- Records the first time every place said yes.
create function private.note_confirmed(session uuid)
returns void
language sql
set search_path = ''
as $$
  update public.sessions s set confirmed_at = now()
  where s.id = session and s.confirmed_at is null and private.session_state(s) = 'confirmed'
$$;

-- Whether person may edit, cancel and ask people for session s: whoever
-- requested it, and the lead mentor.
create function private.manages_session(s public.sessions, person uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select s.requested_by = person or private.can_verify('{"role": "lead-mentor"}', person)
$$;

-- Whether the signed-in person can see a session: the requester, the lead
-- mentor and everyone asked see it from the start; every active member once
-- it has been confirmed.
create function private.can_see_session(session uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.sessions s
    where s.id = session and (
      private.manages_session(s, private.current_person_id())
      or exists (
        select 1 from public.session_people sp
        where sp.session_id = s.id and sp.person_id = private.current_person_id()
      )
      or (s.confirmed_at is not null and exists (
        select 1 from public.people p where p.id = private.current_person_id() and p.status = 'active'
      ))
    )
  )
$$;

-- Whether the signed-in person runs session (requested it, or said yes to a
-- place in it, joined mentors included), or is the lead mentor.
create function private.runs_session(session uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.sessions s
    where s.id = session and (
      private.manages_session(s, private.current_person_id())
      or exists (
        select 1 from public.session_people sp
        where sp.session_id = s.id and sp.person_id = private.current_person_id() and sp.answer = 'yes'
      )
    )
  )
$$;

revoke execute on all functions in schema private from public, anon;
grant execute on function private.can_see_session(uuid), private.runs_session(uuid) to authenticated;
revoke execute on function private.is_mentor(uuid), private.is_ccsd_volunteer(uuid),
  private.meets_session_rule(jsonb, uuid), private.may_request_sessions(uuid),
  private.qualifies(public.sessions, text, uuid), private.has_key_holder(uuid),
  private.session_state(public.sessions), private.note_confirmed(uuid),
  private.manages_session(public.sessions, uuid) from authenticated;

-- Access: read through policies, write only through the functions below.

alter table public.catalog_sessions enable row level security;
alter table public.sessions enable row level security;
alter table public.session_people enable row level security;
alter table public.session_rsvps enable row level security;
alter table public.session_attendance enable row level security;
alter table public.checkins enable row level security;

create policy "signed-in users see the catalog's sessions" on public.catalog_sessions
  for select to authenticated
  using (true);
create policy "see sessions you may see" on public.sessions
  for select to authenticated
  using (private.can_see_session(id));
create policy "see who is on sessions you may see" on public.session_people
  for select to authenticated
  using (private.can_see_session(session_id));
create policy "see your own RSVPs, or all of a session you run" on public.session_rsvps
  for select to authenticated
  using (person_id = (select private.current_person_id()) or private.runs_session(session_id)
    or (select private.is_active_mentor()));
create policy "see your own attendance, or all of a session you run" on public.session_attendance
  for select to authenticated
  using (person_id = (select private.current_person_id()) or private.runs_session(session_id)
    or (select private.is_active_mentor()));
create policy "see check-ins of people you can see" on public.checkins
  for select to authenticated
  using (private.can_see_person(person_id));

revoke all on public.catalog_sessions, public.sessions, public.session_people,
  public.session_rsvps, public.session_attendance, public.checkins from anon, authenticated;
grant select on public.catalog_sessions, public.sessions, public.session_people,
  public.session_rsvps, public.session_attendance, public.checkins to authenticated;

-- Requests a session and asks the people named for each place; a place the
-- requester fills is already a yes. Returns the session's id.
--   kind 'skill': catalog_session_id; title, purpose and subteam come from
--                 the catalog.
--   kind 'work':  title, purpose, subteam (a tree with subteam mentors) and
--                 maybe a board card.
create function public.request_session(
  kind text,
  starts_at timestamptz,
  ends_at timestamptz,
  place text,
  at_school boolean,
  leader uuid,
  subject_mentor uuid,
  second_mentor uuid,
  catalog_session_id text default null,
  title text default '',
  purpose text default '',
  subteam text default '',
  note text default '',
  capacity integer default null,
  board_card_url text default ''
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  cat public.catalog_sessions;
  s public.sessions;
  slot record;
begin
  if me is null or not private.may_request_sessions(me) then
    raise exception 'session refused (requester): only mentors and leads can request sessions';
  end if;
  if request_session.starts_at is null or request_session.ends_at is null
    or request_session.starts_at <= now() then
    raise exception 'session refused (time): a session starts in the future';
  end if;
  if request_session.ends_at <= request_session.starts_at
    or request_session.ends_at > request_session.starts_at + interval '12 hours' then
    raise exception 'session refused (time): a session ends after it starts, within 12 hours';
  end if;
  if length(trim(coalesce(request_session.place, ''))) not between 1 and 120
    or length(trim(coalesce(request_session.note, ''))) > 500
    or length(trim(coalesce(request_session.purpose, ''))) > 500 then
    raise exception 'session refused (input): say where, in at most 120 characters, and keep the note and purpose under 500';
  end if;
  if request_session.at_school is null then
    raise exception 'session refused (input): say whether it is at the school';
  end if;
  if request_session.capacity is not null and request_session.capacity not between 1 and 200 then
    raise exception 'session refused (input): a limit is between 1 and 200 people';
  end if;
  if request_session.subject_mentor = request_session.second_mentor then
    raise exception 'session refused (place): the subject mentor and the second mentor are two different people';
  end if;

  s.id := gen_random_uuid();
  s.kind := request_session.kind;
  s.starts_at := request_session.starts_at;
  s.ends_at := request_session.ends_at;
  s.place := trim(request_session.place);
  s.at_school := request_session.at_school;
  s.note := trim(coalesce(request_session.note, ''));
  s.capacity := request_session.capacity;
  s.requested_by := me;
  s.requested_at := now();
  s.changed_at := now();

  if s.kind = 'skill' then
    select * into cat from public.catalog_sessions c where c.id = request_session.catalog_session_id;
    if not found then
      raise exception 'session refused (unknown-session): % is not in the skill tree', request_session.catalog_session_id;
    end if;
    if cat.subject_mentor is null then
      raise exception 'session refused (catalog): % has no subject mentor rule', cat.name;
    end if;
    s.catalog_session_id := cat.id;
    s.title := cat.name;
    s.purpose := cat.summary;
    s.subteam := cat.tree_id;
    s.leader_rule := coalesce(cat.run_by, '{"role": "mentor"}');
    s.subject_mentor_rule := cat.subject_mentor;
    s.signs_off := cat.signs_off;
    s.board_card_url := '';
  elsif s.kind = 'work' then
    s.title := trim(coalesce(request_session.title, ''));
    s.purpose := trim(coalesce(request_session.purpose, ''));
    s.subteam := trim(coalesce(request_session.subteam, ''));
    s.board_card_url := trim(coalesce(request_session.board_card_url, ''));
    s.signs_off := '[]';
    if length(s.title) not between 1 and 120 then
      raise exception 'session refused (input): a work session needs a title of at most 120 characters';
    end if;
    if not exists (
      select 1 from public.roles r where r.role = 'subteam-mentor' and r.tree = s.subteam and s.subteam <> ''
    ) then
      raise exception 'session refused (subteam): pick a subteam that has subteam mentors';
    end if;
    if s.board_card_url <> '' and s.board_card_url !~ '^https://github\.com/\S+$' then
      raise exception 'session refused (input): the board card link must start with https://github.com/';
    end if;
    s.leader_rule := null;
    s.subject_mentor_rule := jsonb_build_object('role', 'subteam-mentor', 'tree', s.subteam);
  else
    raise exception 'session refused (kind): a session is a skill or a work session';
  end if;

  for slot in
    select * from (values ('leader', request_session.leader),
      ('subject_mentor', request_session.subject_mentor),
      ('second_mentor', request_session.second_mentor)) v (place, person)
  loop
    if slot.person is null or not private.qualifies(s, slot.place, slot.person) then
      raise exception 'session refused (place): % can''t be the %',
        coalesce((select p.display_name from public.people p where p.id = slot.person), 'nobody'),
        replace(slot.place, '_', ' ');
    end if;
  end loop;
  if s.at_school and not (
    private.is_ccsd_volunteer(request_session.subject_mentor)
    or private.is_ccsd_volunteer(request_session.second_mentor)
  ) then
    raise exception 'session refused (key-holder): at the school, one of the two mentors must be a CCSD volunteer to unlock and hold the keys';
  end if;

  insert into public.sessions select s.*;
  insert into public.session_people (session_id, person_id, place, answer, answered_at)
  select s.id, v.person, v.place, case when v.person = me then 'yes' else 'asked' end,
    case when v.person = me then now() end
  from (values ('leader', request_session.leader),
    ('subject_mentor', request_session.subject_mentor),
    ('second_mentor', request_session.second_mentor)) v (place, person);
  perform private.note_confirmed(s.id);
  return s.id;
end
$$;

-- Says yes or no to a place the signed-in person was asked for, or drops out
-- after a yes (place 'joined' leaves as a joined mentor).
create function public.answer_session(session_id uuid, place text, answer text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  if answer_session.answer not in ('yes', 'no') then
    raise exception 'session refused (answer): the answer is yes or no';
  end if;
  select * into s from public.sessions x where x.id = answer_session.session_id for update;
  if not found or me is null or not exists (
    select 1 from public.session_people sp
    where sp.session_id = s.id and sp.person_id = me and sp.place = answer_session.place
      and sp.answer in ('asked', 'yes')
  ) then
    raise exception 'session refused (not-asked): you weren''t asked for that place';
  end if;
  if s.cancelled_at is not null or s.ends_at < now() then
    raise exception 'session refused (closed): the session is cancelled or over';
  end if;
  if answer_session.answer = 'yes' and not private.qualifies(s, answer_session.place, me) then
    raise exception 'session refused (place): you no longer qualify for that place';
  end if;
  update public.session_people sp
  set answer = answer_session.answer, answered_at = now()
  where sp.session_id = s.id and sp.person_id = me and sp.place = answer_session.place;
  perform private.note_confirmed(s.id);
  select * into s from public.sessions x where x.id = s.id;
  return private.session_state(s);
end
$$;

-- Asks person to fill place, in place of whoever declined or hasn't answered
-- yet. Someone who said yes drops out first. Only the session's manager.
create function public.ask_session_person(session_id uuid, place text, person uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = ask_session_person.session_id for update;
  if not found or me is null or not private.manages_session(s, me) then
    raise exception 'session refused (not-allowed): only whoever requested the session, or the lead mentor, can ask people';
  end if;
  if s.cancelled_at is not null or s.ends_at < now() then
    raise exception 'session refused (closed): the session is cancelled or over';
  end if;
  if ask_session_person.place not in ('leader', 'subject_mentor', 'second_mentor') then
    raise exception 'session refused (place): the places are leader, subject mentor and second mentor';
  end if;
  if exists (
    select 1 from public.session_people sp
    where sp.session_id = s.id and sp.place = ask_session_person.place and sp.answer = 'yes'
  ) then
    raise exception 'session refused (filled): someone already said yes to that place; they drop out first';
  end if;
  if not private.qualifies(s, ask_session_person.place, ask_session_person.person) then
    raise exception 'session refused (place): % can''t be the %',
      coalesce((select p.display_name from public.people p where p.id = ask_session_person.person), 'nobody'),
      replace(ask_session_person.place, '_', ' ');
  end if;
  if ask_session_person.place in ('subject_mentor', 'second_mentor') and exists (
    select 1 from public.session_people sp
    where sp.session_id = s.id and sp.person_id = ask_session_person.person and sp.answer <> 'no'
      and sp.place in ('subject_mentor', 'second_mentor') and sp.place <> ask_session_person.place
  ) then
    raise exception 'session refused (place): the subject mentor and the second mentor are two different people';
  end if;

  delete from public.session_people sp
  where sp.session_id = s.id and sp.place = ask_session_person.place and sp.answer = 'asked';
  insert into public.session_people (session_id, person_id, place, answer, answered_at)
  values (s.id, ask_session_person.person, ask_session_person.place,
    case when ask_session_person.person = me then 'yes' else 'asked' end,
    case when ask_session_person.person = me then now() end)
  on conflict (session_id, place, person_id) do update
  set answer = excluded.answer, asked_at = now(), answered_at = excluded.answered_at;

  if s.at_school and (
    select count(*) from public.session_people sp
    where sp.session_id = s.id and sp.place in ('subject_mentor', 'second_mentor') and sp.answer <> 'no'
  ) = 2 and not private.has_key_holder(s.id) then
    raise exception 'session refused (key-holder): at the school, one of the two mentors must be a CCSD volunteer to unlock and hold the keys';
  end if;

  perform private.note_confirmed(s.id);
  select * into s from public.sessions x where x.id = s.id;
  return private.session_state(s);
end
$$;

-- A mentor joins a session they can see, beyond its two mentors.
create function public.join_session(session_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = join_session.session_id;
  if not found or me is null or not private.can_see_session(s.id) or not private.is_mentor(me) then
    raise exception 'session refused (not-allowed): only mentors can join a session';
  end if;
  if s.cancelled_at is not null or s.ends_at < now() then
    raise exception 'session refused (closed): the session is cancelled or over';
  end if;
  insert into public.session_people (session_id, person_id, place, answer, answered_at)
  values (s.id, me, 'joined', 'yes', now())
  on conflict (session_id, place, person_id) do update set answer = 'yes', answered_at = now();
end
$$;

-- "I'll be there" (yes) or "Can't make it" (no), on a confirmed session that
-- hasn't started.
create function public.rsvp_session(session_id uuid, answer text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  if rsvp_session.answer not in ('yes', 'no') then
    raise exception 'session refused (answer): the answer is yes or no';
  end if;
  select * into s from public.sessions x where x.id = rsvp_session.session_id;
  if not found or me is null or s.confirmed_at is null
    or not exists (select 1 from public.people p where p.id = me and p.status = 'active') then
    raise exception 'session refused (not-open): that session isn''t open for RSVPs';
  end if;
  if s.cancelled_at is not null or s.starts_at < now() then
    raise exception 'session refused (closed): the session is cancelled or has started';
  end if;
  insert into public.session_rsvps (session_id, person_id, answer, answered_at)
  values (s.id, me, rsvp_session.answer, now())
  on conflict (session_id, person_id) do update set answer = excluded.answer, answered_at = now();
end
$$;

-- Marks people as required (or not) at a session. Only its manager.
create function public.set_session_required(session_id uuid, people uuid[], required boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = set_session_required.session_id;
  if not found or me is null or not private.manages_session(s, me) then
    raise exception 'session refused (not-allowed): only whoever requested the session, or the lead mentor, can mark people required';
  end if;
  if cardinality(coalesce(set_session_required.people, '{}')) not between 1 and 200
    or exists (
      select 1 from unnest(set_session_required.people) x
      where not exists (select 1 from public.people p where p.id = x and p.status = 'active')
    ) then
    raise exception 'session refused (people): choose between 1 and 200 active team members';
  end if;
  insert into public.session_rsvps (session_id, person_id, required)
  select s.id, x, coalesce(set_session_required.required, false)
  from (select distinct x from unnest(set_session_required.people) x) d
  on conflict (session_id, person_id) do update set required = excluded.required;
end
$$;

-- Changes a session's time, place, note or limit. A new time asks everyone
-- on the session again, except the one changing it. Only its manager.
create function public.change_session(
  session_id uuid,
  starts_at timestamptz,
  ends_at timestamptz,
  place text,
  note text default '',
  capacity integer default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = change_session.session_id for update;
  if not found or me is null or not private.manages_session(s, me) then
    raise exception 'session refused (not-allowed): only whoever requested the session, or the lead mentor, can change it';
  end if;
  if s.cancelled_at is not null or s.ends_at < now() then
    raise exception 'session refused (closed): the session is cancelled or over';
  end if;
  if change_session.starts_at is null or change_session.starts_at <= now()
    or change_session.ends_at <= change_session.starts_at
    or change_session.ends_at > change_session.starts_at + interval '12 hours' then
    raise exception 'session refused (time): a session starts in the future and ends after it starts, within 12 hours';
  end if;
  if length(trim(coalesce(change_session.place, ''))) not between 1 and 120
    or length(trim(coalesce(change_session.note, ''))) > 500
    or (change_session.capacity is not null and change_session.capacity not between 1 and 200) then
    raise exception 'session refused (input): say where in at most 120 characters, a note under 500, and a limit between 1 and 200';
  end if;

  if change_session.starts_at <> s.starts_at or change_session.ends_at <> s.ends_at then
    update public.session_people sp set answer = 'asked', answered_at = null, asked_at = now()
    where sp.session_id = s.id and sp.answer = 'yes' and sp.person_id <> me and sp.place <> 'joined';
  end if;
  update public.sessions x
  set starts_at = change_session.starts_at, ends_at = change_session.ends_at,
    place = trim(change_session.place), note = trim(coalesce(change_session.note, '')),
    capacity = change_session.capacity, changed_at = now()
  where x.id = s.id
  returning * into s;
  return private.session_state(s);
end
$$;

-- Cancels a session. Only its manager.
create function public.cancel_session(session_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = cancel_session.session_id for update;
  if not found or me is null or not private.manages_session(s, me) then
    raise exception 'session refused (not-allowed): only whoever requested the session, or the lead mentor, can cancel it';
  end if;
  update public.sessions x set cancelled_at = now(), changed_at = now()
  where x.id = s.id and x.cancelled_at is null;
end
$$;

-- Sets who came: the whole list, replacing any earlier one. Whoever runs the
-- session, from half an hour before it starts until a day after it ends,
-- once every place has said yes.
create function public.confirm_attendance(session_id uuid, people uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  s public.sessions;
begin
  select * into s from public.sessions x where x.id = confirm_attendance.session_id for update;
  if not found or me is null or not private.runs_session(s.id) then
    raise exception 'session refused (not-allowed): only the people running a session confirm who came';
  end if;
  if private.session_state(s) <> 'confirmed' then
    raise exception 'session refused (not-confirmed): a session runs only once its leader and both mentors have said yes';
  end if;
  if now() < s.starts_at - interval '30 minutes' or now() > s.ends_at + interval '1 day' then
    raise exception 'session refused (time): attendance is confirmed on the day of the session';
  end if;
  if cardinality(coalesce(confirm_attendance.people, '{}')) > 200 or exists (
    select 1 from unnest(coalesce(confirm_attendance.people, '{}')) x
    where not exists (select 1 from public.people p where p.id = x and p.status = 'active')
  ) then
    raise exception 'session refused (people): choose at most 200 active team members';
  end if;
  delete from public.session_attendance a
  where a.session_id = s.id and not a.person_id = any (coalesce(confirm_attendance.people, '{}'));
  insert into public.session_attendance (session_id, person_id, confirmed_by)
  select distinct s.id, x, me from unnest(coalesce(confirm_attendance.people, '{}')) x
  on conflict (session_id, person_id) do update set confirmed_by = excluded.confirmed_by, confirmed_at = now();
  return (select count(*) from public.session_attendance a where a.session_id = s.id);
end
$$;

-- Signs off attendees for one of a skill session's skills through
-- record_signoffs (every sign-off rule applies), recording the session.
create function public.record_session_signoffs(
  session_id uuid,
  item_id text,
  people uuid[],
  result text,
  part text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  s public.sessions;
  outcome jsonb;
begin
  select * into s from public.sessions x where x.id = record_session_signoffs.session_id;
  if not found or not private.can_see_session(s.id) then
    raise exception 'signoff refused (session): no such session';
  end if;
  if s.kind <> 'skill' or not exists (
    select 1 from jsonb_array_elements(s.signs_off) e
    where e ->> 'item' = record_session_signoffs.item_id
      and coalesce(e ->> 'part', '') = coalesce(record_session_signoffs.part, '')
  ) then
    raise exception 'signoff refused (session): % isn''t signed off at %', record_session_signoffs.item_id, s.title;
  end if;
  if private.session_state(s) <> 'confirmed'
    or now() < s.starts_at - interval '30 minutes' or now() > s.ends_at + interval '1 day' then
    raise exception 'signoff refused (session): sign-offs at a session happen on its day, once its leader and both mentors have said yes';
  end if;
  if exists (
    select 1 from unnest(coalesce(record_session_signoffs.people, '{}')) x
    where not exists (
      select 1 from public.session_attendance a where a.session_id = s.id and a.person_id = x
    )
  ) then
    raise exception 'signoff refused (session): confirm who came before signing them off';
  end if;

  outcome := public.record_signoffs(record_session_signoffs.item_id, record_session_signoffs.people,
    record_session_signoffs.result, coalesce(record_session_signoffs.part, ''));
  update public.skill_signoffs x set session_id = s.id
  where x.id in (select (jsonb_array_elements_text(outcome -> 'ids'))::uuid);
  return outcome;
end
$$;

-- What a session is waiting for, for anyone who can see it (null otherwise):
-- see private.session_state.
create function public.session_state(session_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select private.session_state(s) from public.sessions s
  where s.id = session_id and private.can_see_session(s.id)
$$;

revoke execute on function public.request_session(text, timestamptz, timestamptz, text, boolean, uuid, uuid,
    uuid, text, text, text, text, text, integer, text),
  public.answer_session(uuid, text, text),
  public.ask_session_person(uuid, text, uuid),
  public.join_session(uuid),
  public.rsvp_session(uuid, text),
  public.set_session_required(uuid, uuid[], boolean),
  public.change_session(uuid, timestamptz, timestamptz, text, text, integer),
  public.cancel_session(uuid),
  public.confirm_attendance(uuid, uuid[]),
  public.record_session_signoffs(uuid, text, uuid[], text, text),
  public.session_state(uuid)
  from public, anon;
grant execute on function public.request_session(text, timestamptz, timestamptz, text, boolean, uuid, uuid,
    uuid, text, text, text, text, text, integer, text),
  public.answer_session(uuid, text, text),
  public.ask_session_person(uuid, text, uuid),
  public.join_session(uuid),
  public.rsvp_session(uuid, text),
  public.set_session_required(uuid, uuid[], boolean),
  public.change_session(uuid, timestamptz, timestamptz, text, text, integer),
  public.cancel_session(uuid),
  public.confirm_attendance(uuid, uuid[]),
  public.record_session_signoffs(uuid, text, uuid[], text, text),
  public.session_state(uuid)
  to authenticated;
