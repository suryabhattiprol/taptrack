-- TapTrack shared community votes and community-added water points (Supabase / Postgres).
--
-- How to use:
--   1. Create a Supabase project. In Authentication > Sign In / Providers, turn on "Allow anonymous sign-ins".
--   2. Open the SQL editor, run this whole file once.
--   3. Put the project URL and its publishable key into the BACKEND settings near the top of the script in index.html.
--
-- Security model:
--   * Identity is issued by the server: each browser signs in anonymously (no email, no password) and every function
--     uses auth.uid(). Clients cannot choose or forge whose vote they are casting. Supabase rate-limits anonymous
--     sign-ins per IP address (Authentication > Rate Limits), which bounds how many identities one client can mint.
--   * Row Level Security blocks every direct write from the website; all writes go through the SECURITY DEFINER
--     functions below, which validate input.
--   * Rate limits are counted in an append-only action log, so removing and re-casting a vote cannot reset them:
--     300 actions per user per day, and at most 10 vote changes per user per water point per hour. Each user's
--     requests are serialised with a transaction-scoped advisory lock, so parallel requests cannot race past a limit.
--     There is deliberately no global per-point cap, so one user cannot lock a water point for everyone else.
--   * Votes are only readable as per-point totals, so individual voters are never exposed.

-- remove earlier drafts of these functions that took a client-supplied voter id (safe if they never existed)
drop function if exists public.taptrack_cast_vote(text, uuid, text);
drop function if exists public.taptrack_my_votes(uuid);
drop function if exists public.taptrack_add_point(uuid, text, double precision, double precision, text, int, text, text, text, text, text);
drop function if exists public.taptrack_clear_mine(uuid);
drop function if exists public.taptrack_log_action(text, text, int);

create table if not exists public.taptrack_votes (
  point_key  text not null check (point_key ~ '^(wpdx|osm|user):[0-9a-f-]{1,40}$'),
  voter      uuid not null,
  vote       text not null check (vote in ('working','broken','unsafe')),
  updated_at timestamptz not null default now(),
  primary key (point_key, voter)
);

-- if the table already existed from an earlier draft, make sure the strict point_key format check is in place
alter table public.taptrack_votes drop constraint if exists taptrack_votes_point_key_check;
alter table public.taptrack_votes add constraint taptrack_votes_point_key_check check (point_key ~ '^(wpdx|osm|user):[0-9a-f-]{1,40}$');

create table if not exists public.taptrack_points (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(name) between 1 and 60),
  lat        double precision not null check (lat between -90 and 90),
  lng        double precision not null check (lng between -180 and 180),
  source     text not null check (char_length(source) between 1 and 40),
  served     integer not null default 0 check (served between 0 and 100000),
  country    text check (char_length(country) <= 60),
  continent  text check (char_length(continent) <= 30),
  adm1       text check (char_length(adm1) <= 80),
  adm2       text check (char_length(adm2) <= 80),
  voter      uuid not null,
  created_at timestamptz not null default now()
);
create index if not exists taptrack_points_voter_idx on public.taptrack_points (voter, created_at);

-- append-only log of every write action, used only for rate limiting (rows are never deleted by user actions)
create table if not exists public.taptrack_actions (
  id        bigserial primary key,
  voter     uuid not null,
  action    text not null,
  point_key text,
  at        timestamptz not null default now()
);
create index if not exists taptrack_actions_voter_idx on public.taptrack_actions (voter, at);
create index if not exists taptrack_actions_voter_point_idx on public.taptrack_actions (voter, point_key, at);

alter table public.taptrack_votes   enable row level security;
alter table public.taptrack_points  enable row level security;
alter table public.taptrack_actions enable row level security;

-- community points are public to read (without the voter column); votes only as totals; the action log not at all
drop policy if exists "taptrack points are public" on public.taptrack_points;
create policy "taptrack points are public" on public.taptrack_points for select to anon, authenticated using (true);
revoke all on public.taptrack_points from anon, authenticated;
grant select (id, name, lat, lng, source, served, country, continent, adm1, adm2, created_at) on public.taptrack_points to anon, authenticated;
revoke all on public.taptrack_votes, public.taptrack_actions from anon, authenticated;

-- records an action after checking the caller's limits; raises if a limit is hit.
-- The advisory lock (held until the calling transaction ends) serialises each user's requests, so concurrent calls
-- cannot all pass the count before any of them is logged.
create or replace function public.taptrack_log_action(p_action text, p_key text, p_daily int)
returns uuid language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'sign-in required'; end if;
  perform pg_advisory_xact_lock(hashtext('taptrack:' || uid::text));
  if (select count(*) from public.taptrack_actions where voter = uid and at > now() - interval '1 day') >= p_daily then
    raise exception 'daily limit reached';
  end if;
  if p_key is not null and (select count(*) from public.taptrack_actions
      where voter = uid and point_key = p_key and at > now() - interval '1 hour') >= 10 then
    raise exception 'too many changes to this vote right now';
  end if;
  insert into public.taptrack_actions (voter, action, point_key) values (uid, p_action, p_key);
  return uid;
end $$;

-- vote totals per water point
create or replace function public.taptrack_vote_counts()
returns table (point_key text, working int, broken int, unsafe int)
language sql stable security definer set search_path = public as $$
  select point_key,
         count(*) filter (where vote = 'working')::int,
         count(*) filter (where vote = 'broken')::int,
         count(*) filter (where vote = 'unsafe')::int
  from public.taptrack_votes group by point_key;
$$;

-- the signed-in user's own votes
create or replace function public.taptrack_my_votes()
returns table (point_key text, vote text)
language sql stable security definer set search_path = public as $$
  select point_key, vote from public.taptrack_votes where voter = auth.uid();
$$;

-- cast, change, or clear (p_vote null) the signed-in user's vote on one water point
create or replace function public.taptrack_cast_vote(p_key text, p_vote text)
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid;
begin
  if p_key is null or p_key !~ '^(wpdx|osm|user):[0-9a-f-]{1,40}$' then raise exception 'invalid water point'; end if;
  if p_vote is not null and p_vote not in ('working','broken','unsafe') then raise exception 'invalid vote'; end if;
  if p_key like 'user:%' and not exists (select 1 from public.taptrack_points where 'user:' || id = p_key) then
    raise exception 'unknown water point';
  end if;
  uid := public.taptrack_log_action(case when p_vote is null then 'unvote' else 'vote' end, p_key, 300);
  if p_vote is null then
    delete from public.taptrack_votes where point_key = p_key and voter = uid;
  else
    insert into public.taptrack_votes (point_key, voter, vote) values (p_key, uid, p_vote)
    on conflict (point_key, voter) do update set vote = excluded.vote, updated_at = now();
  end if;
end $$;

-- add a community water point plus the reporter's first vote; at most 20 new points per user per day
create or replace function public.taptrack_add_point(p_name text, p_lat double precision, p_lng double precision,
  p_source text, p_served int, p_status text, p_country text, p_continent text, p_adm1 text, p_adm2 text)
returns uuid language plpgsql security definer set search_path = public as $$
declare uid uuid; new_id uuid;
begin
  if p_status not in ('working','broken','unsafe') then raise exception 'invalid status'; end if;
  uid := public.taptrack_log_action('add_point', null, 300);
  if (select count(*) from public.taptrack_points where voter = uid and created_at > now() - interval '1 day') >= 20 then
    raise exception 'daily point limit reached';
  end if;
  insert into public.taptrack_points (name, lat, lng, source, served, country, continent, adm1, adm2, voter)
  values (left(trim(p_name), 60), p_lat, p_lng, left(p_source, 40), greatest(0, least(coalesce(p_served, 0), 100000)),
          left(p_country, 60), left(p_continent, 30), left(p_adm1, 80), left(p_adm2, 80), uid)
  returning id into new_id;
  insert into public.taptrack_votes (point_key, voter, vote) values ('user:' || new_id, uid, p_status);
  return new_id;
end $$;

-- remove everything the signed-in user contributed (counts against the daily action limit)
create or replace function public.taptrack_clear_mine()
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid;
begin
  uid := public.taptrack_log_action('clear', null, 300);
  delete from public.taptrack_votes where voter = uid;
  delete from public.taptrack_votes where point_key in (select 'user:' || id from public.taptrack_points where voter = uid);
  delete from public.taptrack_points where voter = uid;
end $$;

revoke all on function public.taptrack_log_action(text, text, int) from public, anon, authenticated;
revoke all on function public.taptrack_vote_counts(), public.taptrack_my_votes(), public.taptrack_cast_vote(text, text),
  public.taptrack_add_point(text, double precision, double precision, text, int, text, text, text, text, text),
  public.taptrack_clear_mine() from public;
grant execute on function public.taptrack_vote_counts() to anon, authenticated;
grant execute on function public.taptrack_my_votes(), public.taptrack_cast_vote(text, text),
  public.taptrack_add_point(text, double precision, double precision, text, int, text, text, text, text, text),
  public.taptrack_clear_mine() to authenticated;
