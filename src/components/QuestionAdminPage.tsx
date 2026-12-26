import { ChangeEvent, useCallback, useEffect, useState } from "react";
import { Check, Database, ExternalLink, FileUp, HelpCircle, RefreshCw, ShieldCheck, X } from "lucide-react";
import { supabase, supabaseConfigured } from "../lib/supabase";

type ImportOption = {
  player_id: string;
  player_name: string;
  club: string;
  club_short?: string;
  minutes: number;
  total_points: number;
};
type ImportRound = { season: string; gameweek: number; options: ImportOption[] };
type AdminOption = { player_name: string; club: string; minutes: number; points: number };
type AdminRound = {
  round_id: string;
  season: string;
  gameweek: number;
  status: string;
  source_title: string;
  source_url: string;
  highest_points: number;
  options: AdminOption[];
  created_at: string;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function parseAdminRounds(value: unknown): AdminRound[] | null {
  if (!Array.isArray(value)) return null;
  const parsed: AdminRound[] = [];
  for (const item of value) {
    if (
      !isRecord(item) ||
      typeof item.round_id !== "string" ||
      typeof item.season !== "string" ||
      typeof item.gameweek !== "number" ||
      typeof item.status !== "string" ||
      typeof item.source_title !== "string" ||
      typeof item.source_url !== "string" ||
      typeof item.highest_points !== "number" ||
      typeof item.created_at !== "string" ||
      !Array.isArray(item.options)
    ) return null;

    const options: AdminOption[] = [];
    for (const option of item.options) {
      if (
        !isRecord(option) ||
        typeof option.player_name !== "string" ||
        typeof option.club !== "string" ||
        typeof option.minutes !== "number" ||
        typeof option.points !== "number"
      ) return null;
      options.push({ player_name: option.player_name, club: option.club, minutes: option.minutes, points: option.points });
    }
    if (options.length !== 4) return null;
    parsed.push({
      round_id: item.round_id,
      season: item.season,
      gameweek: item.gameweek,
      status: item.status,
      source_title: item.source_title,
      source_url: item.source_url,
      highest_points: item.highest_points,
      options,
      created_at: item.created_at,
    });
  }
  return parsed;
}

function csvRecords(text: string): string[][] {
  const records: string[][] = [];
  let record: string[] = [];
  let field = "";
  let quoted = false;
  const input = text.replace(/^\uFEFF/, "");

  for (let index = 0; index < input.length; index += 1) {
    const char = input[index];
    if (quoted) {
      if (char === '"' && input[index + 1] === '"') {
        field += '"';
        index += 1;
      } else if (char === '"') {
        quoted = false;
      } else {
        field += char;
      }
    } else if (char === '"') {
      quoted = true;
    } else if (char === ",") {
      record.push(field);
      field = "";
    } else if (char === "\n" || char === "\r") {
      if (char === "\r" && input[index + 1] === "\n") index += 1;
      record.push(field);
      if (record.some((value) => value.trim() !== "")) records.push(record);
      record = [];
      field = "";
    } else {
      field += char;
    }
  }

  if (quoted) throw new Error("The CSV file contains an unclosed quoted field.");
  record.push(field);
  if (record.some((value) => value.trim() !== "")) records.push(record);
  return records;
}

function parseCsvRounds(text: string): ImportRound[] {
  const records = csvRecords(text);
  if (records.length < 2) throw new Error("The CSV needs a header row and at least one data row.");
  const headers = records[0].map((header) => header.trim().toLowerCase());
  const required = ["season", "gameweek", "round_key", "player_id", "player_name", "club", "minutes", "total_points"];
  const positions = new Map(headers.map((header, index) => [header, index]));
  const missing = required.filter((header) => !positions.has(header));
  if (missing.length) throw new Error(`CSV is missing required columns: ${missing.join(", ")}.`);

  const groups = new Map<string, ImportRound>();
  for (const record of records.slice(1)) {
    const get = (column: string) => record[positions.get(column) ?? -1]?.trim() ?? "";
    const season = get("season");
    const gameweek = Number(get("gameweek"));
    const roundKey = get("round_key");
    const playerId = get("player_id");
    const playerName = get("player_name");
    const club = get("club");
    const minutes = Number(get("minutes"));
    const totalPoints = Number(get("total_points"));
    if (!season || !roundKey || !playerId || !playerName || !club || !Number.isInteger(gameweek) ||
        !Number.isInteger(minutes) || !Number.isInteger(totalPoints)) {
      throw new Error("CSV rows need valid season, gameweek, round_key, player, club, minutes, and total_points values.");
    }

    const key = JSON.stringify([season, gameweek, roundKey]);
    const group = groups.get(key) ?? { season, gameweek, options: [] };
    group.options.push({
      player_id: playerId,
      player_name: playerName,
      club,
      club_short: get("club_short") || undefined,
      minutes,
      total_points: totalPoints,
    });
    groups.set(key, group);
  }

  return [...groups.values()];
}

function parseJsonRounds(text: string): ImportRound[] {
  const payload: unknown = JSON.parse(text);
  if (!isRecord(payload) || !Array.isArray(payload.rounds)) {
    throw new Error("JSON must contain a top-level rounds array.");
  }
  return payload.rounds.map((round, roundIndex) => {
    if (!isRecord(round) || typeof round.season !== "string" || typeof round.gameweek !== "number" || !Array.isArray(round.options)) {
      throw new Error(`Round ${roundIndex + 1} is missing season, gameweek, or options.`);
    }
    const options = round.options.map((option, optionIndex): ImportOption => {
      if (!isRecord(option)) throw new Error(`Round ${roundIndex + 1}, option ${optionIndex + 1} is invalid.`);
      const playerId = option.player_id;
      const points = option.total_points;
      const minutes = option.minutes;
      if (
        (typeof playerId !== "string" && typeof playerId !== "number") ||
        typeof option.player_name !== "string" ||
        typeof option.club !== "string" ||
        typeof points !== "number" ||
        typeof minutes !== "number"
      ) throw new Error(`Round ${roundIndex + 1}, option ${optionIndex + 1} is missing player stats.`);
      return {
        player_id: String(playerId),
        player_name: option.player_name,
        club: option.club,
        club_short: typeof option.club_short === "string" ? option.club_short : undefined,
        minutes,
        total_points: points,
      };
    });
    return { season: round.season, gameweek: round.gameweek, options };
  });
}

function parseImportFile(text: string, fileName: string): ImportRound[] {
  const extension = fileName.toLowerCase().split(".").pop();
  if (extension === "csv") return parseCsvRounds(text);
  if (extension === "json") return parseJsonRounds(text);
  throw new Error("Choose a .csv or .json file.");
}

export function QuestionAdminPage({ onAuth }: { onAuth: () => void }) {
  const [access, setAccess] = useState<"checking" | "allowed" | "denied">("checking");
  const [rounds, setRounds] = useState<AdminRound[]>([]);
  const [sourceTitle, setSourceTitle] = useState("");
  const [sourceUrl, setSourceUrl] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");

  const loadRounds = useCallback(async () => {
    if (!supabase) return;
    const { data, error: loadError } = await supabase.rpc("fpl_admin_list_captain_call_rounds", { p_limit: 100 });
    if (loadError) {
      setError(loadError.message);
      return;
    }
    const parsed = parseAdminRounds(data);
    if (!parsed) {
      setError("The server returned invalid Captain's Call review data.");
      return;
    }
    setRounds(parsed);
  }, []);

  useEffect(() => {
    let active = true;
    async function checkAccess() {
      if (!supabaseConfigured || !supabase) {
        if (active) setAccess("denied");
        return;
      }
      const { data: userData, error: userError } = await supabase.auth.getUser();
      if (!active) return;
      if (userError) {
        setError(userError.message);
        setAccess("denied");
        return;
      }
      if (!userData.user) {
        setAccess("denied");
        return;
      }
      const { data: profile, error: profileError } = await supabase
        .from("fpl_profiles")
        .select("is_admin")
        .eq("id", userData.user.id)
        .maybeSingle();
      if (!active) return;
      if (profileError) {
        setError(profileError.message);
        setAccess("denied");
        return;
      }
      if (profile?.is_admin !== true) {
        setAccess("denied");
        return;
      }
      setAccess("allowed");
      await loadRounds();
    }
    void checkAccess();
    return () => { active = false; };
  }, [loadRounds]);

  async function importFile(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0];
    event.target.value = "";
    if (!file || !supabase) return;
    setBusy(true);
    setMessage("");
    setError("");
    try {
      const title = sourceTitle.trim();
      if (!title || !sourceUrl.trim()) throw new Error("Enter a source title and source URL first.");
      const url = new URL(sourceUrl.trim());
      if (url.protocol !== "https:") throw new Error("The source URL must use HTTPS.");
      const importedRounds = parseImportFile(await file.text(), file.name);
      if (importedRounds.length < 1 || importedRounds.length > 50) throw new Error("Import between 1 and 50 rounds at a time.");
      for (const [index, round] of importedRounds.entries()) {
        if (round.options.length !== 4) throw new Error(`Round ${index + 1} must contain exactly four options.`);
      }

      const { data, error: importError } = await supabase.rpc("fpl_admin_import_captain_call_rounds", {
        p_payload: { source_title: title, source_url: url.toString(), rounds: importedRounds },
      });
      if (importError) throw new Error(importError.message);
      if (!isRecord(data) || typeof data.rounds_created !== "number") throw new Error("The server returned an invalid import result.");
      setMessage(`Imported ${data.rounds_created} round${data.rounds_created === 1 ? "" : "s"}. They remain unavailable until reviewed.`);
      await loadRounds();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "The import failed.");
    } finally {
      setBusy(false);
    }
  }

  async function reviewRound(roundId: string, approved: boolean) {
    if (!supabase) return;
    setBusy(true);
    setError("");
    setMessage("");
    const { error: reviewError } = await supabase.rpc("fpl_admin_review_captain_call_round", {
      p_round_id: roundId,
      p_approved: approved,
      p_note: null,
    });
    if (reviewError) setError(reviewError.message);
    else {
      setMessage(approved ? "Round approved and now eligible for play." : "Round rejected.");
      await loadRounds();
    }
    setBusy(false);
  }

  return (
    <section className="page-container">
      <div className="page-title"><span className="eyebrow">VERIFIED DATA WORKFLOW</span><h1>Question & data admin</h1></div>
      {access === "checking" ? <div className="admin-notice">Checking administrator access…</div> :
        access === "denied" ? (
          <div className="admin-notice">
            <ShieldCheck />
            <h2>Administrator access required</h2>
            <p>{!supabaseConfigured ? "Configure Supabase before opening data administration." : "Sign in with an administrator account to import and review verified match data."}</p>
            {supabaseConfigured && <button className="primary" onClick={onAuth}>Sign in</button>}
            <p className="admin-help">After your first account exists, an authorized project owner can promote it by setting <code>fpl_profiles.is_admin</code> to true in the Supabase SQL editor.</p>
            {error && <p className="admin-error" role="alert">{error}</p>}
          </div>
        ) : (
          <>
            <div className="admin-summary">
              <div><Database /><span>Captain's Call rounds</span><strong>{rounds.length}</strong></div>
              <div><ShieldCheck /><span>Approved for play</span><strong>{rounds.filter((round) => round.status === "approved").length}</strong></div>
              <div><HelpCircle /><span>Awaiting review</span><strong>{rounds.filter((round) => round.status === "pending_review").length}</strong></div>
            </div>
            <div className="admin-import-card">
              <div><span className="eyebrow">HISTORICAL FPL DATA</span><h2>Import sourced rounds</h2></div>
              <p>Imports require exactly four players with minutes played and source-backed Gameweek points. New records are pending review and cannot appear in a game until approved.</p>
              <label>Source title<input value={sourceTitle} onChange={(event) => setSourceTitle(event.target.value)} placeholder="Official FPL historical data" /></label>
              <label>Source URL<input value={sourceUrl} onChange={(event) => setSourceUrl(event.target.value)} placeholder="https://…" type="url" /></label>
              <label className="admin-file-input"><FileUp size={17} /> {busy ? "Importing…" : "Choose CSV or JSON"}<input type="file" accept=".csv,.json,application/json,text/csv" disabled={busy} onChange={(event) => void importFile(event)} /></label>
              <details>
                <summary>Import format</summary>
                <p>JSON uses a <code>rounds</code> array with <code>season</code>, <code>gameweek</code>, and four <code>options</code>. Each option needs <code>player_id</code>, <code>player_name</code>, <code>club</code>, <code>minutes</code>, and <code>total_points</code>.</p>
                <p>CSV headers: <code>season,gameweek,round_key,player_id,player_name,club,minutes,total_points</code>. Each group of four rows sharing a season, gameweek, and round_key becomes one round. The source title and URL above apply to the whole file.</p>
              </details>
              {message && <p className="admin-success" role="status">{message}</p>}
              {error && <p className="admin-error" role="alert">{error}</p>}
            </div>
            <div className="admin-round-list">
              <div className="admin-round-list-heading"><h2>Imported round review</h2><button className="secondary" onClick={() => void loadRounds()} disabled={busy}><RefreshCw size={15} /> Refresh</button></div>
              {!rounds.length ? <div className="admin-notice">No historical rounds imported yet. Do not approve records unless their source supports the displayed stats.</div> :
                rounds.map((round) => (
                  <article className="admin-round" key={round.round_id}>
                    <div className="admin-round-header">
                      <div><span className="category-pill">{round.season} · GW{round.gameweek}</span><strong className={`admin-status ${round.status}`}>{round.status.replace("_", " ")}</strong></div>
                      <a href={round.source_url} target="_blank" rel="noreferrer">{round.source_title} <ExternalLink size={13} /></a>
                    </div>
                    <div className="admin-round-options">
                      {round.options.map((option) => <div key={`${option.player_name}-${option.points}`}><span>{option.player_name}<small>{option.club} · {option.minutes} minutes</small></span><b>{option.points} pts</b></div>)}
                    </div>
                    {round.status === "pending_review" && <div className="admin-review-actions">
                      <button className="primary" disabled={busy} onClick={() => void reviewRound(round.round_id, true)}><Check size={15} /> Approve</button>
                      <button className="secondary" disabled={busy} onClick={() => void reviewRound(round.round_id, false)}><X size={15} /> Reject</button>
                    </div>}
                  </article>
                ))}
            </div>
          </>
        )}
    </section>
  );
}
