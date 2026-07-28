-- ============================================================================
-- Kfar Perach Ticketing — 0005 create_ticket_from_draft()
-- Atomic ticket creation from a WhatsApp conversation draft, called by the
-- wa-inbound n8n workflow at the "confirm" step. Keeps business logic in the
-- database (per docs/05) so n8n stays thin and the behaviour is pgTAP-testable.
--
-- The before-insert trigger auto-numbers the ticket and derives the SLA; this
-- function additionally queues the department notification (and a manager
-- escalation when priority is urgent), then returns what the family reply needs.
--
-- down: drop function if exists create_ticket_from_draft(jsonb, uuid);
-- ============================================================================
create or replace function create_ticket_from_draft(
  p_draft     jsonb,
  p_family_id uuid default null
)
returns table(ticket_id uuid, ticket_number text, sla_hours int, department_name text)
language plpgsql security definer set search_path = public as $$
declare
  v_dept     uuid := (p_draft->>'department_id')::uuid;
  v_priority int  := coalesce((p_draft->>'priority')::int, 3);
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

  -- Queue the owning-department notification (drained by notify-dispatch).
  insert into notifications(ticket_id, recipient_type, channel, template, payload)
  values (v_id, 'staff', 'email', 'ticket_assigned',
          jsonb_build_object('ticket_id', v_id, 'department_id', v_dept));

  -- Urgent tickets also escalate to a manager.
  if v_priority <= 1 then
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

-- n8n connects with the service_role, which already bypasses RLS; no extra grant.
