create or replace function public.fpl_submit_question_answer(
  p_session_id uuid,
  p_submitted_answer jsonb
)
returns table (
  is_correct boolean,
  timed_out boolean,
  score_awarded integer,
  total_score integer,
  streak integer,
  finished boolean,
  correct_answers jsonb,
  explanation text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_total_rounds integer;
  v_current_round smallint;
  v_streak integer;
  v_item public.fpl_bank_session_items%rowtype;
  v_question public.fpl_questions%rowtype;
  v_answer_values text[] := array[]::text[];
  v_correct_values text[] := array[]::text[];
  v_correct_count integer := 0;
  v_response_ms integer;
  v_score integer := 0;
  v_correct boolean := false;
  v_timed_out boolean := false;
  v_total_score integer;
  v_finished boolean;
  v_value text;
  v_snapshot jsonb;
  v_price_guess numeric;
  v_price_answer numeric;
  v_price_difference numeric;
  v_price_canonical text;
begin
  select s.user_id, s.status, s.total_rounds, bs.current_round, bs.current_streak
  into v_user_id, v_status, v_total_rounds, v_current_round, v_streak
  from public.fpl_sessions s
  join public.fpl_bank_session_state bs on bs.session_id = s.id
  where s.id = p_session_id
  for update of s, bs;
  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then raise exception 'Question session not found'; end if;
  if v_status <> 'started' or v_current_round > v_total_rounds then raise exception 'Question session is already complete'; end if;

  select * into v_item from public.fpl_bank_session_items i
  where i.session_id = p_session_id and i.round_number = v_current_round for update;
  if not found or v_item.answered_at is not null then raise exception 'This question has already been answered'; end if;
  if v_item.started_at is null then raise exception 'Start the current question before answering'; end if;
  select * into v_question from public.fpl_questions q where q.id = v_item.question_id and q.status = 'approved';
  if not found then raise exception 'This question is no longer approved'; end if;

  if jsonb_typeof(p_submitted_answer) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_answer_values
    from jsonb_array_elements_text(p_submitted_answer) as submitted(value);
  elsif jsonb_typeof(p_submitted_answer) = 'string' then
    v_answer_values := array[p_submitted_answer #>> '{}'];
  elsif p_submitted_answer is not null then
    raise exception 'Answer must be text or a list of text answers';
  end if;

  if clock_timestamp() >= v_item.deadline_at then
    v_timed_out := true;
    v_answer_values := array[]::text[];
  end if;

  if v_question.game_mode = 'price' then
    if jsonb_typeof(p_submitted_answer) = 'string' and (p_submitted_answer #>> '{}') ~ '^[0-9]+([.][0-9]{1,2})?$' then
      v_price_guess := (p_submitted_answer #>> '{}')::numeric;
      select a.canonical_answer, a.canonical_answer::numeric into v_price_canonical, v_price_answer
      from public.fpl_answers a where a.question_id = v_question.id
        and a.canonical_answer ~ '^[0-9]+([.][0-9]+)?$' order by a.answer_alias nulls first limit 1;
      if v_price_answer is not null then
        v_price_difference := abs(v_price_guess - v_price_answer);
        v_correct := v_price_difference <= 0.5;
        if v_correct then v_correct_values := array[v_price_canonical]; end if;
        v_score := case
          when v_price_difference = 0 then 100
          when v_price_difference <= 0.1 then 80
          when v_price_difference <= 0.2 then 65
          when v_price_difference <= 0.3 then 50
          when v_price_difference <= 0.5 then 25
          else 0 end;
      end if;
    end if;
  else
    for v_value in select distinct public.fpl_normalize_question_answer(value)
      from unnest(v_answer_values) as submitted(value)
      where public.fpl_normalize_question_answer(value) <> ''
    loop
      if exists (
        select 1 from public.fpl_answers a
        where a.question_id = v_question.id
          and v_value in (
            public.fpl_normalize_question_answer(a.canonical_answer),
            public.fpl_normalize_question_answer(a.normalized_answer),
            public.fpl_normalize_question_answer(a.answer_alias)
          )
      ) then
        select a.canonical_answer into v_value
        from public.fpl_answers a
        where a.question_id = v_question.id
          and v_value in (
            public.fpl_normalize_question_answer(a.canonical_answer),
            public.fpl_normalize_question_answer(a.normalized_answer),
            public.fpl_normalize_question_answer(a.answer_alias)
          )
        limit 1;
        if not (v_value = any(v_correct_values)) then v_correct_values := array_append(v_correct_values, v_value); end if;
      end if;
    end loop;
  end if;

v_correct_count := cardinality(v_correct_values);
  v_correct := v_correct_count > 0;
  if v_question.game_mode = 'name-10' and not v_timed_out and v_correct_count < 10 then
    v_score := least(v_correct_count, 10) * 100;
    select s.total_score into v_total_score
    from public.fpl_sessions s where s.id = p_session_id;
    return query select v_correct, false, v_score, v_total_score, v_streak, false, to_jsonb(v_correct_values), v_question.explanation;
    return;
  end if;
  v_response_ms := greatest(0, floor(extract(epoch from (clock_timestamp() - v_item.started_at)) * 1000)::integer);
  if v_correct and v_question.game_mode <> 'price' then
    if v_question.game_mode = 'name-10' then
      v_score := least(v_correct_count, 10) * 100;
    elsif v_question.game_mode = 'who-am-i' then
      v_score := greatest(20, 100 - (greatest(1, least(v_item.hints_revealed, 5)) - 1) * 20);
    else
      v_score := 100 + greatest(0, 30 - floor(v_response_ms / 500.0)::integer) + least(20, v_streak * 5);
    end if;
  end if;
  if v_question.game_mode <> 'name-10' then
    select coalesce(array_agg(answers.canonical_answer order by answers.canonical_answer), array[]::text[])
    into v_correct_values
    from (select distinct a.canonical_answer from public.fpl_answers a where a.question_id = v_question.id) answers;
  end if;

  update public.fpl_bank_session_items i
  set answered_at = clock_timestamp(), is_correct = v_correct, points_awarded = v_score
  where i.session_id = p_session_id and i.round_number = v_current_round;
  insert into public.fpl_player_answers (session_id, question_id, submitted_answer, is_correct, points_awarded, response_time_ms)
  values (p_session_id, v_question.id::text, coalesce(p_submitted_answer::text, 'null'), v_correct, v_score, v_response_ms);
  insert into public.fpl_question_performance (question_id, times_played, correct_answers, incorrect_answers, average_response_ms, updated_at)
  values (v_question.id, 1, case when v_correct then 1 else 0 end, case when v_correct then 0 else 1 end, v_response_ms, now())
  on conflict (question_id) do update set times_played = fpl_question_performance.times_played + 1,
    correct_answers = fpl_question_performance.correct_answers + case when v_correct then 1 else 0 end,
    incorrect_answers = fpl_question_performance.incorrect_answers + case when v_correct then 0 else 1 end,
    average_response_ms = (coalesce(fpl_question_performance.average_response_ms, 0) * fpl_question_performance.times_played + v_response_ms) / (fpl_question_performance.times_played + 1),
    updated_at = now();
  v_streak := case when v_correct then v_streak + 1 else 0 end;
  update public.fpl_bank_session_state set current_round = current_round + 1, current_streak = v_streak
  where session_id = p_session_id;
  v_finished := v_current_round = v_total_rounds;
  update public.fpl_sessions s set
    total_score = s.total_score + v_score,
    correct_answers = s.correct_answers + case when v_correct then 1 else 0 end,
    incorrect_answers = s.incorrect_answers + case when v_correct then 0 else 1 end,
    status = case when v_finished then 'completed' else s.status end,
    completed_at = case when v_finished then clock_timestamp() else s.completed_at end
  where s.id = p_session_id returning s.total_score into v_total_score;

  if v_finished and v_user_id is not null then
    update public.fpl_profiles p set total_points = coalesce((
      select sum(s.total_score)::integer from public.fpl_sessions s where s.user_id = v_user_id and s.status = 'completed'
    ), 0) where p.id = v_user_id;
  end if;

  return query select v_correct, v_timed_out, v_score, v_total_score, v_streak, v_finished, to_jsonb(v_correct_values), v_question.explanation;
end;
$$;

