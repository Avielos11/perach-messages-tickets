-- pgTAP: mark_overdue_tickets() flips only breached, still-open tickets and
-- queues an escalation notification for each.
begin;
select plan(5);

select id as dept_id from departments where key = 'clinic' \gset

-- (a) open + past due  -> should flip to overdue
insert into tickets(department_id, description, status, sla_due_at)
values (:'dept_id', 'pgtap overdue open', 'in_progress', now() - interval '1 hour')
returning id as t_open \gset

-- (b) completed + past due -> must NOT be touched (already resolved)
insert into tickets(department_id, description, status, sla_due_at, resolved_at)
values (:'dept_id', 'pgtap overdue done', 'completed', now() - interval '1 hour', now())
returning id as t_done \gset

-- (c) open + not yet due -> must NOT be touched
insert into tickets(department_id, description, status, sla_due_at)
values (:'dept_id', 'pgtap not due', 'open', now() + interval '1 day')
returning id as t_future \gset

select is(mark_overdue_tickets(), 1, 'exactly one breached ticket is swept');

select is((select status::text from tickets where id = :'t_open'), 'overdue',
          'breached open ticket flips to overdue');

select is((select status::text from tickets where id = :'t_done'), 'completed',
          'already-resolved ticket is left untouched');

select is((select status::text from tickets where id = :'t_future'), 'open',
          'not-yet-due ticket is left untouched');

select is(
  (select count(*) from notifications
    where ticket_id = :'t_open' and template = 'ticket_overdue')::int,
  1,
  'an escalation notification is queued for the swept ticket');

select * from finish();
rollback;
