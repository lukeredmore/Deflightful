-- Private flights: a flight on a private aircraft, typed by the traveller and visible to them alone (spec
-- docs/superpowers/specs/2026-12-25-private-jet-own-flight-design.md). It is a flights row with an owner, so
-- following, realtime, pushes and the archive work as they are. A registration, a route and a time say where
-- a person is, so every reader below leaves other people's private flights out.

-- Null for airline flights, which every signed-in user may read.
alter table public.flights add column owner_id uuid references auth.users (id) on delete cascade;
create index flights_owner_id_idx on public.flights (owner_id) where owner_id is not null;

-- One row per private flight: what the tracking job knows about the aircraft. Only the latest state is kept,
-- never a path. The sources say whether each runway time was seen by a receiver or entered by the owner.
create table public.private_flight_tracks (
  flight_id       uuid primary key references public.flights (id) on delete cascade,
  icao24          text,
  state           text not null default 'waiting'
                    check (state in ('off', 'waiting', 'searching', 'tracked', 'blocked', 'done')),
  off_source      text check (off_source in ('seen', 'entered')),
  on_source       text check (on_source in ('seen', 'entered')),
  last_seen_at    timestamptz,
  last_checked_at timestamptz,
  asked_at        timestamptz
);

-- One row per private flight created, for the monthly limit: it outlives the flight, so removing a flight
-- does not give the add back. Never says which flight.
create table public.private_flight_adds (
  user_id    uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);
create index private_flight_adds_user_created_idx on public.private_flight_adds (user_id, created_at);

-- ---------------------------------------------------------------------------------------------------
-- Who reads what. Realtime applies flights_read to each subscriber too.
alter policy flights_read on public.flights using (owner_id is null or owner_id = auth.uid());
-- The subquery runs under flights_read, so an event is as visible as its flight.
alter policy flight_events_read on public.flight_events
  using (exists (select 1 from public.flights f where f.id = flight_id));

alter table public.private_flight_tracks enable row level security;
create policy private_flight_tracks_read on public.private_flight_tracks for select to authenticated
  using (exists (select 1 from public.flights f where f.id = flight_id));
revoke all on public.private_flight_tracks from anon, authenticated;
grant select on public.private_flight_tracks to authenticated;

alter table public.private_flight_adds enable row level security;
-- No policy and no client grants: service role only.
revoke all on public.private_flight_adds from anon, authenticated;

-- Nobody but the owner can follow a private flight or get its Live Activity, whatever the caller checked.
create function public.refuse_foreign_private_flight() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.flights f
             where f.id = new.flight_id and f.owner_id is not null and f.owner_id <> new.user_id) then
    raise exception 'private flight';
  end if;
  return new;
end;
$$;
create trigger user_flights_refuse_foreign_private before insert or update on public.user_flights
  for each row execute function public.refuse_foreign_private_flight();
create trigger push_tokens_refuse_foreign_private before insert or update on public.push_tokens
  for each row execute function public.refuse_foreign_private_flight();

-- ---------------------------------------------------------------------------------------------------
-- Creates a private flight, its track and its follow in one transaction, under the lock try_follow uses, so
-- parallel requests cannot pass a limit. Returns { result, flight_id }:
--   ok             created and followed
--   exists         the owner already has it: same registration, departure within 2 hours, not finished
--   monthly_limit  10 private flights were created in the last 30 days
--   plan_limit     the free plan's follows are used up; nothing is kept
create function public.create_private_flight(
  p_user uuid, p_registration text, p_origin text, p_destination text, p_out timestamptz, p_in timestamptz,
  p_in_estimated boolean, p_type text, p_state text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('follow:' || p_user::text, 0));
  select f.id into v_id from public.flights f
  where f.owner_id = p_user and f.registration = p_registration
    and f.scheduled_out between p_out - interval '2 hours' and p_out + interval '2 hours'
    and f.status not in ('arrived', 'landed', 'canceled', 'diverted')
  order by f.scheduled_out
  limit 1;
  if v_id is not null then
    return jsonb_build_object('result', 'exists', 'flight_id', v_id);
  end if;
  if (select count(*) from public.private_flight_adds
      where user_id = p_user and created_at > now() - interval '30 days') >= 10 then
    return jsonb_build_object('result', 'monthly_limit', 'flight_id', null);
  end if;

  v_id := gen_random_uuid();
  insert into public.flights (
    id, provider_id, owner_id, ident, registration, aircraft_type,
    origin_icao, origin_iata, destination_icao, destination_iata,
    scheduled_out, scheduled_in, estimated_in, status)
  values (
    v_id, 'private:' || v_id, p_user, p_registration, p_registration, p_type,
    p_origin, (select a.iata from public.airports a where a.icao = p_origin),
    p_destination, (select a.iata from public.airports a where a.icao = p_destination),
    p_out, case when p_in_estimated then null else p_in end, case when p_in_estimated then p_in end, 'scheduled');
  if public.try_follow(p_user, v_id) = 'plan_limit' then
    delete from public.flights where id = v_id;
    return jsonb_build_object('result', 'plan_limit', 'flight_id', null);
  end if;
  insert into public.private_flight_tracks (flight_id, state) values (v_id, p_state);
  insert into public.private_flight_adds (user_id) values (p_user);
  return jsonb_build_object('result', 'ok', 'flight_id', v_id);
end;
$$;

revoke execute on function
  public.refuse_foreign_private_flight(),
  public.create_private_flight(uuid, text, text, text, timestamptz, timestamptz, boolean, text, text)
from public, anon, authenticated;
grant execute on function
  public.create_private_flight(uuid, text, text, text, timestamptz, timestamptz, boolean, text, text)
to service_role;

-- ---------------------------------------------------------------------------------------------------
-- Existing readers, each with its current body plus the owner filter (create or replace keeps the grants).

-- No provider knows a private flight, so none is asked about it.
create or replace function public.poll_candidates(p_limit int default 500)
returns table (
  id uuid, provider_id text, ident text, operator text,
  origin_icao text, origin_iata text, destination_icao text, destination_iata text,
  scheduled_out timestamptz, scheduled_in timestamptz, estimated_out timestamptz,
  estimated_in timestamptz, actual_out timestamptz, actual_off timestamptz,
  actual_on timestamptz, actual_in timestamptz,
  gate_origin text, gate_destination text, terminal_origin text, terminal_destination text,
  baggage_belt text, aircraft_type text, registration text,
  status public.flight_status, updated_at timestamptz, last_polled_at timestamptz
)
language sql stable security definer set search_path = '' as $$
  select f.id, f.provider_id, f.ident, f.operator,
    f.origin_icao, f.origin_iata, f.destination_icao, f.destination_iata,
    f.scheduled_out, f.scheduled_in, f.estimated_out, f.estimated_in,
    f.actual_out, f.actual_off, f.actual_on, f.actual_in,
    f.gate_origin, f.gate_destination, f.terminal_origin, f.terminal_destination,
    f.baggage_belt, f.aircraft_type, f.registration,
    f.status, f.updated_at, p.last_polled_at
  from public.flights f
  left join public.provider_polls p on p.flight_id = f.id
  where f.owner_id is null
    and f.status not in ('arrived', 'canceled', 'diverted')
    and exists (select 1 from public.user_flights uf where uf.flight_id = f.id)
    and coalesce(f.estimated_out, f.scheduled_out) between now() - interval '30 hours'
                                                      and now() + interval '8 hours'
  order by coalesce(f.estimated_out, f.scheduled_out)
  limit greatest(p_limit, 0);
$$;

-- Friends never see one.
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

-- Nor hear about one.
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
    and not coalesce(s.sharing_paused, false)
    and coalesce(p.status, 'active') = 'active'
    and not exists (select 1 from public.profiles d where d.user_id = w.user_id and d.status = 'deleted')
    and not exists (select 1 from public.user_flights mine where mine.user_id = w.user_id and mine.flight_id = p_flight);
$$;

-- The monthly limit looks back 30 days. cron.schedule upserts by name.
select cron.schedule('private-flight-adds-prune', '50 4 * * *',
  $$delete from public.private_flight_adds where created_at < now() - interval '30 days'$$);
