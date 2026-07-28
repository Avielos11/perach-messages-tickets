-- ============================================================================
-- Kfar Perach Ticketing — 0014 RLS for the new reference tables
--
-- ticket_statuses (0010), divisions (0012) and perach_staff (0013) were created
-- without RLS. Supabase's default privileges give anon/authenticated full CRUD,
-- so without RLS anyone with the public anon key could WRITE them. Enable RLS:
-- readable by anyone via the API (they are dropdown reference data), writable
-- only by admin/manager. This is what makes them safe for Base44 to read.
--
-- down: alter table ... disable row level security; drop the policies.
-- ============================================================================

alter table ticket_statuses enable row level security;
alter table divisions        enable row level security;
alter table perach_staff      enable row level security;

-- Read: open (reference lists for dropdowns).
create policy ref_read_statuses  on ticket_statuses for select using (true);
create policy ref_read_divisions on divisions        for select using (true);
create policy ref_read_staff     on perach_staff      for select using (true);

-- Write: admin/manager only (no policy => denied for everyone else, even with
-- the table-level grants).
create policy ref_write_statuses  on ticket_statuses for all
  using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_divisions on divisions for all
  using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_staff     on perach_staff for all
  using (is_admin_or_manager()) with check (is_admin_or_manager());
