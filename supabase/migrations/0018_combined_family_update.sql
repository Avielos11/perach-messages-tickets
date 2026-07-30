-- ============================================================================
-- Kfar Perach Ticketing — 0018 combine status change + reply into one message
--
-- Replaces the two separate family triggers (status-change, reply) with a single
-- trigger so that when staff change status AND write a reply in the same save,
-- the family gets ONE WhatsApp message:
--     פנייה KP-2026-000003 טופלה. אם יש צורך נוסף השיבו כאן.
--     תשובה:
--     <reply text>
-- Status-only  -> just the status line. Reply-only -> "תשובה:\n<reply>".
--
-- down: restore trg_queue_family_status (0010) and trg_family_reply (0016/0017).
-- ============================================================================

drop trigger if exists trg_queue_family_status on tickets;
drop trigger if exists trg_family_reply        on tickets;
drop function if exists queue_family_status_notification();
drop function if exists queue_family_reply_notification();

create or replace function queue_family_update()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_phone       text;
  v_status_body text;
  v_body        text;
  v_has_reply boolean := new.whatsapp_reply_message is not null
                         and new.whatsapp_reply_message <> ''
                         and new.whatsapp_reply_message is distinct from old.whatsapp_reply_message;
begin
  -- staff reply -> conversation thread (raw text)
  if v_has_reply then
    insert into messages(ticket_id, sender_type, channel, body)
    values (new.id, 'staff', 'whatsapp', new.whatsapp_reply_message);
  end if;

  if new.status is distinct from old.status then
    v_status_body := case new.status
      when 'in_progress'      then format('פנייה %s בטיפול.', new.ticket_number)
      when 'waiting_supplier' then format('לגבי פנייה %s: הפנייה ממתינה לספק חיצוני.', new.ticket_number)
      when 'completed'        then format('פנייה %s טופלה. אם יש צורך נוסף השיבו כאן.', new.ticket_number)
      when 'cancelled'        then format('פנייה %s בוטלה.', new.ticket_number)
      else null
    end;
  end if;

  -- build one combined body
  if v_status_body is not null and v_has_reply then
    v_body := v_status_body || E'\n' || 'תשובה:' || E'\n' || new.whatsapp_reply_message;
  elsif v_status_body is not null then
    v_body := v_status_body;
  elsif v_has_reply then
    v_body := 'תשובה:' || E'\n' || new.whatsapp_reply_message;
  else
    v_body := null;
  end if;

  if v_body is not null and new.family_id is not null then
    select phone_e164 into v_phone from families where id = new.family_id;
    if v_phone is not null then
      insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
      values (new.id, 'family', v_phone, 'whatsapp', 'ticket_update',
              jsonb_build_object('body', v_body, 'ticket_number', new.ticket_number));
    end if;
  end if;
  return new;
end $$;

create trigger trg_queue_family_update
  after update on tickets for each row
  execute function queue_family_update();
