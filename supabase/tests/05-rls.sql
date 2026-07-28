-- pgTAP: RLS posture — every table protected, audit log immutable, and the
-- role/department helper logic that all ticket policies are built on.
begin;
select plan(6);

-- (1) RLS is enabled on every application table.
select is(
  (select count(*)::int from pg_class c
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity
      and c.relname in ('apartments','residents','families','family_residents',
        'departments','services','profiles','tickets','messages','attachments',
        'notifications','audit_log','wa_sessions','settings','ticket_counters')),
  15,
  'RLS is enabled on all 15 application tables');

-- (2) audit_log is append-only: no INSERT/UPDATE/DELETE policy for app roles.
select is(
  (select count(*)::int from pg_policies
    where schemaname = 'public' and tablename = 'audit_log'
      and cmd in ('INSERT','UPDATE','DELETE','ALL')),
  0,
  'audit_log has no write policy (immutable to app roles)');

-- Helper-function logic behind every ticket policy. Build a clinic staffer and
-- a manager, then check the RLS decision functions under each ones JWT.
select id as clinic_dept from departments where key = 'clinic' \gset

insert into auth.users(id, email)
values (gen_random_uuid(), 'pgtap-clinic@example.com') returning id as clinic_uid \gset
update profiles set role = 'clinic', department_id = :'clinic_dept'
  where id = :'clinic_uid';

insert into auth.users(id, email)
values (gen_random_uuid(), 'pgtap-mgr@example.com') returning id as mgr_uid \gset
update profiles set role = 'manager' where id = :'mgr_uid';

-- As the clinic staffer:
select set_config('request.jwt.claim.sub', :'clinic_uid', true);
select is(current_role_name()::text, 'clinic',
          'clinic staff resolves to role clinic');
select ok(not is_admin_or_manager(),
          'clinic staff is not admin/manager');
select is(current_department(), :'clinic_dept'::uuid,
          'clinic staff department matches their profile');

-- As the manager:
select set_config('request.jwt.claim.sub', :'mgr_uid', true);
select ok(is_admin_or_manager(),
          'manager passes is_admin_or_manager()');

select set_config('request.jwt.claim.sub', '', true);
select * from finish();
rollback;
