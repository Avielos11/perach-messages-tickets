-- ============================================================================
-- Kfar Perach Ticketing — 0007 priority: three levels, higher = more urgent
--
-- Business change: priority now has THREE levels with 3 = highest urgency and
-- 1 = lowest (previously five levels with 1 = most urgent). This inverts the
-- meaning, so the escalation rule flips too.
--
--   * check constraint 1..5  -> 1..3
--   * column default 3       -> 1   (lowest; nothing is urgent by default)
--   * create_ticket_from_draft(): default priority 1, escalate when priority = 3
--
-- Forward-only: supersedes the relevant bits of 0001/0005 via ALTER / CREATE OR
-- REPLACE. Existing rows within 1..3 remain valid and are left untouched.
--
-- down: alter table tickets drop constraint tickets_priority_check;
--       alter table tickets add constraint tickets_priority_check check (priority between 1 and 5);
--       alter table tickets alter column priority set default 3;
--       (and restore create_ticket_from_draft from 0005)
-- ============================================================================

alter table tickets drop constraint if exists tickets_priority_check;
alter table tickets add  constraint tickets_priority_check check (priority between 1 and 3);
alter table tickets alter column priority set default 1;

create or replace function create_ticket_from_draft(
  p_draft     jsonb,
  p_family_id uuid default null
)
returns table(ticket_id uuid, ticket_number text, sla_hours int, department_name text)
language plpgsql security definer set search_path = public as $$
declare
  v_dept     uuid := (p_draft->>'department_id')::uuid;
  v_priority int  := coalesce((p_draft->>'priority')::int, 1);   -- default: lowest
  v_id       uuid;
begin
  if v_dept is null then
    raise exception 'create_ticket_from_draft: draft.department_id is required';
  end if;

  insert into tickets(
    family_id, department_id, service_id, resident_id, resident_name_raw,
    relationship, priority, description, channel, ai_summary
  ) values (
    p_family_id,
    v_dept,
    nullif(p_draft->>'service_id', '')::uuid,
    nullif(p_draft->>'resident_id', '')::uuid,
    nullif(p_draft->>'resident_name_raw', ''),
    nullif(p_draft->>'relationship', ''),
    v_priority,
    coalesce(nullif(p_draft->>'description', ''), '(ללא תיאור)'),
    'whatsapp',
    nullif(p_draft->>'ai_summary', '')
  )
  returning id into v_id;

  insert into notifications(ticket_id, recipient_type, channel, template, payload)
  values (v_id, 'staff', 'email', 'ticket_assigned',
          jsonb_build_object('ticket_id', v_id, 'department_id', v_dept));

  -- Urgent = highest level (3) now escalates to a manager.
  if v_priority >= 3 then
    insert into notifications(ticket_id, recipient_type, channel, template, payload)
    values (v_id, 'staff', 'email', 'ticket_escalated',
            jsonb_build_object('ticket_id', v_id, 'reason', 'urgent'));
  end if;

  return query
    select t.id, t.ticket_number, t.sla_hours,
           (select name_he from departments where id = v_dept)
      from tickets t
     where t.id = v_id;
end $$;
