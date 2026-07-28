-- ============================================================================
-- Kfar Perach Ticketing — 0011 default SLA = 14 days for every ticket
--
-- Every ticket now gets a 14-day (336h) SLA by default: all services are set to
-- 336h, the services default is 336h, and tickets_before_insert falls back to
-- 336h even when no service is chosen. A ticket can still carry an explicit
-- sla_hours to override.
--
-- down: alter table services alter column default_sla_hours set default 72;
--       (and restore tickets_before_insert from 0002)
-- ============================================================================

update services set default_sla_hours = 336;
alter table services alter column default_sla_hours set default 336;

create or replace function tickets_before_insert()
returns trigger language plpgsql as $$
begin
  if new.ticket_number is null then
    new.ticket_number := next_ticket_number();
  end if;

  -- Resolve SLA from the service catalogue if not explicitly provided…
  if new.sla_hours is null and new.service_id is not null then
    select default_sla_hours into new.sla_hours from services where id = new.service_id;
  end if;
  -- …and default to 14 days (336h) for every ticket that still has none.
  if new.sla_hours is null then
    new.sla_hours := 336;
  end if;

  if new.sla_hours is not null and new.sla_due_at is null then
    new.sla_due_at := new.created_at + make_interval(hours => new.sla_hours);
  end if;
  return new;
end $$;
