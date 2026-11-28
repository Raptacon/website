-- People, what they are on the team, and who can see whom.
--
-- One row per human in people. What someone is on the team (student, parent of
-- a given student, mentor, volunteer) is a membership; one person can hold
-- several. Standing jobs (board offices, leads, committees) are roles.
--
-- The onboarding system's sync is the only writer: it uses the service-role
-- key, which bypasses row-level security. Signed-in users only read, and only
-- what the policies below allow:
--   - everyone sees themselves;
--   - a parent sees the students they're the parent of;
--   - an active mentor sees everyone.
-- Signed-out visitors (anon) see nothing.

-- Helpers live in a schema the API doesn't expose.
create schema private;
grant usage on schema private to authenticated;

create type public.membership_kind as enum ('student', 'parent', 'mentor', 'volunteer');

create table public.people (
  id uuid primary key default gen_random_uuid(),
  -- The roster's stable key for this person, set by the sync.
  roster_key text not null unique,
  display_name text not null,
  status text not null default 'active' check (status in ('active', 'inactive')),
  synced_at timestamptz not null default now()
);
comment on table public.people is
  'One row per human. No emails, phone numbers or Student IDs: sign-in matching uses sign_in_keys.';

create table public.memberships (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.people (id) on delete cascade,
  kind public.membership_kind not null,
  -- For a parent membership: the student they're the parent of.
  student_id uuid references public.people (id) on delete cascade,
  check ((kind = 'parent') = (student_id is not null)),
  unique nulls not distinct (person_id, kind, student_id)
);
create index memberships_person_id on public.memberships (person_id);
create index memberships_student_id on public.memberships (student_id);

create table public.roles (
  id text primary key,
  name text not null,
  category text not null check (category in ('board', 'lead', 'committee', 'subteam-mentor'))
);

create table public.role_holders (
  person_id uuid not null references public.people (id) on delete cascade,
  role_id text not null references public.roles (id) on delete cascade,
  primary key (person_id, role_id)
);

-- Roster values used to recognise someone the first time they sign in. Never
-- readable through the API (RLS on, no policies). A value shared by two
-- people (a family email) is ambiguous; the sync leaves it out.
create table public.sign_in_keys (
  kind text not null check (kind in ('email', 'github')),
  value text not null check (value = lower(value)),
  person_id uuid not null references public.people (id) on delete cascade,
  primary key (kind, value)
);
create index sign_in_keys_person_id on public.sign_in_keys (person_id);

-- A Supabase sign-in account linked to its person. Created by
-- link_my_account(); one account maps to one person.
create table public.account_links (
  auth_user_id uuid primary key references auth.users (id) on delete cascade,
  person_id uuid not null references public.people (id) on delete cascade,
  linked_at timestamptz not null default now()
);
create index account_links_person_id on public.account_links (person_id);

-- Access helpers. security definer so the policies can read memberships
-- without recursing into memberships' own policy.

create function private.current_person_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select person_id from public.account_links where auth_user_id = auth.uid()
$$;

create function private.is_active_mentor()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships m
    join public.people p on p.id = m.person_id
    where m.person_id = private.current_person_id()
      and m.kind = 'mentor'
      and p.status = 'active'
  )
$$;

create function private.can_see_person(target uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select target = private.current_person_id()
    or private.is_active_mentor()
    or exists (
      select 1
      from public.memberships m
      where m.person_id = private.current_person_id()
        and m.kind = 'parent'
        and m.student_id = target
    )
$$;

revoke execute on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated;

alter table public.people enable row level security;
alter table public.memberships enable row level security;
alter table public.roles enable row level security;
alter table public.role_holders enable row level security;
alter table public.sign_in_keys enable row level security;
alter table public.account_links enable row level security;

create policy "see people you're allowed to see" on public.people
  for select to authenticated
  using (private.can_see_person(id));

create policy "see memberships of people you can see" on public.memberships
  for select to authenticated
  using (private.can_see_person(person_id));

create policy "signed-in users see the role list" on public.roles
  for select to authenticated
  using (true);

create policy "see roles of people you can see" on public.role_holders
  for select to authenticated
  using (private.can_see_person(person_id));

create policy "see your own account link" on public.account_links
  for select to authenticated
  using (auth_user_id = (select auth.uid()));

-- Links the signed-in account to its roster person, the first time they sign
-- in. Returns the person's id, or null when nothing on the roster matches.
--
-- Matches only on values the sign-in provider vouches for:
--   - GitHub: the username in auth.identities, which comes from GitHub. Never
--     user_metadata, which the user can edit through the API.
--   - Email: the account's email once it's confirmed (an emailed sign-in link
--     confirms it).
create function public.link_my_account()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  found uuid;
begin
  if uid is null then
    raise exception 'not signed in';
  end if;

  select person_id into found from public.account_links where auth_user_id = uid;
  if found is not null then
    return found;
  end if;

  select k.person_id into found
  from auth.identities i
  join public.sign_in_keys k
    on k.kind = 'github' and k.value = lower(i.identity_data ->> 'user_name')
  where i.user_id = uid and i.provider = 'github';

  if found is null then
    select k.person_id into found
    from auth.users u
    join public.sign_in_keys k
      on k.kind = 'email' and k.value = lower(u.email)
    where u.id = uid and u.email_confirmed_at is not null;
  end if;

  if found is not null then
    insert into public.account_links (auth_user_id, person_id) values (uid, found);
  end if;
  return found;
end
$$;

revoke execute on function public.link_my_account() from public, anon;
grant execute on function public.link_my_account() to authenticated;

-- Signed-out visitors get nothing, even if a policy is added by mistake.
revoke all on public.people, public.memberships, public.roles, public.role_holders,
  public.sign_in_keys, public.account_links from anon;
-- Signed-in users only read; the sync writes with the service role.
revoke insert, update, delete, truncate on public.people, public.memberships, public.roles,
  public.role_holders, public.sign_in_keys, public.account_links from authenticated;
revoke all on public.sign_in_keys from authenticated;
