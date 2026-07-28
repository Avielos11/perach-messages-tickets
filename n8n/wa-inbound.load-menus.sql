select
 (select coalesce(jsonb_agg(jsonb_build_object(
     'id', d.id, 'key', d.key, 'name', d.name_he,
     'services', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'key', s.key, 'name', s.name_he)
                    order by s.sort_order, s.key), '[]'::jsonb)
                  from services s where s.department_id = d.id and s.active)
   ) order by d.sort_order, d.key), '[]'::jsonb)
   from departments d where d.active) as departments,
 (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.full_name)), '[]'::jsonb)
   from residents r
   join family_residents fr on fr.resident_id = r.id
   join families f on f.id = fr.family_id
   where f.phone_e164 = $1 and r.active) as residents,
 (select coalesce(jsonb_agg(jsonb_build_object(
     'id', dv.id, 'name', dv.name_he,
     'apartments', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name)
                      order by a.name), '[]'::jsonb)
                    from apartments a where a.division_id = dv.id and a.active)
   ) order by dv.sort_order), '[]'::jsonb)
   from divisions dv where dv.active) as divisions;
