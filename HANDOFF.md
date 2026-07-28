# Handoff / Current Status

> Context bridge between machines. Chat history does NOT sync across devices;
> this file + the repo (synced via Dropbox) carry everything you need.

## Where things stand

The full foundation is built and committed to this repo (see `README.md` index):
architecture, Supabase schema + functions/triggers + RLS, seed, WhatsApp flow,
AI prompts, n8n workflow design + starter JSON, dashboard/API doc, ops doc.

**The SQL migrations have NOT yet been run against a live Postgres.** That is the
immediate next task.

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
2. Implement the `wa-inbound` n8n State Machine node (transition table in
   `docs/03-whatsapp-flow.md`) + attach ticket-INSERT / OpenAI / notify branches.
3. Build the `notify-dispatch`, `sla-sweep`, `wa-verify` workflows.
4. Write report views `v_report_*` (`docs/06-dashboard-and-api.md`).
5. Build Base44 dashboard screens.
6. pgTAP tests (`docs/07-testing-deploy-ops.md`).
