-- pgTAP: mark_overdue_tickets() escalates breached OPEN tickets once, without
-- changing their status ("overdue" is derived now, not a status — migration 0010).
begin;
select plan(5);

select id as dept_id from departments where key = 'clinic' \gset

-- (a) open + past due  -> should escalate (status unchanged)
insert into tickets(department_id, description, status, sla_due_at)
values (:'dept_id', 'pgtap overdue open', 'in_progress', now() - interval '1 hour')
returning id as t_open \gset

-- (b) completed + past due -> must NOT escalate (already terminal)
insert into tickets(department_id, description, status, sla_due_at, resolved_at)
values (:'dept_id', 'pgtap overdue done', 'completed', now() - interval '1 hour', now())
returning id as t_done \gset

-- (c) open + not yet due -> must NOT escalate
insert into tickets(department_id, description, status, sla_due_at)
values (:'dept_id', 'pgtap not due', 'new', now() + interval '1 day')
returning id as t_future \gset

select is(mark_overdue_tickets(), 1, 'exactly one breached open ticket is swept');

select is((select status from tickets where id = :'t_open'), 'in_progress',
          'breached ticket keeps its status (overdue is derived, not set)');

select isnt((select overdue_notified_at from tickets where id = :'t_open'), null,
            'breached ticket is stamped overdue_notified_at');

select is(
  (select count(*)::int from notifications
     where ticket_id = :'t_open' and template = 'ticket_overdue'),
  1,
  'an escalation notification is queued for the breached ticket');

-- Idempotent: a second sweep does not re-escalate.
select is(mark_overdue_tickets(), 0, 'second sweep re-escalates nothing');

select * from finish();
rollback;
