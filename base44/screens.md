# Base44 Dashboard — Screens

RTL Hebrew UI. Four areas: **Tickets list**, **Ticket detail**, **Reports**,
**Admin**. Status/priority use color chips throughout.

## 1. Tickets list
- **Table columns:** ticket_number · resident (name or `resident_name_raw`) ·
  department · service · priority chip · status chip · assignee · SLA countdown
  (`sla_due_at` − now; red if overdue) · created_at.
- **Server-side pagination & sort** (bind to `tickets`, order by `created_at desc`).
- **Filters:** status, department, priority, assignee, date range, overdue-only.
- **Search:** ticket_number, resident name, free-text on `description` (trigram
  index exists — an `ilike`/`%` search performs well).
- **Row click →** Ticket detail.
- RLS already scopes rows to the user's department/role — no client-side filtering
  needed for security.

## 2. Ticket detail
- **Header:** ticket_number, status chip, priority, SLA countdown, created_at.
- **AI panel** (advisory, clearly labeled "מערכת"): `ai_summary`, `ai_tags`,
  `ai_urgency`; **duplicate banner** if `ai_duplicate_of` set or
  `find_duplicate_candidates` returns hits ("ייתכן שזו פנייה כפולה" + link).
  Never auto-act on AI output.
- **Conversation thread:** `messages` for this ticket, ordered by `created_at`,
  sender_type styling (family / staff / system / ai). Staff can add a note
  (`insert into messages`, sender_type `staff`).
- **Attachments:** list from `attachments`; open via short-TTL signed URL.
- **Action bar:** change **status** (dropdown), **assign** (`assigned_to`), set
  **priority**, add note. Hide the completed/closed options unless the user is
  staff (DB also enforces this — moving to completed/closed as a non-staff
  session raises an error).
- Changing status to a family-facing value automatically queues a WhatsApp
  update to the family (DB trigger → notify-dispatch) — surface a small "המשפחה
  תעודכן" hint.

## 3. Reports (managers/admins)
Bind each card to a `v_report_*` view (see `data-model.md`). Suggested layout:
- **KPI row:** total open (`v_report_status_counts`), SLA breach %
  (`v_report_sla_breach.breach_rate_pct`), avg resolution hours
  (`v_report_resolution_time`).
- **Charts:** open-vs-closed donut, tickets-by-month line, by-department bar,
  priority distribution, workload-per-staff bar.
- **Tables:** by-resident, by-apartment.
- Optional date-range control (filter `v_report_tickets_by_month` client-side).

## 4. Admin (administrators; some parts managers)
- **Residents / Apartments / Families** CRUD (+ `family_residents` links).
- **Services & SLAs:** edit `services.default_sla_hours` etc. — no deploy needed;
  new services are just rows.
- **Staff roles** (admin only): set `profiles.role` and `department_id`. Guardrail:
  a user can't change their own role (RLS enforces).
- **Settings:** key/value `settings` table.

## Cross-cutting
- **Language/RTL:** Hebrew primary, `dir="rtl"`.
- **Time to handle / SLA in DAYS:** `sla_hours` is stored in hours; always display
  it as **days** (`round(sla_hours / 24)`), and show the SLA countdown
  (`sla_due_at − now`) in days too. Never surface raw hours to users.
- **Status colors (suggested):** open=grey, assigned=blue, in_progress=indigo,
  waiting_for_information=amber, completed=green, closed=slate, cancelled=zinc,
  overdue=red.
- **Priority colors** (3 levels, 3 = highest): 3=red, 2=orange, 1=grey.
- **Empty/again:** all lists are RLS-filtered, so "no rows" can simply mean the
  user's scope is empty — not an error.
