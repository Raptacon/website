-- Row counts for checking a sync, with no names, keys or emails. Read-only.
select
  (select count(*) from public.people where status = 'active') as people_active,
  (select count(*) from public.people where status = 'inactive') as people_inactive,
  (select count(*) from public.memberships where kind = 'student') as students,
  (select count(*) from public.memberships where kind = 'parent') as parent_links,
  (select count(*) from public.memberships where kind = 'mentor') as mentors,
  (select count(*) from public.memberships where kind = 'volunteer') as volunteers,
  (select count(*) from public.people where mentor_ypp_pending) as mentors_ypp_pending,
  (select count(*) from public.people where parent_unlinked) as parents_unlinked,
  (select count(*) from public.role_holders h join public.roles r on r.id = h.role_id
    where r.role = 'ccsd-volunteer') as ccsd_volunteers,
  (select count(*) from public.role_holders h join public.roles r on r.id = h.role_id
    where r.role = 'ccsd-applicant') as ccsd_applicants,
  (select count(*) from public.skill_signoffs) as skill_signoffs,
  (select count(*) from public.roles) as roles,
  (select count(*) from public.role_holders) as role_holders,
  (select count(*) from public.sign_in_keys) as sign_in_keys,
  (select count(*) from public.account_links) as account_links,
  (select count(*) from public.link_refusals) as link_refusals,
  (select count(*) from public.skill_items) as skill_items,
  (select count(*) from public.skill_items where verify_by is not null) as skill_items_with_rules,
  (select count(*) from public.skill_parts) as skill_parts,
  (select season || ' ' || left(version, 7) from private.skill_catalog) as skill_catalog,
  (select count(*) from public.roles where tree <> '') as roles_with_subteam,
  (select count(*) from public.skill_status where status = 'complete') as skills_complete,
  (select count(*) from public.skill_status where status = 'in_progress') as skills_in_progress,
  (select count(*) from public.person_hours) as people_with_hours,
  (select max(synced_at) from public.people) as last_synced_at;
