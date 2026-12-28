-- Distinguish flights the user is taking from flights they are watching for someone else,
-- with an optional traveler name (plain user-typed text, no contacts access) for future group maps.
-- Watched flights get first-class live tracking and archive into past_flights with is_watching = true,
-- but stay out of Passport totals, Runway Regulars, and friend flight/passport sharing.

alter table public.user_flights
  add column is_watching boolean not null default false,
  add column traveler_name text,
  add constraint user_flights_traveler_name_check
    check (traveler_name is null or char_length(btrim(traveler_name)) between 1 and 80);

grant update (is_watching, traveler_name) on public.user_flights to authenticated;

alter table public.past_flights
  add column is_watching boolean not null default false,
  add column traveler_name text,
  add constraint past_flights_traveler_name_check
    check (traveler_name is null or char_length(btrim(traveler_name)) between 1 and 80);

-- Normalize is_watching and traveler_name on writes (based on 20261030000013_manual_past_flights.sql).
create or replace function public.past_flights_fill()
returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  o_icao text; o_lat float8; o_lon float8; o_tz text; o_country text;
  d_icao text; d_lat float8; d_lon float8; d_country text;
  moved boolean := false;
begin
  new.is_watching := coalesce(new.is_watching, false);
  new.traveler_name := nullif(btrim(new.traveler_name), '');

  if tg_op = 'INSERT' and new.flight_id is not null then
    new.source := 'archive';
  end if;
  if new.source = 'archive' then
    return new;
  end if;

  new.ident := upper(regexp_replace(coalesce(new.ident, ''), '\s', '', 'g'));
  new.origin_icao := upper(btrim(coalesce(new.origin_icao, '')));
  new.destination_icao := upper(btrim(coalesce(new.destination_icao, '')));
  new.airline := nullif(btrim(new.airline), '');
  new.aircraft_type := nullif(upper(btrim(new.aircraft_type)), '');
  new.registration := nullif(upper(btrim(new.registration)), '');
  new.delay_minutes := coalesce(new.delay_minutes, 0);
  new.status := coalesce(new.status, 'completed');

  -- ICAO match wins over IATA, as in archive_landed_flights.
  select a.icao, a.lat, a.lon, a.tz, a.country into o_icao, o_lat, o_lon, o_tz, o_country
    from public.airports a where a.icao = new.origin_icao or a.iata = new.origin_icao
    order by (a.icao = new.origin_icao) desc limit 1;
  select a.icao, a.lat, a.lon, a.country into d_icao, d_lat, d_lon, d_country
    from public.airports a where a.icao = new.destination_icao or a.iata = new.destination_icao
    order by (a.icao = new.destination_icao) desc limit 1;
  new.origin_icao := coalesce(o_icao, new.origin_icao);
  new.destination_icao := coalesce(d_icao, new.destination_icao);

  if tg_op = 'UPDATE' then
    moved := (new.origin_icao, new.destination_icao) is distinct from (old.origin_icao, old.destination_icao);
  end if;

  if new.distance_km is null or new.distance_km = 0
     or (moved and new.distance_km = old.distance_km) then
    new.distance_km := coalesce(round(public.haversine_km(o_lat, o_lon, d_lat, d_lon))::int, 0);
  end if;
  if new.origin_country is null or (moved and new.origin_country is not distinct from old.origin_country) then
    new.origin_country := o_country;
  end if;
  if new.destination_country is null
     or (moved and new.destination_country is not distinct from old.destination_country) then
    new.destination_country := d_country;
  end if;
  if new.origin_tz is null or (moved and new.origin_tz is not distinct from old.origin_tz) then
    new.origin_tz := o_tz;
  end if;
  return new;
end;
$$;
revoke execute on function public.past_flights_fill() from public, anon, authenticated;

-- Carry is_watching and traveler_name from user_flights into past_flights on archive
-- (based on 20261225000002_archive_private_flights.sql).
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
      uf.seat_class, uf.seat, uf.reason, uf.booking_code, uf.notes, uf.seat_position,
      uf.is_watching, uf.traveler_name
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
      arrival_delay_minutes, departure_delay_minutes,
      is_watching, traveler_name)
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
      case when f.owner_id is null then dl.arrival end, case when f.owner_id is null then dl.departure end,
      g.is_watching, g.traveler_name
    from gone g
    join public.flights f on f.id = g.flight_id
    left join public.profiles p on p.user_id = g.user_id
    cross join lateral (
      select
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
revoke execute on function public.archive_landed_flights() from public, anon, authenticated;
grant execute on function public.archive_landed_flights() to service_role;

-- Friends only see the user's own flights (not watched flights; based on 20261225000001_private_flights.sql).
create or replace function public.friend_flights(p_friend uuid default null)
returns table (
  friend_id uuid, id uuid, provider_id text, ident text, operator text,
  origin_icao text, origin_iata text, destination_icao text, destination_iata text,
  scheduled_out timestamptz, scheduled_in timestamptz, estimated_out timestamptz, estimated_in timestamptz,
  scheduled_off timestamptz, scheduled_on timestamptz, estimated_off timestamptz, estimated_on timestamptz,
  actual_out timestamptz, actual_off timestamptz, actual_on timestamptz, actual_in timestamptz,
  gate_origin text, gate_destination text, terminal_origin text, terminal_destination text, baggage_belt text,
  aircraft_type text, registration text, status public.flight_status,
  position_lat float8, position_lon float8, position_altitude_ft int, position_ground_speed_kt int,
  position_heading int, position_at timestamptz, updated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select o.user_id, f.id, f.provider_id, f.ident, f.operator,
         f.origin_icao, f.origin_iata, f.destination_icao, f.destination_iata,
         f.scheduled_out, f.scheduled_in, f.estimated_out, f.estimated_in,
         f.scheduled_off, f.scheduled_on, f.estimated_off, f.estimated_on,
         f.actual_out, f.actual_off, f.actual_on, f.actual_in,
         f.gate_origin, f.gate_destination, f.terminal_origin, f.terminal_destination, f.baggage_belt,
         f.aircraft_type, f.registration, f.status,
         f.position_lat, f.position_lon, f.position_altitude_ft, f.position_ground_speed_kt,
         f.position_heading, f.position_at, f.updated_at
  from public.friendships o
  join public.friendships back on back.user_id = auth.uid() and back.friend_id = o.user_id
  join public.user_flights uf on uf.user_id = o.user_id
  join public.flights f on f.id = uf.flight_id
  left join public.friend_settings s on s.user_id = o.user_id
  left join public.profiles p on p.user_id = o.user_id
  where o.friend_id = auth.uid()
    and f.owner_id is null
    and not uf.is_watching
    and (p_friend is null or o.user_id = p_friend)
    and o.share_flights
    and not coalesce(s.sharing_paused, false)
    and coalesce(p.status, 'active') = 'active'
    and f.origin_icao is not null and f.destination_icao is not null
    and not (f.status in ('arrived', 'landed', 'canceled', 'diverted')
             and coalesce(f.actual_in, f.actual_on, f.estimated_in, f.scheduled_in, f.updated_at)
                 < now() - interval '6 hours')
  order by coalesce(f.actual_out, f.estimated_out, f.scheduled_out), f.id;
$$;
revoke execute on function public.friend_flights(uuid) from public, anon, authenticated;
grant execute on function public.friend_flights(uuid) to authenticated, service_role;

-- Friends do not receive alerts for flights the user is only watching.
create or replace function public.friend_alert_watchers(p_flight uuid)
returns table (watcher_id uuid, owner_id uuid, owner_name text, owner_emoji text)
language sql stable security definer set search_path = '' as $$
  select w.user_id, o.user_id, p.display_name, p.emoji
  from public.user_flights uf
  join public.flights f on f.id = uf.flight_id and f.owner_id is null
  join public.friendships o on o.user_id = uf.user_id and o.share_flights
  join public.friendships w on w.user_id = o.friend_id and w.friend_id = o.user_id and w.alerts
  left join public.friend_settings s on s.user_id = o.user_id
  left join public.profiles p on p.user_id = o.user_id
  where uf.flight_id = p_flight
    and not uf.is_watching
    and not coalesce(s.sharing_paused, false)
    and coalesce(p.status, 'active') = 'active'
    and not exists (select 1 from public.profiles d where d.user_id = w.user_id and d.status = 'deleted')
    and not exists (select 1 from public.user_flights mine where mine.user_id = w.user_id and mine.flight_id = p_flight);
$$;
revoke execute on function public.friend_alert_watchers(uuid) from public, anon, authenticated;
grant execute on function public.friend_alert_watchers(uuid) to service_role;

-- Friend Passport totals exclude watched flights (based on 20261031000022_friends.sql).
create or replace function public.friend_passport(p_friend uuid)
returns table (flights bigint, distance_km bigint, air_minutes bigint, airports bigint, countries bigint,
               airlines bigint)
language sql stable security definer set search_path = '' as $$
  select count(*), coalesce(sum(pf.distance_km), 0), coalesce(sum(coalesce(pf.air_minutes, pf.block_minutes)), 0),
         (select count(distinct a) from public.past_flights x,
            lateral (values (x.origin_icao), (x.destination_icao)) v(a)
          where x.user_id = p_friend and not x.is_watching and a is not null),
         (select count(distinct c) from public.past_flights x,
            lateral (values (x.origin_country), (x.destination_country)) v(c)
          where x.user_id = p_friend and not x.is_watching and c is not null),
         count(distinct pf.airline)
  from public.past_flights pf
  where pf.user_id = p_friend
    and not pf.is_watching
    and exists (
      select 1 from public.friendships o
      join public.friendships back on back.user_id = auth.uid() and back.friend_id = o.user_id
      left join public.friend_settings s on s.user_id = o.user_id
      left join public.profiles p on p.user_id = o.user_id
      where o.user_id = p_friend and o.friend_id = auth.uid() and o.share_passport
        and not coalesce(s.sharing_paused, false) and coalesce(p.status, 'active') = 'active')
  having exists (
      select 1 from public.friendships o
      join public.friendships back on back.user_id = auth.uid() and back.friend_id = o.user_id
      left join public.friend_settings s on s.user_id = o.user_id
      where o.user_id = p_friend and o.friend_id = auth.uid() and o.share_passport
        and not coalesce(s.sharing_paused, false));
$$;
revoke execute on function public.friend_passport(uuid) from public, anon, authenticated;
grant execute on function public.friend_passport(uuid) to authenticated, service_role;

-- Runway Regulars excludes watched flights (based on 20261031000035_airport_regulars.sql).
create or replace function public.airport_regulars(p_icao text)
returns table (user_id uuid, is_me boolean, display_name text, emoji text, visits bigint, last_visit date)
language sql stable security definer set search_path = '' as $$
  with people as (
    select auth.uid() as uid, true as me
    where auth.uid() is not null
    union all
    select o.user_id, false
    from public.friendships o
    join public.friendships back on back.user_id = auth.uid() and back.friend_id = o.user_id
    left join public.friend_settings s on s.user_id = o.user_id
    left join public.profiles p on p.user_id = o.user_id
    where o.friend_id = auth.uid()
      and o.share_passport
      and not coalesce(s.sharing_paused, false)
      and coalesce(p.status, 'active') = 'active'
  )
  select pe.uid, pe.me, pr.display_name, pr.emoji, count(*),
         date_trunc('month', max(pf.date))::date
  from people pe
  join public.past_flights pf on pf.user_id = pe.uid
  left join public.profiles pr on pr.user_id = pe.uid
  where upper(p_icao) in (pf.origin_icao, pf.destination_icao)
    and pf.status <> 'canceled'
    and not pf.is_watching
  group by pe.uid, pe.me, pr.display_name, pr.emoji
  order by count(*) desc, max(pf.date) desc, pe.uid
  limit 10;
$$;
revoke execute on function public.airport_regulars(text) from public, anon, authenticated;
grant execute on function public.airport_regulars(text) to authenticated, service_role;
