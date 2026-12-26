create table if not exists public.fpl_question_sources (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fpl_questions(id) on delete cascade,
  source_title text not null,
  source_url text not null,
  verified_at timestamptz not null default now(),
  unique (question_id, source_url)
);

create table if not exists public.fpl_challenge_questions (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null references public.fpl_daily_challenges(id) on delete cascade,
  question_id uuid not null references public.fpl_questions(id),
  display_order integer not null,
  unique (challenge_id, question_id),
  unique (challenge_id, display_order)
);

create unique index if not exists fpl_options_question_order_uidx
  on public.fpl_options(question_id, display_order);
create unique index if not exists fpl_answers_question_normalized_uidx
  on public.fpl_answers(question_id, normalized_answer);

alter table public.fpl_question_sources enable row level security;
alter table public.fpl_challenge_questions enable row level security;

drop policy if exists "Published question sources are readable" on public.fpl_question_sources;
create policy "Published question sources are readable"
  on public.fpl_question_sources for select
  using (exists (select 1 from public.fpl_questions q where q.id = question_id and q.status = 'published'));

drop policy if exists "Published challenge questions are readable" on public.fpl_challenge_questions;
create policy "Published challenge questions are readable"
  on public.fpl_challenge_questions for select
  using (exists (select 1 from public.fpl_daily_challenges c where c.id = challenge_id and c.status = 'published'));

insert into public.fpl_questions
  (id, title, question_text, game_mode, category, difficulty, question_type, explanation, season, time_limit, base_points, status)
values
  ('f0000000-0000-4000-8000-000000000001', 'Goalkeeper clean sheet points', 'How many FPL points does a goalkeeper earn for a clean sheet?', 'trivia', 'FPL Rules', 'easy', 'multiple_choice', 'A goalkeeper earns four points for a clean sheet.', null, 30, 100, 'needs_research'),
  ('f0000000-0000-4000-8000-000000000002', 'Starting squad budget', 'What is the standard budget for building an FPL squad?', 'trivia', 'FPL Rules', 'easy', 'multiple_choice', 'The standard squad budget is £100.0 million.', null, 30, 100, 'needs_research'),
  ('f0000000-0000-4000-8000-000000000003', 'Club player limit', 'What is the maximum number of players you can select from one Premier League club?', 'trivia', 'FPL Rules', 'easy', 'multiple_choice', 'A squad can include no more than three players from one Premier League club.', null, 30, 100, 'needs_research'),
  ('f0000000-0000-4000-8000-000000000004', 'Single-season Premier League goals record', 'Who scored the most goals in a 38-match Premier League season, and how many?', 'trivia', 'Player Records', 'medium', 'multiple_choice', 'Erling Haaland scored 36 goals in 2022/23, a record for a 38-match Premier League season.', '2022/23', 30, 100, 'needs_research'),
  ('f0000000-0000-4000-8000-000000000005', 'Premier League all-time goals record', 'Who is the Premier League all-time leading goalscorer?', 'trivia', 'Premier League History', 'easy', 'multiple_choice', 'Alan Shearer scored 260 Premier League goals.', null, 30, 100, 'needs_research')
on conflict (id) do update set
  title = excluded.title,
  question_text = excluded.question_text,
  game_mode = excluded.game_mode,
  category = excluded.category,
  difficulty = excluded.difficulty,
  question_type = excluded.question_type,
  explanation = excluded.explanation,
  season = excluded.season,
  time_limit = excluded.time_limit,
  base_points = excluded.base_points,
  status = excluded.status,
  updated_at = now();

insert into public.fpl_options (question_id, option_text, display_order)
values
  ('f0000000-0000-4000-8000-000000000001', '2 points', 1),
  ('f0000000-0000-4000-8000-000000000001', '4 points', 2),
  ('f0000000-0000-4000-8000-000000000001', '5 points', 3),
  ('f0000000-0000-4000-8000-000000000001', '6 points', 4),
  ('f0000000-0000-4000-8000-000000000002', '£90.0m', 1),
  ('f0000000-0000-4000-8000-000000000002', '£95.0m', 2),
  ('f0000000-0000-4000-8000-000000000002', '£100.0m', 3),
  ('f0000000-0000-4000-8000-000000000002', '£105.0m', 4),
  ('f0000000-0000-4000-8000-000000000003', '2 players', 1),
  ('f0000000-0000-4000-8000-000000000003', '3 players', 2),
  ('f0000000-0000-4000-8000-000000000003', '4 players', 3),
  ('f0000000-0000-4000-8000-000000000003', '5 players', 4),
  ('f0000000-0000-4000-8000-000000000004', 'Mohamed Salah — 32', 1),
  ('f0000000-0000-4000-8000-000000000004', 'Erling Haaland — 36', 2),
  ('f0000000-0000-4000-8000-000000000004', 'Harry Kane — 30', 3),
  ('f0000000-0000-4000-8000-000000000004', 'Andy Cole — 34', 4),
  ('f0000000-0000-4000-8000-000000000005', 'Wayne Rooney', 1),
  ('f0000000-0000-4000-8000-000000000005', 'Alan Shearer', 2),
  ('f0000000-0000-4000-8000-000000000005', 'Harry Kane', 3),
  ('f0000000-0000-4000-8000-000000000005', 'Thierry Henry', 4)
on conflict (question_id, display_order) do update set option_text = excluded.option_text;

insert into public.fpl_answers (question_id, canonical_answer, normalized_answer, rarity_points)
values
  ('f0000000-0000-4000-8000-000000000001', '4 points', '4 points', 1),
  ('f0000000-0000-4000-8000-000000000002', '£100.0m', '100.0m', 1),
  ('f0000000-0000-4000-8000-000000000003', '3 players', '3 players', 1),
  ('f0000000-0000-4000-8000-000000000004', 'Erling Haaland — 36', 'erling haaland 36', 3),
  ('f0000000-0000-4000-8000-000000000005', 'Alan Shearer', 'alan shearer', 1)
on conflict (question_id, normalized_answer) do update
set canonical_answer = excluded.canonical_answer, rarity_points = excluded.rarity_points;

insert into public.fpl_question_sources (question_id, source_title, source_url)
values
  ('f0000000-0000-4000-8000-000000000001', 'Official Fantasy Premier League Rules', 'https://fantasy.premierleague.com/help/rules'),
  ('f0000000-0000-4000-8000-000000000002', 'Official Fantasy Premier League Rules', 'https://fantasy.premierleague.com/help/rules'),
  ('f0000000-0000-4000-8000-000000000003', 'Official Fantasy Premier League Rules', 'https://fantasy.premierleague.com/help/rules'),
  ('f0000000-0000-4000-8000-000000000004', 'Premier League player statistics', 'https://www.premierleague.com/en/stats/top/players/goals'),
  ('f0000000-0000-4000-8000-000000000005', 'Premier League player statistics', 'https://www.premierleague.com/en/stats/top/players/goals')
on conflict (question_id, source_url) do update set source_title = excluded.source_title;

insert into public.fpl_daily_challenges (challenge_date, title, description, game_mode, duration_seconds, status)
values (current_date, 'FPL Rules & Records', 'Five sourced questions on FPL rules and Premier League records.', 'trivia', 180, 'draft')
on conflict (challenge_date) do nothing;

insert into public.fpl_challenge_questions (challenge_id, question_id, display_order)
select challenge.id, question.id, question.ordering
from public.fpl_daily_challenges challenge
cross join (values
  ('f0000000-0000-4000-8000-000000000001'::uuid, 1),
  ('f0000000-0000-4000-8000-000000000002'::uuid, 2),
  ('f0000000-0000-4000-8000-000000000003'::uuid, 3),
  ('f0000000-0000-4000-8000-000000000004'::uuid, 4),
  ('f0000000-0000-4000-8000-000000000005'::uuid, 5)
) as question(id, ordering)
where challenge.challenge_date = current_date
on conflict (challenge_id, question_id) do update set display_order = excluded.display_order;
