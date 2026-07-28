-- pgTAP: ticket insert side-effects — auto-number, SLA derivation, audit row.
begin;
select plan(5);

-- A clinic service with a known SLA to derive from.
select id as dept_id from departments where key = 'clinic' \gset
select id as svc_id, default_sla_hours as svc_sla
  from services where department_id = :'dept_id' order by sort_order, key limit 1 \gset

-- Ticket WITH a service: number assigned, SLA derived + due date computed.
insert into tickets(department_id, service_id, description)
values (:'dept_id', :'svc_id', 'pgtap sla ticket')
returning id as tid, ticket_number as tnum, sla_hours as th, created_at as cat \gset

select matches((:'tnum')::text, '^KP-[0-9]{4}-[0-9]{6}$',
               'insert auto-assigns a ticket_number');

select is((:th)::int, (:svc_sla)::int,
          'sla_hours is derived from the service default');

select is(
  (select sla_due_at from tickets where id = :'tid'),
  (:'cat')::timestamptz + make_interval(hours => (:svc_sla)::int),
  'sla_due_at = created_at + sla_hours');

-- Ticket WITHOUT a service still gets the 14-day (336h) default SLA (0011).
insert into tickets(department_id, description)
values (:'dept_id', 'pgtap no-service ticket')
returning id as nosvc_tid \gset
select is(
  (select sla_hours from tickets where id = :'nosvc_tid'),
  336,
  'ticket without a service defaults to a 14-day (336h) SLA');

-- Audit row written for the first insert, actor_type = system (no auth.uid()).
select is(
  (select actor_type::text from audit_log
    where entity_id = :'tid' and action = 'INSERT' order by created_at desc limit 1),
  'system'::text,
  'insert writes a system-actor audit row');

select * from finish();
rollback;
