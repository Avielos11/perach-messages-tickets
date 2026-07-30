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
| **Database** | Migrations `0001`–`0020` applied to the live project; pgTAP suite green (`supabase/tests/`, 36 assertions). |
| **wa-inbound** | Full conversation → ticket (incl. caller, division/apartment lists, image). Verified live end-to-end. |
| **wa-verify** | Meta webhook GET handshake. ⚠️ shares path `wa` with wa-inbound — see the path-conflict note under n8n. |
| **notify-dispatch** | Drains the outbox (staff email + family WhatsApp) via `dispatch_prepare()`; **real-time** via a DB webhook (`0009`), daily 08:00 as a safety net. |
| **sla-sweep** | Calls `mark_overdue_tickets()`, daily 08:00. |
| **wa-media** | Downloads a WhatsApp image → private Storage bucket → signed URL on the `attachments` row. Working end-to-end. |
| **Base44 dashboard** | Live against Supabase (reads/writes via the **service_role**). Status, assignee (from `perach_staff`), staff→family WhatsApp reply, and attachment images all working. |
| **Remaining** | Register proactive WhatsApp templates in Meta; attach OpenAI enrichment; permanent WhatsApp System-User token; move off the n8n Cloud trial. |

Several production-blocking bugs were found and fixed during bring-up and are
covered by tests — e.g. two in `audit_row()` (`0002`): a missing `::sender_type`
cast and a `new.status` reference on tables without a `status` column.

> **Security note:** Base44 currently writes via the **service_role** (bypasses
> RLS, no `auth.uid()`), so the status guard was relaxed to trust that role
> (`0015`) and audit rows log `system`. For proper per-user attribution, switch
> Base44 to Supabase Auth so writes carry the user's JWT.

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
                      0012 divisions + apartments · 0013 perach_staff ·
                      0014 reference-table RLS · 0015 whatsapp reply + guard relax ·
                      0016 assignee (perach_staff) + reply in thread ·
                      0017 reply "תשובה:" prefix · 0018 combined status+reply msg ·
                      0019 attachment media pipeline · 0020 attachment url
supabase/seed.sql     Departments, services, settings, storage bucket
supabase/tests/       pgTAP database tests (run ./scripts/run-pgtap.sh)
n8n/workflows/        wa-verify · wa-inbound · notify-dispatch · sla-sweep · wa-media
n8n/wa-inbound.*.js/.sql   Paste-ready code for the wa-inbound State Machine / Load Menus / Build Confirmation nodes
base44/               Dashboard spec: README, data-model, screens, types.ts, build-prompts
scripts/run-pgtap.sh  Test runner
.env.example          All required secrets (copy to .env, never commit)
```

---

## Database

### Apply migrations
Everything through `0020` is already applied to the live project. To (re)apply
elsewhere or after a reset, run `0001` → … → `0020` then `seed.sql`, in order.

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
  called by wa-inbound at confirm (`0005`, extended through `0019`: caller,
  division/apartment, `attachment_media_id`).
- `dispatch_prepare(int)` / `mark_notification_result(...)` — notification outbox
  (`0006`).
- `mark_overdue_tickets()` — SLA sweep; escalates without changing status
  (`0010`; "overdue" is derived, not a status).
- `queue_family_update` trigger — one combined family WhatsApp message on staff
  status change and/or a `whatsapp_reply_message` reply, prefixed `תשובה:`
  (`0018`); replies also land in the `messages` thread.
- **Real-time hooks** (`pg_net`): notification insert → pings `notify-dispatch`
  (`0009`); ticket insert with an image → pings `wa-media` (`0019`). URLs live in
  `settings`.
- Reference lists fetchable via PostgREST: `ticket_statuses`, `divisions`,
  `apartments`, `departments`, `services`, `perach_staff`.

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
4. **`wa-media`**: the same WhatsApp Header-Auth credential on Get Media URL /
   Download Media; the **service_role key** in the Authorization+apikey headers of
   Upload to Storage and Sign URL; a Postgres credential on Insert Attachment.
5. **Publish** each workflow.

The five workflows:
- **wa-verify** — Meta GET verification handshake.
- **wa-inbound** — conversation state machine → `create_ticket_from_draft()`.
- **notify-dispatch** — outbox → Gmail/WhatsApp; triggered **real-time** by the DB
  webhook (`0009`) plus a daily 08:00 safety net.
- **sla-sweep** — `mark_overdue_tickets()`, daily 08:00.
- **wa-media** — WhatsApp image → Storage → signed URL on the attachment; triggered
  real-time by the DB (`0019`).

`notify-dispatch`/`sla-sweep` run **daily at 08:00** to fit the n8n Cloud trial
quota (real-time dispatch still fires via the webhook) — raise the schedule once
off the trial.

> **Path conflict:** `wa-verify` (GET) and `wa-inbound` (POST) both use path `wa`.
> This n8n instance routes by path only, so only one can own it. Keep `wa-inbound`
> active; activate `wa-verify` only when Meta needs to (re)verify the callback.
> If a webhook stops receiving, toggle the workflow off/on to re-register it.

> The whole wa-inbound conversation lives in the single **State Machine** Code
> node. To change the flow, replace just that node's code with
> [`n8n/wa-inbound.state-machine.js`](n8n/wa-inbound.state-machine.js) — no
> re-import, so credentials survive. n8n Cloud can't use `$env`; put real values in
> the nodes/credentials. n8n also treats each `{{ }}` in a Postgres Query-Parameter
> field as a separate parameter — build compound values (paths) in SQL, not the field.

### Conversation flow
welcome → **caller name** (+phone) → department → service → resident →
**division list (חטיבה)** → **apartment list** → relationship → priority →
description → **image** → confirm → ticket. Idempotent on
`wa_sessions.last_wa_message_id`. An attached image is downloaded and stored by
`wa-media`; expected handling time is shown to the family in **days**.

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

**Assignee ("אחראי")** — `tickets.assigned_staff_id` → `perach_staff` (עובדי פרח),
a fetchable staff list (`0013`/`0016`). (`assigned_to` → `profiles` is legacy.)

**Staff → family reply** — set `tickets.whatsapp_reply_message`; the DB adds it to
the `messages` thread and sends the family a WhatsApp message prefixed `תשובה:`.
If the status changed in the same save, it's **one combined message** (`0018`).

**Attachments** — a family image is stored in the private `ticket-attachments`
bucket at `ticket_id/media_id`; the `attachments` row carries a long-lived signed
`url` that Base44 renders as an external `<img>`.

**Security** — RLS default-deny on every table · append-only audit log · private
attachment bucket with signed URLs · anon key + JWT model for Base44 (currently
service_role — see the security note in *Current status*) · no PII in URLs · role
matrix in [`docs/01-architecture.md`](docs/01-architecture.md).

---

## Credentials (`.env`, gitignored — never commit)
- Supabase **DB password** / `SUPABASE_DB_URL` — migrations & n8n DB nodes.
- `SUPABASE_ANON_KEY` — Base44 (browser-safe with RLS).
- `SUPABASE_SERVICE_ROLE_KEY` — n8n `wa-media` (Storage upload + URL signing) and
  Base44 writes. Bypasses RLS — keep server-side, never in a browser.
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
