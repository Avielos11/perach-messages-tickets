# Base44 Data Model

Bind Base44 entities to these Supabase tables and views. Column detail lives in
`supabase/migrations/0001_schema.sql`; this is the dashboard-facing subset.

## Core entities

### `tickets` (the center of everything)
| Field | Type | Notes |
|---|---|---|
| `id` | uuid | |
| `ticket_number` | text | `KP-YYYY-NNNNNN`, read-only (DB-generated) |
| `status` | text → `ticket_statuses.key` | new · in_progress · waiting_supplier · completed · cancelled (labels + rules in the `ticket_statuses` table; "overdue" is derived from `sla_due_at`, not a status) |
| `apartment_id` | uuid → `apartments` | chosen apartment (bot now selects it from a list by division) |
| `priority` | int 1–3 | 3 = highest urgency … 1 = lowest (default 1) |
| `channel` | enum | whatsapp · dashboard · email · phone |
| `resident_id` / `resident_name_raw` | uuid / text | linked resident, or free text the family typed |
| `caller_name` | text | the contact opening the request (שם הפונה) |
| `caller_phone` | text | the caller's WhatsApp number (snapshot; also on `families`) |
| `resident_division` | text | the resident's division / חטיבה (free text) |
| `apartment_raw` | text | apartment name or number as typed (free text) |
| `family_id` | uuid | |
| `department_id` | uuid | required |
| `service_id` | uuid | |
| `subject` / `description` | text | |
| `ai_summary` / `ai_urgency` / `ai_tags` / `ai_duplicate_of` | advisory | never authoritative — display, don't act automatically |
| `sla_hours` / `sla_due_at` | int / timestamptz | SLA countdown |
| `assigned_to` | uuid → profiles | |
| `first_response_at` / `resolved_at` / `closed_at` | timestamptz | stamped by triggers |
| `created_at` / `updated_at` | timestamptz | |

**Writes staff make:** `status`, `assigned_to`, `priority`, `service_id`,
`subject`. Status transitions to `completed`/`closed` require a staff session
(DB-enforced) — the trigger also stamps `resolved_at`/`closed_at` automatically.

### Reference / people
- `residents` — `full_name`, `apartment_id`, `date_of_birth`, `notes`, `active`
- `apartments` — `name`, `division`, `capacity`, `active`
- `families` — `full_name`, `phone_e164`, `email`, `preferred_lang`
- `family_residents` — link (`family_id`, `resident_id`, `relationship`, `is_primary`)
- `departments` — `key`, `name_he`, `name_en`, `sort_order`, `active`
- `services` — `department_id`, `key`, `name_he`, `default_sla_hours`, `active`
- `profiles` — `role`, `full_name`, `email`, `department_id`, `active` (admin-managed)

### Conversation
- `messages` — `ticket_id`, `sender_type`, `body`, `created_at` (the thread)
- `attachments` — `ticket_id`, `storage_path`, `file_name`, `mime_type` — serve
  via **signed URLs** from the private Storage bucket (short TTL)

## Report views (read-only, RLS-safe)

Bind the **Reports** screen to these — never re-aggregate in the client.

| View | Columns | Chart |
|---|---|---|
| `v_report_status_counts` | status, ticket_count | Open vs closed (donut/bar) |
| `v_report_priority_distribution` | priority, ticket_count | Priority mix |
| `v_report_tickets_by_month` | month, opened, resolved | Trend (line) |
| `v_report_by_department` | department_name, total, open_count, overdue_count | By department (bar) |
| `v_report_by_resident` | resident_name, total, open_count | By resident (table) |
| `v_report_by_apartment` | apartment_name, total, open_count | By apartment (bar) |
| `v_report_resolution_time` | department_name, resolved_count, avg_resolution_hours | Avg resolution |
| `v_report_first_response` | department_name, responded_count, avg_first_response_hours | First response |
| `v_report_workload` | staff_name, open_count, overdue_count | Workload per staff |
| `v_report_sla_breach` | with_sla, breached, breach_rate_pct | SLA breach KPI |

## RPC

- `find_duplicate_candidates(p_resident_id uuid, p_description text, p_limit int)`
  → `{id, ticket_number, similarity, status}` — for the duplicate banner on the
  ticket-detail screen.

## Lookup tables (fetch for dropdowns via PostgREST)

Read these read-only reference tables directly for form dropdowns — they are the
single source of truth, so no hard-coding:

| Table | Endpoint | Use |
|---|---|---|
| `ticket_statuses` | `GET /rest/v1/ticket_statuses?order=sort_order` | status dropdown (`key` + `name_he`; `is_open`, `requires_staff`) |
| `departments` | `GET /rest/v1/departments?order=sort_order` | department dropdown |
| `services` | `GET /rest/v1/services?department_id=eq.{id}` | services for a department |
| `divisions` | `GET /rest/v1/divisions?order=sort_order` | division dropdown |
| `apartments` | `GET /rest/v1/apartments?division_id=eq.{id}&order=name` | apartments in a division |
| `perach_staff` | `GET /rest/v1/perach_staff?order=sort_order` | "אחראי" (assignee) dropdown → write `tickets.assigned_staff_id` |

**Attachments:** read `attachments` for the ticket; each row's **`url`** is a ready
long-lived signed URL — render it as an external `<img src>` (for `image/*`
`mime_type`) and open-link `href`, not an internal app route.

## Enum reference

See [`types.ts`](types.ts) for exact string values of every enum
(`ticket_status`, `app_role`, `ticket_channel`, `sender_type`,
`notification_status`).
