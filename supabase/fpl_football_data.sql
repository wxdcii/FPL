-- Normalized football/FPL data plus historical Form Finder rounds.
-- Apply after fpl_question_bank.sql and before fpl_question_engine.sql.

alter table public.fpl_seasons
  add column if not exists start_date date,
  add column if not exists end_date date,
  add column if not exists data_availability jsonb not null default '{}'::jsonb,
  add column if not exists import_status text not null default 'partial',
  add column if not exists verification_status text not null default 'unverified',
  add column if not exists updated_at timestamptz not null default now();

alter table public.fpl_gameweeks
  add column if not exists start_at timestamptz,
  add column if not exists end_at timestamptz,
  add column if not exists data_availability jsonb not null default '{}'::jsonb,
  add column if not exists source_id uuid references public.fpl_data_sources(id),
  add column if not exists verified_at timestamptz;

alter table public.fpl_players
  add column if not exists first_name text,
  add column if not exists second_name text,
  add column if not exists known_name text,
  add column if not exists display_name text,
  add column if not exists date_of_birth date,
  add column if not exists nationality text,
  add column if not exists position text,
  add column if not exists secondary_position text,
  add column if not exists career_start date,
  add column if not exists career_end date,
  add column if not exists image_reference text,
  add column if not exists provider_metadata jsonb not null default '{}'::jsonb,
  add column if not exists is_active boolean not null default true;

alter table public.fpl_clubs
  add column if not exists external_id text,
  add column if not exists code integer,
  add column if not exists country text,
  add column if not exists founded_year integer,
  add column if not exists stadium text,
  add column if not exists logo_reference text,
  add column if not exists is_active boolean not null default true;

alter table public.fpl_player_gameweek_stats
  add column if not exists fixture_id uuid,
  add column if not exists goals integer check (goals is null or goals >= 0),
  add column if not exists assists integer check (assists is null or assists >= 0),
  add column if not exists clean_sheets integer check (clean_sheets is null or clean_sheets >= 0),
  add column if not exists goals_conceded integer check (goals_conceded is null or goals_conceded >= 0),
  add column if not exists saves integer check (saves is null or saves >= 0),
  add column if not exists penalties_saved integer check (penalties_saved is null or penalties_saved >= 0),
  add column if not exists penalties_missed integer check (penalties_missed is null or penalties_missed >= 0),
  add column if not exists yellow_cards integer check (yellow_cards is null or yellow_cards >= 0),
  add column if not exists red_cards integer check (red_cards is null or red_cards >= 0),
  add column if not exists influence numeric,
  add column if not exists creativity numeric,
  add column if not exists threat numeric,
  add column if not exists ict_index numeric,
  add column if not exists transfers_in integer,
  add column if not exists transfers_out integer,
  add column if not exists starts integer,
  add column if not exists expected_goals numeric,
  add column if not exists expected_assists numeric,
  add column if not exists expected_goal_involvements numeric,
  add column if not exists data_completeness jsonb not null default '{}'::jsonb;
alter table public.fpl_player_gameweek_stats
  drop constraint if exists fpl_player_gameweek_stats_total_points_check;

alter table public.fpl_player_season_stats
  add column if not exists starts integer,
  add column if not exists goals integer,
  add column if not exists assists integer,
  add column if not exists clean_sheets integer,
  add column if not exists non_penalty_goals integer,
  add column if not exists penalties integer,
  add column if not exists goals_conceded integer,
  add column if not exists saves integer,
  add column if not exists bonus integer,
  add column if not exists yellow_cards integer,
  add column if not exists red_cards integer,
  add column if not exists points_per_appearance numeric,
  add column if not exists points_per_90 numeric,
  add column if not exists goals_per_90 numeric,
  add column if not exists assists_per_90 numeric,
  add column if not exists expected_goals numeric,
  add column if not exists expected_assists numeric,
  add column if not exists expected_goal_involvements numeric,
  add column if not exists calculation_version text,
  add column if not exists data_completeness jsonb not null default '{}'::jsonb;
alter table public.fpl_player_season_stats
  alter column appearances drop not null,
  alter column appearances drop default,
  alter column minutes drop not null,
  alter column minutes drop default,
  alter column total_points drop not null,
  alter column total_points drop default,
  drop constraint if exists fpl_player_season_stats_total_points_check;

alter table public.fpl_data_import_jobs
  add column if not exists verification_status text not null default 'pending_review',
  add column if not exists verified_at timestamptz,
  add column if not exists review_note text;
alter table public.fpl_data_import_jobs
  drop constraint if exists fpl_data_import_jobs_verification_status_check,
  add constraint fpl_data_import_jobs_verification_status_check
    check (verification_status in ('pending_review','verified','rejected'));

create table if not exists public.fpl_fixtures (
  id uuid primary key default gen_random_uuid(),
  external_fixture_id text unique,
  season_id uuid not null references public.fpl_seasons(id) on delete cascade,
  gameweek_id uuid references public.fpl_gameweeks(id) on delete set null,
  home_club_id uuid not null references public.fpl_clubs(id),
  away_club_id uuid not null references public.fpl_clubs(id),
  kickoff_at timestamptz,
  home_score smallint check (home_score is null or home_score >= 0),
  away_score smallint check (away_score is null or away_score >= 0),
  match_status text not null default 'scheduled',
  source_id uuid not null references public.fpl_data_sources(id),
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  check (home_club_id <> away_club_id)
);

alter table public.fpl_player_gameweek_stats
  add constraint fpl_player_gameweek_stats_fixture_fk
  foreign key (fixture_id) references public.fpl_fixtures(id) on delete set null;

create table if not exists public.fpl_player_club_history (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  club_id uuid not null references public.fpl_clubs(id),
  season_id uuid references public.fpl_seasons(id),
  start_date date,
  end_date date,
  transfer_type text,
  source_id uuid not null references public.fpl_data_sources(id),
  verification_status text not null default 'unverified',
  verified_at timestamptz,
  check (end_date is null or start_date is null or end_date >= start_date)
);

create table if not exists public.fpl_player_transfers (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  from_club_id uuid references public.fpl_clubs(id),
  to_club_id uuid references public.fpl_clubs(id),
  transfer_date date,
  transfer_type text,
  fee numeric,
  currency text,
  source_id uuid not null references public.fpl_data_sources(id),
  verified_at timestamptz
);

create table if not exists public.fpl_player_price_history (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  season_id uuid not null references public.fpl_seasons(id) on delete cascade,
  gameweek_id uuid references public.fpl_gameweeks(id) on delete cascade,
  snapshot_date date,
  price_tenths integer not null check (price_tenths >= 0),
  currency text not null default 'GBP',
  source_id uuid not null references public.fpl_data_sources(id),
  verified_at timestamptz,
  check (gameweek_id is not null or snapshot_date is not null)
);
create unique index if not exists fpl_player_price_history_snapshot_uidx
  on public.fpl_player_price_history (player_id, season_id, coalesce(gameweek_id, '00000000-0000-0000-0000-000000000000'::uuid), coalesce(snapshot_date, date '0001-01-01'));

create table if not exists public.fpl_player_ownership_history (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  season_id uuid not null references public.fpl_seasons(id) on delete cascade,
  gameweek_id uuid not null references public.fpl_gameweeks(id) on delete cascade,
  selected_by_percent numeric check (selected_by_percent is null or selected_by_percent between 0 and 100),
  ownership_count integer check (ownership_count is null or ownership_count >= 0),
  source_id uuid not null references public.fpl_data_sources(id),
  verified_at timestamptz,
  unique (player_id, gameweek_id)
);

create table if not exists public.fpl_managers (
  id uuid primary key default gen_random_uuid(),
  full_name text not null,
  nationality text,
  date_of_birth date,
  image_reference text,
  created_at timestamptz not null default now()
);
create table if not exists public.fpl_manager_club_history (
  id uuid primary key default gen_random_uuid(),
  manager_id uuid not null references public.fpl_managers(id) on delete cascade,
  club_id uuid not null references public.fpl_clubs(id),
  start_date date,
  end_date date,
  source_id uuid not null references public.fpl_data_sources(id),
  verified_at timestamptz
);

create table if not exists public.fpl_player_records (
  id uuid primary key default gen_random_uuid(),
  record_type text not null,
  player_id uuid not null references public.fpl_players(id),
  season_id uuid references public.fpl_seasons(id),
  statistic_value numeric not null,
  unit text not null,
  period jsonb not null default '{}'::jsonb,
  evidence text not null,
  source_id uuid not null references public.fpl_data_sources(id),
  verification_status text not null default 'needs_research',
  verified_at timestamptz,
  last_checked_at timestamptz
);
create table if not exists public.fpl_club_records (
  id uuid primary key default gen_random_uuid(),
  record_type text not null,
  club_id uuid not null references public.fpl_clubs(id),
  season_id uuid references public.fpl_seasons(id),
  statistic_value numeric not null,
  unit text not null,
  evidence text not null,
  source_id uuid not null references public.fpl_data_sources(id),
  verification_status text not null default 'needs_research',
  verified_at timestamptz
);

create table if not exists public.fpl_data_source_registry (
  id uuid primary key default gen_random_uuid(),
  source_name text not null unique,
  provider text,
  base_url text not null,
  data_types text[] not null default '{}',
  available_seasons text[] not null default '{}',
  access_method text not null default 'manual_import',
  license_notes text,
  reliability_status text not null default 'unreviewed',
  last_successful_import timestamptz,
  last_checked_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.fpl_data_import_errors (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.fpl_data_import_jobs(id) on delete cascade,
  row_number integer,
  external_record_id text,
  error_code text not null,
  error_message text not null,
  raw_record jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_question_tags (
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  tag text not null,
  primary key (question_id, tag)
);
create table if not exists public.fpl_question_generation_jobs (
  id uuid primary key default gen_random_uuid(),
  game_mode text not null,
  template_key text not null,
  dataset jsonb not null default '{}'::jsonb,
  status text not null default 'pending_review' check (status in ('running','completed','failed','pending_review')),
  candidates_created integer not null default 0,
  error_summary text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
create table if not exists public.fpl_question_quality_checks (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  check_type text not null,
  passed boolean not null,
  score numeric,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create table if not exists public.fpl_question_exposure_history (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete cascade,
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  session_id uuid references public.fpl_sessions(id) on delete cascade,
  exposed_at timestamptz not null default now()
);
create table if not exists public.fpl_question_performance (
  question_id uuid primary key references public.fpl_questions(id) on delete cascade,
  times_played bigint not null default 0,
  correct_answers bigint not null default 0,
  incorrect_answers bigint not null default 0,
  average_response_ms numeric,
  report_count bigint not null default 0,
  updated_at timestamptz not null default now()
);

create table if not exists public.fpl_form_finder_rounds (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references public.fpl_seasons(id),
  start_gameweek_id uuid not null references public.fpl_gameweeks(id),
  end_gameweek_id uuid not null references public.fpl_gameweeks(id),
  source_id uuid not null references public.fpl_data_sources(id),
  highest_points integer not null,
  correct_player_id uuid references public.fpl_players(id),
  status text not null default 'pending_review' check (status in ('pending_review','approved','rejected','archived')),
  fingerprint text not null unique,
  review_note text,
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.fpl_form_finder_options (
  id uuid primary key default gen_random_uuid(),
  round_id uuid not null references public.fpl_form_finder_rounds(id) on delete cascade,
  player_id uuid not null references public.fpl_players(id),
  club_id uuid references public.fpl_clubs(id),
  display_order smallint not null check (display_order between 1 and 4),
  total_points integer not null,
  gameweek_breakdown jsonb not null,
  goals integer check (goals is null or goals >= 0),
  assists integer check (assists is null or assists >= 0),
  unique (round_id, player_id),
  unique (round_id, display_order)
);
create table if not exists public.fpl_form_finder_session_state (
  session_id uuid primary key references public.fpl_sessions(id) on delete cascade,
  current_round smallint not null default 1 check (current_round between 1 and 6),
  current_streak integer not null default 0 check (current_streak >= 0)
);
create table if not exists public.fpl_form_finder_session_rounds (
  session_id uuid not null references public.fpl_form_finder_session_state(session_id) on delete cascade,
  round_id uuid not null references public.fpl_form_finder_rounds(id),
  display_order smallint not null check (display_order between 1 and 5),
  started_at timestamptz,
  deadline_at timestamptz,
  selected_option_id uuid references public.fpl_form_finder_options(id),
  is_correct boolean,
  points_awarded integer not null default 0,
  answered_at timestamptz,
  primary key (session_id, display_order),
  unique (session_id, round_id)
);

create index if not exists fpl_fixtures_season_gw_idx on public.fpl_fixtures (season_id, gameweek_id);
create index if not exists fpl_player_club_history_player_idx on public.fpl_player_club_history (player_id, season_id);
create index if not exists fpl_player_season_stats_season_points_idx on public.fpl_player_season_stats (season_id, total_points desc);
create index if not exists fpl_player_gameweek_stats_season_points_idx on public.fpl_player_gameweek_stats (season_id, total_points desc);
create index if not exists fpl_form_finder_approved_idx on public.fpl_form_finder_rounds (status, season_id, start_gameweek_id);
create or replace function public.fpl_admin_import_player_season_stats(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source_id uuid;
  v_job_id uuid;
  v_record jsonb;
  v_season_id uuid;
  v_player_id uuid;
  v_external_id text;
  v_player_name text;
  v_season text;
  v_position text;
  v_start_year integer;
  v_appearances integer;
  v_starts integer;
  v_minutes integer;
  v_goals integer;
  v_assists integer;
  v_non_penalty_goals integer;
  v_penalties integer;
  v_clean_sheets integer;
  v_goals_conceded integer;
  v_saves integer;
  v_bonus integer;
  v_yellow_cards integer;
  v_red_cards integer;
  v_total_points integer;
  v_processed integer := 0;
  v_seen text[] := array[]::text[];
  v_source_title text;
  v_source_url text;
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  if jsonb_typeof(p_payload) is distinct from 'object' or jsonb_typeof(p_payload -> 'records') is distinct from 'array'
     or jsonb_array_length(p_payload -> 'records') < 1 or jsonb_array_length(p_payload -> 'records') > 20000 then
    raise exception 'Season-stat import must contain between 1 and 20,000 records';
  end if;
  v_source_title := nullif(btrim(p_payload ->> 'source_title'), '');
  v_source_url := nullif(btrim(p_payload ->> 'source_url'), '');
  if v_source_title is null or coalesce(v_source_url, '') !~ '^https://[^[:space:]]+$' then raise exception 'A source title and HTTPS URL are required'; end if;
  insert into public.fpl_data_sources (source_title, source_url, source_type, imported_by)
  values (v_source_title, v_source_url, 'player_season_statistics', auth.uid()) returning id into v_source_id;
  insert into public.fpl_data_import_jobs (import_type, status, source_id, created_by)
  values ('player_season_stats', 'processing', v_source_id, auth.uid()) returning id into v_job_id;

  for v_record in select value from jsonb_array_elements(p_payload -> 'records') loop
    v_processed := v_processed + 1;
    v_external_id := nullif(btrim(v_record ->> 'player_id'), '');
    v_player_name := nullif(btrim(v_record ->> 'player_name'), '');
    v_season := nullif(btrim(v_record ->> 'season'), '');
    v_position := nullif(btrim(v_record ->> 'position'), '');
    if v_external_id is null or v_player_name is null or v_season is null or v_season !~ '^[0-9]{4}/[0-9]{2}$' then
      raise exception 'Record % needs a player ID, player name, and season in YYYY/YY format', v_processed;
    end if;
    if (v_season || ':' || v_external_id) = any(v_seen) then raise exception 'Duplicate player-season record at row %', v_processed; end if;
    v_seen := array_append(v_seen, v_season || ':' || v_external_id);
    v_start_year := split_part(v_season, '/', 1)::integer;
    if split_part(v_season, '/', 2)::integer <> mod(v_start_year + 1, 100) then raise exception 'Season name does not match start year at row %', v_processed; end if;
    insert into public.fpl_seasons (season_name, start_year, end_year)
    values (v_season, v_start_year, v_start_year + 1)
    on conflict (season_name) do update set season_name = excluded.season_name returning id into v_season_id;
    insert into public.fpl_players (external_player_id, full_name, display_name, known_name, position)
    values (v_external_id, v_player_name, v_player_name, v_player_name, v_position)
    on conflict (external_player_id) do update set full_name = excluded.full_name,
      display_name = excluded.display_name, position = coalesce(excluded.position, fpl_players.position)
    returning id into v_player_id;

    v_appearances := nullif(v_record ->> 'appearances', '')::integer;
    v_starts := nullif(v_record ->> 'starts', '')::integer;
    v_minutes := nullif(v_record ->> 'minutes', '')::integer;
    v_goals := nullif(v_record ->> 'goals', '')::integer;
    v_assists := nullif(v_record ->> 'assists', '')::integer;
    v_non_penalty_goals := nullif(v_record ->> 'non_penalty_goals', '')::integer;
    v_penalties := nullif(v_record ->> 'penalties', '')::integer;
    v_clean_sheets := nullif(v_record ->> 'clean_sheets', '')::integer;
    v_goals_conceded := nullif(v_record ->> 'goals_conceded', '')::integer;
    v_saves := nullif(v_record ->> 'saves', '')::integer;
    v_bonus := nullif(v_record ->> 'bonus', '')::integer;
    v_yellow_cards := nullif(v_record ->> 'yellow_cards', '')::integer;
    v_red_cards := nullif(v_record ->> 'red_cards', '')::integer;
    v_total_points := nullif(v_record ->> 'total_points', '')::integer;
    if (v_appearances is not null and v_appearances < 0) or (v_starts is not null and v_starts < 0)
       or (v_minutes is not null and v_minutes < 0) or (v_goals is not null and v_goals < 0)
       or (v_assists is not null and v_assists < 0) or (v_non_penalty_goals is not null and v_non_penalty_goals < 0)
       or (v_penalties is not null and v_penalties < 0) or (v_clean_sheets is not null and v_clean_sheets < 0)
       or (v_goals_conceded is not null and v_goals_conceded < 0) or (v_saves is not null and v_saves < 0)
       or (v_bonus is not null and v_bonus < 0) or (v_yellow_cards is not null and v_yellow_cards < 0)
       or (v_red_cards is not null and v_red_cards < 0) then raise exception 'Negative season statistic at row %', v_processed; end if;
    if num_nonnull(v_appearances, v_starts, v_minutes, v_goals, v_assists, v_non_penalty_goals, v_penalties,
       v_clean_sheets, v_goals_conceded, v_saves, v_bonus, v_yellow_cards, v_red_cards, v_total_points) = 0 then
      raise exception 'Record % does not contain any statistics', v_processed;
    end if;
    if exists (
      select 1 from public.fpl_player_season_stats existing
      where existing.player_id = v_player_id and existing.season_id = v_season_id and existing.verified_at is not null
    ) then
      raise exception 'Record % matches verified season data; review it through a separate correction workflow', v_processed;
    end if;
    insert into public.fpl_player_season_stats
      (player_id, season_id, source_id, appearances, starts, minutes, goals, assists, non_penalty_goals, penalties,
       clean_sheets, goals_conceded, saves, bonus, yellow_cards, red_cards, total_points, verified_at, data_completeness)
    values (v_player_id, v_season_id, v_source_id, v_appearances, v_starts, v_minutes, v_goals, v_assists,
      v_non_penalty_goals, v_penalties, v_clean_sheets, v_goals_conceded, v_saves, v_bonus, v_yellow_cards,
      v_red_cards, v_total_points, null,
      jsonb_build_object('appearances', v_appearances is not null, 'starts', v_starts is not null,
        'minutes', v_minutes is not null, 'goals', v_goals is not null, 'assists', v_assists is not null,
        'total_points', v_total_points is not null))
    on conflict (player_id, season_id) do update set source_id = excluded.source_id,
      appearances = excluded.appearances, starts = excluded.starts, minutes = excluded.minutes,
      goals = excluded.goals, assists = excluded.assists, non_penalty_goals = excluded.non_penalty_goals,
      penalties = excluded.penalties, clean_sheets = excluded.clean_sheets,
      goals_conceded = excluded.goals_conceded, saves = excluded.saves, bonus = excluded.bonus,
      yellow_cards = excluded.yellow_cards, red_cards = excluded.red_cards, total_points = excluded.total_points,
      verified_at = null, data_completeness = excluded.data_completeness;
  end loop;
  update public.fpl_data_import_jobs set status = 'completed', records_processed = v_processed,
    verification_status = 'pending_review', completed_at = now() where id = v_job_id;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), 'import', 'player_season_stats', null,
    jsonb_build_object('job_id', v_job_id, 'records_processed', v_processed, 'source_id', v_source_id));
  return jsonb_build_object('job_id', v_job_id, 'records_processed', v_processed, 'verification_status', 'pending_review');
end;
$$;

create or replace function public.fpl_admin_list_season_stats_imports(p_limit integer default 100)
returns table (
  job_id uuid, source_title text, source_url text, status text, verification_status text,
  records_processed integer, created_at timestamptz, review_note text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  return query
  select j.id, s.source_title, s.source_url, j.status, j.verification_status,
    j.records_processed, j.created_at, j.review_note
  from public.fpl_data_import_jobs j
  join public.fpl_data_sources s on s.id = j.source_id
  where j.import_type = 'player_season_stats'
  order by j.created_at desc limit greatest(1, least(coalesce(p_limit, 100), 250));
end;
$$;

create or replace function public.fpl_admin_review_season_stats_import(p_job_id uuid, p_approved boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_job public.fpl_data_import_jobs%rowtype; v_updated integer;
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  select * into v_job from public.fpl_data_import_jobs where id = p_job_id for update;
  if not found or v_job.import_type <> 'player_season_stats' then raise exception 'Season-stat import job not found'; end if;
  if v_job.verification_status <> 'pending_review' then raise exception 'This season-stat import has already been reviewed'; end if;
  if p_approved then
    update public.fpl_player_season_stats set verified_at = clock_timestamp()
    where source_id = v_job.source_id;
    get diagnostics v_updated = row_count;
    if v_updated = 0 then raise exception 'The import contains no season-stat records'; end if;
    update public.fpl_data_import_jobs set verification_status = 'verified', verified_at = clock_timestamp(), review_note = nullif(btrim(p_note), '') where id = p_job_id;
  else
    update public.fpl_player_season_stats set verified_at = null where source_id = v_job.source_id;
    update public.fpl_data_import_jobs set verification_status = 'rejected', review_note = nullif(btrim(p_note), '') where id = p_job_id;
  end if;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), case when p_approved then 'verify' else 'reject' end, 'data_import_job', p_job_id,
    jsonb_build_object('updated_records', case when p_approved then v_updated else 0 end, 'note', p_note));
end;
$$;

create or replace function public.fpl_admin_import_form_finder_rounds(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source_id uuid;
  v_job_id uuid;
  v_round jsonb;
  v_option jsonb;
  v_week jsonb;
  v_season_id uuid;
  v_start_id uuid;
  v_end_id uuid;
  v_player_id uuid;
  v_club_id uuid;
  v_round_id uuid;
  v_season text;
  v_source_title text;
  v_source_url text;
  v_external_id text;
  v_player_name text;
  v_club_name text;
  v_start integer;
  v_end integer;
  v_week_number integer;
  v_index integer;
  v_minutes integer;
  v_points integer;
  v_goals integer;
  v_assists integer;
  v_total integer;
  v_highest integer;
  v_option_order integer;
  v_player_ids text[];
  v_fingerprint text;
  v_breakdown jsonb;
  v_created integer := 0;
  v_processed integer := 0;
  v_start_year integer;
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  if jsonb_typeof(p_payload) is distinct from 'object' or jsonb_typeof(p_payload -> 'rounds') is distinct from 'array'
     or jsonb_array_length(p_payload -> 'rounds') < 1 or jsonb_array_length(p_payload -> 'rounds') > 50 then
    raise exception 'Import must contain between 1 and 50 Form Finder rounds';
  end if;
  v_source_title := nullif(btrim(p_payload ->> 'source_title'), '');
  v_source_url := nullif(btrim(p_payload ->> 'source_url'), '');
  if v_source_title is null or v_source_url is null or v_source_url !~ '^https://[^[:space:]]+$' then
    raise exception 'A source title and HTTPS source URL are required';
  end if;
  insert into public.fpl_data_sources (source_title, source_url, source_type, imported_by)
  values (v_source_title, v_source_url, 'historical_fpl_data', auth.uid()) returning id into v_source_id;
  insert into public.fpl_data_import_jobs (import_type, status, source_id, created_by)
  values ('form_finder_historical_gameweeks', 'processing', v_source_id, auth.uid()) returning id into v_job_id;

  for v_round in select value from jsonb_array_elements(p_payload -> 'rounds') loop
    v_processed := v_processed + 1;
    v_season := nullif(btrim(v_round ->> 'season'), '');
    v_start := nullif(v_round ->> 'start_gameweek', '')::integer;
    v_end := nullif(v_round ->> 'end_gameweek', '')::integer;
    if v_season is null or v_season !~ '^[0-9]{4}/[0-9]{2}$' or v_start is null or v_end is null
       or v_start < 1 or v_end > 38 or v_end < v_start or v_end - v_start > 9
       or jsonb_typeof(v_round -> 'options') is distinct from 'array' or jsonb_array_length(v_round -> 'options') <> 4 then
      raise exception 'Round % needs a season, valid continuous Gameweek range, and four players', v_processed;
    end if;
    v_start_year := split_part(v_season, '/', 1)::integer;
    if split_part(v_season, '/', 2)::integer <> mod(v_start_year + 1, 100) then
      raise exception 'Round % season name does not match its start year', v_processed;
    end if;
    insert into public.fpl_seasons (season_name, start_year, end_year)
    values (v_season, v_start_year, v_start_year + 1)
    on conflict (season_name) do update set season_name = excluded.season_name
    returning id into v_season_id;
    insert into public.fpl_gameweeks (season_id, gameweek_number, source_id, finished)
    select v_season_id, n, v_source_id, true from generate_series(v_start, v_end) n
    on conflict (season_id, gameweek_number) do nothing;
    select id into v_start_id from public.fpl_gameweeks where season_id = v_season_id and gameweek_number = v_start;
    select id into v_end_id from public.fpl_gameweeks where season_id = v_season_id and gameweek_number = v_end;

    v_player_ids := array[]::text[];
    v_highest := null;
    v_option_order := 0;
    for v_option in select value from jsonb_array_elements(v_round -> 'options') loop
      v_option_order := v_option_order + 1;
      v_external_id := nullif(btrim(v_option ->> 'player_id'), '');
      v_player_name := nullif(btrim(v_option ->> 'player_name'), '');
      v_club_name := nullif(btrim(v_option ->> 'club'), '');
      if v_external_id is null or v_player_name is null or v_club_name is null
         or jsonb_typeof(v_option -> 'gameweeks') is distinct from 'array'
         or jsonb_array_length(v_option -> 'gameweeks') <> v_end - v_start + 1 then
        raise exception 'Round %, player % needs an ID, name, club, and a statistic row for each Gameweek', v_processed, v_option_order;
      end if;
      if v_external_id = any(v_player_ids) then raise exception 'Round % contains a duplicate player', v_processed; end if;
      v_player_ids := array_append(v_player_ids, v_external_id);
      insert into public.fpl_players (external_player_id, full_name, display_name, known_name)
      values (v_external_id, v_player_name, v_player_name, v_player_name)
      on conflict (external_player_id) do update set full_name = excluded.full_name, display_name = excluded.display_name
      returning id into v_player_id;
      insert into public.fpl_clubs (name) values (v_club_name)
      on conflict (name) do update set name = excluded.name returning id into v_club_id;

      v_total := 0;
      v_index := 0;
      v_breakdown := '[]'::jsonb;
      for v_week in select value from jsonb_array_elements(v_option -> 'gameweeks') loop
        v_index := v_index + 1;
        v_week_number := nullif(v_week ->> 'gameweek', '')::integer;
        v_points := nullif(v_week ->> 'points', '')::integer;
        v_minutes := nullif(v_week ->> 'minutes', '')::integer;
        v_goals := nullif(v_week ->> 'goals', '')::integer;
        v_assists := nullif(v_week ->> 'assists', '')::integer;
        if v_week_number is distinct from v_start + v_index - 1 or v_points is null
           or v_minutes is null or v_minutes < 0 or (v_goals is not null and v_goals < 0)
           or (v_assists is not null and v_assists < 0) then
          raise exception 'Round %, player % has invalid or non-contiguous Gameweek statistics', v_processed, v_option_order;
        end if;
        insert into public.fpl_player_gameweek_stats
          (player_id, club_id, season_id, gameweek_id, source_id, minutes, total_points, goals, assists, verified_at)
        select v_player_id, v_club_id, v_season_id, g.id, v_source_id, v_minutes, v_points, v_goals, v_assists, null
        from public.fpl_gameweeks g where g.season_id = v_season_id and g.gameweek_number = v_week_number
        on conflict (player_id, gameweek_id) do update set club_id = excluded.club_id, source_id = excluded.source_id,
          minutes = excluded.minutes, total_points = excluded.total_points, goals = excluded.goals, assists = excluded.assists,
          verified_at = null;
        v_total := v_total + v_points;
        v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
          'gameweek', v_week_number, 'points', v_points, 'goals', v_goals, 'assists', v_assists
        ));
      end loop;
      v_highest := case when v_highest is null then v_total else greatest(v_highest, v_total) end;
      v_option := v_option || jsonb_build_object('_player_id', v_player_id, '_club_id', v_club_id, '_total_points', v_total, '_breakdown', v_breakdown);
      -- Keep computed option values in the round-local array for insertion below.
      if v_option_order = 1 then
        v_round := jsonb_set(v_round, '{_computed_options}', jsonb_build_array(v_option));
      else
        v_round := jsonb_set(v_round, '{_computed_options}', (v_round -> '_computed_options') || jsonb_build_array(v_option));
      end if;
    end loop;
    v_fingerprint := md5(v_season || ':' || v_start::text || ':' || v_end::text || ':' || array_to_string((select array_agg(ids.player_id order by ids.player_id) from unnest(v_player_ids) as ids(player_id)), ':'));
    insert into public.fpl_form_finder_rounds
      (season_id, start_gameweek_id, end_gameweek_id, source_id, highest_points, status, fingerprint)
    values (v_season_id, v_start_id, v_end_id, v_source_id, v_highest, 'pending_review', v_fingerprint)
    on conflict (fingerprint) do nothing returning id into v_round_id;
    if v_round_id is not null then
      for v_option in select value from jsonb_array_elements(v_round -> '_computed_options') loop
        insert into public.fpl_form_finder_options (round_id, player_id, club_id, display_order, total_points, gameweek_breakdown, goals, assists)
        values (v_round_id, (v_option ->> '_player_id')::uuid, (v_option ->> '_club_id')::uuid,
          (select count(*)::smallint from public.fpl_form_finder_options where round_id = v_round_id) + 1,
          (v_option ->> '_total_points')::integer, v_option -> '_breakdown',
          (select sum(nullif(w ->> 'goals', '')::integer) from jsonb_array_elements(v_option -> '_breakdown') w),
          (select sum(nullif(w ->> 'assists', '')::integer) from jsonb_array_elements(v_option -> '_breakdown') w));
      end loop;
      update public.fpl_form_finder_rounds set correct_player_id = (
        select o.player_id from public.fpl_form_finder_options o where o.round_id = v_round_id
        order by o.total_points desc, o.display_order limit 1
      ) where id = v_round_id;
      v_created := v_created + 1;
    end if;
    v_round_id := null;
  end loop;
  update public.fpl_data_import_jobs set status = 'completed', records_processed = v_processed,
    rounds_created = v_created, completed_at = now() where id = v_job_id;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), 'import', 'form_finder_rounds', null,
    jsonb_build_object('job_id', v_job_id, 'processed', v_processed, 'created', v_created, 'source_id', v_source_id));
  return jsonb_build_object('rounds_processed', v_processed, 'rounds_created', v_created, 'job_id', v_job_id);
exception when others then
  if v_job_id is not null then
    update public.fpl_data_import_jobs set status = 'failed', records_processed = v_processed,
      error_summary = left(sqlerrm, 1000), completed_at = now() where id = v_job_id;
  end if;
  raise;
end;
$$;

alter table public.fpl_fixtures enable row level security;
alter table public.fpl_player_club_history enable row level security;
alter table public.fpl_player_transfers enable row level security;
alter table public.fpl_player_price_history enable row level security;
alter table public.fpl_player_ownership_history enable row level security;
alter table public.fpl_managers enable row level security;
alter table public.fpl_manager_club_history enable row level security;
alter table public.fpl_player_records enable row level security;
alter table public.fpl_club_records enable row level security;
alter table public.fpl_data_source_registry enable row level security;
alter table public.fpl_data_import_errors enable row level security;
alter table public.fpl_question_tags enable row level security;
alter table public.fpl_question_generation_jobs enable row level security;
alter table public.fpl_question_quality_checks enable row level security;
alter table public.fpl_question_exposure_history enable row level security;
alter table public.fpl_question_performance enable row level security;
alter table public.fpl_form_finder_rounds enable row level security;
alter table public.fpl_form_finder_options enable row level security;
alter table public.fpl_form_finder_session_state enable row level security;
alter table public.fpl_form_finder_session_rounds enable row level security;

revoke all on public.fpl_fixtures, public.fpl_player_club_history, public.fpl_player_transfers,
  public.fpl_player_price_history, public.fpl_player_ownership_history, public.fpl_managers,
  public.fpl_manager_club_history, public.fpl_player_records, public.fpl_club_records,
  public.fpl_data_source_registry, public.fpl_data_import_errors, public.fpl_question_tags,
  public.fpl_question_generation_jobs, public.fpl_question_quality_checks,
  public.fpl_question_exposure_history, public.fpl_question_performance,
  public.fpl_form_finder_rounds, public.fpl_form_finder_options,
  public.fpl_form_finder_session_state, public.fpl_form_finder_session_rounds
from anon, authenticated;

create or replace function public.fpl_start_form_finder()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session_id uuid;
  v_available integer;
  v_inserted integer := 0;
  v_round record;
  v_order smallint := 0;
begin
  select count(*) into v_available from public.fpl_form_finder_rounds where status = 'approved';
  if v_available < 5 then raise exception 'Form Finder needs five approved historical rounds; only % are available', v_available; end if;
  insert into public.fpl_sessions (user_id, game_mode, status, total_score, total_rounds)
  values (auth.uid(), 'form-finder', 'started', 0, 5) returning id into v_session_id;
  insert into public.fpl_form_finder_session_state (session_id) values (v_session_id);
  for v_round in
    select id from public.fpl_form_finder_rounds where status = 'approved' order by random() limit 5
  loop
    v_order := v_order + 1;
    v_inserted := v_inserted + 1;
    insert into public.fpl_form_finder_session_rounds (session_id, round_id, display_order)
    values (v_session_id, v_round.id, v_order);
  end loop;
  if v_inserted <> 5 then raise exception 'Form Finder round selection changed while starting'; end if;
  return v_session_id;
end;
$$;

create or replace function public.fpl_get_current_form_finder_round(p_session_id uuid)
returns table (
  session_id uuid, question_index integer, round_id uuid, season text,
  start_gameweek integer, end_gameweek integer, source_title text, source_url text,
  remaining_ms integer, options jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_current smallint;
  v_item public.fpl_form_finder_session_rounds%rowtype;
begin
  select s.user_id, s.status, fs.current_round into v_user_id, v_status, v_current
  from public.fpl_sessions s join public.fpl_form_finder_session_state fs on fs.session_id = s.id
  where s.id = p_session_id for update of s, fs;
  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then raise exception 'Form Finder session not found'; end if;
  if v_status <> 'started' or v_current > 5 then raise exception 'Form Finder session is complete'; end if;
  select * into v_item from public.fpl_form_finder_session_rounds r
  where r.session_id = p_session_id and r.display_order = v_current for update;
  if not found or v_item.answered_at is not null then raise exception 'This Form Finder round is unavailable'; end if;
  if v_item.started_at is null then
    update public.fpl_form_finder_session_rounds r
    set started_at = clock_timestamp(), deadline_at = clock_timestamp() + interval '15 seconds'
    where r.session_id = p_session_id and r.display_order = v_current returning * into v_item;
  end if;
  return query
  select p_session_id, v_current::integer, r.id, s.season_name, gs.gameweek_number, ge.gameweek_number,
    src.source_title, src.source_url,
    greatest(0, floor(extract(epoch from (v_item.deadline_at - clock_timestamp())) * 1000)::integer),
    (select jsonb_agg(jsonb_build_object('id', o.id, 'playerName', p.full_name, 'clubName', coalesce(c.name, 'Club unavailable')) order by o.display_order)
      from public.fpl_form_finder_options o join public.fpl_players p on p.id = o.player_id
      left join public.fpl_clubs c on c.id = o.club_id where o.round_id = r.id)
  from public.fpl_form_finder_rounds r
  join public.fpl_seasons s on s.id = r.season_id
  join public.fpl_gameweeks gs on gs.id = r.start_gameweek_id
  join public.fpl_gameweeks ge on ge.id = r.end_gameweek_id
  join public.fpl_data_sources src on src.id = r.source_id
  where r.id = v_item.round_id;
end;
$$;

create or replace function public.fpl_submit_form_finder_answer(p_session_id uuid, p_option_id uuid)
returns table (
  is_correct boolean, timed_out boolean, score_awarded integer, total_score integer,
  streak integer, finished boolean, correct_player_names text[], advantage integer, actual_points jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_current smallint;
  v_streak integer;
  v_item public.fpl_form_finder_session_rounds%rowtype;
  v_selected public.fpl_form_finder_options%rowtype;
  v_highest integer;
  v_second integer;
  v_top_count integer;
  v_response_ms integer;
  v_score integer := 0;
  v_correct boolean := false;
  v_timeout boolean := false;
  v_finished boolean;
  v_total integer;
  v_correct_names text[];
  v_actual jsonb;
begin
  select s.user_id, s.status, fs.current_round, fs.current_streak
  into v_user_id, v_status, v_current, v_streak
  from public.fpl_sessions s join public.fpl_form_finder_session_state fs on fs.session_id = s.id
  where s.id = p_session_id for update of s, fs;
  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then raise exception 'Form Finder session not found'; end if;
  if v_status <> 'started' or v_current > 5 then raise exception 'Form Finder session is complete'; end if;
  select * into v_item from public.fpl_form_finder_session_rounds r
  where r.session_id = p_session_id and r.display_order = v_current for update;
  if not found or v_item.answered_at is not null or v_item.started_at is null then raise exception 'This round has already been answered or not started'; end if;
  if clock_timestamp() >= v_item.deadline_at then v_timeout := true; p_option_id := null; end if;
  select max(o.total_points) into v_highest from public.fpl_form_finder_options o where o.round_id = v_item.round_id;
  select count(*) into v_top_count from public.fpl_form_finder_options o where o.round_id = v_item.round_id and o.total_points = v_highest;
  select max(o.total_points) into v_second from public.fpl_form_finder_options o where o.round_id = v_item.round_id and o.total_points < v_highest;
  if p_option_id is not null then
    select * into v_selected from public.fpl_form_finder_options o where o.id = p_option_id and o.round_id = v_item.round_id;
    if not found then raise exception 'Selected player does not belong to this round'; end if;
    v_correct := v_selected.total_points = v_highest;
  end if;
  v_response_ms := greatest(0, floor(extract(epoch from (clock_timestamp() - v_item.started_at)) * 1000)::integer);
  if v_correct then v_score := 100 + greatest(0, 30 - floor(v_response_ms / 500.0)::integer) + least(20, v_streak * 5); end if;
  update public.fpl_form_finder_session_rounds set selected_option_id = p_option_id,
    is_correct = v_correct, points_awarded = v_score, answered_at = clock_timestamp()
  where session_id = p_session_id and display_order = v_current;
  insert into public.fpl_player_answers (session_id, question_id, submitted_answer, is_correct, points_awarded, response_time_ms)
  values (p_session_id, v_item.round_id::text, coalesce(p_option_id::text, 'timeout'), v_correct, v_score, v_response_ms);
  v_streak := case when v_correct then v_streak + 1 else 0 end;
  update public.fpl_form_finder_session_state set current_round = current_round + 1, current_streak = v_streak where session_id = p_session_id;
  v_finished := v_current = 5;
  update public.fpl_sessions s set total_score = s.total_score + v_score,
    correct_answers = s.correct_answers + case when v_correct then 1 else 0 end,
    incorrect_answers = s.incorrect_answers + case when v_correct then 0 else 1 end,
    status = case when v_finished then 'completed' else s.status end,
    completed_at = case when v_finished then clock_timestamp() else s.completed_at end
  where s.id = p_session_id returning s.total_score into v_total;
  if v_finished and v_user_id is not null then
    update public.fpl_profiles p set total_points = coalesce((select sum(s.total_score)::integer from public.fpl_sessions s where s.user_id = v_user_id and s.status = 'completed'), 0)
    where p.id = v_user_id;
  end if;
  select array_agg(p.full_name order by p.full_name) into v_correct_names
  from public.fpl_form_finder_options o join public.fpl_players p on p.id = o.player_id
  where o.round_id = v_item.round_id and o.total_points = v_highest;
  select jsonb_agg(jsonb_build_object(
    'optionId', o.id, 'playerName', p.full_name, 'totalPoints', o.total_points,
    'gameweeks', o.gameweek_breakdown, 'goals', o.goals, 'assists', o.assists
  ) order by o.display_order) into v_actual
  from public.fpl_form_finder_options o join public.fpl_players p on p.id = o.player_id where o.round_id = v_item.round_id;
  return query select v_correct, v_timeout, v_score, v_total, v_streak, v_finished, v_correct_names,
    case when v_top_count > 1 then 0 else greatest(0, v_highest - coalesce(v_second, v_highest)) end, v_actual;
end;
$$;

create or replace function public.fpl_admin_list_form_finder_rounds(p_limit integer default 100)
returns table (
  round_id uuid, season text, start_gameweek integer, end_gameweek integer, status text,
  source_title text, source_url text, created_at timestamptz, options jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  return query select r.id, s.season_name, a.gameweek_number, b.gameweek_number, r.status,
    src.source_title, src.source_url, r.created_at,
    (select jsonb_agg(jsonb_build_object('player_name', p.full_name, 'club', coalesce(c.name, 'Club unavailable'),
      'total_points', o.total_points, 'gameweek_breakdown', o.gameweek_breakdown) order by o.display_order)
     from public.fpl_form_finder_options o join public.fpl_players p on p.id = o.player_id
     left join public.fpl_clubs c on c.id = o.club_id where o.round_id = r.id)
  from public.fpl_form_finder_rounds r join public.fpl_seasons s on s.id = r.season_id
    join public.fpl_gameweeks a on a.id = r.start_gameweek_id join public.fpl_gameweeks b on b.id = r.end_gameweek_id
    join public.fpl_data_sources src on src.id = r.source_id
  order by r.created_at desc limit greatest(1, least(coalesce(p_limit, 100), 250));
end;
$$;

create or replace function public.fpl_admin_review_form_finder_round(
  p_round_id uuid,
  p_approved boolean,
  p_note text default null,
  p_source_verified boolean default false
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_round public.fpl_form_finder_rounds%rowtype; v_option_count integer;
begin
  if not public.fpl_is_admin() then raise exception 'Administrator access is required'; end if;
  select * into v_round from public.fpl_form_finder_rounds where id = p_round_id for update;
  if not found then raise exception 'Form Finder round not found'; end if;
  select count(*) into v_option_count from public.fpl_form_finder_options where round_id = p_round_id;
  if p_approved and v_option_count <> 4 then raise exception 'A Form Finder round must have four distinct players'; end if;
  if p_approved and not p_source_verified then raise exception 'Confirm that the source was checked before approving'; end if;
  if p_approved then
    update public.fpl_player_gameweek_stats st set verified_at = clock_timestamp()
    where st.source_id = v_round.source_id and st.season_id = v_round.season_id
      and st.player_id in (select o.player_id from public.fpl_form_finder_options o where o.round_id = p_round_id)
      and exists (
        select 1 from public.fpl_gameweeks g
        join public.fpl_gameweeks first_gw on first_gw.id = v_round.start_gameweek_id
        join public.fpl_gameweeks last_gw on last_gw.id = v_round.end_gameweek_id
        where g.id = st.gameweek_id and g.season_id = v_round.season_id
          and g.gameweek_number between first_gw.gameweek_number and last_gw.gameweek_number
      );
  end if;
  update public.fpl_form_finder_rounds set status = case when p_approved then 'approved' else 'rejected' end,
    reviewed_by = auth.uid(), reviewed_at = clock_timestamp(), review_note = nullif(btrim(p_note), '')
  where id = p_round_id;
  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (auth.uid(), case when p_approved then 'approve' else 'reject' end, 'form_finder_round', p_round_id,
    jsonb_build_object('note', p_note, 'previous_status', v_round.status, 'source_verified', p_source_verified));
end;
$$;

revoke all on function public.fpl_start_form_finder() from public, anon, authenticated;
revoke all on function public.fpl_get_current_form_finder_round(uuid) from public, anon, authenticated;
revoke all on function public.fpl_submit_form_finder_answer(uuid, uuid) from public, anon, authenticated;
revoke all on function public.fpl_admin_list_form_finder_rounds(integer) from public, anon, authenticated;
revoke all on function public.fpl_admin_review_form_finder_round(uuid, boolean, text, boolean) from public, anon, authenticated;
revoke all on function public.fpl_admin_import_form_finder_rounds(jsonb) from public, anon, authenticated;
revoke all on function public.fpl_admin_import_player_season_stats(jsonb) from public, anon, authenticated;
revoke all on function public.fpl_admin_review_season_stats_import(uuid, boolean, text) from public, anon, authenticated;
revoke all on function public.fpl_admin_list_season_stats_imports(integer) from public, anon, authenticated;
grant execute on function public.fpl_start_form_finder() to anon, authenticated;
grant execute on function public.fpl_get_current_form_finder_round(uuid) to anon, authenticated;
grant execute on function public.fpl_submit_form_finder_answer(uuid, uuid) to anon, authenticated;
grant execute on function public.fpl_admin_list_form_finder_rounds(integer) to authenticated;
grant execute on function public.fpl_admin_review_form_finder_round(uuid, boolean, text, boolean) to authenticated;
grant execute on function public.fpl_admin_import_form_finder_rounds(jsonb) to authenticated;
grant execute on function public.fpl_admin_import_player_season_stats(jsonb) to authenticated;
grant execute on function public.fpl_admin_review_season_stats_import(uuid, boolean, text) to authenticated;
grant execute on function public.fpl_admin_list_season_stats_imports(integer) to authenticated;

notify pgrst, 'reload schema';
