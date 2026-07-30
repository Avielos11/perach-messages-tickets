-- ============================================================================
-- Kfar Perach Ticketing — 0017 prefix staff replies with "תשובה:"
--
-- When staff set whatsapp_reply_message, the family should receive it as a new
-- WhatsApp message in the same conversation, prefixed with "תשובה: ". The
-- conversation-thread copy stays the raw text.
--
-- down: restore queue_family_reply_notification from 0016.
-- ============================================================================

create or replace function queue_family_reply_notification()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_phone text;
  v_out   text;
begin
  if new.whatsapp_reply_message is not null and new.whatsapp_reply_message <> ''
     and new.whatsapp_reply_message is distinct from old.whatsapp_reply_message then

    -- conversation thread: raw staff text
    insert into messages(ticket_id, sender_type, channel, body)
    values (new.id, 'staff', 'whatsapp', new.whatsapp_reply_message);

    -- outbound to family: prefixed with the "תשובה:" template
    if new.family_id is not null then
      select phone_e164 into v_phone from families where id = new.family_id;
      if v_phone is not null then
        v_out := 'תשובה: ' || new.whatsapp_reply_message;
        insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
        values (new.id, 'family', v_phone, 'whatsapp', 'ticket_reply',
                jsonb_build_object('body', v_out, 'ticket_number', new.ticket_number));
      end if;
    end if;
  end if;
  return new;
end $$;
