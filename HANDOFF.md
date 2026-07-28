# Handoff / Current Status

> Context bridge between machines. Chat history does NOT sync across devices;
> this file + the repo (synced via Dropbox) carry everything you need.

## Where things stand

The full foundation is built and committed to this repo (see `README.md` index):
architecture, Supabase schema + functions/triggers + RLS, seed, WhatsApp flow,
AI prompts, n8n workflow design + starter JSON, dashboard/API doc, ops doc.

**DONE (2026-07-28):** Migrations `0001`–`0003` + `seed.sql` applied to the live
Supabase project (`prtuelodedeghyxgqkvr`, ap-southeast-2) and verified — ticket
numbering, seed counts, RLS, and the guarded insert all pass. Report views
(`0004_report_views.sql`, ten `v_report_*` views) applied and smoke-tested.
Connection uses the **IPv4 Session pooler** (`aws-0-ap-southeast-2.pooler.supabase.com:5432`,
user `postgres.<ref>`) — the direct `db.<ref>` host is IPv6-only and unreachable here.
Migrations now run through `0007`. `0007` changed **priority to 3 levels**
(3 = highest, 1 = lowest, default 1; previously 1–5 with 1 = urgent) — the
constraint, default, and `create_ticket_from_draft` escalation (now `priority = 3`)
were updated together, and docs/base44/n8n were brought in line.

pgTAP test suite added under `supabase/tests/` (run `./scripts/run-pgtap.sh`) —
36 assertions, all green.

Two production-blocking bugs found & fixed en route (both in `audit_row()`,
`0002`): (1) needed a `::sender_type` cast — was blocking *all* inserts on
audited tables; (2) referenced `new.status` on `profiles`/`residents`/
`attachments`, which have no `status` column — was blocking *all* updates on
those tables. Both now covered by tests.

## Next task: connect to Supabase and apply migrations

On the Windows machine there was no psql / supabase CLI / docker / node, and no
Postgres driver — which blocked execution. Ubuntu likely has better tooling.

### Option A — Supabase CLI (preferred)
```bash
# install if needed:  https://supabase.com/docs/guides/cli
supabase --version
cd kfar-perach-tickets
supabase login
supabase link --project-ref <YOUR_PROJECT_REF>
supabase db push            # applies supabase/migrations/0001..0003
psql "$SUPABASE_DB_URL" -f supabase/seed.sql   # or run seed via Studio SQL editor
```

### Option B — psql directly (no CLI)
```bash
export DBURL="postgresql://postgres:<PASSWORD>@db.<REF>.supabase.co:5432/postgres"
psql "$DBURL" -f supabase/migrations/0001_schema.sql
psql "$DBURL" -f supabase/migrations/0002_functions_triggers.sql
psql "$DBURL" -f supabase/migrations/0003_rls.sql
psql "$DBURL" -f supabase/seed.sql
```

### Option C — Supabase Studio (zero local tooling)
Paste each migration file, in order (0001 → 0002 → 0003 → seed), into the
Studio SQL Editor and run.

## After applying — verify

```sql
-- ticket numbering works and resets per year
select next_ticket_number();                -- expect KP-2026-000001
-- seed loaded
select key, name_he from departments;       -- מרפאה / מקצועות הבריאות
select count(*) from services;              -- 13
-- RLS is on
select relname, relrowsecurity from pg_class
 where relname in ('tickets','profiles','residents');  -- all true
-- guard: creating a ticket auto-numbers + sets SLA
insert into tickets(department_id, description)
  values ((select id from departments where key='clinic'), 'test')
  returning ticket_number, sla_due_at;
```

Then delete the test ticket. If all pass, the DB foundation is verified.

## Credentials needed (never commit these)
- Supabase **project ref** + **DB password** (or full `SUPABASE_DB_URL`) — for migrations.
- `SUPABASE_SERVICE_ROLE_KEY` — for n8n only.
- `SUPABASE_ANON_KEY` — for Base44.
Copy `.env.example` → `.env` and fill in. `.env` is gitignored.

## Remaining work after DB is live (in order)
1. Register WhatsApp message templates in Meta Business Manager.
2. ~~Implement the `wa-inbound` n8n State Machine~~ — **DONE** (`n8n/workflows/wa-inbound.json`,
   14 nodes, full transition table). Ticket creation is via `create_ticket_from_draft()`
   (migration `0005`). **OpenAI enrichment still to attach** at the
   `attachment`→`confirm_summary` transition (advisory `ai_*` fields only).
   All 5 DB-node queries validated live; the 3 Code-node scripts need a first
   run in n8n to confirm (no local JS runtime to lint them here).
3. ~~`notify-dispatch`, `sla-sweep`, `wa-verify`~~ — **DONE**. `notify-dispatch.json`
   drains the outbox (Gmail SMTP + WhatsApp) via `dispatch_prepare()`/`mark_notification_result()`
   (migration `0006`); `sla-sweep.json` calls `mark_overdue_tickets()` every 15 min;
   `wa-verify.json` is the Meta GET handshake. Migration `0006` also adds the
   staff-status-hook trigger (auto-queues a family WhatsApp update on status change).
   **Still to wire in n8n:** Postgres creds on the DB nodes, an SMTP credential,
   a real From address, and (Cloud) real WhatsApp values instead of `$env`.
4. ~~Write report views `v_report_*`~~ — **DONE** (`supabase/migrations/0004_report_views.sql`).
5. ~~Build Base44 dashboard screens~~ — **SPEC DONE** (`base44/`: README, data-model,
   screens, types.ts, build-prompts). Actual build happens in Base44 against the
   live Supabase project (needs `SUPABASE_ANON_KEY`).
6. ~~pgTAP tests~~ — **DONE** (`supabase/tests/`, `scripts/run-pgtap.sh`). Extend
   with RLS row-visibility tests via real JWT once staff auth users exist.
