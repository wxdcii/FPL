-- Count completed sessions belonging to signed-in accounts only.
-- Head-to-Head scores are persisted only after all five answers are
-- verified by the database and the participant ID matches auth.uid().

begin;

create table if not exists public.fpl_head_to_head_leaderboard_saves (
  room_code text not null references public.fpl_head_to_head_matches(room_code) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  total_score integer not null check (total_score between 0 and 500),
  created_at timestamptz not null default now(),
  primary key (room_code, user_id)
);

alter table public.fpl_head_to_head_leaderboard_saves enable row level security;
revoke all on public.fpl_head_to_head_leaderboard_saves from public, anon, authenticated;

create or replace function public.fpl_record_head_to_head_leaderboard_score(
  p_room_code text,
  p_player_id text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_answered integer;
  v_score integer;
  v_correct integer;
  v_saved boolean := false;
begin
  if v_user_id is null or p_player_id is distinct from v_user_id::text then return; end if;
  if p_room_code !~ '^[A-Z0-9]{6}$' then raise exception 'Invalid match room'; end if;

  select count(*)::integer,
         coalesce(sum(a.points_awarded), 0)::integer,
         count(*) filter (where a.is_correct)::integer
    into v_answered, v_score, v_correct
  from public.fpl_head_to_head_answers a
  where a.room_code = p_room_code and a.player_id = v_user_id::text;

  if v_answered <> 5 then return; end if;

  insert into public.fpl_head_to_head_leaderboard_saves (room_code, user_id, total_score)
  values (p_room_code, v_user_id, v_score)
  on conflict (room_code, user_id) do nothing
  returning true into v_saved;

  if not coalesce(v_saved, false) then return; end if;

  insert into public.fpl_sessions (
    user_id, game_mode, status, completed_at, total_score,
    correct_answers, incorrect_answers, total_rounds
  ) values (
    v_user_id, 'head-to-head', 'completed', now(), v_score,
    v_correct, 5 - v_correct, 5
  );

  update public.fpl_profiles p
  set total_points = (
        select coalesce(sum(s.total_score), 0)::integer
        from public.fpl_sessions s
        where s.user_id = v_user_id and s.status = 'completed'
      ),
      updated_at = now()
  where p.id = v_user_id;
end;
$$;

revoke all on function public.fpl_record_head_to_head_leaderboard_score(text, text) from public, anon, authenticated;

create or replace function public.fpl_submit_head_to_head_answer(
  p_room_code text,
  p_question_index integer,
  p_player_id text,
  p_answer text
)
returns table (
  is_correct boolean,
  timed_out boolean,
  points_awarded integer,
  total_score integer,
  correct_answer text,
  explanation text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_question_id uuid;
  v_questions uuid[];
  v_round public.fpl_head_to_head_rounds%rowtype;
  v_correct_answer text;
  v_is_correct boolean := false;
  v_timed_out boolean := false;
  v_points integer := 0;
  v_elapsed integer;
  v_total integer;
begin
  if p_room_code !~ '^[A-Z0-9]{6}$' or p_question_index not between 0 and 4 or
     p_player_id is null or length(p_player_id) not between 1 and 80 then
    raise exception 'Invalid match answer';
  end if;

  select m.question_ids into v_questions
  from public.fpl_head_to_head_matches m
  where m.room_code = p_room_code
  for update;
  if not found then raise exception 'Head-to-Head match not found'; end if;
  v_question_id := v_questions[p_question_index + 1];

  select * into v_round
  from public.fpl_head_to_head_rounds r
  where r.room_code = p_room_code and r.question_index = p_question_index
  for update;
  if not found or v_round.started_at is null then raise exception 'Start this match round before answering'; end if;

  if exists (
    select 1 from public.fpl_head_to_head_answers a
    where a.room_code = p_room_code and a.question_index = p_question_index and a.player_id = p_player_id
  ) then raise exception 'This player already answered this round'; end if;

  if clock_timestamp() >= v_round.deadline_at then
    v_timed_out := true;
    p_answer := null;
  end if;

  select a.canonical_answer into v_correct_answer
  from public.fpl_answers a
  where a.question_id = v_question_id
  order by a.answer_alias nulls first
  limit 1;

  if p_answer is not null and exists (
    select 1 from public.fpl_answers a
    where a.question_id = v_question_id
      and public.fpl_normalize_question_answer(p_answer) in (
        public.fpl_normalize_question_answer(a.canonical_answer),
        public.fpl_normalize_question_answer(a.normalized_answer),
        public.fpl_normalize_question_answer(a.answer_alias)
      )
  ) then v_is_correct := true; end if;

  v_elapsed := greatest(0, floor(extract(epoch from (clock_timestamp() - v_round.started_at)) * 1000)::integer);
  if v_is_correct then v_points := greatest(10, 100 - floor(v_elapsed / 1000.0)::integer * 6); end if;

  insert into public.fpl_head_to_head_answers (
    room_code, question_index, player_id, submitted_answer, is_correct, points_awarded, response_time_ms
  ) values (
    p_room_code, p_question_index, p_player_id, p_answer, v_is_correct, v_points, v_elapsed
  );

  select coalesce(sum(a.points_awarded), 0)::integer into v_total
  from public.fpl_head_to_head_answers a
  where a.room_code = p_room_code and a.player_id = p_player_id;

  perform public.fpl_record_head_to_head_leaderboard_score(p_room_code, p_player_id);

  return query
  select v_is_correct, v_timed_out, v_points, v_total, v_correct_answer, q.explanation
  from public.fpl_questions q
  where q.id = v_question_id;
end;
$$;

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

commit;
