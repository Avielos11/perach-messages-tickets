-- ============================================================================
-- Kfar Perach Ticketing — 0004 report views (v_report_*)
-- Read models for the Base44 dashboard "Reports" screen and any BI tool, so
-- everyone reads the same numbers. Maps 1:1 to docs/06-dashboard-and-api.md.
--
-- SECURITY: every view is created WITH (security_invoker = true) so it executes
-- with the *querying* user's privileges and the base-table RLS in 0003 still
-- applies. Without this, Postgres 15 runs views as their owner and RLS would be
-- bypassed — any authenticated user could read every ticket. Do not remove.
--
-- down: drop view if exists v_report_status_counts, v_report_priority_distribution,
--       v_report_tickets_by_month, v_report_by_department, v_report_by_resident,
--       v_report_by_apartment, v_report_resolution_time, v_report_first_response,
--       v_report_workload, v_report_sla_breach;
-- ============================================================================

-- 1) Open vs closed — count by status ---------------------------------------
create or replace view v_report_status_counts
  with (security_invoker = true) as
select status, count(*)::bigint as ticket_count
from tickets
group by status;

-- 2) Priority distribution ---------------------------------------------------
create or replace view v_report_priority_distribution
  with (security_invoker = true) as
select priority, count(*)::bigint as ticket_count
from tickets
group by priority;

-- 3) Tickets by month (creation cohort) -------------------------------------
create or replace view v_report_tickets_by_month
  with (security_invoker = true) as
select date_trunc('month', created_at) as month,
       count(*)::bigint                                                as opened,
       count(*) filter (where status in ('completed','closed'))::bigint as resolved
from tickets
group by 1;

-- 4a) Tickets by department --------------------------------------------------
create or replace view v_report_by_department
  with (security_invoker = true) as
select d.id                                                            as department_id,
       d.key                                                           as department_key,
       d.name_he                                                       as department_name,
       count(t.*)::bigint                                              as total,
       count(t.*) filter (where t.status not in
             ('completed','closed','cancelled'))::bigint               as open_count,
       count(t.*) filter (where t.status = 'overdue')::bigint          as overdue_count
from departments d
left join tickets t on t.department_id = d.id
group by d.id, d.key, d.name_he;

-- 4b) Tickets by resident ----------------------------------------------------
create or replace view v_report_by_resident
  with (security_invoker = true) as
select r.id                              as resident_id,
       r.full_name                       as resident_name,
       r.apartment_id,
       count(t.*)::bigint                as total,
       count(t.*) filter (where t.status not in
             ('completed','closed','cancelled'))::bigint as open_count
from residents r
left join tickets t on t.resident_id = r.id
group by r.id, r.full_name, r.apartment_id;

-- 4c) Tickets by apartment ---------------------------------------------------
create or replace view v_report_by_apartment
  with (security_invoker = true) as
select a.id                as apartment_id,
       a.name              as apartment_name,
       a.division,
       count(t.*)::bigint  as total,
       count(t.*) filter (where t.status not in
             ('completed','closed','cancelled'))::bigint as open_count
from apartments a
left join tickets t on t.apartment_id = a.id
group by a.id, a.name, a.division;

-- 5) Avg resolution time (created -> resolved) ------------------------------
--    Overall and per department; hours as a numeric for easy charting.
create or replace view v_report_resolution_time
  with (security_invoker = true) as
select d.id                                                    as department_id,
       d.name_he                                               as department_name,
       count(t.*) filter (where t.resolved_at is not null)::bigint as resolved_count,
       round(avg(extract(epoch from (t.resolved_at - t.created_at))
             / 3600.0) filter (where t.resolved_at is not null)::numeric, 2)
                                                               as avg_resolution_hours
from departments d
left join tickets t on t.department_id = d.id
group by d.id, d.name_he;

-- 6) First response time (created -> first_response_at) ---------------------
create or replace view v_report_first_response
  with (security_invoker = true) as
select d.id                                                    as department_id,
       d.name_he                                               as department_name,
       count(t.*) filter (where t.first_response_at is not null)::bigint as responded_count,
       round(avg(extract(epoch from (t.first_response_at - t.created_at))
             / 3600.0) filter (where t.first_response_at is not null)::numeric, 2)
                                                               as avg_first_response_hours
from departments d
left join tickets t on t.department_id = d.id
group by d.id, d.name_he;

-- 7) Professional workload — open tickets per assignee ----------------------
create or replace view v_report_workload
  with (security_invoker = true) as
select p.id                                                    as profile_id,
       p.full_name                                             as staff_name,
       p.department_id,
       count(t.*) filter (where t.status not in
             ('completed','closed','cancelled'))::bigint       as open_count,
       count(t.*) filter (where t.status = 'overdue')::bigint  as overdue_count
from profiles p
left join tickets t on t.assigned_to = p.id
group by p.id, p.full_name, p.department_id;

-- 8) SLA breach rate ---------------------------------------------------------
--    Denominator: tickets that have an SLA. Breached = flipped to 'overdue',
--    or resolved after the deadline, or still open past the deadline.
create or replace view v_report_sla_breach
  with (security_invoker = true) as
with base as (
  select
    (t.status = 'overdue')
      or (t.resolved_at is not null and t.sla_due_at is not null
          and t.resolved_at > t.sla_due_at)
      or (t.resolved_at is null and t.sla_due_at is not null
          and t.sla_due_at < now()
          and t.status not in ('completed','closed','cancelled')) as breached
  from tickets t
  where t.sla_due_at is not null
)
select count(*)::bigint                                as with_sla,
       count(*) filter (where breached)::bigint        as breached,
       round(
         100.0 * count(*) filter (where breached) / nullif(count(*), 0), 1
       )                                               as breach_rate_pct
from base;

-- Expose the read models to the API roles (RLS on base tables still governs
-- which rows each caller actually sees, thanks to security_invoker).
grant select on
  v_report_status_counts, v_report_priority_distribution,
  v_report_tickets_by_month, v_report_by_department, v_report_by_resident,
  v_report_by_apartment, v_report_resolution_time, v_report_first_response,
  v_report_workload, v_report_sla_breach
to authenticated;
