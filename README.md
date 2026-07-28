# Kfar Perach — WhatsApp Ticketing System

Production ticketing for **Kfar Perach**, a residential facility for adults with
autism and intellectual disabilities. Families open structured requests over
WhatsApp; the system routes them to the right department, tracks SLAs, notifies
staff and families, and lets staff resolve and report from a dashboard.

> **Design stance:** deterministic conversation flow, AI advisory only. The system
> **never** auto-closes tickets and **never** makes medical decisions — enforced in
> the workflow *and* a database trigger. Business rules live in Postgres; n8n is
> thin transport glue.

This README is the single source of truth for architecture and current status.

---

## Current status

**Live Supabase project:** `prtuelodedeghyxgqkvr` (region `ap-southeast-2`).
Connect over the **IPv4 session pooler** — `aws-0-ap-southeast-2.pooler.supabase.com:5432`,
user `postgres.prtuelodedeghyxgqkvr` — because the direct `db.<ref>` host is
IPv6-only.

| Area | Status |
|---|---|
| **Database** | Migrations `0001`–`0008` applied to the live project and verified by pgTAP (`supabase/tests/`, 36 assertions green). |
| **wa-inbound** | Full conversation state machine → creates tickets via `create_ticket_from_draft()`. Verified end-to-end with a real WhatsApp ticket. |
| **wa-verify** | Meta webhook GET handshake — built. |
| **notify-dispatch** | Drains the outbox (staff email + family WhatsApp) via `dispatch_prepare()` — built; runs daily 08:00. |
| **sla-sweep** | Calls `mark_overdue_tickets()` — built; runs daily 08:00. |
| **Base44 dashboard** | Spec + build prompts in `base44/`; built in Base44 against Supabase. |
| **Remaining** | Register WhatsApp message templates in Meta; attach OpenAI enrichment to `wa-inbound`; move off the n8n Cloud trial (then raise the workflow frequency); a permanent WhatsApp token. |

Two production-blocking bugs were found and fixed during bring-up (both in
`audit_row()`, `0002`) and are now covered by tests: a missing `::sender_type`
cast (blocked all inserts on audited tables) and a `new.status` reference on
tables without a `status` column (blocked all updates on profiles/residents/
attachments).

---

## Stack

| Layer | Tech |
|---|---|
| Messaging | WhatsApp Business Cloud API (Meta) |
| Orchestration | n8n (Cloud) |
| Database / Auth / Storage | Supabase (Postgres + RLS) |
| AI | OpenAI (`gpt-4o-mini` / `gpt-4o`) — not yet wired |
| Dashboard | Base44 |
| Email | Gmail SMTP |
| VCS | GitHub |

## Architecture at a glance

```
Family ─WhatsApp─► Meta Cloud API ─webhook─► n8n ─► Supabase (Postgres+RLS)
                                              │        ▲   ▲
                                              ├─► OpenAI (classify/summarize)*
                                              ├─► Supabase Storage (attachments)
                                              └─► Gmail / WhatsApp (notifications)
Staff ─login─► Base44 ─RLS-scoped JWT─► Supabase          (* not yet wired)
```

Full detail: [`docs/01-architecture.md`](docs/01-architecture.md).

## Repository layout

```
docs/                 Architecture & specs (read in order 01 → 07)
supabase/migrations/  0001 schema · 0002 functions/triggers · 0003 RLS ·
                      0004 report views · 0005 create_ticket_from_draft ·
                      0006 notification dispatch · 0007 priority (3 levels) ·
                      0008 caller/location fields · 0009 real-time dispatch webhook ·
                      0010 status reference table · 0011 default SLA 14 days ·
                      0012 divisions + apartments
supabase/seed.sql     Departments, services, settings, storage bucket
supabase/tests/       pgTAP database tests (run ./scripts/run-pgtap.sh)
n8n/workflows/        wa-verify · wa-inbound · notify-dispatch · sla-sweep
n8n/wa-inbound.state-machine.js   The wa-inbound State Machine node's code (for pasting)
base44/               Dashboard spec: README, data-model, screens, types.ts, build-prompts
scripts/run-pgtap.sh  Test runner
.env.example          All required secrets (copy to .env, never commit)
```

---

## Database

### Apply migrations
Everything through `0008` is already applied to the live project. To (re)apply
elsewhere or after a reset, run `0001` → … → `0008` then `seed.sql`, in order.

**Supabase CLI:**
```bash
supabase link --project-ref prtuelodedeghyxgqkvr
supabase db push
```

**psql (no CLI)** — use the session-pooler host:
```bash
export PGPASSWORD='<DB password>'
CONN="-h aws-0-ap-southeast-2.pooler.supabase.com -p 5432 -U postgres.prtuelodedeghyxgqkvr -d postgres"
for f in supabase/migrations/0*.sql supabase/seed.sql; do
  psql $CONN -v ON_ERROR_STOP=1 -f "$f"; done
```

**Supabase Studio** — paste each file into the SQL Editor in order (zero tooling).

### Test
```bash
./scripts/run-pgtap.sh          # 36 assertions; safe (each test rolls back)
```

### Verify by hand
```sql
select next_ticket_number();                         -- KP-2026-000001 form
select count(*) from services;                       -- 13
select relrowsecurity from pg_class where relname='tickets';  -- t
```

### Key DB objects
- `next_ticket_number()` — atomic `KP-YYYY-NNNNNN`, resets per year (`0002`).
- `create_ticket_from_draft(jsonb, uuid)` — atomic ticket + notification queue,
  called by wa-inbound at confirm (`0005`, extended in `0007`/`0008`).
- `dispatch_prepare(int)` / `mark_notification_result(...)` — notification outbox
  (`0006`).
- `mark_overdue_tickets()` — SLA sweep (`0002`).
- `queue_family_status_notification` trigger — auto-queues a family WhatsApp
  update on staff status change (`0006`, the "staff-status-hook").

---

## n8n workflows

Import each `n8n/workflows/*.json`. After import you must wire, because secrets
and credential IDs never travel in the export:

1. **Postgres credential** on every DB node — host/port/user above, DB `postgres`,
   your DB password, SSL on.
2. **WhatsApp** (`Send *` HTTP nodes): on n8n **Cloud**, `$env` is unavailable —
   put the real phone-number ID in the URL, and the token in a **Header Auth
   credential** (`Authorization: Bearer <token>`) shared across all three send
   nodes so a token refresh is a one-place edit. WhatsApp test tokens expire in
   ~24h; use a **System User** token for stability.
3. **SMTP credential** + a real From address on `notify-dispatch`'s Send Email.
4. **Publish** each workflow. `wa-verify` (GET) and `wa-inbound` (POST) share path
   `wa` and coexist.

`notify-dispatch` and `sla-sweep` are set to **daily at 08:00** to fit the n8n
Cloud trial quota — raise the frequency once off the trial.

> The whole wa-inbound conversation lives in the single **State Machine** Code
> node. To change the flow, replace just that node's code with
> [`n8n/wa-inbound.state-machine.js`](n8n/wa-inbound.state-machine.js) — no
> re-import, so credentials survive.

### Conversation flow
welcome → **caller name** → department → service → resident → **division (חטיבה)**
→ **apartment** → relationship → priority → description → attachment → confirm →
ticket. Idempotent on `wa_sessions.last_wa_message_id`.

---

## Base44 dashboard

Connect Base44 directly to Supabase — **one source of truth, no data copy/sync.**
Use the **anon** key (RLS makes it browser-safe), Supabase Auth for login (JWT
carries the role → RLS applies), and PostgREST for CRUD. Enable Supabase Realtime
on `tickets`/`messages` so WhatsApp-created tickets appear live. First login
creates a `viewer` profile; promote your admin:
```sql
update profiles set role='administrator' where email='<you>';
```
Full guide, data model, screen specs, `types.ts`, and paste-ready build prompts
are in [`base44/`](base44/README.md).

---

## Domain rules

**Ticket numbering** — `KP-YYYY-NNNNNN`, sequential, resets each calendar year
(`next_ticket_number()`).

**Statuses** — 5, data-driven in the `ticket_statuses` table (fetch via
`GET /rest/v1/ticket_statuses`): `new` (חדשה) · `in_progress` (בטיפול) ·
`waiting_supplier` (ממתינה לספק חיצוני) · `completed` (הושלמה) · `cancelled`
(בוטלה). `completed`/`cancelled` require an authenticated **staff** actor
(DB-enforced). "Overdue" is **derived** from `sla_due_at`, not a status.

**SLA** — every ticket defaults to **14 days** (336h); a service can override.

**Priority** — 3 levels: **3 = highest**, 1 = lowest (default 1). Priority 3
escalates to a manager.

**Divisions & apartments** — structured reference data (`divisions`,
`apartments.division_id`); the bot offers apartments filtered by the chosen
division. Fetch via `GET /rest/v1/divisions` and
`/rest/v1/apartments?division_id=eq.{id}`.

**Security** — RLS default-deny on every table · append-only audit log · private
attachment bucket with signed URLs · service-role confined to n8n · anon key +
per-user JWT for Base44 · no PII in URLs · role matrix in
[`docs/01-architecture.md`](docs/01-architecture.md).

---

## Credentials (`.env`, gitignored — never commit)
- Supabase **DB password** / `SUPABASE_DB_URL` — migrations & n8n DB nodes.
- `SUPABASE_ANON_KEY` — Base44 (browser-safe with RLS).
- `SUPABASE_SERVICE_ROLE_KEY` — n8n only (bypasses RLS); not needed for the
  current Postgres-connection workflows.
- WhatsApp `WHATSAPP_PHONE_NUMBER_ID` / token / verify token; OpenAI key; Gmail
  SMTP user + app password.

Copy `.env.example` → `.env` and fill in.

## Documentation index
1. Architecture → [`docs/01-architecture.md`](docs/01-architecture.md)
2–3. Database → [`supabase/migrations/`](supabase/migrations/) (inline rationale)
4. n8n workflows → [`docs/05-n8n-workflows.md`](docs/05-n8n-workflows.md)
5. WhatsApp flow → [`docs/03-whatsapp-flow.md`](docs/03-whatsapp-flow.md)
6. AI prompts → [`docs/04-ai-prompts.md`](docs/04-ai-prompts.md)
7–8. Dashboard & API → [`docs/06-dashboard-and-api.md`](docs/06-dashboard-and-api.md)
9–12. Testing, deploy, monitoring, maintenance → [`docs/07-testing-deploy-ops.md`](docs/07-testing-deploy-ops.md)
