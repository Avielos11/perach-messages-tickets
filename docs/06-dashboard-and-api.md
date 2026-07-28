# Base44 Dashboard & API

## API surface

There is **no bespoke backend server**. The "API" is:

1. **Supabase auto REST/GraphQL** (PostgREST) over the tables, gated by RLS —
   consumed by Base44 with the logged-in user's JWT.
2. **Postgres RPC** (`SECURITY DEFINER` functions) for privileged operations:
   `mark_overdue_tickets()`, `find_duplicate_candidates()`, `next_ticket_number()`.
3. **n8n webhooks** for event ingress/egress (WhatsApp in, notifications out,
   Base44 status-change hook).

### Key endpoints (PostgREST, RLS-scoped)

| Method | Path | Who | Notes |
|---|---|---|---|
| GET | `/rest/v1/tickets?...` | staff | filter/sort/paginate; RLS limits rows |
| PATCH | `/rest/v1/tickets?id=eq.{id}` | dept staff / mgr | status, assignee, priority |
| GET | `/rest/v1/messages?ticket_id=eq.{id}` | staff | conversation |
| POST | `/rest/v1/messages` | staff | staff note / reply draft |
| GET | Storage signed URL | staff | attachment access, short TTL |
| POST | `/rest/v1/rpc/find_duplicate_candidates` | staff | duplicate hints |

Contract detail for each column is the schema in `supabase/migrations/0001_schema.sql`.
Generate a typed client with `supabase gen types typescript` and commit to
`base44/types.ts` for type safety in the dashboard.

## Base44 dashboard

Connect Base44 to the external Supabase project (URL + anon key); users sign in
with Supabase Auth so their JWT carries the role → RLS applies automatically.

### Screens
- **Tickets list** — server-side pagination; columns: number, resident, dept,
  service, priority, status (color chip), assignee, SLA countdown, created.
  Filters: status, department, priority, assignee, date range, overdue-only.
  Search: ticket number, resident name, free-text (trigram on `description`).
- **Ticket detail** — header (number/status/SLA), AI panel (summary, tags,
  urgency, duplicate banner, "generate suggested reply"), conversation thread,
  attachments (signed URLs), action bar (change status, assign, set priority,
  add note). Status control hides `completed/closed` for non-staff and always
  requires a staff session (DB also enforces this).
- **Reports** — see below.
- **Admin** — residents/apartments/families CRUD, services & SLA config, staff
  roles (admin only), settings.

### Reports & charts (from SQL views)
| Report | Source |
|---|---|
| Open vs closed | count by status |
| Avg SLA / resolution time | `avg(resolved_at - created_at)` |
| First response time | `avg(first_response_at - created_at)` |
| Tickets by month | `date_trunc('month', created_at)` |
| Tickets by department / resident / apartment | group-by |
| Priority distribution | group-by priority |
| Professional workload | group-by `assigned_to`, status open |
| SLA breach rate | share with `status='overdue'` or `resolved_at > sla_due_at` |

Ship these as Postgres **views** (`v_report_*`) so both Base44 and any BI tool
read the same numbers. Managers/admins only (RLS on the views' base tables).

## Notification templates (WhatsApp + email)

Family-facing WhatsApp messages sent proactively (outside the 24h window) must be
pre-approved **message templates** in Meta Business Manager. Register at least:
`ticket_created`, `ticket_status_update`, `ticket_needs_info`, `ticket_completed`.
Staff/manager notifications go by Gmail SMTP (`ticket_assigned`, `ticket_overdue`,
`ticket_escalated`). Bodies map from `docs/03-whatsapp-flow.md`.
