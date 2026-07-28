# Testing, Deployment, Monitoring, Maintenance

## Testing

| Layer | Tool | What |
|---|---|---|
| Database | **pgTAP** in `supabase/tests/` | ticket-number uniqueness & per-year reset; RLS (family/AI cannot close; dept staff can't see other dept); SLA computation; audit rows written; overdue sweep flips only breached open tickets |
| RLS matrix | `supabase test db` | run as each role via `set local role` / JWT claims; assert allowed/denied |
| n8n workflows | Exported JSON + n8n test webhooks | replay recorded WhatsApp payloads; assert state transitions & idempotency (same `wa_message_id` twice → one ticket) |
| AI | Golden-set fixtures | 30+ real-style Hebrew requests → assert schema-valid JSON, urgency sanity, safety_flag on danger phrases |
| E2E | Staging WhatsApp number | full family journey → ticket → staff status change → family notification |

Minimum gates in CI: migrations apply cleanly on a fresh DB, pgTAP green, n8n
JSON validates, TypeScript types compile.

```
supabase db reset            # applies 0001..0003 + seed
supabase test db             # pgTAP
```

## Deployment

Three environments, each isolated: `dev`, `staging`, `prod`.

```mermaid
flowchart LR
  Dev[Local / dev Supabase] --> PR[GitHub PR + CI]
  PR --> Stg[Staging: supabase db push + n8n import]
  Stg --> Prod[Prod: supabase db push + n8n import]
```

- **Schema**: `supabase migration new` → commit → `supabase db push` per env
  (CI on merge to `main` deploys to staging; tagged release → prod). Never edit
  the DB by hand in staging/prod.
- **n8n**: export workflows to `n8n/workflows/*.json`, import per env; secrets in
  n8n credentials, not JSON.
- **WhatsApp**: separate phone number per env; webhook URL points at that env's
  n8n; verify token per env.
- **Base44**: point at the env's Supabase URL/anon key.
- **Rollback**: forward-only migrations; keep a `down` note in each migration's
  header; DB PITR (Supabase) for emergencies.

## Monitoring

| Signal | Source | Alert |
|---|---|---|
| Webhook errors / latency | n8n execution log + Error Trigger workflow | email admin on failure |
| Notifications stuck `pending` | `select count(*) from notifications where status='pending' and created_at < now()-interval '10 min'` | alert |
| Overdue backlog | `sla-sweep` output | daily digest to managers |
| DB health | Supabase dashboard (CPU, connections, slow queries) | Supabase alerts |
| OpenAI errors / cost | token log table | budget alert |
| Failed AI validation | tickets tagged `ai_failed` | daily count |

Add a lightweight `/health` n8n webhook that checks DB connectivity and returns
200 for an external uptime monitor.

## Maintenance

- **Backups**: Supabase automated daily + PITR; test restore quarterly.
- **Retention**: scheduled job purges attachments of closed tickets older than
  `settings.attachment_retention_months`; ticket metadata retained per policy.
- **Secret rotation**: WhatsApp token, OpenAI key, service-role key on a schedule.
- **Access review**: quarterly review of `profiles.role` (esp. admin/manager).
- **Service catalogue**: managers edit `services`/SLAs via the admin screen — no
  deploy needed.
- **Runbooks**: keep short runbooks for "WhatsApp token expired", "webhook down",
  "notifications backlog", "AI outage → fall back to family-chosen routing".

## Extensibility (future modules)

New departments/services are **data**, not code (`departments`/`services` rows),
so Maintenance, Psychiatry, Food, Transportation, Laundry, Social Work, etc. add
without schema change. Deeper modules (knowledge base, document management,
mobile app) attach as new tables + workflows around the same ticket core, reusing
the resident/family/audit/notification foundation.
