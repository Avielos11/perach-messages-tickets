-- ============================================================================
-- Kfar Perach Ticketing — 0012 divisions + apartments (structured, fetchable)
--
-- Reference data the WhatsApp bot and dashboard read via PostgREST
-- (GET /rest/v1/divisions, /rest/v1/apartments?division_id=eq.<id>):
--   רותם         → דירות 13–18
--   סביון        → דירות 7–12
--   כלנית        → דירות 1–6, סיעודית, דיורית
--   שלוחות       → דירת האצ"ל, דירת הגר"א א', דירת הגר"א ב'
--   דיור בקהילה  → בזלת, רעות
--
-- create_ticket_from_draft() now also stores the chosen apartment_id.
--
-- down: drop the divisions table, apartments.division_id, and restore
--       create_ticket_from_draft from 0008.
-- ============================================================================

create table if not exists divisions (
  id         uuid primary key default gen_random_uuid(),
  name_he    text not null unique,
  sort_order int  not null default 0,
  active     boolean not null default true
);

insert into divisions(name_he, sort_order) values
  ('רותם', 1), ('סביון', 2), ('כלנית', 3), ('שלוחות', 4), ('דיור בקהילה', 5)
on conflict (name_he) do nothing;

alter table apartments add column if not exists division_id uuid references divisions(id);
create unique index if not exists uq_apartments_div_name on apartments(division_id, name);

-- Numbered apartments -------------------------------------------------------
insert into apartments(name, division, division_id)
select 'דירה ' || g, d.name_he, d.id from divisions d, generate_series(13,18) g where d.name_he = 'רותם'
union all
select 'דירה ' || g, d.name_he, d.id from divisions d, generate_series(7,12)  g where d.name_he = 'סביון'
union all
select 'דירה ' || g, d.name_he, d.id from divisions d, generate_series(1,6)   g where d.name_he = 'כלנית'
on conflict (division_id, name) do nothing;

-- Named apartments ----------------------------------------------------------
insert into apartments(name, division, division_id)
select v.name, d.name_he, d.id
from divisions d
join (values
  ('כלנית',      'סיעודית'),
  ('כלנית',      'דיורית'),
  ('שלוחות',     'דירת האצ"ל'),
  ('שלוחות',     'דירת הגר"א א'''),
  ('שלוחות',     'דירת הגר"א ב'''),
  ('דיור בקהילה','בזלת'),
  ('דיור בקהילה','רעות')
) v(div, name) on v.div = d.name_he
on conflict (division_id, name) do nothing;

grant select on divisions to authenticated, anon;
-- (apartments already granted to authenticated/anon by Supabase defaults)

-- create_ticket_from_draft(): also persist the chosen apartment_id -----------
create or replace function create_ticket_from_draft(
  p_draft     jsonb,
  p_family_id uuid default null
)
returns table(ticket_id uuid, ticket_number text, sla_hours int, department_name text)
language plpgsql security definer set search_path = public as $$
declare
  v_dept        uuid := (p_draft->>'department_id')::uuid;
  v_priority    int  := coalesce((p_draft->>'priority')::int, 1);
  v_caller_name text := nullif(p_draft->>'caller_name', '');
  v_id          uuid;
begin
  if v_dept is null then
    raise exception 'create_ticket_from_draft: draft.department_id is required';
  end if;

  insert into tickets(
    family_id, department_id, service_id, resident_id, resident_name_raw,
    relationship, priority, description, channel, ai_summary,
    caller_name, caller_phone, resident_division, apartment_raw, apartment_id
  ) values (
    p_family_id, v_dept,
    nullif(p_draft->>'service_id', '')::uuid,
    nullif(p_draft->>'resident_id', '')::uuid,
    nullif(p_draft->>'resident_name_raw', ''),
    nullif(p_draft->>'relationship', ''),
    v_priority,
    coalesce(nullif(p_draft->>'description', ''), '(ללא תיאור)'),
    'whatsapp',
    nullif(p_draft->>'ai_summary', ''),
    v_caller_name,
    nullif(p_draft->>'caller_phone', ''),
    nullif(p_draft->>'resident_division', ''),
    nullif(p_draft->>'apartment_raw', ''),
    nullif(p_draft->>'apartment_id', '')::uuid
  )
  returning id into v_id;

  if v_caller_name is not null and p_family_id is not null then
    update families set full_name = coalesce(nullif(full_name, ''), v_caller_name)
     where id = p_family_id;
  end if;

  insert into notifications(ticket_id, recipient_type, channel, template, payload)
  values (v_id, 'staff', 'email', 'ticket_assigned',
          jsonb_build_object('ticket_id', v_id, 'department_id', v_dept));

  if v_priority >= 3 then
    insert into notifications(ticket_id, recipient_type, channel, template, payload)
    values (v_id, 'staff', 'email', 'ticket_escalated',
            jsonb_build_object('ticket_id', v_id, 'reason', 'urgent'));
  end if;

  return query
    select t.id, t.ticket_number, t.sla_hours,
           (select name_he from departments where id = v_dept)
      from tickets t where t.id = v_id;
end $$;
