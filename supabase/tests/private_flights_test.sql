begin;
create extension if not exists pgtap with schema extensions;
select plan(47);

-- A owns private flights, B is A's friend, C adds many flights in a month.
insert into auth.users (id, instance_id, aud, role, email) values
  ('c1000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'pa@test.local'),
  ('c1000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'pb@test.local'),
  ('c1000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'pc@test.local');

-- An airline flight A follows: the control for every "leaves it out" below, and A's first active follow.
insert into flights (id, provider_id, ident, origin_icao, destination_icao, scheduled_out, scheduled_in, status) values
  ('c2000000-0000-0000-0000-000000000001', 'private-control', 'AF84', 'LFPG', 'KSFO', now() + interval '5 hours', now() + interval '16 hours', 'scheduled');
insert into flight_events (flight_id, kind) values ('c2000000-0000-0000-0000-000000000001', 'update');
insert into user_flights (user_id, flight_id) values
  ('c1000000-0000-0000-0000-00000000000a', 'c2000000-0000-0000-0000-000000000001');
select public.friendship_make('c1000000-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000b');
update friendships set alerts = true where user_id = 'c1000000-0000-0000-0000-00000000000b';

-- Shape and grants
select has_column('public', 'flights', 'owner_id', 'flights has an owner');
select is((select bool_and(relrowsecurity) from pg_class
           where oid in (to_regclass('public.private_flight_tracks'), to_regclass('public.private_flight_adds'))),
  true, 'RLS is on for both new tables');
select ok(not has_table_privilege('authenticated', 'public.private_flight_adds', 'select')
  and not has_table_privilege('authenticated', 'public.private_flight_adds', 'insert')
  and not has_table_privilege('anon', 'public.private_flight_adds', 'select'), 'clients have no grant on private_flight_adds');
select ok(not has_table_privilege('authenticated', 'public.private_flight_tracks', 'insert')
  and not has_table_privilege('authenticated', 'public.private_flight_tracks', 'update')
  and not has_table_privilege('authenticated', 'public.private_flight_tracks', 'delete')
  and not has_table_privilege('anon', 'public.private_flight_tracks', 'select'), 'clients only read private_flight_tracks');
select ok(has_function_privilege('service_role',
  'public.create_private_flight(uuid,text,text,text,timestamptz,timestamptz,boolean,text,text)', 'execute'),
  'the service role creates private flights');
select bag_has('select jobname::text from cron.job', $$values ('private-flight-adds-prune')$$, 'old adds are pruned daily');

-- ---------------------------------------------------------------------------------------------------
-- Creation
create temp table made (step text primary key, r jsonb);
grant select on made to authenticated;
insert into made values ('first', public.create_private_flight('c1000000-0000-0000-0000-00000000000a', 'N123AB',
  'KSFO', 'LFPG', now() + interval '4 hours', now() + interval '14 hours', true, 'GLF6', 'searching'));
select is((select r->>'result' from made where step = 'first'), 'ok', 'a private flight is created');
insert into flight_events (flight_id, kind) select (r->>'flight_id')::uuid, 'update' from made where step = 'first';

create function pg_temp.first_id() returns uuid language sql as
  $$select (r->>'flight_id')::uuid from pg_temp.made where step = 'first'$$;
grant execute on function pg_temp.first_id() to authenticated;

select ok((select provider_id like 'private:%' from flights where id = pg_temp.first_id()), 'its provider_id is private:');
select is((select ident || '/' || registration from flights where id = pg_temp.first_id()), 'N123AB/N123AB',
  'its ident is the registration');
select is((select operator from flights where id = pg_temp.first_id()), null, 'it has no operator');
select is((select owner_id from flights where id = pg_temp.first_id()), 'c1000000-0000-0000-0000-00000000000a'::uuid, 'A owns it');
select results_eq(
  $$select origin_icao, origin_iata, destination_icao, destination_iata, aircraft_type, status::text
    from flights where id = pg_temp.first_id()$$,
  $$values ('KSFO', 'SFO', 'LFPG', 'CDG', 'GLF6', 'scheduled')$$, 'route, IATA codes, type and status are stored');
select ok((select scheduled_out = now() + interval '4 hours' and estimated_in = now() + interval '14 hours'
             and scheduled_in is null from flights where id = pg_temp.first_id()),
  'an estimated arrival goes to estimated_in alone');
select is((select count(*) from user_flights where flight_id = pg_temp.first_id()
             and user_id = 'c1000000-0000-0000-0000-00000000000a'), 1::bigint, 'A follows it');
select is((select state from private_flight_tracks where flight_id = pg_temp.first_id()), 'searching', 'it has a track in the given state');
select throws_ok($$update private_flight_tracks set state = 'lost'$$, '23514', null, 'unknown track states are refused');
select throws_ok($$update private_flight_tracks set off_source = 'guess'$$, '23514', null, 'unknown departure sources are refused');
select throws_ok($$update private_flight_tracks set on_source = 'guess'$$, '23514', null, 'unknown arrival sources are refused');

-- ---------------------------------------------------------------------------------------------------
-- Readers
set local role authenticated;
set local request.jwt.claims = '{"sub":"c1000000-0000-0000-0000-00000000000a","role":"authenticated"}';
select is((select count(*) from flights where id = pg_temp.first_id()), 1::bigint, 'the owner reads the flight');
select is((select count(*) from flight_events where flight_id = pg_temp.first_id()), 1::bigint, 'the owner reads its events');
select is((select count(*) from private_flight_tracks where flight_id = pg_temp.first_id()), 1::bigint, 'the owner reads its track');
select throws_ok($$select public.create_private_flight('c1000000-0000-0000-0000-00000000000a', 'N9', 'KSFO', 'LFPG',
  now(), now(), true, null, 'waiting')$$, '42501', null, 'clients cannot call create_private_flight');

set local request.jwt.claims = '{"sub":"c1000000-0000-0000-0000-00000000000b","role":"authenticated"}';
select is((select count(*) from flights where id = pg_temp.first_id()), 0::bigint, 'B does not read the flight');
select is((select count(*) from flight_events where flight_id = pg_temp.first_id()), 0::bigint, 'B does not read its events');
select is((select count(*) from private_flight_tracks), 0::bigint, 'B reads no track');
select is((select count(*) from flights where id = 'c2000000-0000-0000-0000-000000000001'), 1::bigint, 'B still reads an airline flight');
select is((select count(*) from flight_events where flight_id = 'c2000000-0000-0000-0000-000000000001'), 1::bigint,
  'B still reads an airline flight''s events');
select results_eq($$select id from public.friend_flights('c1000000-0000-0000-0000-00000000000a')$$,
  $$values ('c2000000-0000-0000-0000-000000000001'::uuid)$$, 'friend_flights gives the airline flight alone');
reset role;
set local request.jwt.claims = '';

select is((select count(*) from public.friend_alert_watchers('c2000000-0000-0000-0000-000000000001')), 1::bigint,
  'B hears about A''s airline flight');
select is((select count(*) from public.friend_alert_watchers(pg_temp.first_id())), 0::bigint, 'and not about the private one');
select ok(exists (select 1 from public.poll_candidates() where id = 'c2000000-0000-0000-0000-000000000001'),
  'the airline flight is polled');
select ok(not exists (select 1 from public.poll_candidates() where id = pg_temp.first_id()), 'the private one is not');

-- ---------------------------------------------------------------------------------------------------
-- Nobody else can be attached to it
select throws_ok($$insert into user_flights (user_id, flight_id)
  values ('c1000000-0000-0000-0000-00000000000b', pg_temp.first_id())$$, 'private flight', 'B cannot follow it');
select throws_ok($$insert into push_tokens (user_id, token, kind, flight_id)
  values ('c1000000-0000-0000-0000-00000000000b', 'pf-b', 'live_activity', pg_temp.first_id())$$, 'private flight',
  'B cannot register a push token for it');
insert into push_tokens (user_id, token, kind) values ('c1000000-0000-0000-0000-00000000000b', 'pf-b', 'alert');
select throws_ok($$update push_tokens set flight_id = pg_temp.first_id() where token = 'pf-b'$$, 'private flight',
  'nor move one onto it');
select lives_ok($$insert into push_tokens (user_id, token, kind, flight_id)
  values ('c1000000-0000-0000-0000-00000000000a', 'pf-a', 'live_activity', pg_temp.first_id())$$, 'the owner can');

-- ---------------------------------------------------------------------------------------------------
-- Duplicates and limits
select is(public.create_private_flight('c1000000-0000-0000-0000-00000000000a', 'N123AB', 'KSFO', 'LFPG',
    now() + interval '5 hours', now() + interval '15 hours', true, 'GLF6', 'waiting'),
  jsonb_build_object('result', 'exists', 'flight_id', pg_temp.first_id()), 'an hour later is the same flight');
insert into made values ('second', public.create_private_flight('c1000000-0000-0000-0000-00000000000a', 'N123AB',
  'KSFO', 'LFPG', now() + interval '7 hours', now() + interval '17 hours', false, 'GLF6', 'waiting'));
select is((select r->>'result' from made where step = 'second'), 'ok', 'three hours later is another one');
select ok((select scheduled_in = now() + interval '17 hours' and estimated_in is null from flights
           where id = (select (r->>'flight_id')::uuid from made where step = 'second')),
  'an entered arrival goes to scheduled_in alone');

select is(public.create_private_flight('c1000000-0000-0000-0000-00000000000a', 'N777CD', 'KSFO', 'LFPG',
    now() + interval '30 hours', now() + interval '40 hours', true, null, 'waiting'),
  '{"result": "plan_limit", "flight_id": null}'::jsonb, 'a fourth followed flight passes the free plan');
select is((select count(*) from flights where registration = 'N777CD'), 0::bigint, 'and leaves no flight behind');
select is((select count(*) from private_flight_adds where user_id = 'c1000000-0000-0000-0000-00000000000a'), 2::bigint,
  'only the two created flights count towards the month');

update flights set status = 'landed' where id = pg_temp.first_id();
update flights set status = 'arrived' where id = 'c2000000-0000-0000-0000-000000000001';
select is(public.create_private_flight('c1000000-0000-0000-0000-00000000000a', 'N123AB', 'KSFO', 'LFPG',
    now() + interval '3 hours', now() + interval '13 hours', true, 'GLF6', 'waiting')->>'result',
  'ok', 'a finished flight is not a duplicate');

insert into private_flight_adds (user_id, created_at)
  select 'c1000000-0000-0000-0000-00000000000c'::uuid, now() - n * interval '3 days' from generate_series(1, 9) n
  union all select 'c1000000-0000-0000-0000-00000000000c', now() - interval '31 days';
select is(public.create_private_flight('c1000000-0000-0000-0000-00000000000c', 'N555EF', 'KSFO', 'LFPG',
    now() + interval '4 hours', now() + interval '14 hours', true, null, 'waiting')->>'result',
  'ok', 'a tenth flight in 30 days is allowed, an older one no longer counts');
select is(public.create_private_flight('c1000000-0000-0000-0000-00000000000c', 'N555EF', 'KSFO', 'LFPG',
    now() + interval '24 hours', now() + interval '34 hours', true, null, 'waiting'),
  '{"result": "monthly_limit", "flight_id": null}'::jsonb, 'an eleventh is refused');

-- ---------------------------------------------------------------------------------------------------
-- Account deletion
delete from auth.users where id = 'c1000000-0000-0000-0000-00000000000a';
select is((select count(*) from flights where id = pg_temp.first_id()
             or owner_id = 'c1000000-0000-0000-0000-00000000000a'), 0::bigint, 'deleting A deletes A''s private flights');
select is((select count(*) from flights where id = 'c2000000-0000-0000-0000-000000000001'), 1::bigint, 'and no airline flight');

select * from finish();
rollback;
