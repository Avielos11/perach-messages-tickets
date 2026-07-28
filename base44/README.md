# Base44 Dashboard — Setup

The staff dashboard for Kfar Perach. Base44 connects directly to the existing
Supabase project; there is **no separate backend**. Staff sign in with Supabase
Auth, and every query is already constrained by the Row Level Security defined in
`supabase/migrations/0003_rls.sql` — the dashboard cannot see or change anything
the signed-in user isn't allowed to.

## 1. Connect Base44 to Supabase

In Base44, add a **Supabase** data connection with:

| Field | Value |
|---|---|
| Project URL | `https://prtuelodedeghyxgqkvr.supabase.co` |
| Anon (public) key | `SUPABASE_ANON_KEY` from your `.env` (Supabase → Project Settings → API) |

Use the **anon key**, never the service-role key — the anon key is safe in a
browser because RLS enforces access per logged-in user. The service-role key
bypasses RLS and belongs only in n8n.

## 2. Authentication

- Enable **Supabase Auth** (email/password, or magic link) as the dashboard's
  sign-in.
- On first login a `profiles` row is auto-created with role `viewer`
  (`handle_new_auth_user` trigger). An **administrator** then sets each user's
  real role and `department_id` from the Admin screen.
- The signed-in user's JWT carries `sub` (their `auth.uid()`); RLS helper
  functions (`current_role_name()`, `current_department()`, `is_admin_or_manager()`)
  derive everything from their `profiles` row.

## 3. Roles → what they can see (already enforced by RLS)

| Role | Tickets visible | Writes |
|---|---|---|
| `administrator` | all | everything incl. staff roles |
| `manager` | all | all tickets, reference data, settings |
| `clinic` / `health_professional` | only their department's | their department's tickets |
| `viewer` | all (read-only) | none |
| `family` | — (families never use the dashboard; they use WhatsApp) | — |

You don't need to re-implement these rules in Base44 — build the UI as if the
user can see everything, and RLS returns only permitted rows. Do still **hide
controls** the user can't use (e.g. the status→completed/closed control for
non-staff) for a clean UX; the database is the backstop.

## 4. What to build against

- **Tables** (read/write per RLS): `tickets`, `messages`, `residents`,
  `apartments`, `families`, `family_residents`, `departments`, `services`,
  `profiles`, `settings`.
- **Report views** (read-only, already RLS-safe): the ten `v_report_*` views —
  see [`data-model.md`](data-model.md).
- **RPC** (Postgres functions): `find_duplicate_candidates(resident_id, description)`
  for the duplicate banner on ticket detail.

## 5. Files here

| File | Purpose |
|---|---|
| [`data-model.md`](data-model.md) | Entities, fields, and report views to bind to |
| [`screens.md`](screens.md) | Screen-by-screen specification |
| [`build-prompts.md`](build-prompts.md) | Copy-paste prompts for Base44's AI builder |
| [`types.ts`](types.ts) | TypeScript types for the core entities & enums |

> Regenerate `types.ts` from the live schema anytime with
> `supabase gen types typescript --project-id prtuelodedeghyxgqkvr > base44/types.ts`
> (the hand-written version here matches migrations `0001`–`0006`).
