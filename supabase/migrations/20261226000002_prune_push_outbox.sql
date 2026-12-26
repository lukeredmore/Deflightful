-- Prune delivered push_outbox rows older than 30 days in prune_maintenance().

create index if not exists push_outbox_delivered_idx
  on public.push_outbox (delivered_at)
  where delivered_at is not null;

create or replace function public.prune_maintenance(p_batch int default 5000, p_max_loops int default 20)
returns jsonb
language plpgsql set search_path = '' as $$
declare
  n int; i int;
  n_rate int := 0; n_route int := 0; n_snap int := 0; n_lease int := 0; n_inbox int := 0; n_events int := 0;
  n_outbox int := 0;
begin
  -- Rate limits look back at most an hour.
  for i in 1..p_max_loops loop
    delete from public.rate_events where id in (
      select id from public.rate_events where at < now() - interval '2 hours' limit p_batch);
    get diagnostics n = row_count; n_rate := n_rate + n;
    exit when n < p_batch;
  end loop;
  -- Route searches are reused for 10 minutes (flight-lookup ROUTE_CACHE_MINUTES); an hour is past it.
  for i in 1..p_max_loops loop
    delete from public.route_cache where (origin_icao, destination_icao, date) in (
      select origin_icao, destination_icao, date from public.route_cache
      where fetched_at < now() - interval '1 hour' limit p_batch);
    get diagnostics n = row_count; n_route := n_route + n;
    exit when n < p_batch;
  end loop;
  -- Snapshots of airports nobody opened for a week.
  for i in 1..p_max_loops loop
    delete from public.airport_snapshots where (icao, kind) in (
      select icao, kind from public.airport_snapshots
      where coalesce(last_viewed_at, fetched_at) < now() - interval '7 days' limit p_batch);
    get diagnostics n = row_count; n_snap := n_snap + n;
    exit when n < p_batch;
  end loop;
  for i in 1..p_max_loops loop
    delete from public.airport_refresh_leases where (icao, kind) in (
      select icao, kind from public.airport_refresh_leases
      where until < now() - interval '1 hour' limit p_batch);
    get diagnostics n = row_count; n_lease := n_lease + n;
    exit when n < p_batch;
  end loop;
  -- Processed deliveries after 30 days. Failed rows awaiting replay (processed_at null) stay.
  for i in 1..p_max_loops loop
    delete from public.webhook_inbox where id in (
      select id from public.webhook_inbox
      where processed_at is not null and received_at < now() - interval '30 days' limit p_batch);
    get diagnostics n = row_count; n_inbox := n_inbox + n;
    exit when n < p_batch;
  end loop;
  -- Delivered push notifications after 30 days. Pending rows (delivered_at null) stay.
  for i in 1..p_max_loops loop
    delete from public.push_outbox where id in (
      select id from public.push_outbox
      where delivered_at is not null and delivered_at < now() - interval '30 days' limit p_batch);
    get diagnostics n = row_count; n_outbox := n_outbox + n;
    exit when n < p_batch;
  end loop;
  -- Events older than 90 days of flights nobody follows.
  for i in 1..p_max_loops loop
    delete from public.flight_events where id in (
      select e.id from public.flight_events e
      where e.received_at < now() - interval '90 days'
        and not exists (select 1 from public.user_flights uf where uf.flight_id = e.flight_id)
      limit p_batch);
    get diagnostics n = row_count; n_events := n_events + n;
    exit when n < p_batch;
  end loop;
  return jsonb_build_object(
    'rate_events', n_rate, 'route_cache', n_route, 'airport_snapshots', n_snap,
    'airport_refresh_leases', n_lease, 'webhook_inbox', n_inbox, 'push_outbox', n_outbox,
    'flight_events', n_events);
end;
$$;

revoke execute on function public.prune_maintenance(int, int) from public, anon, authenticated;
grant execute on function public.prune_maintenance(int, int) to service_role;
