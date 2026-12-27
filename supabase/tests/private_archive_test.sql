begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

insert into auth.users (id, instance_id, aud, role, email) values
  ('d1000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'parch-a@test.local');

-- P1 landed 2 h ago, off and on 95 minutes apart, arrived 40 minutes after scheduled_in.
-- P2 landed with a runway arrival only. P3 en route, never seen leaving, long gone. P4 scheduled, never seen.
-- P5 canceled. P6 an airline flight, the control.
insert into flights (id, provider_id, owner_id, ident, operator, registration, origin_icao, destination_icao,
  scheduled_out, scheduled_in, actual_off, actual_on, status, updated_at) values
  ('d2000000-0000-0000-0000-000000000001', 'private:p1', 'd1000000-0000-0000-0000-00000000000a', 'N123AB', null, 'N123AB', 'KSFO', 'KLAX',
    now() - interval '5 hours', now() - interval '2 hours 40 minutes',
    now() - interval '3 hours 35 minutes', now() - interval '2 hours', 'landed', now() - interval '2 hours'),
  ('d2000000-0000-0000-0000-000000000002', 'private:p2', 'd1000000-0000-0000-0000-00000000000a', 'N456CD', null, 'N456CD', 'KSFO', 'KLAX',
    now() - interval '5 hours', now() - interval '2 hours 40 minutes',
    null, now() - interval '2 hours', 'landed', now() - interval '2 hours'),
  ('d2000000-0000-0000-0000-000000000003', 'private:p3', 'd1000000-0000-0000-0000-00000000000a', 'N789EF', null, 'N789EF', 'KSFO', 'KLAX',
    now() - interval '85 hours', now() - interval '80 hours',
    null, null, 'en_route', now() - interval '50 hours'),
  ('d2000000-0000-0000-0000-000000000004', 'private:p4', 'd1000000-0000-0000-0000-00000000000a', 'N111GH', null, 'N111GH', 'KSFO', 'KLAX',
    now() - interval '85 hours', now() - interval '80 hours',
    null, null, 'scheduled', now() - interval '50 hours'),
  ('d2000000-0000-0000-0000-000000000005', 'private:p5', 'd1000000-0000-0000-0000-00000000000a', 'N222IJ', null, 'N222IJ', 'KSFO', 'KLAX',
    now() - interval '5 hours', now() - interval '3 hours',
    null, null, 'canceled', now() - interval '2 hours');
insert into flights (id, provider_id, ident, operator, registration, origin_icao, destination_icao,
  scheduled_out, scheduled_in, actual_out, actual_in, status) values
  ('d2000000-0000-0000-0000-000000000006', 'PARCH-AIR', 'AFR84', 'AFR', 'F-HTYM', 'LFPG', 'KSFO',
    now() - interval '36 hours', now() - interval '24 hours 40 minutes',
    now() - interval '36 hours', now() - interval '25 hours', 'arrived');
insert into user_flights (user_id, flight_id)
  select 'd1000000-0000-0000-0000-00000000000a', id from flights where id::text like 'd2000000-%';
-- P1 actually arrived 40 minutes late.
update flights set scheduled_in = actual_on - interval '40 minutes' where id = 'd2000000-0000-0000-0000-000000000001';


select is(archive_landed_flights(), 5, 'four private flights and the airline flight are archived');

select results_eq(
  $$select ident, airline, registration, air_minutes, block_minutes, delay_minutes,
       arrival_delay_minutes, departure_delay_minutes, status::text
    from past_flights where flight_id = 'd2000000-0000-0000-0000-000000000001'$$,
  $$values (''::text, null::text, 'N123AB'::text, 95, null::int, 0, null::int, null::int, 'completed'::text)$$,
  'a landed private flight: no ident, no airline, registration kept, air time, no delay');
select results_eq(
  $$select ident, airline, registration, air_minutes, block_minutes, delay_minutes,
       arrival_delay_minutes, departure_delay_minutes, status::text
    from past_flights where flight_id = 'd2000000-0000-0000-0000-000000000002'$$,
  $$values (''::text, null::text, 'N456CD'::text, null::int, null::int, 0, null::int, null::int, 'completed'::text)$$,
  'a landing seen without a takeoff has no air time');
select results_eq(
  $$select ident, airline, registration, air_minutes, block_minutes, delay_minutes,
       arrival_delay_minutes, departure_delay_minutes, status::text
    from past_flights where flight_id = 'd2000000-0000-0000-0000-000000000003'$$,
  $$values (''::text, null::text, 'N789EF'::text, null::int, null::int, 0, null::int, null::int, 'completed'::text)$$,
  'an en route private flight that went silent is archived as completed, without times');
select is((select count(*) from past_flights where flight_id = 'd2000000-0000-0000-0000-000000000004'), 0::bigint,
  'a private flight never seen leaving is not archived');
select is((select count(*) from user_flights where flight_id = 'd2000000-0000-0000-0000-000000000004'), 0::bigint,
  'and its follow is removed');
select is((select status::text || '/' || ident || '/' || delay_minutes from past_flights
           where flight_id = 'd2000000-0000-0000-0000-000000000005'), 'canceled//0',
  'a canceled private flight is archived as canceled');
select is((select count(*) from user_flights where flight_id::text like 'd2000000-%'), 0::bigint,
  'every follow is gone');
select results_eq(
  $$select ident, airline, delay_minutes, arrival_delay_minutes from past_flights
    where flight_id = 'd2000000-0000-0000-0000-000000000006'$$,
  $$values ('AFR84'::text, 'AFR'::text, 0, -20)$$, 'an airline flight keeps its ident, airline and delays');

-- ---------------------------------------------------------------------------------------------------
-- Deleting an account deletes its private flights, so the account archive leaves their rows out.
insert into auth.users (id, instance_id, aud, role, email) values
  ('d1000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'parch-b@test.local');
insert into past_flights (user_id, date, ident, origin_icao, destination_icao, airline, registration, status) values
  ('d1000000-0000-0000-0000-00000000000b', now() - interval '3 days', '', 'KSFO', 'KLAX', null, 'N333KL', 'completed'),
  ('d1000000-0000-0000-0000-00000000000b', now() - interval '2 days', '', 'KSFO', 'KLAX', '', 'N444MN', 'completed'),
  ('d1000000-0000-0000-0000-00000000000b', now() - interval '1 day', 'AF84', 'LFPG', 'KSFO', 'AFR', 'F-HTYM', 'completed');
select public.archive_account('d1000000-0000-0000-0000-00000000000b');
select is((select jsonb_array_length(data->'past_flights') from archive.deleted_accounts
           where user_id = 'd1000000-0000-0000-0000-00000000000b'), 1, 'only the airline row is archived');
select is((select data->'past_flights'->0->>'ident' from archive.deleted_accounts
           where user_id = 'd1000000-0000-0000-0000-00000000000b'), 'AF84', 'it is the airline row');
select is((select count(*) from past_flights where user_id = 'd1000000-0000-0000-0000-00000000000b'), 3::bigint,
  'archive_account itself removes nothing');
select ok(has_function_privilege('service_role', 'public.archive_account(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.archive_account(uuid)', 'execute'),
  'grants of archive_account are unchanged');

select * from finish();
rollback;
