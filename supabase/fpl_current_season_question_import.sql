-- Full, repeatable current-season import from the official FPL API.
-- Run this as one script with the temporary http extension enabled in extensions.
begin;

create temporary table fpl_payload on commit drop as
select content::jsonb as body
from extensions.http_get('https://fantasy.premierleague.com/api/bootstrap-static/')
where status = 200 and content_type like 'application/json%';

do $$ begin
  if not exists (select 1 from fpl_payload) then
    raise exception 'The official FPL API did not return a JSON response';
  end if;
end $$;

create temporary table fpl_players_import on commit drop as
with api as (select body from fpl_payload), years as (
  select case when extract(month from current_date) >= 8 then extract(year from current_date)::int
    else extract(year from current_date)::int - 1 end as y
)
select (e.value ->> 'id')::int as player_id,
       concat_ws(' ', e.value ->> 'first_name', e.value ->> 'second_name') as player_name,
       coalesce(nullif(btrim(e.value ->> 'web_name'), ''), concat_ws(' ', e.value ->> 'first_name', e.value ->> 'second_name')) as display_name,
       (e.value ->> 'team')::int as team_id,
       t.value ->> 'name' as team_name,
       t.value ->> 'short_name' as team_short,
       et.value ->> 'singular_name' as position_name,
       greatest(0, coalesce((e.value ->> 'now_cost')::int, 0)) as now_cost,
       greatest(0, coalesce((e.value ->> 'total_points')::int, 0)) as total_points,
       greatest(0, coalesce((e.value ->> 'goals_scored')::int, 0)) as goals_scored,
       greatest(0, coalesce((e.value ->> 'assists')::int, 0)) as assists,
       greatest(0, coalesce((e.value ->> 'clean_sheets')::int, 0)) as clean_sheets,
       greatest(0, coalesce((e.value ->> 'minutes')::int, 0)) as minutes,
       greatest(0, coalesce((e.value ->> 'starts')::int, 0)) as starts,
       greatest(0, coalesce((e.value ->> 'bonus')::int, 0)) as bonus,
       greatest(0, coalesce((e.value ->> 'saves')::int, 0)) as saves,
       greatest(0, coalesce((e.value ->> 'bps')::int, 0)) as bps,
       years.y::text || '/' || right((years.y + 1)::text, 2) as season_name
from api
cross join lateral jsonb_array_elements(api.body -> 'elements') e(value)
left join lateral jsonb_array_elements(api.body -> 'teams') t(value)
  on (t.value ->> 'id')::int = (e.value ->> 'team')::int
left join lateral jsonb_array_elements(api.body -> 'element_types') et(value)
  on (et.value ->> 'id')::int = (e.value ->> 'element_type')::int
cross join years
where t.value ->> 'name' is not null and concat_ws(' ', e.value ->> 'first_name', e.value ->> 'second_name') <> '';

insert into public.fpl_data_sources (id, source_title, source_url, source_type, notes)
select md5('fpl-api:' || min(season_name))::uuid,
       'Fantasy Premier League current-season player statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api',
       'Current player, price, FPL score and Premier League statistic snapshot. Re-run to refresh.'
from fpl_players_import
on conflict (id) do update set imported_at = now(), notes = excluded.notes;

insert into public.fpl_clubs (name, short_name)
select distinct team_name, team_short from fpl_players_import
on conflict (name) do update set short_name = excluded.short_name;

insert into public.fpl_players (external_player_id, full_name, display_name, known_name, current_club_id, position, is_active)
select p.player_id::text, p.player_name, p.display_name, p.display_name, c.id, p.position_name, true
from fpl_players_import p join public.fpl_clubs c on c.name = p.team_name
on conflict (external_player_id) do update set
  full_name = excluded.full_name, display_name = excluded.display_name,
  known_name = excluded.known_name, current_club_id = excluded.current_club_id,
  position = excluded.position, is_active = true, updated_at = now();

create temporary table fpl_facts on commit drop as
select md5('fpl-arena-fact:' || p.season_name || ':' || p.player_id || ':' || s.code)::uuid as question_id,
       'fpl-' || replace(p.season_name, '/', '-') || '-' || p.player_id || '-' || s.code as slug,
       p.player_id, p.player_name, p.display_name, p.team_name, p.position_name, p.season_name,
       s.code, s.label, s.kind,
       case when s.code = 'price' then round(s.raw_value::numeric / 10, 1) else s.raw_value::numeric end as answer_value,
       case when s.code = 'price' then round(s.raw_value::numeric / 10, 1)::text else s.raw_value::bigint::text end as answer_text,
       case s.code
         when 'price' then format('What was %s''s FPL price in £m during %s?', p.player_name, p.season_name)
         when 'points' then format('How many FPL points had %s earned so far in %s?', p.player_name, p.season_name)
         when 'goals' then format('How many Premier League goals had %s scored in %s?', p.player_name, p.season_name)
         when 'assists' then format('How many Premier League assists had %s made in %s?', p.player_name, p.season_name)
         when 'clean_sheets' then format('How many Premier League clean sheets had %s kept in %s?', p.player_name, p.season_name)
         when 'minutes' then format('How many Premier League minutes had %s played in %s?', p.player_name, p.season_name)
         when 'starts' then format('How many Premier League matches had %s started in %s?', p.player_name, p.season_name)
         when 'bonus' then format('How many FPL bonus points had %s earned in %s?', p.player_name, p.season_name)
         when 'saves' then format('How many Premier League goalkeeper saves had %s made in %s?', p.player_name, p.season_name)
         when 'bps' then format('What was %s''s FPL Bonus Points System total in %s?', p.player_name, p.season_name)
       end as question_text
from fpl_players_import p
cross join lateral (values
  ('price', 'FPL price', 'price', p.now_cost, true),
  ('points', 'FPL points', 'fpl', p.total_points, p.total_points > 0),
  ('goals', 'Premier League goals', 'pl', p.goals_scored, p.goals_scored > 0),
  ('assists', 'Premier League assists', 'pl', p.assists, p.assists > 0),
  ('clean_sheets', 'Premier League clean sheets', 'pl', p.clean_sheets, p.clean_sheets > 0),
  ('minutes', 'Premier League minutes', 'pl', p.minutes, p.minutes > 0),
  ('starts', 'Premier League starts', 'pl', p.starts, p.starts > 0),
  ('bonus', 'FPL bonus points', 'fpl', p.bonus, p.bonus > 0),
  ('saves', 'Premier League saves', 'pl', p.saves, p.saves > 0),
  ('bps', 'FPL BPS', 'fpl', p.bps, p.bps > 0)
) s(code, label, kind, raw_value, include_row)
where s.include_row and s.raw_value > 0;

insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type,
   explanation, season, time_limit, base_points, status, verified_at)
select question_id, slug, left(label || ': ' || display_name, 180), question_text,
       case when kind = 'price' then 'price' else 'trivia' end,
       case kind when 'price' then 'FPL Player Prices' when 'pl' then 'Premier League Current Season' else 'FPL Current Season' end,
       'medium', 'numeric',
       format('%s recorded %s %s for %s.', display_name, answer_text, label, season_name),
       season_name, 30, 100, 'approved', now()
from fpl_facts
on conflict (id) do update set
  slug = excluded.slug, title = excluded.title, question_text = excluded.question_text,
  game_mode = excluded.game_mode, category = excluded.category, difficulty = excluded.difficulty,
  question_type = excluded.question_type, explanation = excluded.explanation,
  season = excluded.season, time_limit = excluded.time_limit, base_points = excluded.base_points,
  status = 'approved', verified_at = now(), updated_at = now();

delete from public.fpl_answers a using fpl_facts f where a.question_id = f.question_id;
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id, answer_text, public.fpl_normalize_question_answer(answer_text) from fpl_facts;

insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select question_id, 'Fantasy Premier League current-season player statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api',
       format('Captured %s. Official API player ID %s; field %s = %s.', current_date, player_id, code, answer_text),
       true, 'verified', now(), current_date
from fpl_facts
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title, source_type = excluded.source_type,
  evidence_notes = excluded.evidence_notes, is_primary = true,
  verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

-- Progressive-clue questions: current FPL identity and Premier League facts.
create temporary table fpl_mysteries on commit drop as
select p.*, md5('fpl-arena-who:' || p.season_name || ':' || p.player_id)::uuid as question_id,
       'fpl-who-' || replace(p.season_name, '/', '-') || '-' || p.player_id as slug
from fpl_players_import p where p.total_points > 0;

insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type, explanation, season, time_limit, base_points, status, verified_at)
select question_id, slug, left('Who Am I: ' || display_name, 180),
       'Identify the FPL player from progressive clues about their club, role and current-season statistics.',
       'who-am-i', 'FPL and Premier League Players', 'medium', 'player_clues',
       format('%s plays for %s as a %s. They have %s FPL points, %s goals and a £%sm price.', player_name, team_name, position_name, total_points, goals_scored, round(now_cost::numeric / 10, 1)),
       season_name, 90, 100, 'approved', now()
from fpl_mysteries
on conflict (id) do update set
  slug = excluded.slug, title = excluded.title, question_text = excluded.question_text,
  game_mode = excluded.game_mode, category = excluded.category, difficulty = excluded.difficulty,
  question_type = excluded.question_type, explanation = excluded.explanation, season = excluded.season,
  time_limit = excluded.time_limit, base_points = excluded.base_points,
  status = 'approved', verified_at = now(), updated_at = now();

delete from public.fpl_answers a using fpl_mysteries m where a.question_id = m.question_id;
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id, player_name, public.fpl_normalize_question_answer(player_name) from fpl_mysteries;
delete from public.fpl_question_clues c using fpl_mysteries m where c.question_id = m.question_id;
insert into public.fpl_question_clues (question_id, clue_number, clue_text)
select m.question_id, c.n, c.text
from fpl_mysteries m
cross join lateral (values
  (1, format('I represent %s.', m.team_name)),
  (2, format('I play as a %s.', m.position_name)),
  (3, format('My current FPL price is £%s million.', round(m.now_cost::numeric / 10, 1))),
  (4, format('I have earned %s FPL points so far this season.', m.total_points)),
  (5, format('I have scored %s Premier League goals and made %s assists this season.', m.goals_scored, m.assists))
) c(n, text);
insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select question_id, 'Fantasy Premier League current-season player statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api',
       format('Player identity, club, position and current FPL/Premier League statistics captured %s.', current_date),
       true, 'verified', now(), current_date from fpl_mysteries
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title, source_type = excluded.source_type,
  evidence_notes = excluded.evidence_notes, is_primary = true,
  verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

-- Odd One Out: three players from the named club and one current Premier League player from another club.
create temporary table fpl_odd_options on commit drop as
with clubs as (select distinct team_id, team_name from fpl_players_import), members as (
  select c.team_id, c.team_name, p.player_id, p.player_name, false as odd
  from clubs c cross join lateral (
    select player_id, player_name from fpl_players_import p where p.team_id = c.team_id
    order by md5(c.team_id::text || ':' || p.player_id::text) limit 3
  ) p
  union all
  select c.team_id, c.team_name, x.player_id, x.player_name, true
  from clubs c cross join lateral (
    select player_id, player_name from fpl_players_import p where p.team_id <> c.team_id
    order by md5(c.team_id::text || ':' || p.player_id::text) limit 1
  ) x
)
select md5('fpl-arena-odd:' || min(season_name) || ':' || m.team_id)::uuid as question_id,
       m.team_id, m.team_name, m.player_id, m.player_name, m.odd,
       'fpl-odd-' || m.team_id as slug
from members m cross join fpl_players_import
group by m.team_id, m.team_name, m.player_id, m.player_name, m.odd;

insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type, explanation, season, time_limit, base_points, status, verified_at)
select distinct question_id, slug, left('Odd One Out: ' || team_name, 180),
       format('Three of these players play for %s. Which player is from another club?', team_name),
       'odd-one-out', 'Premier League Clubs and Players', 'easy', 'odd_one_out',
       format('Three listed players represent %s; the remaining player represents a different Premier League club.', team_name),
       (select min(season_name) from fpl_players_import), 30, 100, 'approved', now()
from fpl_odd_options
on conflict (id) do update set
  slug = excluded.slug, title = excluded.title, question_text = excluded.question_text,
  game_mode = excluded.game_mode, category = excluded.category, difficulty = excluded.difficulty,
  question_type = excluded.question_type, explanation = excluded.explanation, season = excluded.season,
  time_limit = excluded.time_limit, base_points = excluded.base_points,
  status = 'approved', verified_at = now(), updated_at = now();
delete from public.fpl_options o using (select distinct question_id from fpl_odd_options) q where o.question_id = q.question_id;
delete from public.fpl_answers a using (select distinct question_id from fpl_odd_options) q where a.question_id = q.question_id;
insert into public.fpl_options (question_id, option_text, display_order)
select question_id, player_name, row_number() over (partition by question_id order by md5(question_id::text || ':' || player_id::text))::int
from fpl_odd_options;
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id, player_name, public.fpl_normalize_question_answer(player_name) from fpl_odd_options where odd;
insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select distinct question_id, 'Fantasy Premier League clubs and players',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api',
       'Official FPL API club IDs identify three players from the named club and one player from another current Premier League club.',
       true, 'verified', now(), current_date from fpl_odd_options
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title, source_type = excluded.source_type,
  evidence_notes = excluded.evidence_notes, is_primary = true,
  verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

-- Higher or Lower comparisons from distinct current FPL and Premier League values.
create temporary table fpl_comparisons on commit drop as
with vals as (
  select p.player_id, p.player_name, p.season_name, s.code, s.label, s.value
  from fpl_players_import p cross join lateral (values
    ('points', 'FPL points', p.total_points::numeric),
    ('goals', 'Premier League goals', p.goals_scored::numeric),
    ('assists', 'Premier League assists', p.assists::numeric),
    ('clean_sheets', 'Premier League clean sheets', p.clean_sheets::numeric),
    ('minutes', 'Premier League minutes', p.minutes::numeric),
    ('bonus', 'FPL bonus points', p.bonus::numeric)
  ) s(code, label, value) where s.value > 0
), paired as (
  select *, lead(player_id) over w as other_id, lead(player_name) over w as other_name,
         lead(value) over w as other_value
  from vals window w as (partition by code order by md5(code || ':' || player_id::text))
)
select md5('fpl-arena-hl:' || season_name || ':' || code || ':' || player_id || ':' || other_id)::uuid as question_id,
       'fpl-hl-' || replace(season_name, '/', '-') || '-' || code || '-' || player_id || '-' || other_id as slug,
       player_name as first_name, value as first_value, other_name as second_name, other_value as second_value,
       label, season_name, case when value > other_value then 'More' else 'Fewer' end as correct
from paired where other_id is not null and value <> other_value;

insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type, explanation, season, time_limit, base_points, status, verified_at)
select question_id, slug, left('Higher or Lower: ' || first_name || ' vs ' || second_name, 180),
       format('Did %s record more or fewer %s in %s than %s?', first_name, label, season_name, second_name),
       'higher-lower', 'FPL and Premier League Statistics', 'medium', 'higher_lower',
       format('%s recorded %s %s; %s recorded %s.', first_name, first_value, label, second_name, second_value),
       season_name, 30, 100, 'approved', now() from fpl_comparisons
on conflict (id) do update set
  slug = excluded.slug, title = excluded.title, question_text = excluded.question_text,
  game_mode = excluded.game_mode, category = excluded.category, difficulty = excluded.difficulty,
  question_type = excluded.question_type, explanation = excluded.explanation, season = excluded.season,
  time_limit = excluded.time_limit, base_points = excluded.base_points,
  status = 'approved', verified_at = now(), updated_at = now();
delete from public.fpl_options o using fpl_comparisons c where o.question_id = c.question_id;
delete from public.fpl_answers a using fpl_comparisons c where a.question_id = c.question_id;
insert into public.fpl_options (question_id, option_text, display_order)
select c.question_id, x.choice, x.n from fpl_comparisons c cross join (values ('More', 1), ('Fewer', 2)) x(choice, n);
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id, correct, public.fpl_normalize_question_answer(correct) from fpl_comparisons;
insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select question_id, 'Fantasy Premier League current-season statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api',
       format('Official current-season API values captured %s: %s = %s; %s = %s.', current_date, first_name, first_value, second_name, second_value),
       true, 'verified', now(), current_date from fpl_comparisons
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title, source_type = excluded.source_type,
  evidence_notes = excluded.evidence_notes, is_primary = true,
  verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

-- Name 10 uses the ten highest current-season FPL point totals.
create temporary table fpl_top_ten on commit drop as
select player_id, player_name, season_name, md5('fpl-arena-name10:' || season_name)::uuid as question_id
from fpl_players_import where total_points > 0 order by total_points desc, player_id limit 10;
insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type, explanation, season, time_limit, base_points, status, verified_at)
select question_id, 'fpl-name10-' || replace(min(season_name), '/', '-'), 'Current-season FPL top ten',
       format('Name the ten players with the most FPL points so far in %s.', min(season_name)),
       'name-10', 'FPL and Premier League Statistics', 'hard', 'name_list',
       format('The accepted names are the ten highest FPL point totals in %s.', min(season_name)), min(season_name), 90, 100, 'approved', now()
from fpl_top_ten group by question_id
on conflict (id) do update set
  slug = excluded.slug, title = excluded.title, question_text = excluded.question_text,
  game_mode = excluded.game_mode, category = excluded.category, difficulty = excluded.difficulty,
  question_type = excluded.question_type, explanation = excluded.explanation, season = excluded.season,
  time_limit = excluded.time_limit, base_points = excluded.base_points,
  status = 'approved', verified_at = now(), updated_at = now();
delete from public.fpl_answers a using (select distinct question_id from fpl_top_ten) q where a.question_id = q.question_id;
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id, player_name, public.fpl_normalize_question_answer(player_name) from fpl_top_ten;
insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select distinct question_id, 'Fantasy Premier League current-season statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api',
       format('Current-season top-ten FPL points captured %s.', current_date), true, 'verified', now(), current_date
from fpl_top_ten group by question_id
on conflict (question_id, source_url) do update set
  source_title = excluded.source_title, source_type = excluded.source_type,
  evidence_notes = excluded.evidence_notes, is_primary = true,
  verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, details)
values (null, 'imported', 'question_bank', jsonb_build_object(
  'source', 'https://fantasy.premierleague.com/api/bootstrap-static/',
  'season', (select min(season_name) from fpl_players_import),
  'fact_questions', (select count(*) from fpl_facts),
  'who_am_i_questions', (select count(*) from fpl_mysteries),
  'odd_one_out_questions', (select count(distinct question_id) from fpl_odd_options),
  'higher_lower_questions', (select count(*) from fpl_comparisons),
  'imported_at', now()
));
commit;
