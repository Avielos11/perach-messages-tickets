-- pgTAP: create_ticket_from_draft() — the wa-inbound "confirm" entry point.
begin;
select plan(6);

select id as dept_id from departments where key = 'clinic' \gset
select id as svc_id, default_sla_hours as svc_sla
  from services where department_id = :'dept_id' order by sort_order, key limit 1 \gset

-- Routine ticket (priority 1 = lowest): one department notification, no escalation.
select ticket_id as t1, ticket_number as tnum, sla_hours as th, department_name as dname
  from create_ticket_from_draft(
    jsonb_build_object('department_id', (:'dept_id')::text,
                       'service_id', (:'svc_id')::text,
                       'priority', '1',
                       'description', 'routine, with, commas'),
    null) \gset

select matches((:'tnum')::text, '^KP-[0-9]{4}-[0-9]{6}$',
               'returns a well-formed ticket_number');
select is((:th)::int, (:svc_sla)::int,
          'SLA is derived from the service via the insert trigger');
select is((:'dname')::text, 'מרפאה'::text,
          'returns the department display name');
select is(
  (select count(*)::int from notifications where ticket_id = :'t1'),
  1,
  'routine ticket queues exactly one (department) notification');

-- Urgent ticket (priority 3 = highest): department notification + manager escalation.
select ticket_id as t2
  from create_ticket_from_draft(
    jsonb_build_object('department_id', (:'dept_id')::text,
                       'priority', '3',
                       'description', 'urgent'),
    null) \gset
select is(
  (select count(*)::int from notifications
     where ticket_id = :'t2' and template in ('ticket_assigned','ticket_escalated')),
  2,
  'urgent ticket also queues a manager escalation');

-- A draft without a department is rejected.
select throws_ok(
  $$select create_ticket_from_draft('{"priority":"3"}'::jsonb, null)$$,
  'create_ticket_from_draft: draft.department_id is required',
  'missing department_id raises');

select * from finish();
rollback;
