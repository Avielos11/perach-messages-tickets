-- ============================================================================
-- Kfar Perach Ticketing — 0015 staff WhatsApp reply + status-guard relax
--
-- (1) whatsapp_reply_message: the Base44 dashboard sends this field on the
--     ticket PATCH. The column did not exist, so PostgREST rejected the whole
--     PATCH with 400 — blocking status/assignee updates too. Add the column and
--     turn it into a feature: when staff set it, queue a family WhatsApp message
--     with that text (delivered by notify-dispatch, real-time via the 0009 hook).
--
-- (2) Status guard: Base44 writes as the service_role (bypasses RLS, no
--     auth.uid), so completed/cancelled (requires_staff) were blocked. Trust the
--     service_role — it is a backend-only secret used by the staff dashboard and
--     n8n; families never hold it. Logged-in staff (auth.uid) still pass.
--
-- down: drop the column/trigger/function; restore tickets_status_guard from 0010.
-- ============================================================================

alter table tickets add column if not exists whatsapp_reply_message text;

-- (1) staff reply -> family WhatsApp
create or replace function queue_family_reply_notification()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_phone text;
begin
  if new.whatsapp_reply_message is not null and new.whatsapp_reply_message <> ''
     and new.whatsapp_reply_message is distinct from old.whatsapp_reply_message
     and new.family_id is not null then
    select phone_e164 into v_phone from families where id = new.family_id;
    if v_phone is not null then
      insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
      values (new.id, 'family', v_phone, 'whatsapp', 'ticket_reply',
              jsonb_build_object('body', new.whatsapp_reply_message,
                                 'ticket_number', new.ticket_number));
    end if;
  end if;
  return new;
end $$;

create trigger trg_family_reply
  after update on tickets for each row
  execute function queue_family_reply_notification();

-- (2) relax the status guard to trust the service_role
create or replace function tickets_status_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_is_backend boolean := coalesce(auth.role(), '') = 'service_role';
begin
  if new.status is distinct from old.status then
    if coalesce((select requires_staff from ticket_statuses where key = new.status), false)
       and auth.uid() is null and not v_is_backend then
      raise exception 'Status "%" can only be set by an authenticated staff member', new.status;
    end if;
    if new.status = 'completed' and new.resolved_at is null then new.resolved_at := now(); end if;
    if new.status = 'cancelled' and new.closed_at   is null then new.closed_at   := now(); end if;
  end if;

  if new.first_response_at is null and (auth.uid() is not null or v_is_backend)
     and new.status in ('in_progress','waiting_supplier') then
    new.first_response_at := now();
  end if;
  return new;
end $$;
