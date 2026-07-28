-- pgTAP: notification dispatch — family status hook, claim semantics, marking.
-- Assertions are scoped to rows this test creates, so pre-existing pending
-- notifications in the environment don't affect the counts.
begin;
select plan(6);

select id as dept_id from departments where key = 'clinic' \gset

-- A manager profile so email resolution has a target.
insert into auth.users(id, email) values (gen_random_uuid(), 'pgtap-mgr-notif@example.com')
  returning id as mgr_uid \gset
update profiles set role = 'manager', full_name = 'Notif Mgr', email = 'pgtap-mgr-notif@example.com'
  where id = :'mgr_uid';

-- A ticket with a family (queues the ticket_assigned staff notification).
insert into families(phone_e164) values ('+972500009999') returning id as fam_id \gset
select ticket_id as tid from create_ticket_from_draft(
  jsonb_build_object('department_id', (:'dept_id')::text, 'priority', '3', 'description', 'notif pgtap'),
  :'fam_id'::uuid) \gset

select nid as staff_nid from (
  select id as nid from notifications where ticket_id = :'tid' and template = 'ticket_assigned' limit 1
) s \gset

-- (1) dispatch_prepare resolves the staff email to include the manager address.
--     (Uses LIKE so other real admin/manager profiles in the environment don't
--     break the assertion.)
select ok(
  (select recipients from dispatch_prepare(500) where notification_id = :'staff_nid')
    like '%pgtap-mgr-notif@example.com%',
  'staff email notification resolves to include the department/manager address');

-- (2) once claimed, a second dispatch_prepare does not return it again.
select is(
  (select count(*)::int from dispatch_prepare(500) where notification_id = :'staff_nid'),
  0,
  'a claimed notification is not handed out twice');

-- (3) mark_notification_result(true) -> sent + sent_at.
select mark_notification_result(:'staff_nid', true, null);
select is(
  (select status::text from notifications where id = :'staff_nid'),
  'sent',
  'mark_notification_result(true) sets status = sent');
select isnt(
  (select sent_at from notifications where id = :'staff_nid'), null,
  'mark_notification_result(true) stamps sent_at');

-- (4) staff status change auto-queues a family WhatsApp update.
select set_config('request.jwt.claim.sub', :'mgr_uid', true);
update tickets set status = 'in_progress' where id = :'tid';
select set_config('request.jwt.claim.sub', '', true);
select is(
  (select channel::text from notifications
     where ticket_id = :'tid' and recipient_type = 'family' order by created_at desc limit 1),
  'whatsapp',
  'staff status change queues a family WhatsApp notification');
select is(
  (select payload->>'body' from notifications
     where ticket_id = :'tid' and recipient_type = 'family' order by created_at desc limit 1),
  ('פנייה ' || (select ticket_number from tickets where id = :'tid') || ' בטיפול.'),
  'family notification body matches the in_progress template');

select * from finish();
rollback;
