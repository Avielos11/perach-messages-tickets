# Database tests (pgTAP)

Behavioural tests for the schema, functions, triggers, and RLS posture.

## Run

```bash
./scripts/run-pgtap.sh
```

The runner reads the connection from `.env`, ensures the `pgtap` extension, and
executes every `NN-*.sql` file. Each file wraps itself in `BEGIN … ROLLBACK`, so
**the database is never mutated** — safe to run against any environment. Exit
code is non-zero if any assertion fails.

Under the Supabase CLI you can instead use `supabase test db` (same files).

## Coverage

| File | What it locks down |
|---|---|
| `01-ticket-numbering.sql` | `KP-YYYY-NNNNNN` format, +1 increment, per-year reset to `000001` |
| `02-sla-audit.sql` | auto-number on insert, SLA derived from service, `sla_due_at` math, system-actor audit row |
| `03-status-guard.sql` | **family/AI/system can never complete or close a ticket**; staff actions stamp `first_response_at` / `resolved_at` |
| `04-overdue-sweep.sql` | `mark_overdue_tickets()` flips only breached *open* tickets and queues an escalation notification |
| `05-rls.sql` | RLS enabled on all 15 tables, `audit_log` immutable to app roles, role/department helper logic behind ticket policies |

## Notes

- `auth.uid()` is simulated by setting `request.jwt.claim.sub`; `05` provisions
  throwaway `auth.users`/`profiles` rows (rolled back) to exercise the helper
  functions the RLS policies are built on.
- These tests caught two production-blocking bugs during initial bring-up: the
  `audit_row()` `::sender_type` cast, and the `audit_row()` `new.status`
  reference failing on tables without a `status` column.
