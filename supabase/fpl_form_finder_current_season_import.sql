-- Import real consecutive Gameweek statistics for Form Finder from the official FPL API.
-- Requires the temporary `http` extension in the `extensions` schema.
begin;

create temporary table ff_bootstrap on commit drop as
select content::jsonb as body
from extensions.http_get('https://fantasy.premierleague.com/api/bootstrap-static/')
where status = 200 and content_type like 'application/json%';

create temporary table ff_events on commit drop as
with candidates as (
  select (e.value ->> 'id')::int as gw
  from ff_bootstrap b cross join lateral jsonb_array_elements(b.body -> 'events') e(value)
  where e.value ->> 'finished' = 'true'
  order by (e.value ->> 'id')::int desc limit 5
)
select c.gw, r.content::jsonb as body
from candidates c
cross join lateral extensions.http_get('https://fantasy.premierleague.com/api/event/' || c.gw::text || '/live/') r
where r.status = 200 and r.content_type like 'application/json%';

do $$ begin
  if (select count(*) from ff_events) < 5 then
    raise exception 'Form Finder needs five completed official FPL Gameweeks; fewer than five API responses were available';
  end if;
end $$;

create temporary table ff_players on commit drop as
select (e.value ->> 'id')::int as player_id,
       concat_ws(' ', e.value ->> 'first_name', e.value ->> 'second_name') as player_name,
       t.value ->> 'name' as club_name,
       years.y::text || '/' || right((years.y + 1)::text, 2) as season_name
from ff_bootstrap b
cross join lateral jsonb_array_elements(b.body -> 'elements') e(value)
left join lateral jsonb_array_elements(b.body -> 'teams') t(value)
  on (t.value ->> 'id')::int = (e.value ->> 'team')::int
cross join lateral (select case when extract(month from current_date) >= 8 then extract(year from current_date)::int else extract(year from current_date)::int - 1 end as y) years
where t.value ->> 'name' is not null;

create temporary table ff_stats on commit drop as
select ev.gw, (e.value ->> 'id')::int as player_id,
       greatest(0, coalesce((e.value -> 'stats' ->> 'minutes')::int, 0)) as minutes,
       (e.value -> 'stats' ->> 'total_points')::int as points,
       greatest(0, coalesce((e.value -> 'stats' ->> 'goals_scored')::int, 0)) as goals,
       greatest(0, coalesce((e.value -> 'stats' ->> 'assists')::int, 0)) as assists
from ff_events ev cross join lateral jsonb_array_elements(ev.body -> 'elements') e(value)
where (e.value -> 'stats' ->> 'total_points')::int >= 0;

insert into public.fpl_data_sources (id, source_title, source_url, source_type, notes)
select md5('fpl-api-form-finder:' || min(season_name))::uuid,
       'FPL Gameweek statistics',
       'https://fantasy.premierleague.com/api/',
       'historical_fpl_data',
       'Official per-Gameweek live endpoints for the latest five completed Gameweeks; imported ' || current_date::text
from ff_players
on conflict (id) do update set imported_at = now(), notes = excluded.notes;

insert into public.fpl_seasons (season_name, start_year, end_year, import_status, verification_status, updated_at)
select min(season_name), split_part(min(season_name), '/', 1)::int,
       split_part(min(season_name), '/', 1)::int + 1, 'completed', 'verified', now()
from ff_players
on conflict (season_name) do update set import_status = 'completed', verification_status = 'verified', updated_at = now()
returning id;

insert into public.fpl_gameweeks (season_id, gameweek_number, source_id, finished, verified_at)
select s.id, ev.gw, d.id, true, now()
from ff_events ev
cross join lateral (select id from public.fpl_seasons where season_name = (select min(season_name) from ff_players)) s
cross join lateral (select id from public.fpl_data_sources where source_url = 'https://fantasy.premierleague.com/api/' order by imported_at desc limit 1) d
on conflict (season_id, gameweek_number) do update set source_id = excluded.source_id, finished = true, verified_at = now();

insert into public.fpl_player_gameweek_stats
  (player_id, club_id, season_id, gameweek_id, source_id, minutes, total_points, goals, assists, verified_at)
select p.id, c.id, s.id, g.id, d.id, st.minutes, st.points, st.goals, st.assists, now()
from ff_stats st
join ff_players f on f.player_id = st.player_id
join public.fpl_players p on p.external_player_id = f.player_id::text
left join public.fpl_clubs c on c.name = f.club_name
join public.fpl_seasons s on s.season_name = f.season_name
join public.fpl_gameweeks g on g.season_id = s.id and g.gameweek_number = st.gw
join public.fpl_data_sources d on d.source_url = 'https://fantasy.premierleague.com/api/'
on conflict (player_id, gameweek_id) do update set
  club_id = excluded.club_id, source_id = excluded.source_id,
  minutes = excluded.minutes, total_points = excluded.total_points,
  goals = excluded.goals, assists = excluded.assists, verified_at = now();

create temporary table ff_windows on commit drop as
select ((select max(gw) from ff_events) - w.back)::int as start_gw,
       ((select max(gw) from ff_events) - w.back + w.span - 1)::int as end_gw,
       w.span
from (values (4, 3), (3, 3), (2, 3), (4, 4), (4, 5)) w(back, span);

create temporary table ff_choices on commit drop as
with totals as (
  select w.start_gw, w.end_gw, w.span, p.player_id, p.player_name, p.club_name,
         sum(st.points)::int as total_points,
         sum(st.goals)::int as goals, sum(st.assists)::int as assists,
         jsonb_agg(jsonb_build_object('gameweek', st.gw, 'points', st.points, 'goals', st.goals, 'assists', st.assists) order by st.gw) as breakdown
  from ff_windows w
  join ff_stats st on st.gw between w.start_gw and w.end_gw
  join ff_players p on p.player_id = st.player_id
  group by w.start_gw, w.end_gw, w.span, p.player_id, p.player_name, p.club_name
  having count(*) = w.span and sum(st.minutes) > 0
), ranked as (
  select *, row_number() over (partition by start_gw, end_gw order by total_points desc, player_id) as score_rank
  from totals
), picked as (
  select *, row_number() over (partition by start_gw, end_gw order by score_rank) as display_order
  from ranked where score_rank in (1, 5, 10, 15)
), fingerprints as (
  select p.start_gw, p.end_gw,
         md5('fpl-form-finder:' || (select min(season_name) from ff_players) || ':' || p.start_gw || ':' || p.end_gw || ':' || string_agg(p.player_id::text, ':' order by p.player_id)) as fingerprint
  from picked p
  group by p.start_gw, p.end_gw
)
select f.fingerprint,
       p.start_gw, p.end_gw, p.display_order, p.player_id, p.player_name, p.club_name,
       p.total_points, p.goals, p.assists, p.breakdown,
       (select min(season_name) from ff_players) as season_name
from picked p join fingerprints f using (start_gw, end_gw);

insert into public.fpl_form_finder_rounds
  (id, season_id, start_gameweek_id, end_gameweek_id, source_id, highest_points,
   correct_player_id, status, fingerprint, review_note, reviewed_at)
select md5('fpl-form-round:' || c.fingerprint)::uuid, s.id, gs.id, ge.id, d.id,
       max(c.total_points), null, 'approved', c.fingerprint,
       'Verified against official FPL API per-Gameweek live data.', now()
from ff_choices c
join public.fpl_seasons s on s.season_name = c.season_name
join public.fpl_gameweeks gs on gs.season_id = s.id and gs.gameweek_number = c.start_gw
join public.fpl_gameweeks ge on ge.season_id = s.id and ge.gameweek_number = c.end_gw
join public.fpl_data_sources d on d.source_url = 'https://fantasy.premierleague.com/api/'
group by c.fingerprint, s.id, gs.id, ge.id, d.id
having count(*) = 4
on conflict (fingerprint) do update set
  highest_points = excluded.highest_points, status = 'approved',
  review_note = excluded.review_note, reviewed_at = now();

insert into public.fpl_form_finder_options
  (round_id, player_id, club_id, display_order, total_points, gameweek_breakdown, goals, assists)
select r.id, p.id, c.id, x.display_order::smallint, x.total_points, x.breakdown, x.goals, x.assists
from ff_choices x
join public.fpl_form_finder_rounds r on r.fingerprint = x.fingerprint
join public.fpl_players p on p.external_player_id = x.player_id::text
left join public.fpl_clubs c on c.name = x.club_name
on conflict (round_id, player_id) do update set
  club_id = excluded.club_id, display_order = excluded.display_order,
  total_points = excluded.total_points, gameweek_breakdown = excluded.gameweek_breakdown,
  goals = excluded.goals, assists = excluded.assists;

update public.fpl_form_finder_rounds r
set correct_player_id = best.player_id
from (
  select distinct on (o.round_id) o.round_id, o.player_id
  from public.fpl_form_finder_options o
  join public.fpl_form_finder_rounds fr on fr.id = o.round_id
  where fr.status = 'approved'
  order by o.round_id, o.total_points desc, o.display_order
) best
where r.id = best.round_id and r.fingerprint in (select distinct fingerprint from ff_choices);

insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, details)
values (null, 'imported', 'form_finder_rounds', jsonb_build_object(
  'source', 'https://fantasy.premierleague.com/api/event/{gameweek}/live/',
  'season', (select min(season_name) from ff_players),
  'gameweeks', (select jsonb_agg(gw order by gw) from ff_events),
  'rounds', (select count(distinct fingerprint) from ff_choices),
  'captured_at', now()
));
commit;
