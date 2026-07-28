-- ============================================================================
-- Kfar Perach Ticketing — 0013 עובדי פרח (Perach staff reference list)
--
-- A simple, fetchable reference list of staff members
-- (GET /rest/v1/perach_staff?order=sort_order) — for dashboard dropdowns
-- (e.g. assignment) and future bot routing. Separate from `profiles`, which
-- are the authenticated dashboard users.
--
-- down: drop table if exists perach_staff;
-- ============================================================================

create table if not exists perach_staff (
  id         uuid primary key default gen_random_uuid(),
  full_name  text not null unique,
  role_title text,
  phone_e164 text,
  active     boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

insert into perach_staff(full_name, sort_order) values
  ('יפית ברגיג',  1),
  ('אסנת שבירו',  2),
  ('יהודה מלצר',  3)
on conflict (full_name) do nothing;

grant select on perach_staff to authenticated, anon;
