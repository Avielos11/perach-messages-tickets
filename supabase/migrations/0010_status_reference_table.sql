-- ============================================================================
-- Kfar Perach Ticketing — 0010 status reference table (5 statuses, data-driven)
--
-- Replaces the ticket_status ENUM with a fetchable reference table so the bot
-- and dashboard read the canonical list + Hebrew labels from one place
-- (GET /rest/v1/ticket_statuses). The five statuses:
--   new (חדשה) · in_progress (בטיפול) · waiting_supplier (ממתינה לספק חיצוני) ·
--   completed (הושלמה) · cancelled (בוטלה)
--
-- "Overdue" is no longer a status — it's derived (open ticket past sla_due_at).
-- mark_overdue_tickets() now only escalates (once) without changing status.
--
-- down: heavy — restore the enum column and prior function/view bodies from
--       0002/0004/0006. Not scripted; recover from git history if needed.
-- ============================================================================

-- 1) Reference table ---------------------------------------------------------
create table if not exists ticket_statuses (
  key            text primary key,
  name_he        text not null,
  sort_order     int  not null default 0,
  is_open        boolean not null default true,   -- counts as "still open"
  requires_staff boolean not null default false   -- only staff may set it
);

insert into ticket_statuses(key, name_he, sort_order, is_open, requires_staff) values
  ('new',              'חדשה',                1, true,  false),
  ('in_progress',      'בטיפול',              2, true,  false),
  ('waiting_supplier', 'ממתינה לספק חיצוני',  3, true,  false),
  ('completed',        'הושלמה',              4, false, true),
  ('cancelled',        'בוטלה',               5, false, true)
on conflict (key) do update
  set name_he=excluded.name_he, sort_order=excluded.sort_order,
      is_open=excluded.is_open, requires_staff=excluded.requires_staff;

grant select on ticket_statuses to authenticated, anon;

-- 2) Track SLA escalation so we don't re-notify every sweep ------------------
alter table tickets add column if not exists overdue_notified_at timestamptz;

-- 3) Convert tickets.status  enum -> text (FK to ticket_statuses) ------------
-- Views depend on the column; drop them here and recreate in section 8.
drop view if exists v_report_status_counts, v_report_tickets_by_month,
  v_report_by_department, v_report_by_resident, v_report_by_apartment,
  v_report_workload, v_report_sla_breach;
drop index if exists idx_tickets_sla_due;
alter table tickets alter column status drop default;
alter table tickets alter column status type text using (
  case status::text
    when 'open'                    then 'new'
    when 'assigned'                then 'in_progress'
    when 'waiting_for_information' then 'waiting_supplier'
    when 'in_progress'             then 'in_progress'
    when 'completed'               then 'completed'
    when 'closed'                  then 'completed'
    when 'cancelled'               then 'cancelled'
    when 'overdue'                 then 'in_progress'
    else 'new'
  end);
alter table tickets alter column status set default 'new';
alter table tickets add constraint tickets_status_fk
  foreign key (status) references ticket_statuses(key);
create index idx_tickets_sla_due on tickets(sla_due_at)
  where status not in ('completed','cancelled');

-- 4) Status lifecycle guard (new keys) --------------------------------------
create or replace function tickets_status_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status then
    if coalesce((select requires_staff from ticket_statuses where key = new.status), false)
       and auth.uid() is null then
      raise exception 'Status "%" can only be set by an authenticated staff member', new.status;
    end if;
    if new.status = 'completed' and new.resolved_at is null then new.resolved_at := now(); end if;
    if new.status = 'cancelled' and new.closed_at   is null then new.closed_at   := now(); end if;
  end if;

  if new.first_response_at is null and auth.uid() is not null
     and new.status in ('in_progress','waiting_supplier') then
    new.first_response_at := now();
  end if;
  return new;
end $$;

-- 5) Overdue sweep: escalate once, don't change status ----------------------
create or replace function mark_overdue_tickets()
returns int language plpgsql security definer set search_path = public as $$
declare v_count int;
begin
  with breached as (
    update tickets t
       set overdue_notified_at = now()
     where t.sla_due_at is not null
       and t.sla_due_at < now()
       and t.overdue_notified_at is null
       and t.status in (select key from ticket_statuses where is_open)
    returning id, ticket_number
  )
  insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
  select id, 'staff', null, 'email', 'ticket_overdue',
         jsonb_build_object('ticket_number', ticket_number)
    from breached;
  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- 6) Family status-change messages (new keys) -------------------------------
create or replace function queue_family_status_notification()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_phone text; v_body text;
begin
  if new.status is distinct from old.status then
    v_body := case new.status
      when 'in_progress'      then format('פנייה %s בטיפול.', new.ticket_number)
      when 'waiting_supplier' then format('לגבי פנייה %s: הפנייה ממתינה לספק חיצוני.', new.ticket_number)
      when 'completed'        then format('פנייה %s טופלה. אם יש צורך נוסף השיבו כאן.', new.ticket_number)
      when 'cancelled'        then format('פנייה %s בוטלה.', new.ticket_number)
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

-- 7) Duplicate finder returns text status now -------------------------------
drop function if exists find_duplicate_candidates(uuid, text, int);
create or replace function find_duplicate_candidates(
  p_resident_id uuid, p_description text, p_limit int default 5)
returns table(id uuid, ticket_number text, similarity real, status text)
language sql stable security definer set search_path = public as $$
  select t.id, t.ticket_number,
         similarity(t.description, p_description) as similarity, t.status
    from tickets t
   where t.resident_id = p_resident_id
     and t.status in (select key from ticket_statuses where is_open)
     and similarity(t.description, p_description) > 0.3
   order by similarity desc
   limit p_limit;
$$;

-- 8) Recreate the status-dependent report views -----------------------------
create or replace view v_report_status_counts with (security_invoker = true) as
select status, count(*)::bigint as ticket_count from tickets group by status;

create or replace view v_report_tickets_by_month with (security_invoker = true) as
select date_trunc('month', created_at) as month,
       count(*)::bigint                                          as opened,
       count(*) filter (where status = 'completed')::bigint      as resolved
from tickets group by 1;

create or replace view v_report_by_department with (security_invoker = true) as
select d.id as department_id, d.key as department_key, d.name_he as department_name,
       count(t.*)::bigint as total,
       count(t.*) filter (where t.status not in ('completed','cancelled'))::bigint as open_count,
       count(t.*) filter (where t.status not in ('completed','cancelled')
                            and t.sla_due_at < now())::bigint as overdue_count
from departments d left join tickets t on t.department_id = d.id
group by d.id, d.key, d.name_he;

create or replace view v_report_by_resident with (security_invoker = true) as
select r.id as resident_id, r.full_name as resident_name, r.apartment_id,
       count(t.*)::bigint as total,
       count(t.*) filter (where t.status not in ('completed','cancelled'))::bigint as open_count
from residents r left join tickets t on t.resident_id = r.id
group by r.id, r.full_name, r.apartment_id;

create or replace view v_report_by_apartment with (security_invoker = true) as
select a.id as apartment_id, a.name as apartment_name, a.division,
       count(t.*)::bigint as total,
       count(t.*) filter (where t.status not in ('completed','cancelled'))::bigint as open_count
from apartments a left join tickets t on t.apartment_id = a.id
group by a.id, a.name, a.division;

create or replace view v_report_workload with (security_invoker = true) as
select p.id as profile_id, p.full_name as staff_name, p.department_id,
       count(t.*) filter (where t.status not in ('completed','cancelled'))::bigint as open_count,
       count(t.*) filter (where t.status not in ('completed','cancelled')
                            and t.sla_due_at < now())::bigint as overdue_count
from profiles p left join tickets t on t.assigned_to = p.id
group by p.id, p.full_name, p.department_id;

create or replace view v_report_sla_breach with (security_invoker = true) as
with base as (
  select (t.status not in ('completed','cancelled') and t.sla_due_at < now())
         or (t.resolved_at is not null and t.sla_due_at is not null and t.resolved_at > t.sla_due_at)
         as breached
  from tickets t where t.sla_due_at is not null
)
select count(*)::bigint as with_sla,
       count(*) filter (where breached)::bigint as breached,
       round(100.0 * count(*) filter (where breached) / nullif(count(*),0), 1) as breach_rate_pct
from base;
