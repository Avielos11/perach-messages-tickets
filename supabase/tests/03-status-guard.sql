-- pgTAP: status lifecycle guard — the safety-critical "never auto-close" rule.
begin;
select plan(4);

select id as dept_id from departments where key = 'clinic' \gset

insert into tickets(department_id, description)
values (:'dept_id', 'pgtap guard ticket')
returning id as tid \gset

-- With NO authenticated actor (family / AI / system), terminal statuses fail.
select set_config('request.jwt.claim.sub', '', true);
select throws_ok(
  format($$update tickets set status='completed' where id=%L$$, :'tid'),
  'Status "completed" can only be set by an authenticated staff member',
  'family/AI/system cannot complete a ticket');

select throws_ok(
  format($$update tickets set status='cancelled' where id=%L$$, :'tid'),
  'Status "cancelled" can only be set by an authenticated staff member',
  'family/AI/system cannot cancel a ticket');

-- With an authenticated staff actor, moving to in_progress stamps first response,
-- and completing stamps resolved_at.
select set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);

update tickets set status='in_progress' where id = :'tid';
select isnt(
  (select first_response_at from tickets where id = :'tid'), null,
  'first staff touch stamps first_response_at');

update tickets set status='completed' where id = :'tid';
select isnt(
  (select resolved_at from tickets where id = :'tid'), null,
  'completing as staff stamps resolved_at');

select set_config('request.jwt.claim.sub', '', true);
select * from finish();
rollback;
