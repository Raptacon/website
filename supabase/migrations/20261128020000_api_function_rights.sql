-- Functions the API can reach run with the caller's rights; anything that
-- needs elevated rights lives in the private schema, which the API doesn't
-- expose (Supabase's security advisor checks for this).

-- The account-linking work moves to private.link_account(). The members page
-- still calls public.link_my_account(), now a wrapper with the caller's rights.
create function private.link_account()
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

  -- GitHub: the username in auth.identities, which comes from GitHub. Never
  -- user_metadata, which the user can edit through the API.
  select k.person_id into found
  from auth.identities i
  join public.sign_in_keys k
    on k.kind = 'github' and k.value = lower(i.identity_data ->> 'user_name')
  where i.user_id = uid and i.provider = 'github';

  -- Email: the account's email once it's confirmed.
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

revoke execute on function private.link_account() from public, anon;
grant execute on function private.link_account() to authenticated;

create or replace function public.link_my_account()
returns uuid
language sql
security invoker
set search_path = ''
as $$
  select private.link_account()
$$;

-- The hosted project's automatic-RLS event trigger function. Only the event
-- trigger runs it; the API roles have no reason to.
do $$
begin
  if to_regprocedure('public.rls_auto_enable()') is not null then
    revoke execute on function public.rls_auto_enable() from public, anon, authenticated;
  end if;
end
$$;
