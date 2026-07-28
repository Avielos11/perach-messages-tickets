-- ============================================================================
-- Kfar Perach Ticketing — 0003 Row Level Security
--
-- Model:
--   * Families never connect to Postgres. n8n uses the service_role key, which
--     BYPASSES RLS; family-scoping is enforced in n8n by phone number.
--   * Staff connect via Base44 with a per-user JWT (auth.uid()). The policies
--     below govern that access. Default-deny: enabling RLS with no matching
--     policy blocks the row.
-- ============================================================================

alter table apartments        enable row level security;
alter table residents         enable row level security;
alter table families          enable row level security;
alter table family_residents  enable row level security;
alter table departments       enable row level security;
alter table services          enable row level security;
alter table profiles          enable row level security;
alter table tickets           enable row level security;
alter table messages          enable row level security;
alter table attachments       enable row level security;
alter table notifications     enable row level security;
alter table audit_log         enable row level security;
alter table wa_sessions       enable row level security;
alter table settings          enable row level security;
alter table ticket_counters   enable row level security;

-- ---------------------------------------------------------------------------
-- Reference data: any authenticated staff may read; only admin/manager write.
-- ---------------------------------------------------------------------------
create policy ref_read_apartments  on apartments  for select using (is_staff());
create policy ref_read_residents   on residents   for select using (is_staff());
create policy ref_read_families    on families    for select using (is_staff());
create policy ref_read_famres      on family_residents for select using (is_staff());
create policy ref_read_departments on departments for select using (is_staff());
create policy ref_read_services    on services    for select using (is_staff());

create policy ref_write_apartments on apartments  for all using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_residents  on residents   for all using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_families   on families    for all using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_famres     on family_residents for all using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_depts      on departments for all using (is_admin_or_manager()) with check (is_admin_or_manager());
create policy ref_write_services   on services    for all using (is_admin_or_manager()) with check (is_admin_or_manager());

-- ---------------------------------------------------------------------------
-- Profiles: a user sees own row; admin/manager see all; admin manages roles.
-- ---------------------------------------------------------------------------
create policy profiles_self_read on profiles for select
  using (id = auth.uid() or is_admin_or_manager());
create policy profiles_self_update on profiles for update
  using (id = auth.uid())
  with check (id = auth.uid() and role = current_role_name());  -- can't change own role
create policy profiles_admin_all on profiles for all
  using (current_role_name() = 'administrator')
  with check (current_role_name() = 'administrator');

-- ---------------------------------------------------------------------------
-- Tickets: visibility by role/department; write by dept staff & managers.
-- ---------------------------------------------------------------------------
create policy tickets_select on tickets for select using (
  is_admin_or_manager()
  or current_role_name() = 'viewer'
  or (current_role_name() in ('clinic','health_professional')
      and department_id = current_department())
);

create policy tickets_update on tickets for update using (
  is_admin_or_manager()
  or (current_role_name() in ('clinic','health_professional')
      and department_id = current_department())
) with check (
  is_admin_or_manager()
  or (current_role_name() in ('clinic','health_professional')
      and department_id = current_department())
);

-- Staff-created (dashboard) tickets.
create policy tickets_insert on tickets for insert with check (
  is_admin_or_manager()
  or (current_role_name() in ('clinic','health_professional')
      and department_id = current_department())
);

-- ---------------------------------------------------------------------------
-- Messages / attachments follow the parent ticket's visibility.
-- ---------------------------------------------------------------------------
create policy messages_select on messages for select using (
  exists (select 1 from tickets t where t.id = messages.ticket_id)
);
create policy messages_insert on messages for insert with check (is_staff());

create policy attachments_select on attachments for select using (
  exists (select 1 from tickets t where t.id = attachments.ticket_id)
);
create policy attachments_write on attachments for all using (is_staff()) with check (is_staff());

-- ---------------------------------------------------------------------------
-- Notifications & audit: managers/admins read; nobody edits audit.
-- ---------------------------------------------------------------------------
create policy notifications_read on notifications for select using (is_admin_or_manager());
create policy audit_read on audit_log for select using (is_admin_or_manager());
-- (No insert/update/delete policies on audit_log for app roles => immutable.
--  Trigger inserts run as SECURITY DEFINER and bypass RLS.)

-- ---------------------------------------------------------------------------
-- Settings: admin/manager read+write.
-- ---------------------------------------------------------------------------
create policy settings_rw on settings for all using (is_admin_or_manager()) with check (is_admin_or_manager());

-- wa_sessions & ticket_counters: no staff policies => only service_role
-- (n8n) touches them. Left default-deny for authenticated users on purpose.
