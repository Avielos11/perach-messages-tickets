-- ============================================================================
-- Kfar Perach Ticketing — 0016 assignee from perach_staff + reply in thread
--
-- (1) "אחראי" should be one of עובדי פרח (perach_staff), but tickets.assigned_to
--     references profiles (login users). Add assigned_staff_id -> perach_staff so
--     the dashboard can assign a staff member; retarget the workload report.
--
-- (2) A staff whatsapp_reply_message should also appear in the conversation
--     thread — insert it into messages (sender_type=staff) in addition to
--     queueing the outbound WhatsApp.
--
-- down: drop column assigned_staff_id; restore v_report_workload from 0010;
--       restore queue_family_reply_notification from 0015.
-- ============================================================================

alter table tickets
  add column if not exists assigned_staff_id uuid references perach_staff(id) on delete set null;
create index if not exists idx_tickets_assigned_staff on tickets(assigned_staff_id);

-- (1) workload report by perach_staff
drop view if exists v_report_workload;
create view v_report_workload with (security_invoker = true) as
select s.id as staff_id, s.full_name as staff_name,
       count(t.*) filter (where t.status not in ('completed','cancelled'))::bigint as open_count,
       count(t.*) filter (where t.status not in ('completed','cancelled')
                            and t.sla_due_at < now())::bigint as overdue_count
from perach_staff s
left join tickets t on t.assigned_staff_id = s.id
group by s.id, s.full_name;

-- (2) reply -> family WhatsApp AND into the conversation thread
create or replace function queue_family_reply_notification()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_phone text;
begin
  if new.whatsapp_reply_message is not null and new.whatsapp_reply_message <> ''
     and new.whatsapp_reply_message is distinct from old.whatsapp_reply_message then

    -- add to the conversation thread so staff/dashboard see it
    insert into messages(ticket_id, sender_type, channel, body)
    values (new.id, 'staff', 'whatsapp', new.whatsapp_reply_message);

    -- and send it to the family on WhatsApp
    if new.family_id is not null then
      select phone_e164 into v_phone from families where id = new.family_id;
      if v_phone is not null then
        insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
        values (new.id, 'family', v_phone, 'whatsapp', 'ticket_reply',
                jsonb_build_object('body', new.whatsapp_reply_message,
                                   'ticket_number', new.ticket_number));
      end if;
    end if;
  end if;
  return new;
end $$;
