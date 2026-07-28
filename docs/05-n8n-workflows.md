# n8n Workflows

n8n is thin integration glue. Business rules live in Postgres; n8n orchestrates
transport, AI calls, and notifications. Five workflows:

| # | Workflow | Trigger | Purpose |
|---|---|---|---|
| 1 | `wa-inbound` | Webhook (WhatsApp) | Drive the conversation state machine; create tickets |
| 2 | `wa-verify` | Webhook GET | Meta webhook verification handshake |
| 3 | `notify-dispatch` | Schedule (30s) / DB event | Drain `notifications` outbox → WhatsApp/Gmail |
| 4 | `sla-sweep` | Schedule (every 15 min) | Call `mark_overdue_tickets()`, escalate |
| 5 | `staff-status-hook` | Webhook from Base44 / DB trigger | On staff status change → queue family notification |

## 1. `wa-inbound` (core)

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
Poll `select * from notifications where status='pending' limit 50`. For each:
route by `channel` (WhatsApp template vs Gmail SMTP), send, then update
`status='sent', sent_at=now()` or `status='failed', error=...`. Respect WhatsApp's
24h window: use approved templates for family notifications sent proactively.

## 4. `sla-sweep`
`select mark_overdue_tickets();` every 15 min. Then select tickets overdue longer
than `escalate_after_hours_overdue` and queue a manager escalation notification.

## 5. `staff-status-hook`
Base44 calls an n8n webhook (or a Postgres `AFTER UPDATE` trigger writes to
`notifications`) when a ticket status changes, so the family gets the mapped
message from `docs/03-whatsapp-flow.md`.

## Error handling (all workflows)
- Wrap external calls in n8n's *Error Trigger* workflow → write to a
  `workflow_errors` log + alert email to admin.
- Retries: 3× exponential backoff on 429/5xx from WhatsApp/OpenAI.
- Every workflow is **idempotent**: safe to re-run on the same payload.

Export each workflow to `n8n/workflows/*.json` and commit. A starter for
`wa-inbound` is in `n8n/workflows/wa-inbound.starter.json`.
