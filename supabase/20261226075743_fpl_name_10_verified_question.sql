-- Seed one source-checked Name 10 question so the mode is playable.
-- The accepted answers are the Premier League's all-time top ten goalscorers
-- shown by its official all-seasons goals leaderboard on 26 December 2026.

begin;

insert into public.fpl_questions (
  id, slug, title, question_text, game_mode, category, difficulty,
  question_type, explanation, time_limit, base_points, status, verified_at
)
values (
  'f1000000-0000-4000-8000-000000000010',
  'premier-league-all-time-top-ten-goalscorers-20261226',
  'Premier League all-time top ten goalscorers',
  'Name the ten players in the Premier League all-time top goalscorers list, as ranked on 26 December 2026.',
  'name-10',
  'Premier League Records',
  'hard',
  'name_list',
  'The Premier League all-seasons goals leaderboard lists these ten players at the top on 26 December 2026. The order is not required.',
  90,
  100,
  'approved',
  now()
)
on conflict (id) do update set
  slug = excluded.slug,
  title = excluded.title,
  question_text = excluded.question_text,
  game_mode = excluded.game_mode,
  category = excluded.category,
  difficulty = excluded.difficulty,
  question_type = excluded.question_type,
  explanation = excluded.explanation,
  time_limit = excluded.time_limit,
  base_points = excluded.base_points,
  status = excluded.status,
  verified_at = excluded.verified_at,
  updated_at = now();

insert into public.fpl_question_sources (
  question_id, source_title, source_url, source_type, evidence_notes,
  is_primary, verification_status, verified_at
)
values (
  'f1000000-0000-4000-8000-000000000010',
  'Premier League: All-time top goal scorers',
  'https://www.premierleague.com/en/stats/top/players/goals?season=all&statMetric=goals',
  'official_statistics',
  'Checked 26 December 2026. The official all-seasons leaderboard lists the ten accepted names below.',
  true,
  'verified',
  now()
)
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title,
  source_type = excluded.source_type,
  evidence_notes = excluded.evidence_notes,
  is_primary = excluded.is_primary,
  verification_status = 'verified',
  verified_at = now();

insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
values
  ('f1000000-0000-4000-8000-000000000010', 'Alan Shearer', public.fpl_normalize_question_answer('Alan Shearer')),
  ('f1000000-0000-4000-8000-000000000010', 'Harry Kane', public.fpl_normalize_question_answer('Harry Kane')),
  ('f1000000-0000-4000-8000-000000000010', 'Wayne Rooney', public.fpl_normalize_question_answer('Wayne Rooney')),
  ('f1000000-0000-4000-8000-000000000010', 'Mohamed Salah', public.fpl_normalize_question_answer('Mohamed Salah')),
  ('f1000000-0000-4000-8000-000000000010', 'Andrew Cole', public.fpl_normalize_question_answer('Andrew Cole')),
  ('f1000000-0000-4000-8000-000000000010', 'Sergio Agüero', public.fpl_normalize_question_answer('Sergio Agüero')),
  ('f1000000-0000-4000-8000-000000000010', 'Frank Lampard', public.fpl_normalize_question_answer('Frank Lampard')),
  ('f1000000-0000-4000-8000-000000000010', 'Thierry Henry', public.fpl_normalize_question_answer('Thierry Henry')),
  ('f1000000-0000-4000-8000-000000000010', 'Robbie Fowler', public.fpl_normalize_question_answer('Robbie Fowler')),
  ('f1000000-0000-4000-8000-000000000010', 'Jermain Defoe', public.fpl_normalize_question_answer('Jermain Defoe'))
on conflict (question_id, normalized_answer) do update set
  canonical_answer = excluded.canonical_answer,
  answer_alias = null;

insert into public.fpl_answers (question_id, canonical_answer, normalized_answer, answer_alias)
values (
  'f1000000-0000-4000-8000-000000000010',
  'Sergio Agüero',
  public.fpl_normalize_question_answer('Sergio Aguero'),
  'Sergio Aguero'
)
on conflict (question_id, normalized_answer) do update set
  canonical_answer = excluded.canonical_answer,
  answer_alias = excluded.answer_alias;

insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
values (
  null,
  'approved',
  'question',
  'f1000000-0000-4000-8000-000000000010',
  jsonb_build_object(
    'note', 'Source-checked bootstrap question; official Premier League all-seasons leaderboard reviewed 2026-12-26.',
    'source_verified', true,
    'migration', '20261226075743_fpl_name_10_verified_question'
  )
);

commit;
