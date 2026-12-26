create or replace function public.fpl_create_profile_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  profile_name text;
begin
  profile_name := left(coalesce(
    nullif(btrim(new.raw_user_meta_data ->> 'display_name'), ''),
    nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
    'Manager'
  ), 30);

  insert into public.fpl_profiles (id, username, display_name)
  values (
    new.id,
    'manager-' || substring(replace(new.id::text, '-', '') from 1 for 8),
    profile_name
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

drop trigger if exists fpl_create_profile_after_signup on auth.users;
create trigger fpl_create_profile_after_signup
  after insert on auth.users
  for each row execute function public.fpl_create_profile_for_new_user();

insert into public.fpl_profiles (id, username, display_name)
select
  users.id,
  'manager-' || substring(replace(users.id::text, '-', '') from 1 for 8),
  left(coalesce(
    nullif(btrim(users.raw_user_meta_data ->> 'display_name'), ''),
    nullif(split_part(coalesce(users.email, ''), '@', 1), ''),
    'Manager'
  ), 30)
from auth.users as users
on conflict (id) do nothing;

alter table public.fpl_profiles enable row level security;
alter table public.fpl_sessions enable row level security;

drop policy if exists "Users can update own profile" on public.fpl_profiles;
create policy "Users can update own profile"
  on public.fpl_profiles for update
  using (auth.uid() = id)
  with check (auth.uid() = id);

revoke insert, update, delete on public.fpl_profiles from anon, authenticated;
grant select on public.fpl_profiles to anon, authenticated;
grant update (display_name, avatar_url, country_code, is_public)
  on public.fpl_profiles to authenticated;

drop policy if exists "Users manage own sessions" on public.fpl_sessions;
drop policy if exists "Users can read own sessions" on public.fpl_sessions;
create policy "Users can read own sessions"
  on public.fpl_sessions for select
  using (auth.uid() = user_id);

revoke all on public.fpl_sessions from anon, authenticated;
grant select on public.fpl_sessions to authenticated;

create or replace function public.fpl_submit_score(p_game_mode text, p_score integer)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
begin
  if current_user_id is null then
    raise exception 'Sign in is required to save an online score.';
  end if;

  if p_game_mode is null or p_game_mode not in (
    'trivia', 'name-10', 'who-am-i', 'price', 'higher-lower',
    'odd-one-out', 'build-xi', 'head-to-head'
  ) then
    raise exception 'Unsupported game mode.';
  end if;

  if p_score is null or p_score < 0 or p_score > 5000 then
    raise exception 'Score must be between 0 and 5000.';
  end if;

  insert into public.fpl_sessions (
    user_id, game_mode, status, completed_at, total_score
  ) values (
    current_user_id, p_game_mode, 'completed', now(), p_score
  );

  update public.fpl_profiles as profile
  set total_points = (
    select coalesce(sum(session.total_score), 0)::integer
    from public.fpl_sessions as session
    where session.user_id = current_user_id
      and session.status = 'completed'
  ),
  updated_at = now()
  where profile.id = current_user_id;

  if not found then
    raise exception 'The account profile is missing. Please sign out and sign in again.';
  end if;
end;
$$;

revoke all on function public.fpl_submit_score(text, integer) from public, anon, authenticated;
grant execute on function public.fpl_submit_score(text, integer) to authenticated;

create or replace function public.fpl_get_leaderboard(p_limit integer default 50)
returns table (
  rank_position integer,
  user_id uuid,
  username text,
  display_name text,
  total_points integer,
  games_played integer,
  best_score integer
)
language sql
stable
security definer
set search_path = ''
as $$
  with player_totals as (
    select
      profile.id,
      profile.username,
      profile.display_name,
      coalesce(sum(session.total_score), 0)::integer as points,
      count(session.id)::integer as games,
      coalesce(max(session.total_score), 0)::integer as best
    from public.fpl_profiles as profile
    join public.fpl_sessions as session
      on session.user_id = profile.id
      and session.status = 'completed'
      and session.game_mode = 'head-to-head'
    where profile.is_public
    group by profile.id, profile.username, profile.display_name
    having count(session.id) > 0
  )
  select
    row_number() over (order by player_totals.points desc, player_totals.best desc, player_totals.display_name)::integer,
    player_totals.id,
    player_totals.username,
    player_totals.display_name,
    player_totals.points,
    player_totals.games,
    player_totals.best
  from player_totals
  order by player_totals.points desc, player_totals.best desc, player_totals.display_name
  limit greatest(1, least(coalesce(p_limit, 50), 100));
$$;

revoke all on function public.fpl_get_leaderboard(integer) from public;
grant execute on function public.fpl_get_leaderboard(integer) to anon, authenticated;

revoke all on function public.fpl_create_profile_for_new_user() from public, anon, authenticated;

notify pgrst, 'reload schema';
