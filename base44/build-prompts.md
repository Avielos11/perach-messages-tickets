# Base44 Build Prompts

Copy-paste prompts for Base44's AI builder. Run them in order, after connecting
the Supabase data source (see `README.md`). Adjust names to match how Base44
exposes your tables/views.

> Shared context to prepend (or set once in project settings):
> *"This is a Hebrew, right-to-left staff dashboard for a residential care
> facility's ticketing system. Data is in Supabase; access is already enforced by
> Row Level Security based on the signed-in user's role, so do not add your own
> access checks — just build the UI. Never expose the service-role key."*

## 0. Auth
```
Add Supabase email/password authentication. After login, load the current user's
row from `profiles` (id = auth uid) to get their role and department_id; keep it
in app state. Show the user's name and role in the top bar with a sign-out button.
```

## 1. Tickets list (home)
```
Build a "Tickets" page: a paginated, sortable table bound to the `tickets` table,
default sort created_at descending, RTL Hebrew. Columns: ticket_number, resident
(resident_name_raw or joined residents.full_name), department (departments.name_he),
service (services.name_he), priority as a colored chip (3 levels, 3=red highest…1=grey lowest), status as a
colored chip, assignee (profiles.full_name), an SLA countdown computed from
sla_due_at (show red "באיחור" when overdue), and created_at.
Add filters: status, department, priority, assignee, date range, and an
"overdue only" toggle. Add a search box matching ticket_number, resident name, or
description (case-insensitive contains). Clicking a row opens the Ticket detail page.
```

## 2. Ticket detail
```
Build a "Ticket" detail page for a selected ticket id. Layout:
- Header: ticket_number, status chip, priority, SLA countdown, created_at.
- An "AI (מערכת)" panel showing ai_summary, ai_tags, ai_urgency, clearly marked as
  advisory. If ai_duplicate_of is set, or the RPC find_duplicate_candidates(
  resident_id, description, 5) returns rows, show an amber "ייתכן שזו פנייה כפולה"
  banner linking to the candidate tickets.
- A conversation thread from `messages` where ticket_id matches, ordered by
  created_at, styled by sender_type (family/staff/system/ai). A box for staff to
  add a note, inserting into messages with sender_type='staff'.
- Attachments from `attachments`, each opened via a short-lived Supabase Storage
  signed URL.
- An action bar to change status (dropdown of ticket_status values), set
  assigned_to (profiles in the same department), and set priority. Only show the
  'completed'/'closed' status options when the user's role is staff
  (administrator/manager/clinic/health_professional). Persist changes to the tickets row.
```

## 3. Reports
```
Build a "Reports" page for managers/admins, RTL. Bind each widget to a read-only
Supabase view:
- KPI cards: open tickets (sum of open-ish statuses from v_report_status_counts),
  SLA breach % (v_report_sla_breach.breach_rate_pct), average resolution hours
  (v_report_resolution_time).
- Donut: open vs closed from v_report_status_counts.
- Line chart: v_report_tickets_by_month (opened vs resolved).
- Bar charts: v_report_by_department (total/open/overdue) and
  v_report_priority_distribution and v_report_workload (open_count per staff_name).
- Tables: v_report_by_resident and v_report_by_apartment.
Do not aggregate in the client — read the views as-is.
```

## 4. Admin
```
Build an "Admin" section (administrators only; residents/apartments/families/
services also editable by managers):
- CRUD tables for residents, apartments, families, and family_residents links.
- A services editor for services (name_he, default_sla_hours, active).
- A staff manager for profiles: set role (app_role enum) and department_id.
  Prevent a user from editing their own role.
- A key/value editor for the settings table.
```

## Notes for the builder
- Enum string values are in `types.ts` — use them verbatim for dropdowns.
- All timestamps are ISO `timestamptz`; render in local time, RTL.
- If a list returns no rows it usually means the signed-in user's RLS scope is
  empty, not an error — show a friendly empty state.
