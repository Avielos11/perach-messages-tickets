# n8n Workflows

n8n is thin integration glue. Business rules live in Postgres; n8n orchestrates
transport, AI calls, and notifications. Five workflows:

| # | Workflow | Trigger | Purpose |
|---|---|---|---|
| 1 | `wa-inbound` | Webhook (WhatsApp) | Drive the conversation state machine; create tickets |
| 2 | `wa-verify` | Webhook GET | Meta webhook verification handshake |
| 3 | `notify-dispatch` | Schedule (30s) / DB event | Drain `notifications` outbox → WhatsApp/Gmail |
| 4 | `sla-sweep` | Schedule (every 15 min) | Call `mark_overdue_tickets()`, escalate |
| 5 | `staff-status-hook` | **DB trigger** (`0006`) | On staff status change → queue family WhatsApp notification (no n8n workflow needed) |

## 1. `wa-inbound` (core)

**Built:** `n8n/workflows/wa-inbound.json` (14 nodes). The deterministic state
machine lives in a Code node; ticket creation at the confirm step calls the
`create_ticket_from_draft()` DB function (which also queues the department/manager
notifications). Idempotency is by `wa_sessions.last_wa_message_id`. OpenAI
enrichment is not yet attached — it plugs in at the `attachment`→`confirm_summary`
transition and only writes advisory `ai_*` fields.

```mermaid
flowchart TD
  A[Webhook: POST /wa] --> B{Dedupe wa_message_id?}
  B -- seen --> Z[200 OK, stop]
  B -- new --> C[Upsert wa_sessions by phone]
  C --> D{current_step?}
  D --> E[Apply payload → draft, compute next_step]
  E --> F{next_step = ai_process?}
  F -- no --> G[Send next interactive message] --> Z
  F -- yes --> H[SQL: find_duplicate_candidates]
  H --> I[OpenAI: analyze request JSON]
  I --> J[Validate JSON schema]
  J --> K[Send confirm_summary card] --> Z
  D --> L{step = confirm & button = confirm?}
  L -- yes --> M[INSERT ticket + messages + attachment]
  M --> N[Send ticket_number confirmation]
  N --> O[Queue notifications: assigned dept, manager if P<=1]
  O --> P[Clear wa_sessions.draft, step=welcome] --> Z
```

**Key nodes**
- *Webhook* → respond `200` immediately (Meta requires <5s); heavy work continues
  async via the "Respond to Webhook" node early.
- *Postgres* nodes use the **service_role** credential (bypasses RLS). All family
  scoping is by `phone_e164` from the verified WhatsApp payload.
- *HTTP Request* → WhatsApp Graph API `POST /{phone_number_id}/messages`.
- *OpenAI* node with JSON mode; *Function* node validates and clamps output.
- *Idempotency*: first node checks `messages.wa_message_id`; store it on every
  inbound.

## 2. `wa-verify`
GET handler returning `hub.challenge` when `hub.verify_token` matches
`WHATSAPP_VERIFY_TOKEN`. One node.

## 3. `notify-dispatch`
Calls `select * from dispatch_prepare(50)` — a DB function that atomically claims
a batch of pending notifications (via a `claimed_at` stamp, auto-requeue after
10 min), resolves recipients (department staff + managers for email, family phone
for WhatsApp), and returns a rendered Hebrew subject/body. Routes each row by
`channel` (Gmail SMTP vs WhatsApp), then reports back with
`mark_notification_result(id, ok, error)`. Respect WhatsApp's 24h window: use
approved templates for family notifications sent proactively.
**Built:** `n8n/workflows/notify-dispatch.json`.

## 4. `sla-sweep`
`select mark_overdue_tickets();` every 15 min. Then select tickets overdue longer
than `escalate_after_hours_overdue` and queue a manager escalation notification.

## 5. `staff-status-hook` (implemented as a DB trigger)
Implemented in `0006` as a Postgres `AFTER UPDATE` trigger
(`queue_family_status_notification`) that writes a family WhatsApp row to
`notifications` whenever a ticket's status changes — so the family gets the mapped
message from `docs/03-whatsapp-flow.md` with no separate n8n workflow. The daily
`notify-dispatch` run then delivers it.

## Error handling (all workflows)
- Wrap external calls in n8n's *Error Trigger* workflow → write to a
  `workflow_errors` log + alert email to admin.
- Retries: 3× exponential backoff on 429/5xx from WhatsApp/OpenAI.
- Every workflow is **idempotent**: safe to re-run on the same payload.

Export each workflow to `n8n/workflows/*.json` and commit. Built and committed:
`wa-verify.json`, `wa-inbound.json` (full state machine → `create_ticket_from_draft`),
`notify-dispatch.json`, and `sla-sweep.json`. On n8n Cloud, replace `$env.*`
references in the WhatsApp/SMTP nodes with real values (Cloud can't set env vars),
and set Postgres credentials on the DB nodes. `notify-dispatch`/`sla-sweep` run
daily at 08:00 to fit the trial execution quota — increase the frequency once off
the trial.
