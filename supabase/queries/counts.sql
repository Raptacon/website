-- Row counts for checking a sync, with no names, keys or emails. Read-only.
select
  (select count(*) from public.people where status = 'active') as people_active,
  (select count(*) from public.people where status = 'inactive') as people_inactive,
  (select count(*) from public.memberships where kind = 'student') as students,
  (select count(*) from public.memberships where kind = 'parent') as parent_links,
  (select count(*) from public.memberships where kind = 'mentor') as mentors,
  (select count(*) from public.memberships where kind = 'volunteer') as volunteers,
  (select count(*) from public.roles) as roles,
  (select count(*) from public.role_holders) as role_holders,
  (select count(*) from public.sign_in_keys) as sign_in_keys,
  (select count(*) from public.account_links) as account_links,
  (select count(*) from public.link_refusals) as link_refusals,
  (select count(*) from public.skill_items) as skill_items,
  (select count(*) from public.skill_status where status = 'complete') as skills_complete,
  (select count(*) from public.skill_status where status = 'in_progress') as skills_in_progress,
  (select count(*) from public.person_hours) as people_with_hours,
  (select max(synced_at) from public.people) as last_synced_at;
