import { mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";

const outDir = join(process.cwd(), ".historical-import");
await mkdir(outDir, { recursive: true });

function parseCsv(text) {
  const rows = [];
  let row = [];
  let field = "";
  let quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (quoted && ch === '"' && text[i + 1] === '"') { field += '"'; i += 1; }
    else if (ch === '"') quoted = !quoted;
    else if (!quoted && ch === ",") { row.push(field); field = ""; }
    else if (!quoted && (ch === "\n" || ch === "\r")) {
      if (ch === "\r" && text[i + 1] === "\n") i += 1;
      row.push(field);
      if (row.some((item) => item !== "")) rows.push(row);
      row = [];
      field = "";
    } else field += ch;
  }
  if (field || row.length) { row.push(field); rows.push(row); }
  const headers = rows.shift()?.map((item) => item.trim()) ?? [];
  return rows.map((cells) => Object.fromEntries(headers.map((name, index) => [name, cells[index] ?? ""])));
}

const number = (value) => {
  if (value === "" || value == null) return null;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? Math.trunc(parsed) : null;
};
const esc = (value) => String(value ?? "").replaceAll("'", "''");
const json = (value) => (typeof value === "string" ? value : JSON.stringify(value)).replaceAll("'", "''");
const seasonLabel = (dash) => `${dash.slice(0, 4)}/${dash.slice(5)}`;

async function getCsv(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`HTTP ${response.status} for ${url}`);
  return parseCsv(await response.text());
}

function clueSet(player, difficulty, season) {
  const club = player.team_name;
  const position = player.position;
  const apps = player.appearances;
  const starts = player.starts ?? 0;
  const goals = player.goals ?? 0;
  const assists = player.assists ?? 0;
  const minutes = player.minutes ?? 0;
  const cleanSheets = player.clean_sheets ?? 0;
  if (difficulty === "easy") return [
    `In ${season}, I played Premier League football for ${club}.`,
    `My position was ${position}.`,
    `I made ${apps} league appearances, starting ${starts} times.`,
    `I scored ${goals} Premier League goals and supplied ${assists} assists.`,
    `I played ${minutes} minutes and kept ${cleanSheets} clean sheets.`,
  ];
  if (difficulty === "hard") return [
    `I featured in the Premier League during the ${season} season.`,
    `I recorded ${goals} goals and ${assists} assists in that campaign.`,
    `I started ${starts} of my ${apps} league appearances.`,
    `I played as a ${position} for ${club}.`,
    `My season included ${minutes} minutes and ${cleanSheets} clean sheets.`,
  ];
  return [
    `I played as a ${position} in the ${season} Premier League season.`,
    `I made ${apps} league appearances and started ${starts} matches.`,
    `My club that season was ${club}.`,
    `I scored ${goals} league goals and made ${assists} assists.`,
    `I logged ${minutes} minutes and kept ${cleanSheets} clean sheets.`,
  ];
}

function questionSql(dash, players) {
  const season = seasonLabel(dash);
  const sourceUrl = `https://github.com/imadeddine-belkat/Premier-League-Stats/blob/main/pl_stats/_merged/players/${dash}_players_stats.csv`;
  const records = players.filter((p) => p.player_id && p.player_name && p.team_name && p.appearances >= 8)
    .map((p, index) => {
      const difficulty = ["easy", "medium", "hard"][index % 3];
      return {
        ...p,
        difficulty,
        clues: clueSet(p, difficulty, season),
      };
    });
  const payload = JSON.stringify({ season, seasonStart: Number(dash.slice(0, 4)), sourceUrl, records });
  return `do $import$ declare v jsonb := '${json(payload)}'::jsonb; r jsonb; v_clue jsonb; v_season_id uuid; v_player_id uuid; v_question_id uuid; v_source_id uuid; v_external_id text; v_name text; v_slug text; v_idx integer; begin
insert into public.fpl_data_sources (id, source_title, source_url, source_type, notes)
values (md5('pl-archive:' || (v->>'season'))::uuid, 'Historical Premier League player statistics', v->>'sourceUrl', 'historical_player_statistics', 'Season totals from the public Premier League Stats archive, which documents Premier League/PulseLive feeds. Imported as Premier League statistics; no FPL points are inferred.')
on conflict (id) do update set source_url=excluded.source_url, notes=excluded.notes;
select id into v_source_id from public.fpl_data_sources where id=md5('pl-archive:' || (v->>'season'))::uuid;
insert into public.fpl_seasons (season_name,start_year,end_year,import_status,verification_status,updated_at)
values (v->>'season',(v->>'seasonStart')::integer,(v->>'seasonStart')::integer+1,'completed','verified',now())
on conflict (season_name) do update set import_status='completed',verification_status='verified',updated_at=now() returning id into v_season_id;
for r in select value from jsonb_array_elements(v->'records') loop
  v_external_id := 'pl-archive:' || (r->>'player_id'); v_name := r->>'player_name';
  insert into public.fpl_players (external_player_id,full_name,display_name,known_name,position,nationality)
  values (v_external_id,v_name,v_name,v_name,r->>'position',nullif(r->>'nationality',''))
  on conflict (external_player_id) do update set full_name=excluded.full_name,display_name=excluded.display_name,position=excluded.position,nationality=excluded.nationality
  returning id into v_player_id;
  insert into public.fpl_player_season_stats (player_id,season_id,source_id,appearances,minutes,total_points,starts,goals,assists,clean_sheets,yellow_cards,red_cards,verified_at,data_completeness)
  values (v_player_id,v_season_id,v_source_id,(r->>'appearances')::integer,(r->>'minutes')::integer,nullif(r->>'total_points','')::integer,(r->>'starts')::integer,(r->>'goals')::integer,(r->>'assists')::integer,(r->>'clean_sheets')::integer,(r->>'yellow_cards')::integer,(r->>'red_cards')::integer,now(),jsonb_build_object('source_scope','Premier League season statistics','fpl_points_available',false))
  on conflict (player_id,season_id) do update set source_id=excluded.source_id,appearances=excluded.appearances,minutes=excluded.minutes,starts=excluded.starts,goals=excluded.goals,assists=excluded.assists,clean_sheets=excluded.clean_sheets,yellow_cards=excluded.yellow_cards,red_cards=excluded.red_cards,verified_at=now(),data_completeness=excluded.data_completeness;
  v_slug := 'who-am-i-pl-' || replace(v->>'season','/','-') || '-' || (r->>'player_id');
  insert into public.fpl_questions (title,question_text,game_mode,category,difficulty,question_type,explanation,season,time_limit,base_points,status,slug,verified_at)
  values ('Who Am I: ' || v_name || ' (' || (v->>'season') || ')','Identify the Premier League player from clues about their ' || (v->>'season') || ' season.','who-am-i','Premier League History',r->>'difficulty','player_clues',v_name || ' played for ' || (r->>'team_name') || ' in ' || (v->>'season') || ': ' || (r->>'appearances') || ' appearances, ' || (r->>'goals') || ' goals, ' || (r->>'assists') || ' assists and ' || (r->>'minutes') || ' minutes.',v->>'season',90,100,'approved',v_slug,now())
  on conflict (slug) do update set question_text=excluded.question_text,difficulty=excluded.difficulty,explanation=excluded.explanation,verified_at=now(),status='approved'
  returning id into v_question_id;
  if v_question_id is null then select id into v_question_id from public.fpl_questions where slug=v_slug; end if;
  delete from public.fpl_question_clues where question_id=v_question_id;
  delete from public.fpl_answers where question_id=v_question_id;
  delete from public.fpl_question_sources where question_id=v_question_id;
  insert into public.fpl_question_sources (question_id,source_title,source_url,verified_at,source_type,evidence_notes,is_primary,verification_status)
  values (v_question_id,'Historical Premier League player statistics',v->>'sourceUrl',now(),'historical_statistics','Season-level appearances, starts, goals, assists, clean sheets, cards and minutes. This source does not provide historical FPL points.',true,'verified') returning id into v_source_id;
  v_idx := 0;
  for v_clue in select value from jsonb_array_elements(r->'clues') loop
    v_idx := v_idx + 1;
    insert into public.fpl_question_clues (question_id,clue_number,clue_text,source_id) values (v_question_id,v_idx,v_clue#>>'{}',v_source_id);
  end loop;
  insert into public.fpl_answers (question_id,canonical_answer,normalized_answer)
  values (v_question_id,v_name,public.fpl_normalize_question_answer(v_name));
end loop;
end $import$;`;
}

function csvNum(row, key) { return number(row[key]); }

for (let year = 2009; year <= 2026; year += 1) {
  const dash = `${year}-${String((year + 1) % 100).padStart(2, "0")}`;
  const url = `https://raw.githubusercontent.com/imadeddine-belkat/Premier-League-Stats/main/pl_stats/_merged/players/${dash}_players_stats.csv`;
  const rows = await getCsv(url);
  const playerMap = new Map();
  for (const r of rows) {
    const playerId = String(r.playerId ?? "");
    if (!playerId) continue;
    const stats = {
      player_id: playerId, player_name: r.playerName?.trim() ?? "", position: r.position?.trim() ?? "",
      team_name: r.team_name?.trim() ?? "", nationality: r.nationality?.trim() ?? "",
      appearances: csvNum(r, "appearances") ?? csvNum(r, "gamesPlayed") ?? 0,
      starts: csvNum(r, "starts") ?? 0, minutes: csvNum(r, "timePlayed") ?? 0,
      goals: csvNum(r, "goals") ?? 0, assists: csvNum(r, "goalAssists") ?? 0,
      clean_sheets: csvNum(r, "cleanSheets") ?? 0, yellow_cards: csvNum(r, "yellowCards") ?? 0,
      red_cards: csvNum(r, "totalRedCards") ?? 0, total_points: "",
    };
    const existing = playerMap.get(playerId);
    if (!existing) playerMap.set(playerId, { ...stats, clubs: new Set([stats.team_name]) });
    else {
      for (const key of ["appearances", "starts", "minutes", "goals", "assists", "clean_sheets", "yellow_cards", "red_cards"]) existing[key] += stats[key];
      existing.clubs.add(stats.team_name);
    }
  }
  const players = [...playerMap.values()].map((p) => ({ ...p, team_name: [...p.clubs].filter(Boolean).join(" and ") }));
  const output = join(outDir, `who-am-i-${dash}.sql`);
  await writeFile(output, questionSql(dash, players), "utf8");
  console.log(`Prepared ${dash}: ${players.filter((p) => p.appearances >= 8).length} historical player-season records`);
}
