-- Add calculation-based multiple-choice questions and balance five-round
-- FPL Knowledge and Head-to-Head games as 1 easy, 2 medium, 2 hard.
begin;

create temporary table fpl_rate_facts on commit drop as
with facts as (
  select split_part(q.slug, '-', 4)::integer as player_id,
         split_part(q.slug, '-', 5) as metric,
         a.canonical_answer::numeric as value
  from public.fpl_questions q
  join public.fpl_answers a on a.question_id = q.id
  where q.slug like 'fpl-2026-27-%'
    and q.game_mode in ('trivia', 'price')
    and q.status = 'approved'
    and a.canonical_answer ~ '^[0-9]+(\.[0-9]+)?$'
), stats as (
  select player_id,
    max(value) filter (where metric = 'points') as points,
    max(value) filter (where metric = 'minutes') as minutes,
    max(value) filter (where metric = 'goals') as goals,
    max(value) filter (where metric = 'assists') as assists,
    max(value) filter (where metric = 'bonus') as bonus
  from facts group by player_id
)
select s.*, p.full_name, p.position
from stats s
join public.fpl_players p on p.external_player_id = s.player_id::text
where s.minutes >= 450 and s.points > 0;

create temporary table fpl_rate_questions on commit drop as
with values_by_metric as (
  select player_id, full_name, position, points, minutes, goals, assists, bonus,
         metric, label, round(value, 3) as rate
  from fpl_rate_facts p
  cross join lateral (values
    ('points_per_90', 'FPL points per 90 minutes', points * 90 / minutes),
    ('goals_per_90', 'Premier League goals per 90 minutes', goals * 90 / minutes),
    ('assists_per_90', 'Premier League assists per 90 minutes', assists * 90 / minutes),
    ('bonus_per_90', 'FPL bonus points per 90 minutes', bonus * 90 / minutes)
  ) v(metric, label, value)
  where value > 0
), unique_rates as (
  select distinct on (metric, position, rate)
         metric, label, position, rate, player_id, full_name,
         points, minutes, goals, assists, bonus
  from values_by_metric
  order by metric, position, rate, player_id
), ranked as (
  select *, row_number() over (partition by metric, position order by rate desc) as rank_no
  from unique_rates
), four_player_groups as (
  select a.metric, a.label, a.position,
    a.player_id as p1_id, a.full_name as p1_name, a.rate as p1_rate,
    a.points as p1_points, a.minutes as p1_minutes, a.goals as p1_goals, a.assists as p1_assists, a.bonus as p1_bonus,
    b.player_id as p2_id, b.full_name as p2_name, b.rate as p2_rate,
    b.points as p2_points, b.minutes as p2_minutes, b.goals as p2_goals, b.assists as p2_assists, b.bonus as p2_bonus,
    c.player_id as p3_id, c.full_name as p3_name, c.rate as p3_rate,
    c.points as p3_points, c.minutes as p3_minutes, c.goals as p3_goals, c.assists as p3_assists, c.bonus as p3_bonus,
    d.player_id as p4_id, d.full_name as p4_name, d.rate as p4_rate,
    d.points as p4_points, d.minutes as p4_minutes, d.goals as p4_goals, d.assists as p4_assists, d.bonus as p4_bonus
  from ranked a
  join ranked b on b.metric = a.metric and b.position = a.position and b.rank_no = a.rank_no + 1
  join ranked c on c.metric = a.metric and c.position = a.position and c.rank_no = a.rank_no + 2
  join ranked d on d.metric = a.metric and d.position = a.position and d.rank_no = a.rank_no + 3
  where a.rank_no = 1
     or a.rank_no <= (select max(rank_no) - 3 from ranked r where r.metric = a.metric and r.position = a.position)
), candidates as (
  select *,
    (p1_rate - p2_rate) / greatest(abs(p1_rate), 0.01) as top_gap,
    md5('fpl-arena-balanced-2026-27:' || metric || ':' || position || ':' || p1_id || ':' || p2_id || ':' || p3_id || ':' || p4_id)::uuid as question_id
  from four_player_groups
  where p1_name <> p2_name and p1_name <> p3_name and p1_name <> p4_name
    and p2_name <> p3_name and p2_name <> p4_name and p3_name <> p4_name
)
select *,
  case when top_gap <= 0.05 then 'hard' else 'medium' end as difficulty,
  'fpl-logic-2026-27-' || metric || '-' || p1_id || '-' || p2_id || '-' || p3_id || '-' || p4_id as slug,
  format('Which player recorded the highest %s in 2026/27 among these four %ss?', label, lower(position)) as question_text,
  case metric
    when 'points_per_90' then format('FPL points per 90 minutes: %s %s, %s %s, %s %s, and %s %s.',
      p1_name, trim_scale(p1_rate), p2_name, trim_scale(p2_rate), p3_name, trim_scale(p3_rate), p4_name, trim_scale(p4_rate))
    when 'goals_per_90' then format('Premier League goals per 90 minutes: %s %s, %s %s, %s %s, and %s %s.',
      p1_name, trim_scale(p1_rate), p2_name, trim_scale(p2_rate), p3_name, trim_scale(p3_rate), p4_name, trim_scale(p4_rate))
    when 'assists_per_90' then format('Premier League assists per 90 minutes: %s %s, %s %s, %s %s, and %s %s.',
      p1_name, trim_scale(p1_rate), p2_name, trim_scale(p2_rate), p3_name, trim_scale(p3_rate), p4_name, trim_scale(p4_rate))
    else format('FPL bonus points per 90 minutes: %s %s, %s %s, %s %s, and %s %s.',
      p1_name, trim_scale(p1_rate), p2_name, trim_scale(p2_rate), p3_name, trim_scale(p3_rate), p4_name, trim_scale(p4_rate))
  end as explanation
from candidates
where top_gap > 0 and top_gap <= 0.20;

insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type,
   explanation, season, time_limit, base_points, status, verified_at)
select question_id, slug, left('Rate calculation: ' || label, 180), question_text,
       'trivia', 'FPL and Premier League Statistics', difficulty, 'multiple_choice',
       explanation, '2026/27', 30, case when difficulty = 'hard' then 150 else 120 end, 'approved', now()
from fpl_rate_questions
on conflict (id) do update set
  title = excluded.title, question_text = excluded.question_text, game_mode = excluded.game_mode,
  category = excluded.category, difficulty = excluded.difficulty, question_type = excluded.question_type,
  explanation = excluded.explanation, season = excluded.season, time_limit = excluded.time_limit,
  base_points = excluded.base_points, status = 'approved', verified_at = now(), updated_at = now();

delete from public.fpl_options o using fpl_rate_questions q where o.question_id = q.question_id;
delete from public.fpl_answers a using fpl_rate_questions q where a.question_id = q.question_id;
insert into public.fpl_options (question_id, option_text, display_order)
select q.question_id, choice.name, row_number() over (
  partition by q.question_id order by md5(q.question_id::text || choice.player_id::text)
)::smallint
from fpl_rate_questions q
cross join lateral (values
  (q.p1_id, q.p1_name), (q.p2_id, q.p2_name), (q.p3_id, q.p3_name), (q.p4_id, q.p4_name)
) choice(player_id, name);
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id, p1_name, public.fpl_normalize_question_answer(p1_name)
from fpl_rate_questions;

insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select question_id, 'Fantasy Premier League current-season player statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api', explanation,
       true, 'verified', now(), current_date
from fpl_rate_questions
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title, evidence_notes = excluded.evidence_notes,
  is_primary = true, verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

create or replace function public.fpl_start_question_game(p_game_mode text, p_rounds integer default 5)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_mode text := case when p_game_mode = 'head-to-head' then 'trivia' else p_game_mode end;
  v_rounds integer := least(greatest(coalesce(p_rounds, 5), 1), 15);
  v_session_id uuid;
  v_available integer;
  v_total_available integer;
  v_selected integer;
  v_easy_available integer;
  v_medium_available integer;
  v_hard_available integer;
  v_avoid_seen boolean := auth.uid() is not null;
begin
  if v_mode not in ('trivia', 'name-10', 'who-am-i', 'price', 'higher-lower', 'odd-one-out') then
    raise exception 'Unsupported question game mode';
  end if;
  if v_mode in ('name-10', 'who-am-i') then v_rounds := 1; end if;

  select count(*) into v_available
  from public.fpl_questions q
  where q.status = 'approved' and q.game_mode = v_mode
    and (not v_avoid_seen or not exists (
      select 1 from public.fpl_question_exposure_history e
      where e.user_id = auth.uid() and e.question_id = q.id and e.exposed_at > now() - interval '30 days'
    ));
  if v_available < v_rounds then
    select count(*) into v_total_available from public.fpl_questions q where q.status = 'approved' and q.game_mode = v_mode;
    if v_total_available < v_rounds then raise exception 'This game needs % approved questions; only % are available', v_rounds, v_total_available; end if;
    v_avoid_seen := false;
  end if;

  if v_mode = 'trivia' and v_rounds = 5 then
    select count(*) filter (where q.difficulty = 'easy'),
           count(*) filter (where q.difficulty = 'medium'),
           count(*) filter (where q.difficulty in ('hard', 'expert'))
    into v_easy_available, v_medium_available, v_hard_available
    from public.fpl_questions q
    where q.status = 'approved' and q.game_mode = 'trivia'
      and (not v_avoid_seen or not exists (
        select 1 from public.fpl_question_exposure_history e
        where e.user_id = auth.uid() and e.question_id = q.id and e.exposed_at > now() - interval '30 days'
      ));
    if v_easy_available < 1 or v_medium_available < 2 or v_hard_available < 2 then
      v_avoid_seen := false;
      select count(*) filter (where q.difficulty = 'easy'),
             count(*) filter (where q.difficulty = 'medium'),
             count(*) filter (where q.difficulty in ('hard', 'expert'))
      into v_easy_available, v_medium_available, v_hard_available
      from public.fpl_questions q where q.status = 'approved' and q.game_mode = 'trivia';
    end if;
    if v_easy_available < 1 or v_medium_available < 2 or v_hard_available < 2 then
      raise exception 'FPL Knowledge needs 1 easy, 2 medium and 2 hard questions';
    end if;
  end if;

  insert into public.fpl_sessions (user_id, game_mode, status, total_score, total_rounds)
  values (auth.uid(), p_game_mode, 'started', 0, v_rounds) returning id into v_session_id;
  insert into public.fpl_bank_session_state (session_id) values (v_session_id);

  if v_mode = 'trivia' and v_rounds = 5 then
    insert into public.fpl_bank_session_items (session_id, question_id, round_number)
    select v_session_id, chosen.id, chosen.round_number::smallint
    from (
      select ranked.id, row_number() over (order by ranked.difficulty_order, ranked.slot_no) as round_number
      from (
        select q.id,
          case when q.difficulty = 'easy' then 1 when q.difficulty = 'medium' then 2 else 3 end as difficulty_order,
          row_number() over (
            partition by case when q.difficulty in ('hard', 'expert') then 'hard' else q.difficulty end
            order by random()
          ) as slot_no
        from public.fpl_questions q
        where q.status = 'approved' and q.game_mode = 'trivia'
          and q.difficulty in ('easy', 'medium', 'hard', 'expert')
          and (not v_avoid_seen or not exists (
            select 1 from public.fpl_question_exposure_history e
            where e.user_id = auth.uid() and e.question_id = q.id and e.exposed_at > now() - interval '30 days'
          ))
      ) ranked
      where (ranked.difficulty_order = 1 and ranked.slot_no = 1)
         or (ranked.difficulty_order = 2 and ranked.slot_no <= 2)
         or (ranked.difficulty_order = 3 and ranked.slot_no <= 2)
    ) chosen;
  else
    insert into public.fpl_bank_session_items (session_id, question_id, round_number)
    select v_session_id, selected.id, selected.round_number::smallint
    from (
      select q.id, row_number() over (order by random()) as round_number
      from public.fpl_questions q
      where q.status = 'approved' and q.game_mode = v_mode
        and (not v_avoid_seen or not exists (
          select 1 from public.fpl_question_exposure_history e
          where e.user_id = auth.uid() and e.question_id = q.id and e.exposed_at > now() - interval '30 days'
        ))
      order by random() limit v_rounds
    ) selected;
  end if;
  get diagnostics v_selected = row_count;
  if v_selected <> v_rounds then raise exception 'Question selection changed while the game was starting'; end if;
  if auth.uid() is not null then
    insert into public.fpl_question_exposure_history (user_id, question_id, session_id)
    select auth.uid(), i.question_id, v_session_id from public.fpl_bank_session_items i where i.session_id = v_session_id
    on conflict (user_id, session_id, question_id) where user_id is not null do nothing;
  end if;
  return v_session_id;
end;
$$;

create or replace function public.fpl_get_head_to_head_round(p_room_code text, p_question_index integer)
returns table (
  question_index integer, title text, question_text text, category text,
  time_limit integer, options jsonb, remaining_ms integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare v_questions uuid[]; v_question_id uuid; v_deadline timestamptz;
begin
  if p_room_code !~ '^[A-Z0-9]{6}$' or p_question_index not between 0 and 4 then raise exception 'Invalid match round'; end if;
  with eligible as materialized (
    select q.id, q.difficulty,
      case when q.difficulty = 'easy' then 1 when q.difficulty = 'medium' then 2 else 3 end as difficulty_order
    from public.fpl_questions q
    where q.status = 'approved' and q.game_mode = 'trivia' and q.question_type = 'multiple_choice'
      and q.difficulty in ('easy', 'medium', 'hard', 'expert')
      and (select count(*) from public.fpl_options o where o.question_id = q.id) = 4
      and exists (
        select 1 from public.fpl_options o join public.fpl_answers a on a.question_id = o.question_id
        where o.question_id = q.id
          and public.fpl_normalize_question_answer(o.option_text) = public.fpl_normalize_question_answer(a.canonical_answer)
      )
  ), counts as (
    select count(*) filter (where difficulty = 'easy') as easy_count,
           count(*) filter (where difficulty = 'medium') as medium_count,
           count(*) filter (where difficulty in ('hard', 'expert')) as hard_count
    from eligible
  ), chosen as (
    select ranked.id, ranked.difficulty_order, ranked.slot_no
    from (
      select e.id, e.difficulty_order,
        row_number() over (
          partition by case when e.difficulty in ('hard', 'expert') then 'hard' else e.difficulty end
          order by md5(e.id::text || p_room_code)
        ) as slot_no
      from eligible e
    ) ranked
    where (ranked.difficulty_order = 1 and ranked.slot_no = 1)
       or (ranked.difficulty_order = 2 and ranked.slot_no <= 2)
       or (ranked.difficulty_order = 3 and ranked.slot_no <= 2)
  )
  insert into public.fpl_head_to_head_matches (room_code, question_ids)
  select p_room_code,
    array(select c.id from chosen c order by c.difficulty_order, c.slot_no)
  from counts
  where easy_count >= 1 and medium_count >= 2 and hard_count >= 2
  on conflict (room_code) do nothing;

  select m.question_ids into v_questions from public.fpl_head_to_head_matches m where m.room_code = p_room_code for update;
  if not found then raise exception 'Head-to-Head needs one easy, two medium and two hard questions'; end if;
  if cardinality(v_questions) <> 5
     or (select count(distinct u.question_id) from unnest(v_questions) as u(question_id)) <> 5 then
    raise exception 'Head-to-Head match contains duplicate questions';
  end if;
  v_question_id := v_questions[p_question_index + 1];
  insert into public.fpl_head_to_head_rounds (room_code, question_index) values (p_room_code, p_question_index) on conflict do nothing;
  select r.deadline_at into v_deadline from public.fpl_head_to_head_rounds r
  where r.room_code = p_room_code and r.question_index = p_question_index for update;
  if v_deadline is null then
    update public.fpl_head_to_head_rounds r set started_at = clock_timestamp(), deadline_at = clock_timestamp() + interval '15 seconds'
    where r.room_code = p_room_code and r.question_index = p_question_index returning r.deadline_at into v_deadline;
  end if;
  return query select p_question_index, q.title, q.question_text, q.category, greatest(1, least(q.time_limit, 15)),
    (select jsonb_agg(jsonb_build_object('id', o.id, 'text', o.option_text) order by o.display_order) from public.fpl_options o where o.question_id = q.id),
    greatest(0, floor(extract(epoch from (v_deadline - clock_timestamp())) * 1000)::integer)
  from public.fpl_questions q where q.id = v_question_id and q.status = 'approved';
end;
$$;

commit;
