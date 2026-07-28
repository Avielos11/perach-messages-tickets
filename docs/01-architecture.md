# Kfar Perach — WhatsApp Ticketing System · Architecture

> Residential facility for adults with autism and intellectual disabilities.
> Families open structured tickets over WhatsApp; staff resolve them from a dashboard.

## 1. Design principles

1. **Deterministic flow, AI on the edges.** The menu (department → service → resident → priority) is a deterministic state machine using WhatsApp *interactive list/button* messages. AI only processes the free-text description and attachments. Rationale: families of this population need a predictable, low-friction UI; we never want an LLM to *drive* the conversation or make routing the sole source of truth. AI **advises**, humans decide.
2. **State lives in Postgres, not in n8n.** n8n workflows are stateless integration glue. All conversation state is a row in `wa_sessions`. This makes the bot restart-safe, horizontally scalable, and testable without n8n.
3. **Two trust zones.**
   - *Family zone*: no direct DB access. n8n acts on their behalf using the Supabase **service role**, scoping every operation by the WhatsApp-verified phone number.
   - *Staff zone*: Base44 dashboard → Supabase with a **per-user JWT**; Row Level Security enforces role permissions in the database itself.
4. **Never auto-close, never decide medically.** Enforced in three places: AI system prompt, n8n workflow (no status transition to `Closed`/`Completed` without a staff actor), and a DB trigger that rejects family/AI-actor closes.
5. **Audit everything that mutates a ticket.** Append-only `audit_log` written by triggers, not application code, so it cannot be bypassed.

## 2. High-level architecture

```mermaid
flowchart LR
    F[Family on WhatsApp] -->|messages| MetaAPI[WhatsApp Business Cloud API]
    MetaAPI -->|webhook| N8N[n8n Orchestration]
    N8N -->|read/write state + tickets| SB[(Supabase Postgres)]
    N8N -->|classify / summarize| OpenAI[OpenAI API]
    N8N -->|upload media| Storage[Supabase Storage]
    N8N -->|send replies / templates| MetaAPI
    N8N -->|overdue reminders| Cron[n8n Scheduler]

    Staff[Staff / Manager] -->|login JWT| Base44[Base44 Dashboard]
    Base44 -->|RLS-scoped queries| SB
    Base44 -->|signed URLs| Storage
    N8N -->|notifications| Gmail[Gmail SMTP]
    N8N -->|notifications| MetaAPI

    subgraph Supabase
      SB
      Storage
      Auth[Supabase Auth]
    end
    Base44 --> Auth
```

## 3. Component responsibilities

| Component | Responsibility | Not responsible for |
|---|---|---|
| **WhatsApp Cloud API** | Transport: inbound messages, media, interactive menus, template sends | Business logic |
| **n8n** | Webhook handling, state-machine transitions, calling OpenAI, writing tickets, notifications, scheduled SLA checks | Storing conversation state, authz decisions (delegated to Postgres) |
| **Supabase Postgres** | System of record, ticket numbering, RLS authz, audit, SLA computation, business rules via triggers | Talking to WhatsApp |
| **Supabase Storage** | Attachments (images/PDF/Word/medical docs), private bucket, signed URLs | — |
| **OpenAI** | Summarize, classify, urgency, keywords, entities, duplicate hints, suggested reply | Any autonomous action; final routing decision |
| **Base44** | Staff dashboard: list/search/filter, ticket detail, status updates, reports/charts | Family-facing UI |
| **Gmail SMTP** | Email notifications to staff/managers | — |

## 4. Conversation orchestration (why a state machine, not a chatbot)

```mermaid
stateDiagram-v2
    [*] --> Welcome
    Welcome --> ChooseDepartment
    ChooseDepartment --> ChooseService
    ChooseService --> IdentifyResident
    IdentifyResident --> Relationship
    Relationship --> Priority
    Priority --> Description
    Description --> Attachment
    Attachment --> AIProcess
    AIProcess --> ConfirmSummary
    ConfirmSummary --> Created: user confirms
    ConfirmSummary --> Description: user edits
    Created --> [*]
```

Each transition reads `wa_sessions.current_step` + the inbound payload and writes the next step atomically. A session expires after 30 min of inactivity (`expires_at`); a new inbound message after expiry restarts at `Welcome` while preserving a link to the phone's known family record.

## 5. Alternatives considered

| Decision | Chosen | Alternative | Why |
|---|---|---|---|
| Conversation engine | n8n + Postgres state | Flowise/Rasa/LLM agent | Deterministic, auditable, no hallucinated routing; staff can reason about every branch |
| Ticket numbers | Counter table + trigger (`KP-YYYY-NNNNNN`) | Postgres `SEQUENCE` | Sequences don't reset per year and leak gaps on rollback; counter table gives clean, gap-minimal, per-year numbering |
| Family authz | Service-role in n8n, scoped by phone | Give families Supabase Auth accounts | Families won't manage passwords; phone is already verified by WhatsApp |
| Staff authz | Postgres RLS by role | App-layer checks in Base44 | Enforced in the DB; can't be bypassed by a buggy frontend or a second client |
| Media | Supabase Storage private bucket + signed URLs | Store bytes in DB / public bucket | Cheap, scalable, privacy-preserving for medical docs |

## 6. Roles & permissions (summary — enforced by RLS, see `docs/02-database.md`)

| Role | Tickets visible | Can update status | Can assign | Admin |
|---|---|---|---|---|
| `administrator` | all | yes | yes | full |
| `manager` | all | yes | yes | reports, staff |
| `clinic` | dept = Clinic | yes (own dept) | within dept | no |
| `health_professional` | dept = Health Professionals | yes (own dept) | within dept | no |
| `family` | (WhatsApp only, no dashboard) | no | no | no |
| `viewer` | all (read-only) | no | no | no |

## 7. Security posture

- **RLS on every table**, default-deny; policies per role (see `0003_rls.sql`).
- **Least data**: store medical *free text* the family typed, not structured clinical records. AI summary is advisory metadata.
- **Attachments**: private bucket, access only via short-lived signed URLs minted for authorized staff; audit each mint.
- **Secrets**: WhatsApp token, OpenAI key, service-role key live in n8n credentials / environment, never in the repo. See `.env.example`.
- **Audit log**: append-only, trigger-written, immutable to application roles.
- **PII in transit**: never place resident data in URL query strings (notifications link to ticket by opaque UUID/number only).
- **Retention**: configurable purge of closed tickets' attachments after N months (`settings` key `attachment_retention_months`).

## 8. Environments & deploy (detail in `docs/07-deployment.md`)

`dev` → `staging` → `prod`, each its own Supabase project + n8n instance + WhatsApp number. Schema changes flow through `supabase/migrations` in Git. n8n workflows are exported as JSON in `n8n/workflows` and imported per environment.
