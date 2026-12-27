-- Editing a private flight and what its owner says about it (private-flight). Each call changes the flight and
-- its track in one transaction under the flight's row lock, so the tracking job never sees one without the
-- other. Lock order everywhere: the owner's follow lock (when an add or a duplicate counts), the flight, its track.
-- Both return { result, flight }, with the flights row on ok and null otherwise. A refusal changes nothing.

-- Replaces the plan of a flight that has not left:
--   not_found      no such private flight of p_user
--   too_late       it has left or is over
--   exists         p_user has another one: same registration, departure within 2 hours, not finished
--   monthly_limit  another registration counts as an add, and 10 were made in the last 30 days
create function public.edit_private_flight(
  p_user uuid, p_flight uuid, p_registration text, p_origin text, p_destination text, p_out timestamptz,
  p_in timestamptz, p_in_estimated boolean, p_type text, p_state text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  f public.flights;
  v_other boolean;
begin
  perform pg_advisory_xact_lock(hashtextextended('follow:' || p_user::text, 0));
  select * into f from public.flights where id = p_flight and owner_id = p_user for update;
  if not found then
    return jsonb_build_object('result', 'not_found', 'flight', null);
  end if;
  if f.actual_off is not null or f.status not in ('scheduled', 'departed', 'unknown') then
    return jsonb_build_object('result', 'too_late', 'flight', null);
  end if;
  if exists (select 1 from public.flights o
             where o.owner_id = p_user and o.id <> p_flight and o.registration = p_registration
               and o.scheduled_out between p_out - interval '2 hours' and p_out + interval '2 hours'
               and o.status not in ('arrived', 'landed', 'canceled', 'diverted')) then
    return jsonb_build_object('result', 'exists', 'flight', null);
  end if;
  v_other := f.registration is distinct from p_registration;
  if v_other then
    if (select count(*) from public.private_flight_adds
        where user_id = p_user and created_at > now() - interval '30 days') >= 10 then
      return jsonb_build_object('result', 'monthly_limit', 'flight', null);
    end if;
    insert into public.private_flight_adds (user_id) values (p_user);
  end if;

  update public.flights set
    ident = p_registration, registration = p_registration, aircraft_type = p_type,
    origin_icao = p_origin, origin_iata = (select a.iata from public.airports a where a.icao = p_origin),
    destination_icao = p_destination,
    destination_iata = (select a.iata from public.airports a where a.icao = p_destination),
    scheduled_out = p_out,
    scheduled_in = case when p_in_estimated then null else p_in end,
    estimated_in = case when p_in_estimated then p_in end,
    position_lat = case when v_other then null else position_lat end,
    position_lon = case when v_other then null else position_lon end,
    position_altitude_ft = case when v_other then null else position_altitude_ft end,
    position_ground_speed_kt = case when v_other then null else position_ground_speed_kt end,
    position_heading = case when v_other then null else position_heading end,
    position_at = case when v_other then null else position_at end,
    updated_at = now()
  where id = p_flight
  returning * into f;
  -- Another aircraft is looked up again. The same one keeps what is known, and tracking that gave up on the
  -- old times, or had no source, starts again.
  update public.private_flight_tracks set
    icao24 = case when v_other then null else icao24 end,
    state = case when v_other or state in ('done', 'off') then p_state else state end,
    last_seen_at = case when v_other then null else last_seen_at end,
    last_checked_at = case when v_other then null else last_checked_at end,
    asked_at = null
  where flight_id = p_flight;
  return jsonb_build_object('result', 'ok', 'flight', to_jsonb(f));
end;
$$;

-- p_action is took_off, landed or canceled; p_at the time of the first two; p_destination (ICAO) where it
-- landed when that is not the planned airport. No event is written, so no push goes out.
--   not_found        no such private flight of p_user
--   too_late         the flight is past the point where this can be said
--   too_early        p_at is more than 12 hours before the planned departure
--   before_take_off  p_at is before the take-off
create function public.act_on_private_flight(
  p_user uuid, p_flight uuid, p_action text, p_at timestamptz, p_destination text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  f public.flights;
  v_refusal text;
begin
  if p_action is null or p_action not in ('took_off', 'landed', 'canceled') then
    raise exception 'unknown action';
  end if;
  select * into f from public.flights where id = p_flight and owner_id = p_user for update;
  v_refusal := case
    when not found then 'not_found'
    when p_action = 'canceled' and (f.actual_off is not null or f.status not in ('scheduled', 'departed', 'unknown'))
      then 'too_late'
    when p_action = 'took_off' and f.status not in ('scheduled', 'departed', 'unknown', 'en_route') then 'too_late'
    -- Landed again corrects the time or the airport.
    when p_action = 'landed' and f.status not in ('scheduled', 'departed', 'unknown', 'en_route', 'landed')
      then 'too_late'
    when p_action <> 'canceled' and p_at < f.scheduled_out - interval '12 hours' then 'too_early'
    when p_action = 'landed' and p_at < f.actual_off then 'before_take_off'
  end;
  if v_refusal is not null then
    return jsonb_build_object('result', v_refusal, 'flight', null);
  end if;

  if p_action = 'took_off' then
    -- An arrival nobody typed follows the take-off by as much as it moved from the plan, or from the take-off said
    -- before: the trip keeps its planned length, however often the time is corrected.
    update public.flights set
      estimated_in = case when scheduled_in is null then estimated_in + (p_at - coalesce(actual_off, scheduled_out))
        else estimated_in end,
      actual_off = p_at, status = 'en_route', updated_at = now()
    where id = p_flight returning * into f;
    update public.private_flight_tracks set off_source = 'entered' where flight_id = p_flight;
  elsif p_action = 'landed' then
    update public.flights set
      actual_on = p_at, status = 'landed',
      destination_icao = coalesce(p_destination, destination_icao),
      destination_iata = case when p_destination is null then destination_iata
        else (select a.iata from public.airports a where a.icao = p_destination) end,
      updated_at = now()
    where id = p_flight returning * into f;
    update public.private_flight_tracks set on_source = 'entered', state = 'done' where flight_id = p_flight;
  else
    update public.flights set status = 'canceled', updated_at = now()
    where id = p_flight returning * into f;
    update public.private_flight_tracks set state = 'done' where flight_id = p_flight;
  end if;
  return jsonb_build_object('result', 'ok', 'flight', to_jsonb(f));
end;
$$;

revoke execute on function
  public.edit_private_flight(uuid, uuid, text, text, text, timestamptz, timestamptz, boolean, text, text),
  public.act_on_private_flight(uuid, uuid, text, timestamptz, text)
from public, anon, authenticated;
grant execute on function
  public.edit_private_flight(uuid, uuid, text, text, text, timestamptz, timestamptz, boolean, text, text),
  public.act_on_private_flight(uuid, uuid, text, timestamptz, text)
to service_role;
