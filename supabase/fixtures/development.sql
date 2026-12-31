-- TEST ONLY. Deliberately outside migrations. Requires explicit transaction-local opt-in.
do $$ begin
  if current_setting('studio.test_fixture', true) is distinct from 'on' then
    raise exception 'development fixtures disabled';
  end if;
end $$;
insert into studio.rooms (id,name,active) values
  ('00000000-0000-4000-8000-000000000001','Studio A',true),
  ('00000000-0000-4000-8000-000000000002','Studio B',true);
insert into studio.packages (id,room_id,name,price_sen,active) values
  ('00000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000001','TEST ONLY A',15000,true),
  ('00000000-0000-4000-8000-000000000012','00000000-0000-4000-8000-000000000002','TEST ONLY B',9000,true);
do $$ begin
  if to_regclass('studio.room_package_offers') is not null then
    execute 'insert into studio.room_package_offers(room_id,package_code) '
      ||'select r.id,p.code from studio.rooms r cross join studio.package_types p '
      ||'on conflict(room_id,package_code) do nothing';
  end if;
end $$;
insert into studio.terms_versions (id,content) values
  ('00000000-0000-4000-8000-000000000021',
    'Practice session. No booking or payment will be made.');
insert into studio.policy (terms_id,hold_seconds,fpx_sen,qr_basis_points) values
  ('00000000-0000-4000-8000-000000000021',600,100,100);
-- Generate fresh local review terms from the same versions used for new holds.
do $$ begin
  if to_regprocedure('studio.package_terms_content(text)') is not null then
    update studio.terms_versions set content=studio.package_terms_content(content)
      where id='00000000-0000-4000-8000-000000000021';
  end if;
end $$;
-- One explicit day exercises dated overrides. All other dates use the weekly schedule.
insert into studio.operating_windows (room_id,local_day,opens,closes)
select r.id, (current_timestamp at time zone 'Asia/Kuala_Lumpur')::date + 7, w.a, w.b
from studio.rooms r cross join (values
  (time '09:00',time '13:00'),(time '14:30',time '18:00'),(time '20:00',time '23:00')
) w(a,b);
