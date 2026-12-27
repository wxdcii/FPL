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
    from public.fpl_profiles profile
    join public.fpl_sessions session
      on session.user_id = profile.id
      and session.status = 'completed'
      and session.game_mode = 'head-to-head'
    join auth.users users on users.id = profile.id
    where profile.is_public
      and coalesce(users.is_anonymous, false) = false
      and coalesce(users.raw_app_meta_data ->> 'provider', '') <> 'anonymous'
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
