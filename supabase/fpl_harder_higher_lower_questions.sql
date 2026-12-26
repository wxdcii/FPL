-- Retire the old random player pairings and rebuild Higher or Lower from
-- close, position-matched 2026/27 comparisons and derived rate stats.
begin;

update public.fpl_questions
set status = 'pending_review', difficulty = 'easy', updated_at = now()
where game_mode = 'higher-lower' and status = 'approved';

create temporary table fpl_hard_comparisons on commit drop as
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
    max(value) filter (where metric = 'bonus') as bonus,
    max(value) filter (where metric = 'starts') as starts,
    max(value) filter (where metric = 'bps') as bps,
    max(value) filter (where metric = 'clean_sheets') as clean_sheets,
    max(value) filter (where metric = 'saves') as saves,
    max(value) filter (where metric = 'price') as price
  from facts group by player_id
), player_stats as (
  select s.*, p.full_name, p.position
  from stats s
  join public.fpl_players p on p.external_player_id = s.player_id::text
), metric_values as (
  select player_id, full_name, position, metric, label, round(value, 2) as value
  from player_stats p
  cross join lateral (values
    ('points', 'FPL points', points),
    ('minutes', 'Premier League minutes', minutes),
    ('goals', 'Premier League goals', goals),
    ('assists', 'Premier League assists', assists),
    ('bonus', 'FPL bonus points', bonus),
    ('starts', 'Premier League starts', starts),
    ('bps', 'FPL Bonus Points System points', bps),
    ('clean_sheets', 'Premier League clean sheets', clean_sheets),
    ('saves', 'Premier League goalkeeper saves', saves),
    ('points_per_90', 'FPL points per 90 minutes', case when minutes >= 450 then points * 90 / minutes end),
    ('goals_per_90', 'Premier League goals per 90 minutes', case when minutes >= 450 then goals * 90 / minutes end),
    ('assists_per_90', 'Premier League assists per 90 minutes', case when minutes >= 450 then assists * 90 / minutes end),
    ('bonus_per_90', 'FPL bonus points per 90 minutes', case when minutes >= 450 then bonus * 90 / minutes end)
  ) v(metric, label, value)
  where value > 0
), unique_values as (
  select metric, label, position, value,
         min(player_id) as player_id, min(full_name) as player_name
  from metric_values
  group by metric, label, position, value
), adjacent as (
  select *,
    lag(value) over (partition by metric, position order by value) as lower_value,
    lag(player_id) over (partition by metric, position order by value) as lower_player_id,
    lag(player_name) over (partition by metric, position order by value) as lower_player_name
  from unique_values
), candidates as (
  select a.*, hi.full_name as higher_player_name,
         case a.metric
           when 'points_per_90' then format('%s recorded %s FPL points per 90 minutes (%s points in %s minutes); %s recorded %s FPL points per 90 minutes (%s points in %s minutes).', a.lower_player_name, trim_scale(a.lower_value), coalesce(slo.points,0), coalesce(slo.minutes,0), hi.full_name, trim_scale(a.value), coalesce(shi.points,0), coalesce(shi.minutes,0))
           when 'goals_per_90' then format('%s recorded %s Premier League goals per 90 minutes (%s goals in %s minutes); %s recorded %s Premier League goals per 90 minutes (%s goals in %s minutes).', a.lower_player_name, trim_scale(a.lower_value), coalesce(slo.goals,0), coalesce(slo.minutes,0), hi.full_name, trim_scale(a.value), coalesce(shi.goals,0), coalesce(shi.minutes,0))
           when 'assists_per_90' then format('%s recorded %s Premier League assists per 90 minutes (%s assists in %s minutes); %s recorded %s Premier League assists per 90 minutes (%s assists in %s minutes).', a.lower_player_name, trim_scale(a.lower_value), coalesce(slo.assists,0), coalesce(slo.minutes,0), hi.full_name, trim_scale(a.value), coalesce(shi.assists,0), coalesce(shi.minutes,0))
           when 'bonus_per_90' then format('%s recorded %s FPL bonus points per 90 minutes (%s bonus points in %s minutes); %s recorded %s FPL bonus points per 90 minutes (%s bonus points in %s minutes).', a.lower_player_name, trim_scale(a.lower_value), coalesce(slo.bonus,0), coalesce(slo.minutes,0), hi.full_name, trim_scale(a.value), coalesce(shi.bonus,0), coalesce(shi.minutes,0))
           else format('%s recorded %s %s; %s recorded %s.', a.lower_player_name, trim_scale(a.lower_value), a.label, hi.full_name, trim_scale(a.value))
         end as evidence
  from adjacent a
  join public.fpl_players hi on hi.external_player_id = a.player_id::text
  left join player_stats slo on slo.player_id = a.lower_player_id
  left join player_stats shi on shi.player_id = a.player_id
  where a.lower_value is not null
    and a.lower_player_id <> a.player_id
    and abs(a.value - a.lower_value) / greatest(abs(a.value), abs(a.lower_value), 1) <= 0.25
)
select md5('fpl-arena-hl-hard:2026/27:' || metric || ':' || position || ':' || lower_player_id || ':' || player_id)::uuid as question_id,
       'fpl-hl-hard-2026-27-' || metric || '-' || lower_player_id || '-' || player_id as slug,
       metric, label, position, lower_player_id, player_id as higher_player_id,
       lower_player_name, higher_player_name,
       lower_value, value as higher_value, evidence,
       (get_byte(decode(md5(metric || ':' || position || ':' || lower_player_id || ':' || player_id), 'hex'), 0) % 2 = 0) as lower_first
from candidates;

insert into public.fpl_questions
  (id, slug, title, question_text, game_mode, category, difficulty, question_type,
   explanation, season, time_limit, base_points, status, verified_at)
select question_id, slug,
       left('Close call: ' || lower_player_name || ' vs ' || higher_player_name, 180),
       case when lower_first then format('Did %s record more or fewer %s in 2026/27 than %s?', lower_player_name, label, higher_player_name)
            else format('Did %s record more or fewer %s in 2026/27 than %s?', higher_player_name, label, lower_player_name) end,
       'higher-lower', 'Advanced FPL and Premier League Analytics',
       case when abs(higher_value - lower_value) / greatest(abs(higher_value), abs(lower_value), 1) <= 0.08 then 'expert' else 'hard' end,
       'higher_lower',
       evidence,
       '2026/27', 25, 150, 'approved', now()
from fpl_hard_comparisons
on conflict (id) do update set
  title = excluded.title, question_text = excluded.question_text, game_mode = excluded.game_mode,
  category = excluded.category, difficulty = excluded.difficulty, question_type = excluded.question_type,
  explanation = excluded.explanation, season = excluded.season, time_limit = excluded.time_limit,
  base_points = excluded.base_points, status = 'approved', verified_at = now(), updated_at = now();

-- Store exact More/Fewer options and answer for the standard question RPC.
delete from public.fpl_options o using fpl_hard_comparisons c where o.question_id = c.question_id;
delete from public.fpl_answers a using fpl_hard_comparisons c where a.question_id = c.question_id;
insert into public.fpl_options (question_id, option_text, display_order)
select question_id, choice, n from fpl_hard_comparisons cross join (values ('More',1),('Fewer',2)) x(choice,n);
insert into public.fpl_answers (question_id, canonical_answer, normalized_answer)
select question_id,
       case when lower_first then 'Fewer' else 'More' end,
       case when lower_first then 'fewer' else 'more' end
from fpl_hard_comparisons;

insert into public.fpl_question_sources
  (question_id, source_title, source_url, source_type, evidence_notes, is_primary, verification_status, verified_at, source_date)
select question_id, 'Fantasy Premier League 2026/27 player statistics',
       'https://fantasy.premierleague.com/api/bootstrap-static/', 'official_fpl_api', evidence,
       true, 'verified', now(), current_date
from fpl_hard_comparisons
on conflict (question_id, source_url) do update set
  evidence_notes = excluded.evidence_notes, is_primary = true,
  verification_status = 'verified', verified_at = now(), source_date = excluded.source_date;

commit;
