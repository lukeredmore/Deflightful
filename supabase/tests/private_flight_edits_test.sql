begin;
create extension if not exists pgtap with schema extensions;
select plan(52);

-- A edits and flies, B is someone else, C has used up the month. now() is the same for the whole test.
insert into auth.users (id, instance_id, aud, role, email) values
  ('d1000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'ea@test.local'),
  ('d1000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'eb@test.local'),
  ('d1000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'ec@test.local');
insert into private_flight_adds (user_id)
  select 'd1000000-0000-0000-0000-00000000000c'::uuid from generate_series(1, 10);

-- 1: the flight under test. 2: the one it could collide with. 3: C's. 9: an airline flight.
insert into flights (id, provider_id, owner_id, ident, registration, origin_icao, destination_icao, scheduled_out, scheduled_in, status) values
  ('d2000000-0000-0000-0000-000000000001', 'private:e1', 'd1000000-0000-0000-0000-00000000000a', 'N1AA', 'N1AA', 'KSFO', 'LFPG', now() - interval '1 hour', now() + interval '9 hours', 'scheduled'),
  ('d2000000-0000-0000-0000-000000000002', 'private:e2', 'd1000000-0000-0000-0000-00000000000a', 'N2BB', 'N2BB', 'KSFO', 'LFPG', now() + interval '5 hours', now() + interval '15 hours', 'scheduled'),
  ('d2000000-0000-0000-0000-000000000003', 'private:e3', 'd1000000-0000-0000-0000-00000000000c', 'N3CC', 'N3CC', 'KSFO', 'LFPG', now() + interval '5 hours', now() + interval '15 hours', 'scheduled'),
  ('d2000000-0000-0000-0000-000000000009', 'edits-airline', null, 'AF84', 'N1AA', 'LFPG', 'KSFO', now() - interval '1 hour', now() + interval '10 hours', 'scheduled');
insert into private_flight_tracks (flight_id) values
  ('d2000000-0000-0000-0000-000000000001'), ('d2000000-0000-0000-0000-000000000002'), ('d2000000-0000-0000-0000-000000000003');

-- Puts flight 1 back as it was, tracked, with `p_status` and the take-off time given.
create function pg_temp.reset(p_status text default 'scheduled', p_off timestamptz default null, p_state text default 'tracked')
returns void language sql as $$
  update flights set ident = 'N1AA', registration = 'N1AA', destination_icao = 'LFPG', destination_iata = 'CDG',
    scheduled_out = now() - interval '1 hour', scheduled_in = now() + interval '9 hours', estimated_in = null,
    status = p_status::flight_status, actual_off = p_off, actual_on = null,
    position_lat = 37, position_lon = -122, position_at = now()
  where id = 'd2000000-0000-0000-0000-000000000001';
  update private_flight_tracks set icao24 = 'a00001', state = p_state, last_seen_at = now(), last_checked_at = now(),
    asked_at = now(), off_source = null, on_source = null
  where flight_id = 'd2000000-0000-0000-0000-000000000001';
$$;
create function pg_temp.edit(p_registration text, p_out timestamptz default now() + interval '1 hour',
  p_state text default 'waiting', p_user uuid default 'd1000000-0000-0000-0000-00000000000a',
  p_flight uuid default 'd2000000-0000-0000-0000-000000000001')
returns text language sql as $$
  select public.edit_private_flight(p_user, p_flight, p_registration, 'LFPG', 'LFMN', p_out, p_out + interval '2 hours',
    true, 'CL35', p_state)->>'result';
$$;
create function pg_temp.act(p_action text, p_at timestamptz default now(), p_destination text default null,
  p_user uuid default 'd1000000-0000-0000-0000-00000000000a', p_flight uuid default 'd2000000-0000-0000-0000-000000000001')
returns text language sql as $$
  select public.act_on_private_flight(p_user, p_flight, p_action, p_at, p_destination)->>'result';
$$;
-- Flight 1 and its track, whole, and how many adds A has: what a refusal must leave alone.
create function pg_temp.snapshot() returns jsonb language sql as $$
  select jsonb_build_array(to_jsonb(f), to_jsonb(t),
    (select count(*) from private_flight_adds where user_id = 'd1000000-0000-0000-0000-00000000000a'))
  from flights f join private_flight_tracks t on t.flight_id = f.id where f.id = 'd2000000-0000-0000-0000-000000000001';
$$;
create function pg_temp.adds() returns bigint language sql as
  $$select count(*) from private_flight_adds where user_id = 'd1000000-0000-0000-0000-00000000000a'$$;
create temp table before (s jsonb);

-- ---------------------------------------------------------------------------------------------------
-- Grants
select ok(has_function_privilege('service_role', f, 'execute') and not has_function_privilege('anon', f, 'execute')
  and not has_function_privilege('authenticated', f, 'execute'), 'service role only: ' || f)
from unnest(array[
  'public.edit_private_flight(uuid,uuid,text,text,text,timestamptz,timestamptz,boolean,text,text)',
  'public.act_on_private_flight(uuid,uuid,text,timestamptz,text)']) f;

-- ---------------------------------------------------------------------------------------------------
-- Edits: another aircraft
select pg_temp.reset();
select is(pg_temp.edit('N9ZZ'), 'ok', 'a registration can change');
select results_eq(
  $$select ident, registration, origin_icao, origin_iata, destination_icao, destination_iata, aircraft_type
    from flights where id = 'd2000000-0000-0000-0000-000000000001'$$,
  $$values ('N9ZZ', 'N9ZZ', 'LFPG', 'CDG', 'LFMN', 'NCE', 'CL35')$$, 'every field is replaced');
select ok((select scheduled_out = now() + interval '1 hour' and scheduled_in is null
             and estimated_in = now() + interval '3 hours' and position_lat is null and position_lon is null
             and position_at is null from flights where id = 'd2000000-0000-0000-0000-000000000001'),
  'an estimated arrival goes to estimated_in alone, the position is cleared');
select results_eq(
  $$select icao24, state, last_seen_at, last_checked_at, asked_at from private_flight_tracks
    where flight_id = 'd2000000-0000-0000-0000-000000000001'$$,
  $$values (null::text, 'waiting', null::timestamptz, null::timestamptz, null::timestamptz)$$, 'tracking restarts');
select is(pg_temp.adds(), 1::bigint, 'and it counts as one add');

-- Edits: the same aircraft
select is(pg_temp.edit('N9ZZ', now() + interval '2 hours'), 'ok', 'a time can change alone');
select is(pg_temp.adds(), 1::bigint, 'which is free');
select pg_temp.reset('scheduled', null, 'blocked');
select pg_temp.edit('N1AA') as said \gset
select results_eq(
  $$select icao24, state, asked_at from private_flight_tracks where flight_id = 'd2000000-0000-0000-0000-000000000001'$$,
  $$values ('a00001', 'blocked', null::timestamptz)$$, 'the aircraft and its block stay, the question can be asked again');
select is((select position_lat from flights where id = 'd2000000-0000-0000-0000-000000000001'), 37::float8, 'so does the position');
select pg_temp.reset('scheduled', null, 'done');
select pg_temp.edit('N1AA') as said \gset
select is((select state from private_flight_tracks where flight_id = 'd2000000-0000-0000-0000-000000000001'), 'waiting',
  'a tracking that gave up starts again');
select pg_temp.reset('scheduled', null, 'off');
select pg_temp.edit('N1AA') as said \gset
select is((select state from private_flight_tracks where flight_id = 'd2000000-0000-0000-0000-000000000001'), 'waiting',
  'so does one that had no source');
select pg_temp.reset('scheduled', null, 'done');
select pg_temp.edit('N1AA', p_state => 'off') as said \gset
select is((select state from private_flight_tracks where flight_id = 'd2000000-0000-0000-0000-000000000001'), 'off',
  'without a source it is off');

-- Edits refused: nothing moves
select pg_temp.reset();
insert into before select pg_temp.snapshot();
select is(pg_temp.edit('N8YY', p_user => 'd1000000-0000-0000-0000-00000000000b'), 'not_found', 'B cannot edit A''s flight');
select is(pg_temp.edit('N8YY', p_flight => 'd2000000-0000-0000-0000-000000000009'), 'not_found', 'nor A an airline flight');
select is(pg_temp.edit('N8YY', p_flight => gen_random_uuid()), 'not_found', 'nor one that is not there');
select is(pg_temp.edit('N2BB', now() + interval '3 hours'), 'exists', 'an edit cannot become another flight of A');
select is(pg_temp.snapshot(), (select s from before), 'refused edits leave flight, track and adds alone');
select is(pg_temp.edit('N2BB', now() + interval '150 minutes'), 'ok', 'more than 2 hours apart is another flight');
select is(pg_temp.edit('N2BB', now() + interval '4 hours'), 'exists', 'a new time alone can collide too');
update flights set status = 'canceled' where id = 'd2000000-0000-0000-0000-000000000002';
select is(pg_temp.edit('N2BB', now() + interval '4 hours'), 'ok', 'a finished flight does not collide');

select is(pg_temp.edit('N4DD', now() + interval '4 hours', p_user => 'd1000000-0000-0000-0000-00000000000c',
    p_flight => 'd2000000-0000-0000-0000-000000000003'), 'monthly_limit', 'an edit cannot pass the monthly limit');
select is((select registration from flights where id = 'd2000000-0000-0000-0000-000000000003'), 'N3CC', 'the flight stays');
select is(pg_temp.edit('N3CC', now() + interval '4 hours', p_user => 'd1000000-0000-0000-0000-00000000000c',
    p_flight => 'd2000000-0000-0000-0000-000000000003'), 'ok', 'a new time is still allowed');
select is((select count(*) from private_flight_adds where user_id = 'd1000000-0000-0000-0000-00000000000c'), 10::bigint,
  'and neither counts');

create function pg_temp.late(p_action text) returns setof text language plpgsql as $$
declare c record;
begin
  for c in select * from (values ('en_route', null::timestamptz), ('scheduled', now() - interval '5 minutes'),
      ('landed', null), ('arrived', null), ('diverted', null), ('canceled', null)) v(status, off) loop
    perform pg_temp.reset(c.status, c.off);
    delete from before;
    insert into before select pg_temp.snapshot();
    return next case p_action when 'edit' then pg_temp.edit('N7XX') else pg_temp.act(p_action) end
      || case when pg_temp.snapshot() = (select s from before) then '' else ', changed' end;
  end loop;
end $$;
select is((select array_agg(distinct r) from pg_temp.late('edit') r), array['too_late'], 'no edit after take-off, landing or cancel');
select is((select array_agg(distinct r) from pg_temp.late('canceled') r), array['too_late'], 'nor a cancel');

-- ---------------------------------------------------------------------------------------------------
-- Actions
select pg_temp.reset();
select is(pg_temp.act('took_off', now() - interval '30 minutes'), 'ok', 'took off');
select ok((select f.actual_off = now() - interval '30 minutes' and f.status = 'en_route' and t.off_source = 'entered'
             and t.state = 'tracked'
           from flights f join private_flight_tracks t on t.flight_id = f.id where f.id = 'd2000000-0000-0000-0000-000000000001'),
  'time, status and source are stored together');
update private_flight_tracks set off_source = 'seen' where flight_id = 'd2000000-0000-0000-0000-000000000001';
select pg_temp.act('took_off', now() - interval '40 minutes') as said \gset
select ok((select f.actual_off = now() - interval '40 minutes' and t.off_source = 'entered'
           from flights f join private_flight_tracks t on t.flight_id = f.id where f.id = 'd2000000-0000-0000-0000-000000000001'),
  'a typed time replaces a seen one');

delete from before; insert into before select pg_temp.snapshot();
select is(pg_temp.act('landed', now() - interval '41 minutes'), 'before_take_off', 'no landing before the take-off');
select is(pg_temp.act('landed', p_user => 'd1000000-0000-0000-0000-00000000000b'), 'not_found', 'nor by B');
select is(pg_temp.snapshot(), (select s from before), 'both leave the flight alone');

select is(pg_temp.act('landed', now() - interval '10 minutes', 'LFMN'), 'ok', 'landed');
select ok((select f.actual_on = now() - interval '10 minutes' and f.status = 'landed' and f.destination_icao = 'LFMN'
             and f.destination_iata = 'NCE' and t.on_source = 'entered' and t.state = 'done'
           from flights f join private_flight_tracks t on t.flight_id = f.id where f.id = 'd2000000-0000-0000-0000-000000000001'),
  'time, airport, source and end of tracking are stored together');
select pg_temp.act('landed', now() - interval '5 minutes') as said \gset
select ok((select actual_on = now() - interval '5 minutes' and destination_icao = 'LFMN'
           from flights where id = 'd2000000-0000-0000-0000-000000000001'), 'a landing can be corrected');
select is(pg_temp.act('took_off'), 'too_late', 'no take-off once landed');

-- Without a typed arrival the estimate follows the take-off: the planned length, 10 hours here, from when it left
select pg_temp.reset();
update flights set scheduled_in = null, estimated_in = now() + interval '9 hours'
where id = 'd2000000-0000-0000-0000-000000000001';
create function pg_temp.eta() returns interval language sql as
  $$select estimated_in - now() from flights where id = 'd2000000-0000-0000-0000-000000000001'$$;
select pg_temp.act('took_off', now() - interval '20 minutes') as said \gset
select is(pg_temp.eta(), interval '10 hours' - interval '20 minutes', 'the estimated arrival is the take-off plus the planned length');
select pg_temp.act('took_off', now() - interval '50 minutes') as said \gset
select is(pg_temp.eta(), interval '10 hours' - interval '50 minutes', 'a corrected take-off moves it');
select pg_temp.act('took_off', now() - interval '20 minutes') as said \gset
select is(pg_temp.eta(), interval '10 hours' - interval '20 minutes', 'and correcting it again does not drift');
select is((select scheduled_in from flights where id = 'd2000000-0000-0000-0000-000000000001'), null, 'no arrival is made up as typed');
select pg_temp.reset();
select pg_temp.act('took_off', now() - interval '20 minutes') as said \gset
select ok((select scheduled_in = now() + interval '9 hours' and estimated_in is null
           from flights where id = 'd2000000-0000-0000-0000-000000000001'), 'a typed arrival stays as typed');

select pg_temp.reset();
select is(pg_temp.act('canceled', null), 'ok', 'canceled');
select ok((select f.status = 'canceled' and t.state = 'done'
           from flights f join private_flight_tracks t on t.flight_id = f.id where f.id = 'd2000000-0000-0000-0000-000000000001'),
  'and tracking ends with it');
select is(pg_temp.act('landed'), 'too_late', 'a canceled flight does not land');

-- The time of an action: 12 hours before the planned departure at the earliest
select pg_temp.reset();
delete from before; insert into before select pg_temp.snapshot();
select is(pg_temp.act('took_off', now() - interval '13 hours 1 minute'), 'too_early', 'no take-off over 12 hours early');
select is(pg_temp.act('landed', now() - interval '13 hours 1 minute'), 'too_early', 'nor landing');
select is(pg_temp.snapshot(), (select s from before), 'both leave the flight alone');
select is(pg_temp.act('took_off', now() - interval '13 hours'), 'ok', '12 hours early is accepted');
select throws_ok($$select pg_temp.act('explode')$$, 'P0001', null, 'an unknown action is an error');
select is((select count(*) from flight_events where flight_id = 'd2000000-0000-0000-0000-000000000001'), 0::bigint,
  'nothing here makes an event');

select * from finish();
rollback;
