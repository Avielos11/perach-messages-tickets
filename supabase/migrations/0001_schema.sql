-- ============================================================================
-- Kfar Perach Ticketing — 0001 schema
-- Core tables, enums, indexes. Functions/triggers in 0002, RLS in 0003.
-- ============================================================================

create extension if not exists "pgcrypto";      -- gen_random_uuid()
create extension if not exists "pg_trgm";        -- fuzzy search / duplicate hints

-- ---------------------------------------------------------------------------
-- Enums
-- ---------------------------------------------------------------------------
create type app_role as enum (
  'administrator', 'manager', 'clinic', 'health_professional', 'family', 'viewer'
);

create type ticket_status as enum (
  'open', 'assigned', 'waiting_for_information',
  'in_progress', 'completed', 'closed', 'cancelled', 'overdue'
);

create type ticket_channel as enum ('whatsapp', 'dashboard', 'email', 'phone');

create type sender_type as enum ('family', 'staff', 'system', 'ai');

create type notification_status as enum ('pending', 'sent', 'failed');

-- ---------------------------------------------------------------------------
-- Organisation reference data
-- ---------------------------------------------------------------------------
create table apartments (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,               -- e.g. "דירה 3"
  division    text,                         -- "אגף" / wing
  capacity    int,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

create table residents (
  id            uuid primary key default gen_random_uuid(),
  full_name     text not null,
  apartment_id  uuid references apartments(id) on delete set null,
  date_of_birth date,
  notes         text,
  active        boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index idx_residents_apartment on residents(apartment_id);
create index idx_residents_name_trgm on residents using gin (full_name gin_trgm_ops);

-- A "family" row is one contact person (a WhatsApp number).
create table families (
  id            uuid primary key default gen_random_uuid(),
  full_name     text,
  phone_e164    text not null unique,       -- +9725...
  email         text,
  preferred_lang text not null default 'he',
  active        boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index idx_families_phone on families(phone_e164);

-- A contact may relate to several residents, each with its own relationship.
create table family_residents (
  family_id    uuid not null references families(id) on delete cascade,
  resident_id  uuid not null references residents(id) on delete cascade,
  relationship text,                        -- parent / sibling / guardian ...
  is_primary   boolean not null default false,
  primary key (family_id, resident_id)
);

create table departments (
  id        uuid primary key default gen_random_uuid(),
  key       text not null unique,           -- 'clinic', 'health_professionals'
  name_he   text not null,
  name_en   text,
  active    boolean not null default true,
  sort_order int not null default 0
);

create table services (
  id                uuid primary key default gen_random_uuid(),
  department_id     uuid not null references departments(id) on delete cascade,
  key               text not null,          -- 'blood_tests', 'speech_therapy'
  name_he           text not null,
  name_en           text,
  default_sla_hours int not null default 72,
  active            boolean not null default true,
  sort_order        int not null default 0,
  unique (department_id, key)
);

-- ---------------------------------------------------------------------------
-- Users / staff.  profiles.id === auth.users.id (Supabase Auth)
-- ---------------------------------------------------------------------------
create table profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  role          app_role not null default 'viewer',
  full_name     text,
  email         text,
  phone_e164    text,
  department_id uuid references departments(id) on delete set null,
  active        boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index idx_profiles_dept on profiles(department_id);
create index idx_profiles_role on profiles(role);

-- ---------------------------------------------------------------------------
-- Tickets
-- ---------------------------------------------------------------------------
create table tickets (
  id                       uuid primary key default gen_random_uuid(),
  ticket_number            text unique,                    -- KP-2026-000001 (set by trigger)
  status                   ticket_status not null default 'open',
  priority                 int not null default 3 check (priority between 1 and 5),
  channel                  ticket_channel not null default 'whatsapp',

  resident_id              uuid references residents(id) on delete set null,
  resident_name_raw        text,                           -- what the family typed
  family_id                uuid references families(id) on delete set null,
  relationship             text,
  apartment_id             uuid references apartments(id) on delete set null,

  department_id            uuid not null references departments(id),
  service_id               uuid references services(id),

  subject                  text,
  description              text not null,                  -- family free text

  -- AI advisory fields (never authoritative)
  ai_summary               text,
  ai_category              text,
  ai_urgency               int check (ai_urgency between 1 and 5),
  ai_tags                  text[] not null default '{}',
  ai_recommended_dept_id   uuid references departments(id),
  ai_sentiment             text,                           -- positive/neutral/negative
  ai_duplicate_of          uuid references tickets(id),

  -- SLA
  sla_hours                int,
  sla_due_at               timestamptz,

  assigned_to              uuid references profiles(id) on delete set null,

  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  first_response_at        timestamptz,
  resolved_at              timestamptz,
  closed_at                timestamptz
);
create index idx_tickets_status      on tickets(status);
create index idx_tickets_department  on tickets(department_id);
create index idx_tickets_assigned    on tickets(assigned_to);
create index idx_tickets_resident    on tickets(resident_id);
create index idx_tickets_family      on tickets(family_id);
create index idx_tickets_created     on tickets(created_at desc);
create index idx_tickets_sla_due     on tickets(sla_due_at) where status not in ('completed','closed','cancelled');
create index idx_tickets_desc_trgm   on tickets using gin (description gin_trgm_ops);

-- ---------------------------------------------------------------------------
-- Conversation log
-- ---------------------------------------------------------------------------
create table messages (
  id            uuid primary key default gen_random_uuid(),
  ticket_id     uuid references tickets(id) on delete cascade,
  sender_type   sender_type not null,
  sender_id     uuid,                       -- profile id or family id (soft ref)
  channel       ticket_channel not null default 'whatsapp',
  body          text,
  wa_message_id text,                       -- WhatsApp message id (idempotency)
  created_at    timestamptz not null default now()
);
create index idx_messages_ticket on messages(ticket_id, created_at);
create unique index idx_messages_wa on messages(wa_message_id) where wa_message_id is not null;

-- ---------------------------------------------------------------------------
-- Attachments (bytes live in Supabase Storage; row is metadata)
-- ---------------------------------------------------------------------------
create table attachments (
  id           uuid primary key default gen_random_uuid(),
  ticket_id    uuid references tickets(id) on delete cascade,
  message_id   uuid references messages(id) on delete set null,
  storage_path text not null,               -- bucket path
  file_name    text,
  mime_type    text,
  size_bytes   bigint,
  uploaded_by  sender_type not null default 'family',
  created_at   timestamptz not null default now()
);
create index idx_attachments_ticket on attachments(ticket_id);

-- ---------------------------------------------------------------------------
-- Notifications outbox
-- ---------------------------------------------------------------------------
create table notifications (
  id             uuid primary key default gen_random_uuid(),
  ticket_id      uuid references tickets(id) on delete cascade,
  recipient_type sender_type not null,      -- family / staff
  recipient_ref  text,                       -- phone or email
  channel        ticket_channel not null,    -- whatsapp / email
  template       text,
  payload        jsonb not null default '{}',
  status         notification_status not null default 'pending',
  error          text,
  created_at     timestamptz not null default now(),
  sent_at        timestamptz
);
create index idx_notifications_status on notifications(status) where status = 'pending';

-- ---------------------------------------------------------------------------
-- Append-only audit log (written by triggers only)
-- ---------------------------------------------------------------------------
create table audit_log (
  id          bigint generated always as identity primary key,
  actor_id    uuid,                          -- auth.uid() or null (system)
  actor_type  sender_type not null default 'system',
  action      text not null,                 -- INSERT / UPDATE / status_change ...
  entity_type text not null,
  entity_id   uuid,
  before      jsonb,
  after       jsonb,
  created_at  timestamptz not null default now()
);
create index idx_audit_entity on audit_log(entity_type, entity_id, created_at);

-- ---------------------------------------------------------------------------
-- WhatsApp conversation state machine
-- ---------------------------------------------------------------------------
create table wa_sessions (
  id           uuid primary key default gen_random_uuid(),
  phone_e164   text not null unique,
  family_id    uuid references families(id) on delete set null,
  current_step text not null default 'welcome',
  draft        jsonb not null default '{}',  -- accumulates dept/service/resident/...
  last_wa_message_id text,
  expires_at   timestamptz not null default (now() + interval '30 minutes'),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index idx_wa_sessions_phone on wa_sessions(phone_e164);

-- ---------------------------------------------------------------------------
-- Per-year ticket counter (see next_ticket_number() in 0002)
-- ---------------------------------------------------------------------------
create table ticket_counters (
  year       int primary key,
  last_value bigint not null default 0
);

-- ---------------------------------------------------------------------------
-- Key/value settings
-- ---------------------------------------------------------------------------
create table settings (
  key         text primary key,
  value       jsonb not null,
  description text,
  updated_at  timestamptz not null default now()
);
