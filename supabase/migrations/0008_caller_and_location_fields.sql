-- ============================================================================
-- Kfar Perach Ticketing — 0008 caller + resident-location fields
--
-- Capture, on each ticket, the details the WhatsApp bot now collects:
--   * caller_name       — the contact person opening the request (שם הפונה)
--   * caller_phone       — their WhatsApp number (snapshot; also on families)
--   * resident_division  — the resident's division / חטיבה (free text)
--   * apartment_raw      — the apartment name or number as typed (free text)
--
-- create_ticket_from_draft() is extended to persist them, and to backfill the
-- contact's name onto the families row.
--
-- down: alter table tickets
--         drop column if exists caller_name, drop column if exists caller_phone,
--         drop column if exists resident_division, drop column if exists apartment_raw;
--       (and restore create_ticket_from_draft from 0007)
-- ============================================================================

alter table tickets add column if not exists caller_name       text;
alter table tickets add column if not exists caller_phone      text;
alter table tickets add column if not exists resident_division text;
alter table tickets add column if not exists apartment_raw     text;

create or replace function create_ticket_from_draft(
  p_draft     jsonb,
  p_family_id uuid default null
)
returns table(ticket_id uuid, ticket_number text, sla_hours int, department_name text)
language plpgsql security definer set search_path = public as $$
declare
  v_dept        uuid := (p_draft->>'department_id')::uuid;
  v_priority    int  := coalesce((p_draft->>'priority')::int, 1);
  v_caller_name text := nullif(p_draft->>'caller_name', '');
  v_id          uuid;
begin
  if v_dept is null then
    raise exception 'create_ticket_from_draft: draft.department_id is required';
  end if;

  insert into tickets(
    family_id, department_id, service_id, resident_id, resident_name_raw,
    relationship, priority, description, channel, ai_summary,
    caller_name, caller_phone, resident_division, apartment_raw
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
    nullif(p_draft->>'ai_summary', ''),
    v_caller_name,
    nullif(p_draft->>'caller_phone', ''),
    nullif(p_draft->>'resident_division', ''),
    nullif(p_draft->>'apartment_raw', '')
  )
  returning id into v_id;

  -- Keep the contact's name on the family record (fill if empty).
  if v_caller_name is not null and p_family_id is not null then
    update families
       set full_name = coalesce(nullif(full_name, ''), v_caller_name)
     where id = p_family_id;
  end if;

  insert into notifications(ticket_id, recipient_type, channel, template, payload)
  values (v_id, 'staff', 'email', 'ticket_assigned',
          jsonb_build_object('ticket_id', v_id, 'department_id', v_dept));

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
