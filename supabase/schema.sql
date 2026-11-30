-- TapTrack shared community votes and community-added water points (Supabase / Postgres).
--
-- How to use: create a Supabase project, open its SQL editor, run this whole file once, then put the project URL and
-- its publishable key into the BACKEND settings near the top of the script in index.html.
--
-- Security model: visitors have no accounts. Each browser makes a random voter id. Row Level Security blocks every
-- direct write from the website; all writes go through the validated SECURITY DEFINER functions below, which check
-- values and apply daily rate limits. Votes are only readable as per-point totals, so voter ids are never exposed.

create table if not exists public.taptrack_votes (
  point_key  text not null check (char_length(point_key) between 3 and 64),
  voter      uuid not null,
  vote       text not null check (vote in ('working','broken','unsafe')),
  updated_at timestamptz not null default now(),
  primary key (point_key, voter)
);
create index if not exists taptrack_votes_voter_idx on public.taptrack_votes (voter, updated_at);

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

alter table public.taptrack_votes  enable row level security;
alter table public.taptrack_points enable row level security;

-- community points are public to read (without the voter column); votes are only readable as totals
drop policy if exists "taptrack points are public" on public.taptrack_points;
create policy "taptrack points are public" on public.taptrack_points for select to anon, authenticated using (true);
revoke all on public.taptrack_points from anon, authenticated;
grant select (id, name, lat, lng, source, served, country, continent, adm1, adm2, created_at) on public.taptrack_points to anon, authenticated;
revoke all on public.taptrack_votes from anon, authenticated;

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

-- this browser's own votes
create or replace function public.taptrack_my_votes(p_voter uuid)
returns table (point_key text, vote text)
language sql stable security definer set search_path = public as $$
  select point_key, vote from public.taptrack_votes where voter = p_voter;
$$;

-- cast, change, or clear (p_vote null) a vote; at most 300 vote changes per browser per day
create or replace function public.taptrack_cast_vote(p_key text, p_voter uuid, p_vote text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_vote is null then
    delete from public.taptrack_votes where point_key = p_key and voter = p_voter;
    return;
  end if;
  if p_vote not in ('working','broken','unsafe') then raise exception 'invalid vote'; end if;
  if (select count(*) from public.taptrack_votes where voter = p_voter and updated_at > now() - interval '1 day') >= 300 then
    raise exception 'daily vote limit reached';
  end if;
  insert into public.taptrack_votes (point_key, voter, vote) values (p_key, p_voter, p_vote)
  on conflict (point_key, voter) do update set vote = excluded.vote, updated_at = now();
end $$;

-- add a community water point plus the reporter's first vote; at most 20 new points per browser per day
create or replace function public.taptrack_add_point(p_voter uuid, p_name text, p_lat double precision, p_lng double precision,
  p_source text, p_served int, p_status text, p_country text, p_continent text, p_adm1 text, p_adm2 text)
returns uuid language plpgsql security definer set search_path = public as $$
declare new_id uuid;
begin
  if (select count(*) from public.taptrack_points where voter = p_voter and created_at > now() - interval '1 day') >= 20 then
    raise exception 'daily point limit reached';
  end if;
  insert into public.taptrack_points (name, lat, lng, source, served, country, continent, adm1, adm2, voter)
  values (left(trim(p_name), 60), p_lat, p_lng, left(p_source, 40), greatest(0, least(coalesce(p_served, 0), 100000)),
          left(p_country, 60), left(p_continent, 30), left(p_adm1, 80), left(p_adm2, 80), p_voter)
  returning id into new_id;
  perform public.taptrack_cast_vote('user:' || new_id, p_voter, p_status);
  return new_id;
end $$;

-- remove everything this browser contributed
create or replace function public.taptrack_clear_mine(p_voter uuid)
returns void language sql security definer set search_path = public as $$
  delete from public.taptrack_votes where voter = p_voter;
  delete from public.taptrack_votes where point_key in (select 'user:' || id from public.taptrack_points where voter = p_voter);
  delete from public.taptrack_points where voter = p_voter;
$$;

revoke all on function public.taptrack_vote_counts(), public.taptrack_my_votes(uuid), public.taptrack_cast_vote(text, uuid, text),
  public.taptrack_add_point(uuid, text, double precision, double precision, text, int, text, text, text, text, text),
  public.taptrack_clear_mine(uuid) from public;
grant execute on function public.taptrack_vote_counts(), public.taptrack_my_votes(uuid), public.taptrack_cast_vote(text, uuid, text),
  public.taptrack_add_point(uuid, text, double precision, double precision, text, int, text, text, text, text, text),
  public.taptrack_clear_mine(uuid) to anon, authenticated;
