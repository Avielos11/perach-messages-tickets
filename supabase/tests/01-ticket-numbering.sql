-- pgTAP: ticket numbering — format, monotonic increment, per-year reset.
-- Runs inside a rolled-back transaction; the live counter is never touched.
begin;
select plan(4);

-- Start from a known-empty counter for the current year, then take two numbers.
delete from ticket_counters where year = extract(year from now())::int;
select next_ticket_number() as t1 \gset
select next_ticket_number() as t2 \gset

select matches((:'t1')::text, '^KP-[0-9]{4}-[0-9]{6}$',
               'next_ticket_number() returns KP-YYYY-NNNNNN');

select is(right((:'t1')::text, 6), '000001'::text,
          'numbering resets to 000001 for a fresh year');

select is(right((:'t2')::text, 6)::int, right((:'t1')::text, 6)::int + 1,
          'successive ticket numbers increment by 1');

select is(split_part((:'t1')::text, '-', 2), extract(year from now())::text,
          'ticket number embeds the current year');

select * from finish();
rollback;
