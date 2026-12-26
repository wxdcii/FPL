create table if not exists public.fpl_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text unique not null,
  display_name text not null,
  avatar_url text,
  country_code text,
  total_points integer not null default 0,
  competitive_rating integer not null default 1000,
  is_public boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.fpl_questions (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  question_text text not null,
  game_mode text not null,
  category text not null,
  difficulty text not null,
  question_type text not null,
  explanation text,
  season text,
  gameweek integer,
  time_limit integer not null default 30,
  base_points integer not null default 100,
  status text not null default 'draft',
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.fpl_options (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  option_text text not null,
  display_order integer not null,
  unique (question_id, display_order)
);

create table if not exists public.fpl_answers (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  canonical_answer text not null,
  normalized_answer text not null,
  answer_alias text,
  rarity_points integer,
  unique (question_id, normalized_answer)
);

create table if not exists public.fpl_question_sources (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  source_title text not null,
  source_url text not null,
  verified_at timestamptz not null default now(),
  unique (question_id, source_url)
);

create table if not exists public.fpl_daily_challenges (
  id uuid primary key default gen_random_uuid(),
  challenge_date date unique not null,
  title text not null,
  description text,
  game_mode text not null,
  duration_seconds integer not null default 300,
  status text not null default 'draft',
  published_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.fpl_challenge_questions (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null references public.fpl_daily_challenges(id) on delete cascade,
  question_id uuid not null references public.fpl_questions(id),
  display_order integer not null,
  unique (challenge_id, question_id),
  unique (challenge_id, display_order)
);

create table if not exists public.fpl_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  challenge_id uuid references public.fpl_daily_challenges(id),
  game_mode text not null,
  status text not null default 'started',
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  total_score integer not null default 0,
  duration_seconds integer,
  is_official boolean not null default false
);

create table if not exists public.fpl_player_answers (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.fpl_sessions(id) on delete cascade,
  question_id text not null,
  submitted_answer text,
  is_correct boolean not null,
  points_awarded integer not null default 0,
  response_time_ms integer,
  created_at timestamptz not null default now()
);

alter table public.fpl_profiles enable row level security;
alter table public.fpl_questions enable row level security;
alter table public.fpl_options enable row level security;
alter table public.fpl_answers enable row level security;
alter table public.fpl_question_sources enable row level security;
alter table public.fpl_daily_challenges enable row level security;
alter table public.fpl_challenge_questions enable row level security;
alter table public.fpl_sessions enable row level security;
alter table public.fpl_player_answers enable row level security;

create policy "Public profiles are readable" on public.fpl_profiles for select using (is_public or auth.uid() = id);
create policy "Users can update own profile" on public.fpl_profiles for update using (auth.uid() = id);
create policy "Published questions are readable" on public.fpl_questions for select using (status = 'published');
create policy "Published challenge questions are readable" on public.fpl_options for select using (exists (select 1 from public.fpl_questions q where q.id = question_id and q.status = 'published'));
create policy "Published answers are readable" on public.fpl_answers for select using (exists (select 1 from public.fpl_questions q where q.id = question_id and q.status = 'published'));
create policy "Published question sources are readable" on public.fpl_question_sources for select using (exists (select 1 from public.fpl_questions q where q.id = question_id and q.status = 'published'));
create policy "Published challenges are readable" on public.fpl_daily_challenges for select using (status = 'published');
create policy "Published challenge questions are readable" on public.fpl_challenge_questions for select using (exists (select 1 from public.fpl_daily_challenges c where c.id = challenge_id and c.status = 'published'));
create policy "Users manage own sessions" on public.fpl_sessions for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "Users manage own answers" on public.fpl_player_answers for all using (exists (select 1 from public.fpl_sessions s where s.id = session_id and s.user_id = auth.uid()));
