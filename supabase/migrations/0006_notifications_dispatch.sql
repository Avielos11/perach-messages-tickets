-- ============================================================================
-- Kfar Perach Ticketing — 0006 notification dispatch
--
-- Completes the notifications outbox:
--   * a status-change trigger that queues a family WhatsApp update whenever
--     staff move a ticket (the "staff-status-hook", implemented as a DB trigger
--     per docs/05 rather than a Base44 webhook);
--   * dispatch_prepare(): atomically claims a batch of pending notifications and
--     returns them with resolved recipients + a rendered subject/body, so the
--     notify-dispatch n8n workflow stays thin;
--   * mark_notification_result(): the workflow reports success/failure back.
--
-- Claim model: a `claimed_at` stamp (not an enum state) prevents overlapping
-- dispatch runs from double-sending; rows stuck >10 min are auto-requeued.
--
-- down: drop trigger if exists trg_queue_family_status on tickets;
--       drop function if exists queue_family_status_notification();
--       drop function if exists dispatch_prepare(int);
--       drop function if exists mark_notification_result(uuid, boolean, text);
--       alter table notifications drop column if exists claimed_at;
-- ============================================================================

alter table notifications add column if not exists claimed_at timestamptz;
create index if not exists idx_notifications_claim
  on notifications(created_at) where status = 'pending';

-- ---------------------------------------------------------------------------
-- staff-status-hook: queue a family WhatsApp message on staff status changes.
-- ---------------------------------------------------------------------------
create or replace function queue_family_status_notification()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_phone text;
  v_body  text;
begin
  if new.status is distinct from old.status then
    v_body := case new.status
      when 'assigned'                then format('הפנייה %s הועברה לטיפול הצוות.', new.ticket_number)
      when 'waiting_for_information' then format('לגבי פנייה %s: נדרש מידע נוסף.', new.ticket_number)
      when 'in_progress'             then format('פנייה %s בטיפול.', new.ticket_number)
      when 'completed'               then format('פנייה %s טופלה. אם יש צורך נוסף השיבו כאן.', new.ticket_number)
      when 'closed'                  then format('פנייה %s נסגרה. תודה.', new.ticket_number)
      else null
    end;

    if v_body is not null and new.family_id is not null then
      select phone_e164 into v_phone from families where id = new.family_id;
      if v_phone is not null then
        insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
        values (new.id, 'family', v_phone, 'whatsapp', 'ticket_status_update',
                jsonb_build_object('status', new.status, 'body', v_body,
                                   'ticket_number', new.ticket_number));
      end if;
    end if;
  end if;
  return new;
end $$;

create trigger trg_queue_family_status
  after update on tickets for each row
  execute function queue_family_status_notification();

-- ---------------------------------------------------------------------------
-- dispatch_prepare(): claim a batch and return ready-to-send deliveries.
-- ---------------------------------------------------------------------------
create or replace function dispatch_prepare(p_limit int default 50)
returns table(
  notification_id uuid,
  channel         text,
  template        text,
  recipients      text,   -- comma-separated emails, or one WhatsApp phone
  subject         text,
  body            text
)
language plpgsql security definer set search_path = public as $$
begin
  return query
  with claimed as (
    update notifications n
       set claimed_at = now()
     where n.id in (
       select id from notifications
        where status = 'pending'
          and (claimed_at is null or claimed_at < now() - interval '10 minutes')
        order by created_at
        limit p_limit
        for update skip locked
     )
    returning n.*
  )
  select
    c.id,
    c.channel::text,
    c.template,
    case
      when c.recipient_type = 'family' then coalesce(c.recipient_ref, '')
      when c.channel = 'email' then (
        select string_agg(distinct p.email, ',')
          from profiles p
         where p.active and p.email is not null
           and ( p.role in ('manager','administrator')
                 or p.department_id = (select t.department_id from tickets t where t.id = c.ticket_id) )
      )
      else coalesce(c.recipient_ref, '')
    end as recipients,
    case c.template
      when 'ticket_assigned'  then 'פנייה חדשה'
      when 'ticket_escalated' then 'הסלמה: פנייה דחופה'
      when 'ticket_overdue'   then 'פנייה חרגה מ-SLA'
      else 'עדכון פנייה'
    end as subject,
    coalesce(
      c.payload->>'body',
      case c.template
        when 'ticket_assigned'  then format('פנייה חדשה %s נפתחה ומחכה לטיפול.',
                                            (select ticket_number from tickets where id = c.ticket_id))
        when 'ticket_escalated' then format('פנייה %s סומנה כדחופה ודורשת התייחסות.',
                                            (select ticket_number from tickets where id = c.ticket_id))
        when 'ticket_overdue'   then format('פנייה %s חרגה מזמן הטיפול (SLA).',
                                            coalesce(c.payload->>'ticket_number',
                                                     (select ticket_number from tickets where id = c.ticket_id)))
        else format('עדכון בפנייה %s.', (select ticket_number from tickets where id = c.ticket_id))
      end
    ) as body
  from claimed c;
end $$;

-- ---------------------------------------------------------------------------
-- mark_notification_result(): workflow reports back per notification.
-- ---------------------------------------------------------------------------
create or replace function mark_notification_result(
  p_id uuid, p_ok boolean, p_error text default null)
returns void
language sql security definer set search_path = public as $$
  update notifications
     set status  = case when p_ok then 'sent'::notification_status
                                   else 'failed'::notification_status end,
         sent_at = case when p_ok then now() end,
         error   = p_error
   where id = p_id;
$$;
