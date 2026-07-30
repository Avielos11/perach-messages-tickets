-- ============================================================================
-- Kfar Perach Ticketing — 0019 attachment media pipeline
--
-- When a family sends an image in the WhatsApp flow, the state machine captures
-- its WhatsApp media_id. Persist it on the ticket, and on ticket creation ping
-- an n8n "wa-media" workflow (via pg_net) which downloads the image from the
-- WhatsApp Graph API, uploads it to the private `ticket-attachments` Storage
-- bucket, and inserts an `attachments` row — which Base44 then reads.
--
-- down: drop trigger trg_ping_media; drop function ping_media_download();
--       alter table tickets drop column attachment_media_id;
--       delete from settings where key='n8n_media_webhook';
--       (restore create_ticket_from_draft from 0012)
-- ============================================================================

alter table tickets add column if not exists attachment_media_id text;

insert into settings(key, value)
values ('n8n_media_webhook',
        jsonb_build_object('url', 'https://perach.app.n8n.cloud/webhook/wa-media'))
on conflict (key) do update set value = excluded.value;

-- create_ticket_from_draft(): also persist attachment_media_id
create or replace function create_ticket_from_draft(
  p_draft jsonb, p_family_id uuid default null)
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
    caller_name, caller_phone, resident_division, apartment_raw, apartment_id,
    attachment_media_id
  ) values (
    p_family_id, v_dept,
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
    nullif(p_draft->>'apartment_raw', ''),
    nullif(p_draft->>'apartment_id', '')::uuid,
    nullif(p_draft->>'attachment_media_id', '')
  )
  returning id into v_id;

  if v_caller_name is not null and p_family_id is not null then
    update families set full_name = coalesce(nullif(full_name, ''), v_caller_name)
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
      from tickets t where t.id = v_id;
end $$;

-- On ticket insert with a media_id, ping the wa-media workflow.
create or replace function ping_media_download()
returns trigger language plpgsql security definer set search_path = public, net as $$
declare v_url text;
begin
  if new.attachment_media_id is not null and new.attachment_media_id <> '' then
    select value->>'url' into v_url from settings where key = 'n8n_media_webhook';
    if v_url is not null and v_url <> '' then
      perform net.http_post(
        url     := v_url,
        headers := jsonb_build_object('Content-Type', 'application/json'),
        body    := jsonb_build_object('ticket_id', new.id,
                                      'media_id',  new.attachment_media_id));
    end if;
  end if;
  return new;
end $$;

create trigger trg_ping_media
  after insert on tickets for each row
  execute function ping_media_download();
