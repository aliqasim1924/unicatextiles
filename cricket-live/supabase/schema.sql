-- Cricket Live — Supabase schema
-- Run once in Supabase → SQL Editor → New query → paste → Run.
--
-- Design:
--   matches        one row per match; `state` holds the compact overlay snapshot the phone renders.
--   match_events   append-only ball-by-ball log; the scorer replays it to compute the score (undo = delete last).
-- Anyone with the anon key can READ (the phone and the browser overlay need no login).
-- Only the signed-in scorer who created a match can WRITE to it.

create extension if not exists pgcrypto;

create table if not exists public.matches (
  id          uuid primary key default gen_random_uuid(),
  owner_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title       text not null,
  setup       jsonb not null,
  display     jsonb not null default '{"showOverlay": true, "banner": null, "showThisOver": true}'::jsonb,
  state       jsonb,
  status      text not null default 'setup' check (status in ('setup', 'live', 'innings_break', 'completed')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists matches_updated_idx on public.matches (updated_at desc);

create table if not exists public.match_events (
  id          bigint generated always as identity primary key,
  match_id    uuid not null references public.matches (id) on delete cascade,
  seq         integer not null,
  payload     jsonb not null,
  created_at  timestamptz not null default now(),
  unique (match_id, seq) -- stops a double-tap (or a second scorer tab) from recording the same ball twice
);

create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists matches_touch on public.matches;
create trigger matches_touch before update on public.matches
  for each row execute function public.touch_updated_at();

-- Row Level Security
alter table public.matches enable row level security;
alter table public.match_events enable row level security;

drop policy if exists "matches readable by everyone" on public.matches;
create policy "matches readable by everyone" on public.matches
  for select using (true);

drop policy if exists "owner inserts matches" on public.matches;
create policy "owner inserts matches" on public.matches
  for insert to authenticated with check (owner_id = auth.uid());

drop policy if exists "owner updates matches" on public.matches;
create policy "owner updates matches" on public.matches
  for update to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());

drop policy if exists "owner deletes matches" on public.matches;
create policy "owner deletes matches" on public.matches
  for delete to authenticated using (owner_id = auth.uid());

drop policy if exists "events readable by everyone" on public.match_events;
create policy "events readable by everyone" on public.match_events
  for select using (true);

drop policy if exists "owner writes events" on public.match_events;
create policy "owner writes events" on public.match_events
  for all to authenticated
  using (exists (select 1 from public.matches m where m.id = match_id and m.owner_id = auth.uid()))
  with check (exists (select 1 from public.matches m where m.id = match_id and m.owner_id = auth.uid()));

-- Realtime: push every score change on `matches` to the phone instantly.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'matches'
  ) then
    alter publication supabase_realtime add table public.matches;
  end if;
end $$;
