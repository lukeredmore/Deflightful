create table if not exists public.push_outbox (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete cascade,
  flight_id uuid references public.flights(id) on delete set null,
  kind text not null,
  title text not null,
  body text not null,
  level text not null default 'info',
  deep_link text not null,
  tag text,
  created_at timestamptz not null default now(),
  delivered_at timestamptz
);

create index if not exists push_outbox_pending_idx
  on public.push_outbox (created_at)
  where delivered_at is null;

alter table public.push_outbox enable row level security;
