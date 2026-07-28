# Kfar Perach — WhatsApp Ticketing System

Production-ready ticketing for **Kfar Perach**, a residential facility for adults
with autism and intellectual disabilities. Families open structured requests over
WhatsApp; the system classifies them with AI, routes them to the right department,
tracks SLAs, and lets staff resolve and report from a dashboard.

> **Design stance:** deterministic conversation flow, AI advisory only. The system
> **never** auto-closes tickets and **never** makes medical decisions — enforced in
> the AI prompt, the workflow, *and* a database trigger.

## Stack

| Layer | Tech |
|---|---|
| Messaging | WhatsApp Business Cloud API (Meta) |
| Orchestration | n8n |
| Database / Auth / Storage | Supabase (Postgres + RLS) |
| AI | OpenAI (`gpt-4o-mini` / `gpt-4o`) |
| Dashboard | Base44 |
| Email | Gmail SMTP |
| VCS / CI | GitHub |

## Architecture at a glance

```
Family ─WhatsApp─► Meta Cloud API ─webhook─► n8n ─► Supabase (Postgres+RLS)
                                              │        ▲   ▲
                                              ├─► OpenAI (classify/summarize)
                                              ├─► Supabase Storage (attachments)
                                              └─► Gmail / WhatsApp (notifications)
Staff ─login─► Base44 ─RLS-scoped JWT─► Supabase
```

Full detail: [`docs/01-architecture.md`](docs/01-architecture.md).

## Repository layout

```
docs/                 Architecture & specs (read in order 01 → 07)
supabase/migrations/  0001 schema · 0002 functions/triggers · 0003 RLS ·
                      0004 report views · 0005 create_ticket_from_draft ·
                      0006 notification dispatch · 0007 priority (3 levels)
supabase/seed.sql     Departments, services, settings, storage bucket
supabase/tests/       pgTAP database tests (run ./scripts/run-pgtap.sh)
n8n/workflows/        wa-verify · wa-inbound · notify-dispatch · sla-sweep
base44/               Dashboard spec: README, data-model, screens, types.ts, build-prompts
.env.example          All required secrets (copy to .env, never commit)
```

## Build status

- **Database** — migrations `0001`–`0007` applied to the live Supabase project and
  verified by a pgTAP suite (`supabase/tests/`, `./scripts/run-pgtap.sh`).
- **Workflows** — `wa-verify`, `wa-inbound` (full conversation → ticket),
  `notify-dispatch` (staff email + family WhatsApp), and `sla-sweep` are built as
  importable JSON. Ticket creation and notification dispatch run through Postgres
  functions (`create_ticket_from_draft`, `dispatch_prepare`).
- **Dashboard** — Base44 spec + build prompts in `base44/`; built against Supabase.
- **Remaining** — register WhatsApp message templates in Meta; attach OpenAI
  enrichment to `wa-inbound`.

## Documentation index (the 12 deliverables)

1. High-level architecture → [`docs/01-architecture.md`](docs/01-architecture.md)
2–3. Database & Supabase schema → [`supabase/migrations/`](supabase/migrations/) + inline rationale
4. n8n workflows → [`docs/05-n8n-workflows.md`](docs/05-n8n-workflows.md)
5. WhatsApp flows → [`docs/03-whatsapp-flow.md`](docs/03-whatsapp-flow.md)
6. AI prompts → [`docs/04-ai-prompts.md`](docs/04-ai-prompts.md)
7. Base44 dashboard → [`docs/06-dashboard-and-api.md`](docs/06-dashboard-and-api.md)
8. APIs → [`docs/06-dashboard-and-api.md`](docs/06-dashboard-and-api.md)
9–12. Testing, deployment, monitoring, maintenance → [`docs/07-testing-deploy-ops.md`](docs/07-testing-deploy-ops.md)

## Quick start (dev)

```bash
cp .env.example .env            # fill in secrets
supabase start                  # local Postgres + Studio
supabase db reset               # applies migrations 0001–0007 + seed
./scripts/run-pgtap.sh          # run the database tests (green = healthy)
# import n8n/workflows/*.json into your n8n instance
# point a WhatsApp test number's webhook at n8n /webhook/wa
```

> No Supabase CLI? Apply migrations directly with `psql` against
> `SUPABASE_DB_URL` (use the IPv4 **session pooler** host, e.g.
> `aws-0-<region>.pooler.supabase.com:5432`, if the direct `db.<ref>` host is
> IPv6-only). See `HANDOFF.md`.

## Ticket numbering
`KP-YYYY-NNNNNN`, sequential, resets each calendar year — generated atomically by
`next_ticket_number()` (see `supabase/migrations/0002_functions_triggers.sql`).

## Status lifecycle
`open → assigned → waiting_for_information → in_progress → completed → closed`
(plus `cancelled`, `overdue`). Transitions to `completed`/`closed` require an
authenticated staff actor (DB-enforced).

## Security highlights
RLS default-deny on every table · append-only audit log · private attachment
bucket with signed URLs · service-role confined to n8n · no PII in URLs · role
matrix in [`docs/01-architecture.md`](docs/01-architecture.md).
