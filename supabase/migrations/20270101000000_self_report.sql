-- Self-reported items (onboarding ADR 0008 decision 11): items the skill tree
-- marks verify.method = self are ones only the person can know (joining
-- Discord, reading the FIRST Safety Manual, CCSD training, CPR). People record
-- their own, and undo them if they were wrong; nobody records or undoes one
-- for someone else. Recorded in skill_signoffs with the person as signer, so
-- the copy to the roster and the history work as for sign-offs.

-- Records (done = true) or undoes (done = false) one of the signed-in
-- person's own self-reported items. Refuses an item that isn't self-reported
-- or isn't for them. Recording what's already the case changes nothing.
-- Returns { recorded: 0 | 1, status: 'complete' | 'todo' }.
create function public.record_self_report(item_id text, done boolean, note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := private.current_person_id();
  my_name text;
  item public.skill_items;
  catalog private.skill_catalog;
  the_note text := trim(coalesce(record_self_report.note, ''));
  latest text;
  now_done boolean;
begin
  if me is null then
    raise exception 'signoff refused (signer): sign in with an account linked to the roster';
  end if;
  select p.display_name into my_name from public.people p where p.id = me and p.status = 'active';
  if my_name is null then
    raise exception 'signoff refused (signer): only active team members can report skills';
  end if;
  if record_self_report.done is null then
    raise exception 'signoff refused (result): say whether it''s done';
  end if;
  if length(the_note) > 500 then
    raise exception 'signoff refused (input): the note is too long';
  end if;

  select * into item from public.skill_items i where i.id = record_self_report.item_id;
  if not found then
    raise exception 'signoff refused (unknown-item): % is not in the skill tree', record_self_report.item_id;
  end if;
  if item.verify_method <> 'self' then
    raise exception 'signoff refused (not-self): % isn''t one you report yourself', item.name;
  end if;
  if not private.member_roles(me) && item.roles then
    raise exception 'signoff refused (not-for-role): % isn''t for you', item.name;
  end if;
  select * into catalog from private.skill_catalog;
  if not found then
    raise exception 'signoff refused (catalog): the skill catalog has not been synced yet';
  end if;

  -- Where it stands now: their latest report not yet in the roster, else the
  -- roster's status.
  select s.action into latest from public.skill_signoffs s
  where s.person_id = me and s.verifier_id = me and s.item_id = item.id and s.copied_at is null
  order by s.recorded_at desc limit 1;
  now_done := coalesce(latest = 'complete', exists (
    select 1 from public.skill_status st
    where st.person_id = me and st.item_id = item.id and st.status = 'complete'
  ));
  if now_done = record_self_report.done then
    return jsonb_build_object('recorded', 0, 'status', case when now_done then 'complete' else 'todo' end);
  end if;

  insert into public.skill_signoffs (season, catalog_version, person_id, item_id, item_name, action,
    note, verifier_id, verifier_name)
  values (catalog.season, catalog.version, me, item.id, item.name,
    case when record_self_report.done then 'complete' else 'revoke' end,
    the_note, me, my_name);
  return jsonb_build_object('recorded', 1,
    'status', case when record_self_report.done then 'complete' else 'todo' end);
end
$$;

revoke execute on function public.record_self_report(text, boolean, text) from public, anon;
grant execute on function public.record_self_report(text, boolean, text) to authenticated;
