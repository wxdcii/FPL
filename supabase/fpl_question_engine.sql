-- Server-authoritative gameplay for the centralized, approved question bank.
-- Apply after fpl_question_bank.sql and fpl_football_data.sql.
-- Questions remain unavailable until approved.

create table if not exists public.fpl_question_clues (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  clue_number smallint not null check (clue_number between 1 and 10),
  clue_text text not null,
  source_id uuid references public.fpl_question_sources(id) on delete set null,
  unique (question_id, clue_number)
);

create table if not exists public.fpl_bank_session_state (
  session_id uuid primary key references public.fpl_sessions(id) on delete cascade,
  current_round smallint not null default 1 check (current_round between 1 and 16),
  current_streak integer not null default 0 check (current_streak >= 0),
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_bank_session_items (
  session_id uuid not null references public.fpl_bank_session_state(session_id) on delete cascade,
  question_id uuid not null references public.fpl_questions(id),
  round_number smallint not null check (round_number between 1 and 15),
  started_at timestamptz,
  deadline_at timestamptz,
  hints_revealed smallint not null default 1 check (hints_revealed between 1 and 10),
  answered_at timestamptz,
  is_correct boolean,
  points_awarded integer not null default 0,
  primary key (session_id, round_number),
  unique (session_id, question_id)
);

create table if not exists public.fpl_head_to_head_matches (
  room_code text primary key check (room_code ~ '^[A-Z0-9]{6}$'),
  question_ids uuid[] not null check (cardinality(question_ids) = 5),
  created_at timestamptz not null default now()
);
create table if not exists public.fpl_head_to_head_rounds (
  room_code text not null references public.fpl_head_to_head_matches(room_code) on delete cascade,
  question_index smallint not null check (question_index between 0 and 4),
  started_at timestamptz,
  deadline_at timestamptz,
  primary key (room_code, question_index)
);
create table if not exists public.fpl_head_to_head_answers (
  id uuid primary key default gen_random_uuid(),
  room_code text not null,
  question_index smallint not null,
  player_id text not null,
  submitted_answer text,
  is_correct boolean not null,
  points_awarded integer not null default 0,
  response_time_ms integer not null,
  created_at timestamptz not null default now(),
  foreign key (room_code, question_index) references public.fpl_head_to_head_rounds(room_code, question_index) on delete cascade,
  unique (room_code, question_index, player_id)
);

create index if not exists fpl_bank_session_items_question_idx
  on public.fpl_bank_session_items (question_id);
create index if not exists fpl_question_clues_question_idx
  on public.fpl_question_clues (question_id, clue_number);
create unique index if not exists fpl_question_exposure_session_uidx
  on public.fpl_question_exposure_history (user_id, session_id, question_id) where user_id is not null;
create unique index if not exists fpl_daily_session_user_challenge_uidx
  on public.fpl_sessions (user_id, challenge_id) where user_id is not null and challenge_id is not null;

alter table public.fpl_question_clues enable row level security;
alter table public.fpl_bank_session_state enable row level security;
alter table public.fpl_bank_session_items enable row level security;
alter table public.fpl_head_to_head_matches enable row level security;
alter table public.fpl_head_to_head_rounds enable row level security;
alter table public.fpl_head_to_head_answers enable row level security;
revoke all on public.fpl_question_clues, public.fpl_bank_session_state, public.fpl_bank_session_items
  from anon, authenticated;
revoke all on public.fpl_head_to_head_matches, public.fpl_head_to_head_rounds, public.fpl_head_to_head_answers
  from anon, authenticated;

create or replace function public.fpl_normalize_question_answer(p_value text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(lower(coalesce(p_value, '')), '[^a-z0-9]+', '', 'g');
$$;

create or replace function public.fpl_question_snapshot(p_question_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(q) || jsonb_build_object(
    'options', (select coalesce(jsonb_agg(o.option_text order by o.display_order), '[]'::jsonb) from public.fpl_options o where o.question_id = q.id),
    'answers', (select coalesce(jsonb_agg(jsonb_build_object('canonical', a.canonical_answer, 'normalized', a.normalized_answer, 'alias', a.answer_alias)), '[]'::jsonb) from public.fpl_answers a where a.question_id = q.id),
    'clues', (select coalesce(jsonb_agg(jsonb_build_object('number', c.clue_number, 'text', c.clue_text) order by c.clue_number), '[]'::jsonb) from public.fpl_question_clues c where c.question_id = q.id),
    'sources', (select coalesce(jsonb_agg(to_jsonb(src)), '[]'::jsonb) from public.fpl_question_sources src where src.question_id = q.id)
  )
  from public.fpl_questions q where q.id = p_question_id;
$$;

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
  v_avoid_seen boolean := auth.uid() is not null;
begin
  if v_mode not in ('trivia', 'name-10', 'who-am-i', 'price', 'higher-lower', 'odd-one-out') then
    raise exception 'Unsupported question game mode';
  end if;
  if v_mode = 'name-10' or v_mode = 'who-am-i' then
    v_rounds := 1;
  end if;

  select count(*) into v_available
  from public.fpl_questions q
  where q.status = 'approved' and q.game_mode = v_mode
    and (not v_avoid_seen or not exists (
      select 1 from public.fpl_question_exposure_history e
      where e.user_id = auth.uid() and e.question_id = q.id and e.exposed_at > now() - interval '30 days'
    ));
  if v_available < v_rounds then
    select count(*) into v_total_available from public.fpl_questions q where q.status = 'approved' and q.game_mode = v_mode;
    if v_total_available < v_rounds then
      raise exception 'This game needs % approved questions; only % are available', v_rounds, v_total_available;
    end if;
    v_avoid_seen := false;
  end if;

  insert into public.fpl_sessions (user_id, game_mode, status, total_score, total_rounds)
  values (auth.uid(), p_game_mode, 'started', 0, v_rounds)
  returning id into v_session_id;

  insert into public.fpl_bank_session_state (session_id) values (v_session_id);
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
    order by random()
    limit v_rounds
  ) selected;
  get diagnostics v_selected = row_count;
  if v_selected <> v_rounds then
    raise exception 'Question selection changed while the game was starting';
  end if;
  if auth.uid() is not null then
    insert into public.fpl_question_exposure_history (user_id, question_id, session_id)
    select auth.uid(), i.question_id, v_session_id from public.fpl_bank_session_items i where i.session_id = v_session_id
    on conflict (user_id, session_id, question_id) where user_id is not null do nothing;
  end if;

  return v_session_id;
end;
$$;

create or replace function public.fpl_get_question_round(p_session_id uuid)
returns table (
  question_index integer,
  total_rounds integer,
  question_id uuid,
  game_mode text,
  title text,
  question_text text,
  question_type text,
  category text,
  difficulty text,
  explanation text,
  time_limit integer,
  season text,
  gameweek integer,
  options jsonb,
  clues jsonb,
  clue_count integer,
  remaining_ms integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_current_round smallint;
  v_item public.fpl_bank_session_items%rowtype;
begin
  select s.user_id, s.status, bs.current_round
  into v_user_id, v_status, v_current_round
  from public.fpl_sessions s
  join public.fpl_bank_session_state bs on bs.session_id = s.id
  where s.id = p_session_id
  for update of s, bs;

  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then
    raise exception 'Question session not found';
  end if;
  if v_status <> 'started' then raise exception 'Question session is already complete'; end if;

  select * into v_item
  from public.fpl_bank_session_items i
  where i.session_id = p_session_id and i.round_number = v_current_round
  for update;
  if not found then raise exception 'No question is available for this round'; end if;
  if v_item.answered_at is not null then raise exception 'This question has already been answered'; end if;

  if v_item.started_at is null then
    update public.fpl_bank_session_items i
    set started_at = clock_timestamp(),
        deadline_at = clock_timestamp() + make_interval(secs => (
          select greatest(1, least(q.time_limit, 300)) from public.fpl_questions q where q.id = i.question_id
        ))
    where i.session_id = p_session_id and i.round_number = v_current_round
    returning * into v_item;
  end if;

  return query
  select v_current_round::integer,
    s.total_rounds,
    q.id,
    q.game_mode,
    q.title,
    q.question_text,
    q.question_type,
    q.category,
    q.difficulty,
    null::text,
    greatest(1, least(q.time_limit, 300)),
    q.season,
    q.gameweek,
    coalesce((
      select jsonb_agg(jsonb_build_object('id', o.id, 'text', o.option_text) order by o.display_order)
      from public.fpl_options o where o.question_id = q.id
    ), '[]'::jsonb),
    coalesce((
      select jsonb_agg(jsonb_build_object('number', c.clue_number, 'text', c.clue_text) order by c.clue_number)
      from public.fpl_question_clues c where c.question_id = q.id and c.clue_number <= v_item.hints_revealed
    ), '[]'::jsonb),
    (select count(*)::integer from public.fpl_question_clues c where c.question_id = q.id),
    greatest(0, floor(extract(epoch from (v_item.deadline_at - clock_timestamp())) * 1000)::integer)
  from public.fpl_sessions s
  join public.fpl_questions q on q.id = v_item.question_id
  where s.id = p_session_id;
end;
$$;

create or replace function public.fpl_reveal_question_clue(p_session_id uuid)
returns table (clue_number integer, clue_text text, total_clues integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_round smallint;
  v_item public.fpl_bank_session_items%rowtype;
  v_total integer;
begin
  select s.user_id, s.status, bs.current_round into v_user_id, v_status, v_round
  from public.fpl_sessions s join public.fpl_bank_session_state bs on bs.session_id = s.id
  where s.id = p_session_id for update of s, bs;
  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then raise exception 'Question session not found'; end if;
  if v_status <> 'started' then raise exception 'Question session is complete'; end if;
  select * into v_item from public.fpl_bank_session_items i
  where i.session_id = p_session_id and i.round_number = v_round for update;
  if not found or v_item.answered_at is not null then raise exception 'This question is unavailable'; end if;
  if clock_timestamp() >= v_item.deadline_at then raise exception 'The clue timer has expired'; end if;
  select count(*) into v_total from public.fpl_question_clues c where c.question_id = v_item.question_id;
  if v_item.hints_revealed >= v_total then raise exception 'There are no more clues'; end if;
  update public.fpl_bank_session_items i set hints_revealed = hints_revealed + 1
  where i.session_id = p_session_id and i.round_number = v_round returning i.hints_revealed into v_round;
  return query select c.clue_number::integer, c.clue_text, v_total
  from public.fpl_question_clues c where c.question_id = v_item.question_id and c.clue_number = v_round;
end;
$$;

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
  insert into public.fpl_head_to_head_matches (room_code, question_ids)
  select p_room_code, array(select chosen.id from (
    select q.id from public.fpl_questions q where q.status = 'approved' and q.game_mode = 'trivia'
      and q.question_type = 'multiple_choice'
      and (select count(*) from public.fpl_options o where o.question_id = q.id) = 4
      and exists (
        select 1 from public.fpl_options o join public.fpl_answers a on a.question_id = o.question_id
        where o.question_id = q.id
          and public.fpl_normalize_question_answer(o.option_text) = public.fpl_normalize_question_answer(a.canonical_answer)
      )
    order by md5(q.id::text || p_room_code) limit 5
  ) chosen)
  where (select count(*) from public.fpl_questions q where q.status = 'approved' and q.game_mode = 'trivia'
    and q.question_type = 'multiple_choice'
    and (select count(*) from public.fpl_options o where o.question_id = q.id) = 4
    and exists (
      select 1 from public.fpl_options o join public.fpl_answers a on a.question_id = o.question_id
      where o.question_id = q.id
        and public.fpl_normalize_question_answer(o.option_text) = public.fpl_normalize_question_answer(a.canonical_answer)
    )) >= 5
  on conflict (room_code) do nothing;
  select m.question_ids into v_questions from public.fpl_head_to_head_matches m where m.room_code = p_room_code for update;
  if not found then raise exception 'Head-to-Head needs five approved FPL Knowledge questions'; end if;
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

create or replace function public.fpl_submit_head_to_head_answer(
  p_room_code text, p_question_index integer, p_player_id text, p_answer text
)
returns table (is_correct boolean, timed_out boolean, points_awarded integer, total_score integer, correct_answer text, explanation text)
language plpgsql
security definer
set search_path = ''
as $$
declare v_question_id uuid; v_questions uuid[]; v_round public.fpl_head_to_head_rounds%rowtype;
  v_correct_answer text; v_is_correct boolean := false; v_timed_out boolean := false;
  v_points integer := 0; v_elapsed integer; v_total integer;
begin
  if p_room_code !~ '^[A-Z0-9]{6}$' or p_question_index not between 0 and 4 or
     p_player_id is null or length(p_player_id) not between 1 and 80 then raise exception 'Invalid match answer'; end if;
  select m.question_ids into v_questions from public.fpl_head_to_head_matches m where m.room_code = p_room_code for update;
  if not found then raise exception 'Head-to-Head match not found'; end if;
  v_question_id := v_questions[p_question_index + 1];
  select * into v_round from public.fpl_head_to_head_rounds r
  where r.room_code = p_room_code and r.question_index = p_question_index for update;
  if not found or v_round.started_at is null then raise exception 'Start this match round before answering'; end if;
  if exists (select 1 from public.fpl_head_to_head_answers a where a.room_code = p_room_code and a.question_index = p_question_index and a.player_id = p_player_id) then
    raise exception 'This player already answered this round';
  end if;
  if clock_timestamp() >= v_round.deadline_at then v_timed_out := true; p_answer := null; end if;
  select a.canonical_answer into v_correct_answer from public.fpl_answers a
  where a.question_id = v_question_id order by a.answer_alias nulls first limit 1;
  if p_answer is not null and exists (
    select 1 from public.fpl_answers a where a.question_id = v_question_id
      and public.fpl_normalize_question_answer(p_answer) in (
        public.fpl_normalize_question_answer(a.canonical_answer), public.fpl_normalize_question_answer(a.normalized_answer),
        public.fpl_normalize_question_answer(a.answer_alias))
  ) then v_is_correct := true; end if;
  v_elapsed := greatest(0, floor(extract(epoch from (clock_timestamp() - v_round.started_at)) * 1000)::integer);
  if v_is_correct then v_points := greatest(10, 100 - floor(v_elapsed / 1000.0)::integer * 6); end if;
  insert into public.fpl_head_to_head_answers (room_code, question_index, player_id, submitted_answer, is_correct, points_awarded, response_time_ms)
  values (p_room_code, p_question_index, p_player_id, p_answer, v_is_correct, v_points, v_elapsed);
  select coalesce(sum(a.points_awarded), 0)::integer into v_total from public.fpl_head_to_head_answers a
  where a.room_code = p_room_code and a.player_id = p_player_id;
  return query select v_is_correct, v_timed_out, v_points, v_total, v_correct_answer, q.explanation
  from public.fpl_questions q where q.id = v_question_id;
end;
$$;

create or replace function public.fpl_get_head_to_head_score(p_room_code text, p_player_id text)
returns table (total_score integer, answered integer, finished boolean)
language sql
security definer
set search_path = ''
as $$
  select coalesce(sum(a.points_awarded), 0)::integer,
    count(a.id)::integer,
    count(a.id) >= 5
  from public.fpl_head_to_head_answers a
  where a.room_code = p_room_code and a.player_id = p_player_id
    and p_room_code ~ '^[A-Z0-9]{6}$' and p_player_id is not null;
$$;

create or replace function public.fpl_get_daily_challenge_info()
returns table (available boolean, title text, description text, challenge_date date, question_count integer, completed boolean, score integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_challenge_id uuid;
  v_status text;
  v_available integer;
  v_count integer;
  v_completed boolean := false;
  v_score integer := 0;
begin
  select count(*) into v_available from public.fpl_questions q where q.status = 'approved' and q.game_mode = 'trivia';
  if v_available < 5 then
    return query select false, 'Daily challenge unavailable', 'Five approved FPL Knowledge questions are needed to publish today’s fixed challenge.', current_date, 0, false, 0;
    return;
  end if;
  select c.id, c.status into v_challenge_id, v_status
  from public.fpl_daily_challenges c where c.challenge_date = current_date for update;
  if not found then
    insert into public.fpl_daily_challenges (challenge_date, title, description, game_mode, duration_seconds, status)
    values (current_date, 'Daily FPL Challenge', 'Five approved questions selected once for today.', 'trivia', 180, 'draft')
    on conflict (challenge_date) do nothing returning id into v_challenge_id;
    if v_challenge_id is null then
      select c.id, c.status into v_challenge_id, v_status from public.fpl_daily_challenges c where c.challenge_date = current_date for update;
    else v_status := 'draft'; end if;
  end if;
  if v_status <> 'published' then
    delete from public.fpl_challenge_questions cq where cq.challenge_id = v_challenge_id;
    insert into public.fpl_challenge_questions (challenge_id, question_id, display_order)
    select v_challenge_id, chosen.id, chosen.ordering
    from (select q.id, row_number() over (order by md5(q.id::text || current_date::text)) as ordering
      from public.fpl_questions q where q.status = 'approved' and q.game_mode = 'trivia'
      order by md5(q.id::text || current_date::text) limit 5) chosen;
    select count(*) into v_count from public.fpl_challenge_questions cq where cq.challenge_id = v_challenge_id;
    if v_count < 5 then
      return query select false, 'Daily challenge unavailable', 'Today’s challenge does not have five approved questions.', current_date, v_count, false, 0;
      return;
    end if;
    update public.fpl_daily_challenges c set title = 'Daily FPL Challenge',
      description = 'Five approved questions selected once for today.', status = 'published', published_at = clock_timestamp()
    where c.id = v_challenge_id;
  end if;
  select count(*) into v_count from public.fpl_challenge_questions cq where cq.challenge_id = v_challenge_id;
  if auth.uid() is not null then
    select s.status = 'completed', s.total_score into v_completed, v_score
    from public.fpl_sessions s where s.user_id = auth.uid() and s.challenge_id = v_challenge_id
    order by s.started_at desc limit 1;
    v_completed := coalesce(v_completed, false); v_score := coalesce(v_score, 0);
  end if;
  return query select v_count = 5, 'Daily FPL Challenge', 'A fixed set of approved questions for today.', current_date, v_count, v_completed, v_score;
end;
$$;

create or replace function public.fpl_start_daily_challenge()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_challenge_id uuid;
  v_session_id uuid;
  v_existing_status text;
begin
  if v_user_id is null then raise exception 'Sign in to start today’s official daily challenge'; end if;
  perform * from public.fpl_get_daily_challenge_info();
  select c.id into v_challenge_id from public.fpl_daily_challenges c
  where c.challenge_date = current_date and c.status = 'published';
  if v_challenge_id is null then raise exception 'Today’s daily challenge is not available'; end if;
  select s.id, s.status into v_session_id, v_existing_status
  from public.fpl_sessions s where s.user_id = v_user_id and s.challenge_id = v_challenge_id
  order by s.started_at desc limit 1 for update;
  if v_session_id is not null then
    if v_existing_status = 'started' then return v_session_id; end if;
    raise exception 'Today’s official daily challenge attempt is already complete';
  end if;
  insert into public.fpl_sessions (user_id, challenge_id, game_mode, status, total_score, total_rounds)
  values (v_user_id, v_challenge_id, 'daily', 'started', 0, 5)
  on conflict (user_id, challenge_id) where user_id is not null and challenge_id is not null do nothing
  returning id into v_session_id;
  if v_session_id is null then
    select s.id, s.status into v_session_id, v_existing_status from public.fpl_sessions s
    where s.user_id = v_user_id and s.challenge_id = v_challenge_id for update;
    if v_existing_status = 'started' then return v_session_id; end if;
    raise exception 'Today’s official daily challenge attempt is already complete';
  end if;
  insert into public.fpl_bank_session_state (session_id) values (v_session_id);
  insert into public.fpl_bank_session_items (session_id, question_id, round_number)
  select v_session_id, cq.question_id, cq.display_order::smallint
  from public.fpl_challenge_questions cq where cq.challenge_id = v_challenge_id order by cq.display_order;
  if (select count(*) from public.fpl_bank_session_items i where i.session_id = v_session_id) <> 5 then
    raise exception 'Today’s fixed question set is incomplete';
  end if;
  return v_session_id;
end;
$$;

create or replace function public.fpl_admin_list_questions(p_limit integer default 200)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', q.id, 'title', q.title, 'question_text', q.question_text, 'game_mode', q.game_mode,
      'category', q.category, 'difficulty', q.difficulty, 'question_type', q.question_type,
      'explanation', q.explanation, 'season', q.season, 'gameweek', q.gameweek,
      'time_limit', q.time_limit, 'status', q.status, 'version', q.version,
      'options', (select coalesce(jsonb_agg(o.option_text order by o.display_order), '[]'::jsonb) from public.fpl_options o where o.question_id = q.id),
      'answers', (select coalesce(jsonb_agg(jsonb_build_object('canonical', a.canonical_answer, 'alias', a.answer_alias) order by a.canonical_answer), '[]'::jsonb) from public.fpl_answers a where a.question_id = q.id),
      'clues', (select coalesce(jsonb_agg(c.clue_text order by c.clue_number), '[]'::jsonb) from public.fpl_question_clues c where c.question_id = q.id),
      'sources', (select coalesce(jsonb_agg(jsonb_build_object('title', src.source_title, 'url', src.source_url, 'verification_status', src.verification_status) order by src.is_primary desc, src.source_title), '[]'::jsonb) from public.fpl_question_sources src where src.question_id = q.id)
    ) order by q.updated_at desc)
    from (select * from public.fpl_questions order by updated_at desc limit greatest(1, least(coalesce(p_limit, 200), 500))) q
  ), '[]'::jsonb);
end;
$$;

create or replace function public.fpl_admin_save_question(p_payload jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_question_id uuid;
  v_source_id uuid;
  v_answer jsonb;
  v_source jsonb;
  v_clue jsonb;
  v_option text;
  v_alias text;
  v_index integer;
  v_version integer;
  v_title text;
  v_question_text text;
  v_mode text;
  v_difficulty text;
  v_question_type text;
  v_slug text;
  v_source_count integer;
  v_answer_count integer;
  v_option_count integer;
  v_snapshot jsonb;
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  if jsonb_typeof(p_payload) is distinct from 'object' then raise exception 'Question payload must be an object'; end if;
  v_title := nullif(btrim(p_payload ->> 'title'), '');
  v_question_text := nullif(btrim(p_payload ->> 'question_text'), '');
  v_mode := p_payload ->> 'game_mode';
  v_difficulty := p_payload ->> 'difficulty';
  v_question_type := p_payload ->> 'question_type';
  if v_title is null or v_question_text is null then raise exception 'Question title and wording are required'; end if;
  if v_mode not in ('trivia','name-10','who-am-i','price','higher-lower','odd-one-out') then raise exception 'Unsupported question game mode'; end if;
  if v_difficulty not in ('easy','medium','hard','expert') then raise exception 'Difficulty must be easy, medium, hard, or expert'; end if;
  if v_question_type not in ('multiple_choice','text','numeric','name_list','player_clues','higher_lower','odd_one_out') then raise exception 'Unsupported question type'; end if;
  if jsonb_typeof(p_payload -> 'answers') is distinct from 'array' or jsonb_array_length(p_payload -> 'answers') < 1 then raise exception 'At least one accepted answer is required'; end if;
  if jsonb_typeof(p_payload -> 'sources') is distinct from 'array' or jsonb_array_length(p_payload -> 'sources') < 1 then raise exception 'At least one source is required'; end if;
  v_slug := lower(regexp_replace(v_title, '[^a-zA-Z0-9]+', '-', 'g')) || '-' || substr(gen_random_uuid()::text, 1, 8);

  if nullif(p_payload ->> 'id', '') is not null then
    v_question_id := (p_payload ->> 'id')::uuid;
    select q.version into v_version from public.fpl_questions q where q.id = v_question_id for update;
    if not found then raise exception 'Question not found'; end if;
    v_snapshot := public.fpl_question_snapshot(v_question_id);
    insert into public.fpl_question_versions (question_id, version, snapshot, changed_by, change_note)
    values (v_question_id, v_version, v_snapshot, auth.uid(), 'Edited in question admin')
    on conflict (question_id, version) do nothing;
    update public.fpl_questions set title = v_title, question_text = v_question_text, game_mode = v_mode,
      category = coalesce(nullif(btrim(p_payload ->> 'category'), ''), 'General'),
      difficulty = v_difficulty, question_type = v_question_type,
      explanation = nullif(btrim(p_payload ->> 'explanation'), ''),
      season = nullif(btrim(p_payload ->> 'season'), ''),
      gameweek = nullif(p_payload ->> 'gameweek', '')::integer,
      time_limit = greatest(1, least(coalesce(nullif(p_payload ->> 'time_limit', '')::integer, 30), 300)),
      status = case when coalesce((p_payload ->> 'submit_for_review')::boolean, false) then 'pending_review' else 'draft' end,
      version = version + 1, updated_at = now(), archived_at = null
    where id = v_question_id;
    delete from public.fpl_options where question_id = v_question_id;
    delete from public.fpl_answers where question_id = v_question_id;
    delete from public.fpl_question_clues where question_id = v_question_id;
    delete from public.fpl_question_sources where question_id = v_question_id;
  else
    insert into public.fpl_questions (slug, title, question_text, game_mode, category, difficulty, question_type,
      explanation, season, gameweek, time_limit, status, created_by)
    values (v_slug, v_title, v_question_text, v_mode, coalesce(nullif(btrim(p_payload ->> 'category'), ''), 'General'),
      v_difficulty, v_question_type, nullif(btrim(p_payload ->> 'explanation'), ''),
      nullif(btrim(p_payload ->> 'season'), ''), nullif(p_payload ->> 'gameweek', '')::integer,
      greatest(1, least(coalesce(nullif(p_payload ->> 'time_limit', '')::integer, 30), 300)),
      case when coalesce((p_payload ->> 'submit_for_review')::boolean, false) then 'pending_review' else 'draft' end, auth.uid())
    returning id into v_question_id;
  end if;

  v_index := 0;
  if jsonb_typeof(p_payload -> 'options') = 'array' then
    for v_option in select jsonb_array_elements_text(p_payload -> 'options') loop
      v_index := v_index + 1;
      if nullif(btrim(v_option), '') is not null then
        insert into public.fpl_options (question_id, option_text, display_order) values (v_question_id, btrim(v_option), v_index);
      end if;
    end loop;
  end if;
  v_index := 0;
  for v_answer in select value from jsonb_array_elements(p_payload -> 'answers') loop
    if jsonb_typeof(v_answer) = 'string' then v_answer := jsonb_build_object('canonical', v_answer, 'aliases', '[]'::jsonb); end if;
    v_option := nullif(btrim(v_answer ->> 'canonical'), '');
    if v_option is null then raise exception 'Each accepted answer needs canonical text'; end if;
    v_index := v_index + 1;
    insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
    values (v_question_id, v_option, public.fpl_normalize_question_answer(v_option))
    on conflict (question_id, normalized_answer) do nothing;
    if jsonb_typeof(v_answer -> 'aliases') = 'array' then
      for v_alias in select jsonb_array_elements_text(v_answer -> 'aliases') loop
        if nullif(btrim(v_alias), '') is not null then
          insert into public.fpl_answers (question_id, canonical_answer, normalized_answer, answer_alias)
          values (v_question_id, v_option, public.fpl_normalize_question_answer(v_alias), btrim(v_alias))
          on conflict (question_id, normalized_answer) do nothing;
        end if;
      end loop;
    end if;
  end loop;
  v_index := 0;
  if jsonb_typeof(p_payload -> 'clues') = 'array' then
    for v_clue in select value from jsonb_array_elements(p_payload -> 'clues') loop
      v_index := v_index + 1;
      v_option := case when jsonb_typeof(v_clue) = 'string' then v_clue #>> '{}' else v_clue ->> 'text' end;
      if nullif(btrim(v_option), '') is not null then
        insert into public.fpl_question_clues (question_id, clue_number, clue_text) values (v_question_id, v_index, btrim(v_option));
      end if;
    end loop;
  end if;
  for v_source in select value from jsonb_array_elements(p_payload -> 'sources') loop
    if nullif(btrim(v_source ->> 'title'), '') is null or coalesce(v_source ->> 'url', '') !~ '^https://[^[:space:]]+$' then
      raise exception 'Each source requires a title and HTTPS URL';
    end if;
    insert into public.fpl_question_sources (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status)
    values (v_question_id, btrim(v_source ->> 'title'), btrim(v_source ->> 'url'),
      coalesce(nullif(v_source ->> 'type', ''), 'other'), nullif(btrim(v_source ->> 'notes'), ''),
      coalesce((v_source ->> 'is_primary')::boolean, false), 'unverified');
  end loop;

  select count(*) into v_source_count from public.fpl_question_sources where question_id = v_question_id;
  select count(*) into v_answer_count from public.fpl_answers where question_id = v_question_id;
  select count(*) into v_option_count from public.fpl_options where question_id = v_question_id;
  if v_answer_count < 1 then raise exception 'Question needs at least one canonical answer'; end if;
  if v_question_type in ('multiple_choice','odd_one_out') and v_option_count <> 4 then raise exception 'Multiple-choice questions need exactly four distinct options'; end if;
  if v_question_type = 'player_clues' and (select count(*) from public.fpl_question_clues where question_id = v_question_id) < 5 then raise exception 'Who Am I questions need at least five clues'; end if;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), 'save', 'question', v_question_id, jsonb_build_object('status', case when coalesce((p_payload ->> 'submit_for_review')::boolean, false) then 'pending_review' else 'draft' end));
  return v_question_id;
end;
$$;

create or replace function public.fpl_admin_review_question(p_question_id uuid, p_decision text, p_note text default null, p_sources_verified boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_question public.fpl_questions%rowtype;
  v_source_count integer;
  v_answer_count integer;
  v_option_count integer;
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  if p_decision not in ('approved','rejected','needs_research','outdated','archived') then raise exception 'Unsupported review decision'; end if;
  select * into v_question from public.fpl_questions where id = p_question_id for update;
  if not found then raise exception 'Question not found'; end if;
  select count(*) into v_source_count from public.fpl_question_sources where question_id = p_question_id;
  select count(*) into v_answer_count from public.fpl_answers where question_id = p_question_id;
  select count(*) into v_option_count from public.fpl_options where question_id = p_question_id;
  if p_decision = 'approved' then
    if v_source_count < 1 or v_answer_count < 1 then raise exception 'Approval requires a source and a correct answer'; end if;
    if not p_sources_verified then raise exception 'Confirm that the evidence was checked before approving'; end if;
    if v_question.question_type in ('multiple_choice','odd_one_out') and v_option_count <> 4 then raise exception 'Approval requires four answer options'; end if;
    if v_question.question_type in ('multiple_choice','odd_one_out') and not exists (
      select 1 from public.fpl_options o join public.fpl_answers a on a.question_id = o.question_id
      where o.question_id = p_question_id
        and public.fpl_normalize_question_answer(o.option_text) = public.fpl_normalize_question_answer(a.canonical_answer)
    ) then raise exception 'A correct answer must match one of the four displayed options'; end if;
    if v_question.question_type = 'player_clues' and (select count(*) from public.fpl_question_clues where question_id = p_question_id) < 5 then raise exception 'Approval requires five clues'; end if;
    update public.fpl_question_sources set verification_status = 'verified', verified_by = auth.uid(), verified_at = now()
    where question_id = p_question_id;
  end if;
  insert into public.fpl_question_versions (question_id, version, snapshot, changed_by, change_note)
  values (p_question_id, v_question.version, public.fpl_question_snapshot(p_question_id), auth.uid(), coalesce(p_note, 'Review status changed'))
  on conflict (question_id, version) do nothing;
  update public.fpl_questions set status = p_decision, reviewed_by = auth.uid(),
    approved_by = case when p_decision = 'approved' then auth.uid() else approved_by end,
    verified_at = case when p_decision = 'approved' then now() else verified_at end,
    archived_at = case when p_decision = 'archived' then now() else null end,
    updated_at = now() where id = p_question_id;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), p_decision, 'question', p_question_id, jsonb_build_object('note', p_note, 'previous_status', v_question.status));
end;
$$;

create or replace function public.fpl_admin_generate_goals_ratio_questions(p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_group record;
  v_source public.fpl_data_sources%rowtype;
  v_season_name text;
  v_candidates jsonb;
  v_option jsonb;
  v_question_id uuid;
  v_job_id uuid;
  v_slug text;
  v_correct text;
  v_explanation text;
  v_ratio numeric;
  v_second numeric;
  v_gap numeric;
  v_difficulty text;
  v_order integer;
  v_created integer := 0;
  v_question_ids jsonb := '[]'::jsonb;
  v_limit integer := greatest(1, least(coalesce(p_limit, 100), 500));
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  insert into public.fpl_question_generation_jobs (game_mode, template_key, status, created_by)
  values ('trivia', 'verified_goals_per_appearance_same_position', 'running', auth.uid()) returning id into v_job_id;

  for v_group in
    select ps.season_id, ps.source_id, p.position
    from public.fpl_player_season_stats ps
    join public.fpl_players p on p.id = ps.player_id
    where ps.verified_at is not null and ps.goals is not null and ps.appearances > 0 and p.position is not null
    group by ps.season_id, ps.source_id, p.position
    having count(*) >= 4
    order by ps.season_id, p.position
    limit v_limit
  loop
    select s.season_name into v_season_name from public.fpl_seasons s where s.id = v_group.season_id;
    select * into v_source from public.fpl_data_sources src where src.id = v_group.source_id;
    select jsonb_agg(jsonb_build_object('player_id', ranked.player_id, 'name', ranked.full_name, 'ratio', ranked.ratio) order by ranked.ratio desc)
    into v_candidates
    from (
      select p.id as player_id, p.full_name, ps.goals::numeric / nullif(ps.appearances, 0) as ratio
      from public.fpl_player_season_stats ps
      join public.fpl_players p on p.id = ps.player_id
      where ps.season_id = v_group.season_id and ps.source_id = v_group.source_id and ps.verified_at is not null
        and ps.goals is not null and ps.appearances > 0 and p.position = v_group.position
      order by ps.goals::numeric / nullif(ps.appearances, 0) desc, p.full_name
      limit 4
    ) ranked;
    if jsonb_array_length(coalesce(v_candidates, '[]'::jsonb)) <> 4 then continue; end if;
    v_correct := v_candidates -> 0 ->> 'name';
    v_ratio := (v_candidates -> 0 ->> 'ratio')::numeric;
    v_second := (v_candidates -> 1 ->> 'ratio')::numeric;
    v_gap := case when v_ratio = 0 then 0 else abs(v_ratio - v_second) / abs(v_ratio) end;
    v_difficulty := case when v_gap <= 0.05 then 'expert' when v_gap <= 0.15 then 'hard' when v_gap <= 0.35 then 'medium' else 'easy' end;
    v_slug := 'generated-goals-per-appearance-' || md5(v_season_name || ':' || v_group.position || ':' || v_group.source_id::text);
    v_explanation := 'Verified goals per appearance from ' || v_source.source_title || ': ' || (
      select string_agg(item ->> 'name' || ' (' || round((item ->> 'ratio')::numeric, 3)::text || ')', ', ' order by ordinal)
      from jsonb_array_elements(v_candidates) with ordinality as candidate(item, ordinal)
    ) || '.';
    insert into public.fpl_questions (slug, title, question_text, game_mode, category, difficulty, question_type,
      explanation, season, time_limit, base_points, status, created_by)
    values (v_slug, v_season_name || ' goals-per-appearance comparison',
      'Among these four ' || lower(v_group.position) || 's, who recorded the highest goals-per-appearance ratio in the ' || v_season_name || ' Premier League season?',
      'trivia', 'Historical statistical comparisons', v_difficulty, 'multiple_choice', v_explanation, v_season_name, 15, 100, 'pending_review', auth.uid())
    on conflict (slug) do nothing returning id into v_question_id;
    if v_question_id is null then continue; end if;
    v_order := 0;
    for v_option in
      select candidate.item from jsonb_array_elements(v_candidates) with ordinality as candidate(item, ordinal)
      order by md5(candidate.item ->> 'player_id' || v_question_id::text)
    loop
      v_order := v_order + 1;
      insert into public.fpl_options (question_id, option_text, display_order)
      values (v_question_id, v_option ->> 'name', v_order);
    end loop;
    insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
    values (v_question_id, v_correct, public.fpl_normalize_question_answer(v_correct));
    insert into public.fpl_answers (question_id, canonical_answer, normalized_answer, answer_alias)
    select v_question_id, v_correct, public.fpl_normalize_question_answer(alias.alias), alias.alias
    from public.fpl_player_aliases alias
    join public.fpl_players p on p.id = alias.player_id
    where p.full_name = v_correct
    on conflict (question_id, normalized_answer) do nothing;
    insert into public.fpl_question_sources (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status)
    values (v_question_id, v_source.source_title, v_source.source_url, v_source.source_type,
      'Generated from verified player season statistics; values shown in the explanation are goals divided by appearances.', true, 'unverified');
    v_created := v_created + 1;
    v_question_ids := v_question_ids || jsonb_build_array(v_question_id);
  end loop;

  update public.fpl_question_generation_jobs set status = 'completed', candidates_created = v_created,
    dataset = jsonb_build_object('question_ids', v_question_ids), completed_at = now()
  where id = v_job_id;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), 'generate_candidates', 'question_generation_job', v_job_id,
    jsonb_build_object('template', 'verified_goals_per_appearance_same_position', 'created', v_created));
  return jsonb_build_object('job_id', v_job_id, 'candidates_created', v_created, 'status', 'completed');
end;
$$;

revoke all on function public.fpl_normalize_question_answer(text) from public, anon, authenticated;
revoke all on function public.fpl_question_snapshot(uuid) from public, anon, authenticated;
revoke all on function public.fpl_start_question_game(text, integer) from public, anon, authenticated;
revoke all on function public.fpl_get_question_round(uuid) from public, anon, authenticated;
revoke all on function public.fpl_reveal_question_clue(uuid) from public, anon, authenticated;
revoke all on function public.fpl_submit_question_answer(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.fpl_admin_list_questions(integer) from public, anon, authenticated;
revoke all on function public.fpl_admin_save_question(jsonb) from public, anon, authenticated;
revoke all on function public.fpl_admin_review_question(uuid, text, text, boolean) from public, anon, authenticated;
revoke all on function public.fpl_admin_generate_goals_ratio_questions(integer) from public, anon, authenticated;
revoke all on function public.fpl_get_head_to_head_round(text, integer) from public, anon, authenticated;
revoke all on function public.fpl_submit_head_to_head_answer(text, integer, text, text) from public, anon, authenticated;
revoke all on function public.fpl_get_head_to_head_score(text, text) from public, anon, authenticated;
revoke all on function public.fpl_get_daily_challenge_info() from public, anon, authenticated;
revoke all on function public.fpl_start_daily_challenge() from public, anon, authenticated;
grant execute on function public.fpl_start_question_game(text, integer) to anon, authenticated;
grant execute on function public.fpl_get_question_round(uuid) to anon, authenticated;
grant execute on function public.fpl_reveal_question_clue(uuid) to anon, authenticated;
grant execute on function public.fpl_submit_question_answer(uuid, jsonb) to anon, authenticated;
grant execute on function public.fpl_admin_list_questions(integer) to authenticated;
grant execute on function public.fpl_admin_save_question(jsonb) to authenticated;
grant execute on function public.fpl_admin_review_question(uuid, text, text, boolean) to authenticated;
grant execute on function public.fpl_admin_generate_goals_ratio_questions(integer) to authenticated;
grant execute on function public.fpl_get_head_to_head_round(text, integer) to anon, authenticated;
grant execute on function public.fpl_submit_head_to_head_answer(text, integer, text, text) to anon, authenticated;
grant execute on function public.fpl_get_head_to_head_score(text, text) to anon, authenticated;
grant execute on function public.fpl_get_daily_challenge_info() to anon, authenticated;
grant execute on function public.fpl_start_daily_challenge() to authenticated;
revoke all on function public.fpl_submit_score(text, integer) from public, anon, authenticated;

notify pgrst, 'reload schema';
