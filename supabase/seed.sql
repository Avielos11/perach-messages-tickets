-- ============================================================================
-- Kfar Perach Ticketing — seed reference data
-- Idempotent: safe to re-run.
-- ============================================================================

-- Departments -----------------------------------------------------------------
insert into departments (key, name_he, name_en, sort_order) values
  ('clinic',               'מרפאה',            'Clinic',              1),
  ('health_professionals', 'מקצועות הבריאות',  'Health Professionals', 2)
on conflict (key) do update set name_he = excluded.name_he, name_en = excluded.name_en;

-- Services --------------------------------------------------------------------
-- Clinic
insert into services (department_id, key, name_he, name_en, default_sla_hours, sort_order)
select d.id, s.key, s.name_he, s.name_en, s.sla, s.ord
from departments d
join (values
  ('appointment',    'תור רפואי',       'Medical appointment', 72,  1),
  ('blood_tests',    'בדיקות דם',       'Blood tests',         72,  2),
  ('prescription',   'מרשם',            'Prescription',        48,  3),
  ('psychiatry',     'פסיכיאטריה',      'Psychiatry',          96,  4),
  ('dental',         'טיפול שיניים',    'Dental',              120, 5),
  ('medical_summary','סיכום רפואי',     'Medical summary',     120, 6),
  ('other',          'אחר',             'Other',               96,  99)
) as s(key, name_he, name_en, sla, ord) on true
where d.key = 'clinic'
on conflict (department_id, key) do update
  set name_he = excluded.name_he, default_sla_hours = excluded.default_sla_hours;

-- Health Professionals
insert into services (department_id, key, name_he, name_en, default_sla_hours, sort_order)
select d.id, s.key, s.name_he, s.name_en, s.sla, s.ord
from departments d
join (values
  ('speech',        'קלינאות תקשורת',  'Speech Therapy',       96,  1),
  ('occupational',  'ריפוי בעיסוק',    'Occupational Therapy', 96,  2),
  ('physiotherapy', 'פיזיותרפיה',      'Physiotherapy',        96,  3),
  ('nutrition',     'תזונה',           'Nutrition',            120, 4),
  ('equipment',     'ציוד',            'Equipment',            120, 5),
  ('other',         'אחר',             'Other',                96,  99)
) as s(key, name_he, name_en, sla, ord) on true
where d.key = 'health_professionals'
on conflict (department_id, key) do update
  set name_he = excluded.name_he, default_sla_hours = excluded.default_sla_hours;

-- Settings --------------------------------------------------------------------
insert into settings (key, value, description) values
  ('facility_name',            '"כפר פרח"'::jsonb,        'Facility display name'),
  ('default_priority',         '3'::jsonb,                'Default ticket priority 1-5'),
  ('session_timeout_minutes',  '30'::jsonb,               'WhatsApp session inactivity timeout'),
  ('overdue_reminder_hours',   '24'::jsonb,               'Re-remind cadence for overdue tickets'),
  ('attachment_retention_months', '24'::jsonb,            'Purge closed-ticket attachments after N months'),
  ('notify_manager_priority',  '1'::jsonb,                'Also notify manager when priority <= this'),
  ('escalate_after_hours_overdue', '48'::jsonb,           'Escalate to manager after N hours overdue')
on conflict (key) do update set value = excluded.value;

-- Storage bucket for attachments (private) ------------------------------------
insert into storage.buckets (id, name, public)
values ('ticket-attachments', 'ticket-attachments', false)
on conflict (id) do nothing;
