-- A private flight lands in the Passport as private (spec docs/superpowers/specs/2026-12-25-private-jet-own-flight-design.md):
-- no airline, no flight number (ident ''), no delay (it has no schedule to be late against). Only the registration,
-- route and times it has stay. A private flight that left but was never seen landing (actual_off set, or en_route)
-- is archived as completed like an airline flight with a gate departure; one never seen leaving is dropped.
-- archive_landed_flights as in 20261103000001 with those changes; create or replace keeps its grants.
create or replace function public.archive_landed_flights()
returns int
language plpgsql set search_path = '' as $$
declare n int; n_dropped int;
begin
  if not pg_try_advisory_xact_lock(hashtextextended('archive_landed_flights', 0)) then
    return 0;
  end if;
  with due as (
    select f.id,
      case when f.status in ('arrived', 'landed', 'canceled', 'diverted') then 'finished'
           when f.actual_out is not null
             or (f.owner_id is not null and (f.actual_off is not null or f.status = 'en_route')) then 'stuck_flown'
           else 'stuck_unflown' end as kind
    from public.flights f
    where exists (select 1 from public.user_flights uf where uf.flight_id = f.id)
      and (
        (f.status in ('arrived', 'landed', 'canceled', 'diverted')
          and coalesce(f.actual_in, f.actual_on, f.estimated_in, f.scheduled_in) < now() - interval '1 hour')
        or (f.status in ('scheduled', 'departed', 'en_route', 'unknown')
          and coalesce(f.estimated_in, f.scheduled_in) < now() - interval '72 hours'
          and f.updated_at < now() - interval '48 hours'))
    order by f.id
    limit 500
  ),
  gone as (
    delete from public.user_flights uf using due
    where uf.flight_id = due.id
    returning uf.user_id, uf.flight_id, due.kind,
      uf.seat_class, uf.seat, uf.reason, uf.booking_code, uf.notes, uf.seat_position
  ),
  tokens as (
    delete from public.push_tokens t using gone
    where t.kind = 'live_activity' and t.user_id = gone.user_id and t.flight_id = gone.flight_id
  ),
  ins as (
    insert into public.past_flights (
      user_id, flight_id, date, ident, origin_icao, destination_icao, airline, aircraft_type,
      registration, distance_km, block_minutes, delay_minutes, status, origin_tz,
      seat_class, seat, reason, booking_code, notes, seat_position,
      origin_country, destination_country, air_minutes,
      arrival_delay_minutes, departure_delay_minutes)
    select g.user_id, f.id,
      coalesce(f.actual_out, f.scheduled_out, f.estimated_out,
               f.actual_in, f.actual_on, f.estimated_in, f.scheduled_in),
      case when f.owner_id is null then f.ident else '' end,
      coalesce(f.origin_icao, o.icao, f.origin_iata, ''),
      coalesce(f.destination_icao, d.icao, f.destination_iata, ''),
      case when f.owner_id is null then f.operator end, f.aircraft_type, f.registration,
      coalesce(round(public.haversine_km(o.lat, o.lon, d.lat, d.lon))::int, 0),
      case when g.kind = 'finished' and f.status <> 'canceled' and f.actual_in > f.actual_out
        then round(extract(epoch from (f.actual_in - f.actual_out)) / 60)::int end,
      case when f.owner_id is not null or g.kind <> 'finished' or f.status in ('canceled', 'diverted') then 0
        else greatest(0, coalesce(round(extract(epoch from
          (coalesce(f.actual_in, f.actual_on) - f.scheduled_in)) / 60)::int, 0)) end,
      case when g.kind <> 'finished' then 'completed'::public.past_flight_status
           when f.status = 'canceled' then 'canceled'::public.past_flight_status
           when f.status = 'diverted' then 'diverted'::public.past_flight_status
           else 'completed'::public.past_flight_status end,
      o.tz,
      g.seat_class, g.seat, g.reason, g.booking_code, g.notes, g.seat_position,
      o.country, d.country,
      case when f.actual_on > f.actual_off
        then round(extract(epoch from (f.actual_on - f.actual_off)) / 60)::int end,
      case when f.owner_id is null then dl.arrival end, case when f.owner_id is null then dl.departure end
    from gone g
    join public.flights f on f.id = g.flight_id
    left join public.profiles p on p.user_id = g.user_id
    -- Signed (negative: early) and clamped to the column's two day bound so one odd feed value cannot fail the
    -- whole batch. Gate times when both are known, else runway times; null when the actual is unknown.
    -- A canceled flight never left, a diverted one left but never reached its scheduled arrival.
    cross join lateral (
      select
        -- greatest and least skip nulls, so a null raw value must not reach them.
        case when raw.arrival is not null then greatest(-2880, least(2880, raw.arrival)) end as arrival,
        case when raw.departure is not null then greatest(-2880, least(2880, raw.departure)) end as departure
      from (select
        case when g.kind = 'finished' and f.status not in ('canceled', 'diverted')
             then round(extract(epoch from
               case when f.actual_in is not null and f.scheduled_in is not null then f.actual_in - f.scheduled_in
                    else f.actual_on - f.scheduled_on end) / 60)::int end as arrival,
        case when f.status <> 'canceled'
             then round(extract(epoch from
               case when f.actual_out is not null and f.scheduled_out is not null then f.actual_out - f.scheduled_out
                    else f.actual_off - f.scheduled_off end) / 60)::int end as departure) raw
    ) dl
    left join lateral (
      select a.icao, a.lat, a.lon, a.tz, a.country from public.airports a
      where a.icao = f.origin_icao or a.iata = f.origin_iata
      order by (a.icao = f.origin_icao) desc nulls last limit 1) o on true
    left join lateral (
      select a.icao, a.lat, a.lon, a.country from public.airports a
      where a.icao = f.destination_icao or a.iata = f.destination_iata
      order by (a.icao = f.destination_icao) desc nulls last limit 1) d on true
    where g.kind <> 'stuck_unflown' and coalesce(p.status, 'active') = 'active'
    on conflict (user_id, flight_id) do nothing
    returning 1
  )
  select (select count(*) from ins), (select count(*) from gone where kind = 'stuck_unflown')
    into n, n_dropped;
  if n_dropped > 0 then
    raise log 'archive_landed_flights: % follow(s) of stuck flights never seen leaving removed', n_dropped;
  end if;
  return n;
end;
$$;

-- archive_account as in 20261107000030, but private flights are not copied into the archive.
create or replace function public.archive_account(p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_table text;
  v_rows jsonb;
  v_data jsonb := '{}'::jsonb;
begin
  if exists (select 1 from archive.deleted_accounts where user_id = p_user) then
    return;
  end if;
  foreach v_table in array array['profiles', 'past_flights', 'user_flights', 'friendships', 'friend_settings',
    'flight_shares', 'notification_preferences', 'push_tokens', 'sms_alerts', 'sms_flight_prefs', 'sms_log',
    'favorite_airports']
  loop
    -- Deleting the account deletes its private flights too, so their Passport rows stay out of the archive.
    execute format('select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from public.%I t where t.user_id = $1'
                   || case when v_table = 'past_flights'
                           then ' and not (t.ident = '''' and coalesce(t.airline, '''') = '''')' else '' end,
                   v_table)
      into v_rows using p_user;
    v_data := v_data || jsonb_build_object(v_table, v_rows);
  end loop;
  insert into archive.deleted_accounts (user_id, email, data)
  values (p_user, (select email from auth.users where id = p_user), v_data)
  on conflict (user_id) do nothing;
end; $$;
revoke all on function public.archive_account(uuid) from public, anon, authenticated;
grant execute on function public.archive_account(uuid) to service_role;
