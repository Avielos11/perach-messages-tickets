-- ============================================================================
-- Kfar Perach Ticketing — 0002 functions & triggers
-- ============================================================================

-- ---------------------------------------------------------------------------
-- Role helpers (used by RLS in 0003). SECURITY DEFINER to read profiles
-- without recursive RLS.
-- ---------------------------------------------------------------------------
create or replace function current_role_name()
returns app_role
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid();
$$;

create or replace function current_department()
returns uuid
language sql stable security definer set search_path = public as $$
  select department_id from profiles where id = auth.uid();
$$;

create or replace function is_staff()
returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select role in ('administrator','manager','clinic','health_professional','viewer')
     from profiles where id = auth.uid()), false);
$$;

create or replace function is_admin_or_manager()
returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select role in ('administrator','manager') from profiles where id = auth.uid()),
    false);
$$;

-- ---------------------------------------------------------------------------
-- updated_at maintenance
-- ---------------------------------------------------------------------------
create or replace function set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

create trigger trg_residents_updated   before update on residents   for each row execute function set_updated_at();
create trigger trg_families_updated     before update on families    for each row execute function set_updated_at();
create trigger trg_profiles_updated     before update on profiles    for each row execute function set_updated_at();
create trigger trg_tickets_updated      before update on tickets     for each row execute function set_updated_at();
create trigger trg_wa_sessions_updated  before update on wa_sessions for each row execute function set_updated_at();

-- ---------------------------------------------------------------------------
-- Sequential ticket number:  KP-YYYY-NNNNNN, resets each calendar year.
-- Atomic via upsert with row-level locking on ticket_counters.
-- ---------------------------------------------------------------------------
create or replace function next_ticket_number()
returns text
language plpgsql security definer set search_path = public as $$
declare
  y   int := extract(year from now())::int;
  seq bigint;
begin
  insert into ticket_counters(year, last_value)
    values (y, 1)
  on conflict (year)
    do update set last_value = ticket_counters.last_value + 1
  returning last_value into seq;

  return format('KP-%s-%s', y, lpad(seq::text, 6, '0'));
end $$;

create or replace function tickets_before_insert()
returns trigger language plpgsql as $$
begin
  if new.ticket_number is null then
    new.ticket_number := next_ticket_number();
  end if;

  -- Resolve SLA from the service catalogue if not explicitly provided.
  if new.sla_hours is null and new.service_id is not null then
    select default_sla_hours into new.sla_hours from services where id = new.service_id;
  end if;
  if new.sla_hours is not null and new.sla_due_at is null then
    new.sla_due_at := new.created_at + make_interval(hours => new.sla_hours);
  end if;
  return new;
end $$;

create trigger trg_tickets_before_insert
  before insert on tickets for each row execute function tickets_before_insert();

-- ---------------------------------------------------------------------------
-- Status lifecycle guards + timestamp bookkeeping.
--   * families / AI may never move a ticket to completed/closed.
--   * completed/closed require a staff actor (auth.uid() present).
--   * stamp first_response_at / resolved_at / closed_at.
-- ---------------------------------------------------------------------------
create or replace function tickets_status_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status then

    if new.status in ('completed','closed') and auth.uid() is null then
      raise exception 'Tickets can only be completed/closed by an authenticated staff member';
    end if;

    if new.status = 'completed' and new.resolved_at is null then
      new.resolved_at := now();
    end if;
    if new.status = 'closed' and new.closed_at is null then
      new.closed_at := now();
    end if;
    if new.status = 'cancelled' and new.closed_at is null then
      new.closed_at := now();
    end if;
  end if;

  -- First staff touch on the ticket.
  if new.first_response_at is null and auth.uid() is not null
     and new.status in ('assigned','in_progress','waiting_for_information') then
    new.first_response_at := now();
  end if;

  return new;
end $$;

create trigger trg_tickets_status_guard
  before update on tickets for each row execute function tickets_status_guard();

-- ---------------------------------------------------------------------------
-- Audit log (append-only). Captures actor from auth.uid().
-- ---------------------------------------------------------------------------
create or replace function audit_row()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_before jsonb;
  v_after  jsonb;
  v_action text;
begin
  if tg_op = 'INSERT' then
    v_before := null; v_after := to_jsonb(new); v_action := 'INSERT';
  elsif tg_op = 'UPDATE' then
    v_before := to_jsonb(old); v_after := to_jsonb(new);
    -- Compare via jsonb so this trigger works on tables without a `status`
    -- column (profiles/residents/attachments); only `tickets` has one.
    v_action := case when (v_after->>'status') is distinct from (v_before->>'status')
                     then 'status_change' else 'UPDATE' end;
  elsif tg_op = 'DELETE' then
    v_before := to_jsonb(old); v_after := null; v_action := 'DELETE';
  end if;

  insert into audit_log(actor_id, actor_type, action, entity_type, entity_id, before, after)
  values (
    auth.uid(),
    (case when auth.uid() is null then 'system' else 'staff' end)::sender_type,
    v_action, tg_table_name,
    coalesce((v_after->>'id')::uuid, (v_before->>'id')::uuid),
    v_before, v_after
  );
  return coalesce(new, old);
end $$;

create trigger trg_audit_tickets     after insert or update or delete on tickets     for each row execute function audit_row();
create trigger trg_audit_residents   after insert or update or delete on residents   for each row execute function audit_row();
create trigger trg_audit_profiles    after insert or update or delete on profiles    for each row execute function audit_row();
create trigger trg_audit_attachments after insert or update or delete on attachments for each row execute function audit_row();

-- ---------------------------------------------------------------------------
-- Overdue sweep: called by n8n scheduler (or pg_cron). Flips breached,
-- still-open tickets to 'overdue' and queues an escalation notification.
-- Returns the number of tickets flipped.
-- ---------------------------------------------------------------------------
create or replace function mark_overdue_tickets()
returns int
language plpgsql security definer set search_path = public as $$
declare v_count int;
begin
  with breached as (
    update tickets
       set status = 'overdue'
     where sla_due_at is not null
       and sla_due_at < now()
       and status in ('open','assigned','waiting_for_information','in_progress')
    returning id, ticket_number, assigned_to, family_id
  )
  insert into notifications(ticket_id, recipient_type, recipient_ref, channel, template, payload)
  select id, 'staff', null, 'email', 'ticket_overdue',
         jsonb_build_object('ticket_number', ticket_number)
    from breached;
  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- ---------------------------------------------------------------------------
-- Duplicate-detection helper: candidate open tickets for the same resident
-- with similar description (trigram similarity). AI makes the final call.
-- ---------------------------------------------------------------------------
create or replace function find_duplicate_candidates(
  p_resident_id uuid, p_description text, p_limit int default 5)
returns table(id uuid, ticket_number text, similarity real, status ticket_status)
language sql stable security definer set search_path = public as $$
  select t.id, t.ticket_number,
         similarity(t.description, p_description) as similarity, t.status
    from tickets t
   where t.resident_id = p_resident_id
     and t.status not in ('closed','cancelled','completed')
     and similarity(t.description, p_description) > 0.3
   order by similarity desc
   limit p_limit;
$$;

-- ---------------------------------------------------------------------------
-- Auto-provision a profile row when a staff auth user is created.
-- ---------------------------------------------------------------------------
create or replace function handle_new_auth_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, email, full_name, role)
  values (new.id, new.email, new.raw_user_meta_data->>'full_name', 'viewer')
  on conflict (id) do nothing;
  return new;
end $$;

create trigger trg_on_auth_user_created
  after insert on auth.users for each row execute function handle_new_auth_user();
