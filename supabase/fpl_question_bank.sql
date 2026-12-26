-- Verified question bank and historical-data foundation.
-- Existing published seed questions are moved back to research until their
-- evidence has been reviewed against the source material.
-- Imported Captain's Call rounds stay unavailable until an admin approves them.

alter table public.fpl_profiles
  add column if not exists is_admin boolean not null default false;

alter table public.fpl_questions
  add column if not exists slug text,
  add column if not exists category_id uuid,
  add column if not exists subcategory text,
  add column if not exists language text not null default 'en',
  add column if not exists version integer not null default 1,
  add column if not exists verified_at timestamptz,
  add column if not exists reviewed_by uuid references auth.users(id),
  add column if not exists approved_by uuid references auth.users(id),
  add column if not exists archived_at timestamptz;

update public.fpl_questions
set status = 'needs_research'
where status = 'published';

update public.fpl_questions
set slug = id::text
where slug is null or btrim(slug) = '';

update public.fpl_questions
set difficulty = case lower(difficulty)
  when 'beginner' then 'easy'
  when 'easy' then 'easy'
  when 'intermediate' then 'medium'
  when 'medium' then 'medium'
  when 'advanced' then 'hard'
  when 'hard' then 'hard'
  when 'expert' then 'expert'
  else 'medium'
end;

alter table public.fpl_questions
  alter column status set default 'draft',
  alter column difficulty set default 'medium';

alter table public.fpl_questions
  drop constraint if exists fpl_questions_status_check,
  drop constraint if exists fpl_questions_difficulty_check;

alter table public.fpl_questions
  add constraint fpl_questions_status_check
    check (status in ('draft', 'needs_research', 'pending_review', 'approved', 'rejected', 'outdated', 'archived')),
  add constraint fpl_questions_difficulty_check
    check (difficulty in ('easy', 'medium', 'hard', 'expert'));

create unique index if not exists fpl_questions_slug_unique
  on public.fpl_questions (slug);

create table if not exists public.fpl_question_categories (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid references public.fpl_question_categories(id) on delete set null,
  name text not null,
  slug text not null unique,
  description text,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table public.fpl_questions
  drop constraint if exists fpl_questions_category_id_fkey,
  add constraint fpl_questions_category_id_fkey
    foreign key (category_id) references public.fpl_question_categories(id) on delete set null;

alter table public.fpl_question_sources
  add column if not exists source_type text not null default 'other',
  add column if not exists source_date date,
  add column if not exists evidence_notes text,
  add column if not exists is_primary boolean not null default false,
  add column if not exists verification_status text not null default 'unverified',
  add column if not exists verified_by uuid references auth.users(id),
  add column if not exists verified_at timestamptz;

alter table public.fpl_question_sources
  drop constraint if exists fpl_question_sources_verification_status_check,
  add constraint fpl_question_sources_verification_status_check
    check (verification_status in ('unverified', 'verified', 'rejected'));

alter table public.fpl_sessions
  add column if not exists correct_answers integer not null default 0,
  add column if not exists incorrect_answers integer not null default 0,
  add column if not exists total_rounds integer not null default 0,
  add column if not exists metadata jsonb not null default '{}'::jsonb;

create table if not exists public.fpl_question_versions (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  version integer not null,
  snapshot jsonb not null,
  changed_by uuid references auth.users(id),
  change_note text,
  created_at timestamptz not null default now(),
  unique (question_id, version)
);

create table if not exists public.fpl_question_reports (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  reporter_id uuid references auth.users(id) on delete set null,
  reason text not null check (reason in ('incorrect', 'outdated', 'ambiguous', 'source', 'other')),
  details text,
  status text not null default 'open' check (status in ('open', 'reviewing', 'resolved', 'dismissed')),
  resolved_by uuid references auth.users(id),
  resolved_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_data_sources (
  id uuid primary key default gen_random_uuid(),
  source_title text not null,
  source_url text not null,
  source_type text not null default 'historical_fpl_data',
  imported_by uuid references auth.users(id),
  imported_at timestamptz not null default now(),
  notes text
);

create table if not exists public.fpl_data_import_jobs (
  id uuid primary key default gen_random_uuid(),
  import_type text not null,
  status text not null default 'processing'
    check (status in ('processing', 'completed', 'failed')),
  source_id uuid references public.fpl_data_sources(id),
  records_processed integer not null default 0,
  rounds_created integer not null default 0,
  error_summary text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);

create table if not exists public.fpl_admin_audit_logs (
  id uuid primary key default gen_random_uuid(),
  admin_id uuid references auth.users(id),
  action text not null,
  entity_type text not null,
  entity_id uuid,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_seasons (
  id uuid primary key default gen_random_uuid(),
  season_name text not null unique,
  start_year integer not null,
  end_year integer not null,
  created_at timestamptz not null default now(),
  check (end_year = start_year + 1)
);

create table if not exists public.fpl_gameweeks (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references public.fpl_seasons(id) on delete cascade,
  gameweek_number integer not null check (gameweek_number between 1 and 38),
  deadline_at timestamptz,
  finished boolean not null default false,
  created_at timestamptz not null default now(),
  unique (season_id, gameweek_number)
);

create table if not exists public.fpl_clubs (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  short_name text,
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_players (
  id uuid primary key default gen_random_uuid(),
  external_player_id text not null unique,
  full_name text not null,
  current_club_id uuid references public.fpl_clubs(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.fpl_player_aliases (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  alias text not null,
  created_at timestamptz not null default now(),
  unique (player_id, alias)
);

create table if not exists public.fpl_player_gameweek_stats (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  club_id uuid references public.fpl_clubs(id) on delete set null,
  season_id uuid not null references public.fpl_seasons(id) on delete cascade,
  gameweek_id uuid not null references public.fpl_gameweeks(id) on delete cascade,
  source_id uuid not null references public.fpl_data_sources(id),
  minutes integer not null check (minutes >= 0),
  total_points integer not null check (total_points >= 0),
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  unique (player_id, gameweek_id)
);

create table if not exists public.fpl_player_season_stats (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.fpl_players(id) on delete cascade,
  season_id uuid not null references public.fpl_seasons(id) on delete cascade,
  source_id uuid not null references public.fpl_data_sources(id),
  appearances integer not null default 0 check (appearances >= 0),
  minutes integer not null default 0 check (minutes >= 0),
  total_points integer not null default 0 check (total_points >= 0),
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  unique (player_id, season_id)
);

create table if not exists public.fpl_captain_call_rounds (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references public.fpl_seasons(id),
  gameweek_id uuid not null references public.fpl_gameweeks(id),
  source_id uuid not null references public.fpl_data_sources(id),
  highest_points integer not null default 0 check (highest_points >= 0),
  correct_player_id uuid references public.fpl_players(id),
  status text not null default 'pending_review'
    check (status in ('pending_review', 'approved', 'rejected', 'archived')),
  fingerprint text not null unique,
  review_note text,
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_captain_call_options (
  id uuid primary key default gen_random_uuid(),
  round_id uuid not null references public.fpl_captain_call_rounds(id) on delete cascade,
  player_id uuid not null references public.fpl_players(id),
  stat_id uuid not null references public.fpl_player_gameweek_stats(id),
  display_order smallint not null check (display_order between 1 and 4),
  points integer not null check (points >= 0),
  unique (round_id, player_id),
  unique (round_id, display_order)
);

create table if not exists public.fpl_captain_call_sessions (
  session_id uuid primary key references public.fpl_sessions(id) on delete cascade,
  current_round smallint not null default 1 check (current_round between 1 and 6),
  current_streak integer not null default 0 check (current_streak >= 0),
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_captain_call_session_rounds (
  session_id uuid not null references public.fpl_captain_call_sessions(session_id) on delete cascade,
  round_id uuid not null references public.fpl_captain_call_rounds(id),
  display_order smallint not null check (display_order between 1 and 5),
  started_at timestamptz,
  deadline_at timestamptz,
  selected_option_id uuid references public.fpl_captain_call_options(id),
  is_correct boolean,
  points_awarded integer not null default 0,
  answered_at timestamptz,
  primary key (session_id, display_order),
  unique (session_id, round_id)
);

create index if not exists fpl_questions_status_category_idx
  on public.fpl_questions (status, category_id, difficulty);
create index if not exists fpl_question_reports_status_idx
  on public.fpl_question_reports (status, created_at desc);
create index if not exists fpl_player_gameweek_stats_gameweek_idx
  on public.fpl_player_gameweek_stats (gameweek_id, total_points desc);
create index if not exists fpl_captain_call_rounds_approved_idx
  on public.fpl_captain_call_rounds (status, season_id, gameweek_id);

alter table public.fpl_question_categories enable row level security;
alter table public.fpl_question_versions enable row level security;
alter table public.fpl_question_reports enable row level security;
alter table public.fpl_data_sources enable row level security;
alter table public.fpl_data_import_jobs enable row level security;
alter table public.fpl_admin_audit_logs enable row level security;
alter table public.fpl_seasons enable row level security;
alter table public.fpl_gameweeks enable row level security;
alter table public.fpl_clubs enable row level security;
alter table public.fpl_players enable row level security;
alter table public.fpl_player_aliases enable row level security;
alter table public.fpl_player_gameweek_stats enable row level security;
alter table public.fpl_player_season_stats enable row level security;
alter table public.fpl_captain_call_rounds enable row level security;
alter table public.fpl_captain_call_options enable row level security;
alter table public.fpl_captain_call_sessions enable row level security;
alter table public.fpl_captain_call_session_rounds enable row level security;

revoke all on public.fpl_question_categories,
  public.fpl_question_versions,
  public.fpl_question_reports,
  public.fpl_data_sources,
  public.fpl_data_import_jobs,
  public.fpl_admin_audit_logs,
  public.fpl_seasons,
  public.fpl_gameweeks,
  public.fpl_clubs,
  public.fpl_players,
  public.fpl_player_aliases,
  public.fpl_player_gameweek_stats,
  public.fpl_player_season_stats,
  public.fpl_captain_call_rounds,
  public.fpl_captain_call_options,
  public.fpl_captain_call_sessions,
  public.fpl_captain_call_session_rounds
from anon, authenticated;

drop policy if exists "Published questions are readable" on public.fpl_questions;
create policy "Approved questions are readable"
  on public.fpl_questions for select
  using (status = 'approved');

drop policy if exists "Published challenge questions are readable" on public.fpl_options;
create policy "Approved question options are readable"
  on public.fpl_options for select
  using (
    exists (
      select 1 from public.fpl_questions q
      where q.id = fpl_options.question_id and q.status = 'approved'
    )
  );

drop policy if exists "Published answers are readable" on public.fpl_answers;
drop policy if exists "Published question sources are readable" on public.fpl_question_sources;
create policy "Approved question sources are readable"
  on public.fpl_question_sources for select
  using (
    exists (
      select 1 from public.fpl_questions q
      where q.id = fpl_question_sources.question_id and q.status = 'approved'
    )
  );

create or replace function public.fpl_is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.fpl_profiles p
    where p.id = auth.uid() and p.is_admin
  );
$$;

create or replace function public.fpl_admin_import_captain_call_rounds(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source_id uuid;
  v_job_id uuid;
  v_round_data jsonb;
  v_option_data jsonb;
  v_season_id uuid;
  v_gameweek_id uuid;
  v_round_id uuid;
  v_player_id uuid;
  v_club_id uuid;
  v_stat_id uuid;
  v_season_name text;
  v_source_title text;
  v_source_url text;
  v_external_player_id text;
  v_player_name text;
  v_club_name text;
  v_fingerprint text;
  v_seen_ids text[];
  v_round_number integer;
  v_start_year integer;
  v_points integer;
  v_minutes integer;
  v_highest_points integer;
  v_highest_count integer;
  v_option_order integer;
  v_processed integer := 0;
  v_rounds_created integer := 0;
begin
  if not public.fpl_is_admin() then
    raise exception 'Administrator access is required';
  end if;

  if jsonb_typeof(p_payload) is distinct from 'object'
     or jsonb_typeof(p_payload -> 'rounds') is distinct from 'array'
     or jsonb_array_length(p_payload -> 'rounds') < 1
     or jsonb_array_length(p_payload -> 'rounds') > 50 then
    raise exception 'Import must contain between 1 and 50 Captain''s Call rounds';
  end if;

  v_source_title := nullif(btrim(p_payload ->> 'source_title'), '');
  v_source_url := nullif(btrim(p_payload ->> 'source_url'), '');
  if v_source_title is null or v_source_url is null or v_source_url !~ '^https://[^[:space:]]+$' then
    raise exception 'A source title and HTTPS source URL are required';
  end if;

  insert into public.fpl_data_sources (source_title, source_url, source_type, imported_by)
  values (v_source_title, v_source_url, 'captain_call_import', auth.uid())
  returning id into v_source_id;

  insert into public.fpl_data_import_jobs (import_type, source_id, created_by)
  values ('captain_call_rounds', v_source_id, auth.uid())
  returning id into v_job_id;

  for v_round_data in
    select value from jsonb_array_elements(p_payload -> 'rounds')
  loop
    v_season_name := nullif(btrim(v_round_data ->> 'season'), '');
    if v_season_name is null or v_season_name !~ '^[0-9]{4}/[0-9]{2}$' then
      raise exception 'Season must use YYYY/YY format';
    end if;

    v_start_year := substring(v_season_name from 1 for 4)::integer;
    if substring(v_season_name from 6 for 2)::integer <> (v_start_year + 1) % 100 then
      raise exception 'Season start and end years do not match';
    end if;
    v_round_number := (v_round_data ->> 'gameweek')::integer;
    if v_round_number < 1 or v_round_number > 38 then
      raise exception 'Gameweek must be between 1 and 38';
    end if;
    if jsonb_typeof(v_round_data -> 'options') is distinct from 'array'
       or jsonb_array_length(v_round_data -> 'options') <> 4 then
      raise exception 'Each round must contain exactly four options';
    end if;

    select md5(
      v_season_name || ':' || v_round_number::text || ':' ||
      string_agg(btrim(value ->> 'player_id'), ',' order by btrim(value ->> 'player_id'))
    )
    into v_fingerprint
    from jsonb_array_elements(v_round_data -> 'options');

    insert into public.fpl_seasons (season_name, start_year, end_year)
    values (v_season_name, v_start_year, v_start_year + 1)
    on conflict (season_name) do update set season_name = excluded.season_name
    returning id into v_season_id;

    insert into public.fpl_gameweeks (season_id, gameweek_number, finished)
    values (v_season_id, v_round_number, true)
    on conflict (season_id, gameweek_number) do update set finished = true
    returning id into v_gameweek_id;

    v_seen_ids := array[]::text[];
    v_fingerprint := v_season_name || ':' || v_round_number::text || ':';
    for v_option_data in
      select value from jsonb_array_elements(v_round_data -> 'options')
    loop
      v_external_player_id := nullif(btrim(v_option_data ->> 'player_id'), '');
      v_player_name := nullif(btrim(v_option_data ->> 'player_name'), '');
      v_club_name := nullif(btrim(v_option_data ->> 'club'), '');
      v_points := (v_option_data ->> 'total_points')::integer;
      v_minutes := (v_option_data ->> 'minutes')::integer;

      if v_external_player_id is null or v_player_name is null
         or v_external_player_id !~ '^[0-9]+$'
         or v_club_name is null or v_points is null or v_points < 0
         or v_minutes is null or v_minutes <= 0 then
        raise exception 'Every option needs a player id, name, club, non-negative points, and minutes above zero';
      end if;
      if v_external_player_id = any(v_seen_ids) then
        raise exception 'A round cannot contain the same player more than once';
      end if;
      v_seen_ids := array_append(v_seen_ids, v_external_player_id);
      v_processed := v_processed + 1;

      insert into public.fpl_clubs (name, short_name)
      values (v_club_name, nullif(btrim(v_option_data ->> 'club_short'), ''))
      on conflict (name) do update
        set short_name = coalesce(excluded.short_name, public.fpl_clubs.short_name)
      returning id into v_club_id;

      insert into public.fpl_players (external_player_id, full_name, current_club_id)
      values (v_external_player_id, v_player_name, v_club_id)
      on conflict (external_player_id) do update
        set full_name = excluded.full_name,
            current_club_id = excluded.current_club_id,
            updated_at = now()
      returning id into v_player_id;

      insert into public.fpl_player_gameweek_stats
        (player_id, club_id, season_id, gameweek_id, source_id, minutes, total_points)
      values (v_player_id, v_club_id, v_season_id, v_gameweek_id, v_source_id, v_minutes, v_points)
      on conflict (player_id, gameweek_id) do update
        set club_id = excluded.club_id,
            source_id = excluded.source_id,
            minutes = excluded.minutes,
            total_points = excluded.total_points
      returning id into v_stat_id;

      if v_option_order is null then
        v_option_order := 1;
      else
        v_option_order := v_option_order + 1;
      end if;

      if v_option_order = 1 then
        insert into public.fpl_captain_call_rounds
          (season_id, gameweek_id, source_id, fingerprint)
        values (v_season_id, v_gameweek_id, v_source_id, v_fingerprint)
        returning id into v_round_id;
        v_highest_points := v_points;
        v_highest_count := 1;
      else
        if v_points > v_highest_points then
          v_highest_points := v_points;
          v_highest_count := 1;
        elsif v_points = v_highest_points then
          v_highest_count := v_highest_count + 1;
        end if;
      end if;

      insert into public.fpl_captain_call_options
        (round_id, player_id, stat_id, display_order, points)
      values (v_round_id, v_player_id, v_stat_id, v_option_order, v_points);
    end loop;

    if v_option_order <> 4 then
      raise exception 'Each round must contain exactly four options';
    end if;

    update public.fpl_captain_call_rounds r
    set highest_points = v_highest_points,
        correct_player_id = case when v_highest_count = 1 then (
          select o.player_id from public.fpl_captain_call_options o
          where o.round_id = v_round_id and o.points = v_highest_points
          limit 1
        ) else null end
    where r.id = v_round_id;

    v_rounds_created := v_rounds_created + 1;
    v_option_order := null;
  end loop;

  update public.fpl_data_import_jobs
  set status = 'completed',
      records_processed = v_processed,
      rounds_created = v_rounds_created,
      completed_at = now()
  where id = v_job_id;

  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'imported',
    'captain_call_rounds',
    v_job_id,
    jsonb_build_object('rounds_created', v_rounds_created, 'records_processed', v_processed, 'source_url', v_source_url)
  );

  return jsonb_build_object('job_id', v_job_id, 'rounds_created', v_rounds_created, 'records_processed', v_processed);
end;
$$;

create or replace function public.fpl_admin_list_captain_call_rounds(p_limit integer default 100)
returns table (
  round_id uuid,
  season text,
  gameweek integer,
  status text,
  source_title text,
  source_url text,
  highest_points integer,
  options jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.fpl_is_admin() then
    raise exception 'Administrator access is required';
  end if;

  return query
  select r.id,
         s.season_name,
         g.gameweek_number,
         r.status,
         src.source_title,
         src.source_url,
         r.highest_points,
         (
           select jsonb_agg(
             jsonb_build_object(
               'player_name', p.full_name,
               'club', c.name,
               'minutes', st.minutes,
               'points', o.points
             ) order by o.display_order
           )
           from public.fpl_captain_call_options o
           join public.fpl_players p on p.id = o.player_id
           join public.fpl_player_gameweek_stats st on st.id = o.stat_id
           left join public.fpl_clubs c on c.id = st.club_id
           where o.round_id = r.id
         ),
         r.created_at
  from public.fpl_captain_call_rounds r
  join public.fpl_seasons s on s.id = r.season_id
  join public.fpl_gameweeks g on g.id = r.gameweek_id
  join public.fpl_data_sources src on src.id = r.source_id
  order by r.created_at desc
  limit least(greatest(coalesce(p_limit, 100), 1), 200);
end;
$$;

create or replace function public.fpl_admin_review_captain_call_round(
  p_round_id uuid,
  p_approved boolean,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_option_count integer;
  v_source_url text;
begin
  if not public.fpl_is_admin() then
    raise exception 'Administrator access is required';
  end if;

  select count(*), max(src.source_url)
  into v_option_count, v_source_url
  from public.fpl_captain_call_options o
  join public.fpl_captain_call_rounds r on r.id = o.round_id
  join public.fpl_data_sources src on src.id = r.source_id
  join public.fpl_player_gameweek_stats st on st.id = o.stat_id
  where o.round_id = p_round_id
    and st.minutes > 0;

  if v_option_count <> 4 then
    raise exception 'The round must have four valid player-stat options before review';
  end if;
  if p_approved and (v_source_url is null or v_source_url !~ '^https://[^[:space:]]+$') then
    raise exception 'An HTTPS source is required before approval';
  end if;

  update public.fpl_captain_call_rounds
  set status = case when p_approved then 'approved' else 'rejected' end,
      review_note = nullif(btrim(p_note), ''),
      reviewed_by = auth.uid(),
      reviewed_at = now()
  where id = p_round_id;

  if not found then
    raise exception 'Captain''s Call round not found';
  end if;

  insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    case when p_approved then 'approved' else 'rejected' end,
    'captain_call_round',
    p_round_id,
    jsonb_build_object('note', nullif(btrim(p_note), ''))
  );
end;
$$;

create or replace function public.fpl_start_captain_call()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session_id uuid;
  v_round record;
  v_order smallint := 0;
  v_available integer;
begin
  select count(*) into v_available
  from public.fpl_captain_call_rounds
  where status = 'approved';

  if v_available < 5 then
    raise exception 'Captain''s Call needs at least five approved, sourced rounds before it can start';
  end if;

  insert into public.fpl_sessions (user_id, game_mode, status, total_score, total_rounds)
  values (auth.uid(), 'captains-call', 'started', 0, 5)
  returning id into v_session_id;

  insert into public.fpl_captain_call_sessions (session_id)
  values (v_session_id);

  for v_round in
    select id
    from public.fpl_captain_call_rounds
    where status = 'approved'
    order by random()
    limit 5
  loop
    v_order := v_order + 1;
    insert into public.fpl_captain_call_session_rounds (session_id, round_id, display_order)
    values (v_session_id, v_round.id, v_order);
  end loop;

  return v_session_id;
end;
$$;

create or replace function public.fpl_get_current_captain_call_round(p_session_id uuid)
returns table (
  session_id uuid,
  question_index integer,
  round_id uuid,
  season text,
  gameweek integer,
  source_title text,
  source_url text,
  deadline_at timestamptz,
  remaining_ms integer,
  options jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_current_round smallint;
  v_session_round public.fpl_captain_call_session_rounds%rowtype;
begin
  select s.user_id, s.status, cs.current_round
  into v_user_id, v_status, v_current_round
  from public.fpl_sessions s
  join public.fpl_captain_call_sessions cs on cs.session_id = s.id
  where s.id = p_session_id
  for update of s, cs;

  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then
    raise exception 'Captain''s Call session not found';
  end if;
  if v_status <> 'started' or v_current_round > 5 then
    raise exception 'Captain''s Call session is already complete';
  end if;

  select * into v_session_round
  from public.fpl_captain_call_session_rounds sr
  where sr.session_id = p_session_id and sr.display_order = v_current_round
  for update;

  if v_session_round.started_at is null then
    update public.fpl_captain_call_session_rounds sr
    set started_at = clock_timestamp(),
        deadline_at = clock_timestamp() + interval '15 seconds'
    where sr.session_id = p_session_id and sr.display_order = v_current_round
    returning * into v_session_round;
  end if;

  return query
  select p_session_id,
         v_current_round::integer,
         r.id,
         s.season_name,
         g.gameweek_number,
         src.source_title,
         src.source_url,
         v_session_round.deadline_at,
         greatest(0, floor(extract(epoch from (v_session_round.deadline_at - clock_timestamp())) * 1000)::integer),
         (
           select jsonb_agg(
             jsonb_build_object(
               'id', o.id,
               'playerName', p.full_name,
               'clubName', c.name
             ) order by o.display_order
           )
           from public.fpl_captain_call_options o
           join public.fpl_players p on p.id = o.player_id
           join public.fpl_player_gameweek_stats st on st.id = o.stat_id
           left join public.fpl_clubs c on c.id = st.club_id
           where o.round_id = r.id
         )
  from public.fpl_captain_call_rounds r
  join public.fpl_seasons s on s.id = r.season_id
  join public.fpl_gameweeks g on g.id = r.gameweek_id
  join public.fpl_data_sources src on src.id = r.source_id
  where r.id = v_session_round.round_id;
end;
$$;

create or replace function public.fpl_submit_captain_call_answer(
  p_session_id uuid,
  p_option_id uuid
)
returns table (
  is_correct boolean,
  timed_out boolean,
  score_awarded integer,
  total_score integer,
  streak integer,
  finished boolean,
  correct_player_names text[],
  actual_points jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_session_status text;
  v_current_round smallint;
  v_streak integer;
  v_session_round public.fpl_captain_call_session_rounds%rowtype;
  v_selected public.fpl_captain_call_options%rowtype;
  v_highest_points integer;
  v_response_ms integer;
  v_score_awarded integer := 0;
  v_is_correct boolean := false;
  v_timed_out boolean := false;
  v_total_score integer;
  v_finished boolean;
  v_correct_names text[];
  v_actual_points jsonb;
begin
  select s.user_id, s.status, cs.current_round, cs.current_streak
  into v_user_id, v_session_status, v_current_round, v_streak
  from public.fpl_sessions s
  join public.fpl_captain_call_sessions cs on cs.session_id = s.id
  where s.id = p_session_id
  for update of s, cs;

  if not found or (v_user_id is not null and v_user_id <> auth.uid()) then
    raise exception 'Captain''s Call session not found';
  end if;
  if v_session_status <> 'started' or v_current_round > 5 then
    raise exception 'Captain''s Call session is already complete';
  end if;

  select * into v_session_round
  from public.fpl_captain_call_session_rounds sr
  where sr.session_id = p_session_id and sr.display_order = v_current_round
  for update;

  if v_session_round.answered_at is not null then
    raise exception 'This round has already been answered';
  end if;
  if v_session_round.started_at is null or v_session_round.deadline_at is null then
    raise exception 'Start the current round before answering';
  end if;

  if clock_timestamp() >= v_session_round.deadline_at then
    v_timed_out := true;
    p_option_id := null;
  end if;

  select max(o.points) into v_highest_points
  from public.fpl_captain_call_options o
  where o.round_id = v_session_round.round_id;

  if p_option_id is not null then
    select * into v_selected
    from public.fpl_captain_call_options o
    where o.id = p_option_id and o.round_id = v_session_round.round_id;
    if not found then
      raise exception 'Selected option does not belong to this round';
    end if;
    v_is_correct := v_selected.points = v_highest_points;
  end if;

  v_response_ms := greatest(
    0,
    floor(extract(epoch from (clock_timestamp() - v_session_round.started_at)) * 1000)::integer
  );
  if v_is_correct then
    v_score_awarded := 100
      + greatest(0, 30 - floor(v_response_ms / 500.0)::integer)
      + least(20, v_streak * 5);
  end if;

  update public.fpl_captain_call_session_rounds
  set selected_option_id = p_option_id,
      is_correct = v_is_correct,
      points_awarded = v_score_awarded,
      answered_at = clock_timestamp()
  where session_id = p_session_id and display_order = v_current_round;

  insert into public.fpl_player_answers
    (session_id, question_id, submitted_answer, is_correct, points_awarded, response_time_ms)
  values (
    p_session_id,
    v_session_round.round_id::text,
    coalesce(p_option_id::text, 'timeout'),
    v_is_correct,
    v_score_awarded,
    v_response_ms
  );

  v_streak := case when v_is_correct then v_streak + 1 else 0 end;
  update public.fpl_captain_call_sessions
  set current_round = current_round + 1,
      current_streak = v_streak
  where session_id = p_session_id;

  update public.fpl_sessions s
  set total_score = s.total_score + v_score_awarded,
      correct_answers = s.correct_answers + case when v_is_correct then 1 else 0 end,
      incorrect_answers = s.incorrect_answers + case when v_is_correct then 0 else 1 end,
      status = case when v_current_round = 5 then 'completed' else s.status end,
      completed_at = case when v_current_round = 5 then clock_timestamp() else s.completed_at end
  where s.id = p_session_id
  returning s.total_score into v_total_score;

  v_finished := v_current_round = 5;
  if v_finished and v_user_id is not null then
    update public.fpl_profiles p
    set total_points = coalesce((
      select sum(s.total_score)
      from public.fpl_sessions s
      where s.user_id = v_user_id and s.status = 'completed'
    ), 0)
    where p.id = v_user_id;
  end if;

  select array_agg(p.full_name order by p.full_name)
  into v_correct_names
  from public.fpl_captain_call_options o
  join public.fpl_players p on p.id = o.player_id
  where o.round_id = v_session_round.round_id and o.points = v_highest_points;

  select jsonb_agg(
    jsonb_build_object(
      'optionId', o.id,
      'playerName', p.full_name,
      'points', o.points
    ) order by o.display_order
  )
  into v_actual_points
  from public.fpl_captain_call_options o
  join public.fpl_players p on p.id = o.player_id
  where o.round_id = v_session_round.round_id;

  return query
  select v_is_correct,
         v_timed_out,
         v_score_awarded,
         v_total_score,
         v_streak,
         v_finished,
         v_correct_names,
         v_actual_points;
end;
$$;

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
    'odd-one-out', 'head-to-head'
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

revoke all on function public.fpl_is_admin() from public, anon;
revoke all on function public.fpl_admin_import_captain_call_rounds(jsonb) from public, anon, authenticated;
revoke all on function public.fpl_admin_list_captain_call_rounds(integer) from public, anon, authenticated;
revoke all on function public.fpl_admin_review_captain_call_round(uuid, boolean, text) from public, anon, authenticated;
revoke all on function public.fpl_start_captain_call() from public, anon, authenticated;
revoke all on function public.fpl_get_current_captain_call_round(uuid) from public, anon, authenticated;
revoke all on function public.fpl_submit_captain_call_answer(uuid, uuid) from public, anon, authenticated;
revoke all on function public.fpl_submit_score(text, integer) from public, anon, authenticated;

grant execute on function public.fpl_is_admin() to authenticated;
grant execute on function public.fpl_admin_import_captain_call_rounds(jsonb) to authenticated;
grant execute on function public.fpl_admin_list_captain_call_rounds(integer) to authenticated;
grant execute on function public.fpl_admin_review_captain_call_round(uuid, boolean, text) to authenticated;
grant execute on function public.fpl_start_captain_call() to anon, authenticated;
grant execute on function public.fpl_get_current_captain_call_round(uuid) to anon, authenticated;
grant execute on function public.fpl_submit_captain_call_answer(uuid, uuid) to anon, authenticated;
grant execute on function public.fpl_submit_score(text, integer) to authenticated;

notify pgrst, 'reload schema';
