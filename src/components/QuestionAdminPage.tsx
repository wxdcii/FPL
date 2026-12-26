import { ChangeEvent, FormEvent, useCallback, useEffect, useState } from "react";
import { Check, Database, ExternalLink, FileUp, HelpCircle, Plus, RefreshCw, Save, ShieldCheck, X } from "lucide-react";
import { supabase, supabaseConfigured } from "../lib/supabase";

type Status = "draft" | "needs_research" | "pending_review" | "approved" | "rejected" | "outdated" | "archived";
type QuestionRecord = {
  id: string; title: string; question_text: string; game_mode: string; category: string; difficulty: string;
  question_type: string; explanation: string | null; season: string | null; gameweek: number | null;
  time_limit: number; status: Status; version: number; options: string[]; answers: { canonical: string; alias: string | null }[];
  clues: string[]; sources: { title: string; url: string; verification_status: string }[];
};
type FormOption = { player_id: string; player_name: string; club: string; gameweeks: { gameweek: number; minutes: number; points: number; goals: number | null; assists: number | null }[] };
type FormRound = { season: string; start_gameweek: number; end_gameweek: number; options: FormOption[] };
type FormReviewRound = { round_id: string; season: string; start_gameweek: number; end_gameweek: number; status: string; source_title: string; source_url: string; created_at: string; options: { player_name: string; club: string; total_points: number; gameweek_breakdown: { gameweek: number; points: number }[] }[] };
type SeasonImport = { job_id: string; source_title: string; source_url: string; status: string; verification_status: string; records_processed: number; created_at: string; review_note: string | null };
type Tab = "questions" | "form-finder" | "season-stats";

const questionDefaults = {
  title: "", question_text: "", game_mode: "trivia", category: "FPL History", difficulty: "medium",
  question_type: "multiple_choice", explanation: "", season: "", gameweek: "", time_limit: "15",
  options: "", answers: "", clues: "", source_title: "", source_url: "", source_notes: "",
};
type QuestionForm = typeof questionDefaults;

function isRecord(value: unknown): value is Record<string, unknown> { return typeof value === "object" && value !== null; }

function parseQuestions(value: unknown): QuestionRecord[] | null {
  if (!Array.isArray(value)) return null;
  const result: QuestionRecord[] = [];
  for (const row of value) {
    if (!isRecord(row) || typeof row.id !== "string" || typeof row.title !== "string" || typeof row.question_text !== "string" ||
        typeof row.game_mode !== "string" || typeof row.category !== "string" || typeof row.difficulty !== "string" ||
        typeof row.question_type !== "string" || typeof row.status !== "string" || !Array.isArray(row.options) ||
        !Array.isArray(row.answers) || !Array.isArray(row.clues) || !Array.isArray(row.sources)) return null;
    const answers = row.answers.flatMap((answer): QuestionRecord["answers"] => isRecord(answer) && typeof answer.canonical === "string"
      ? [{ canonical: answer.canonical, alias: typeof answer.alias === "string" ? answer.alias : null }] : []);
    const sources = row.sources.flatMap((source): QuestionRecord["sources"] => isRecord(source) && typeof source.title === "string" &&
      typeof source.url === "string" && typeof source.verification_status === "string"
      ? [{ title: source.title, url: source.url, verification_status: source.verification_status }] : []);
    result.push({
      id: row.id, title: row.title, question_text: row.question_text, game_mode: row.game_mode,
      category: row.category, difficulty: row.difficulty, question_type: row.question_type,
      explanation: typeof row.explanation === "string" ? row.explanation : null,
      season: typeof row.season === "string" ? row.season : null,
      gameweek: typeof row.gameweek === "number" ? row.gameweek : null,
      time_limit: typeof row.time_limit === "number" ? row.time_limit : 15,
      status: row.status as Status, version: typeof row.version === "number" ? row.version : 1,
      options: row.options.filter((option): option is string => typeof option === "string"), answers,
      clues: row.clues.filter((clue): clue is string => typeof clue === "string"), sources,
    });
  }
  return result;
}

function parseFormRounds(value: unknown): FormReviewRound[] | null {
  if (!Array.isArray(value)) return null;
  return value.flatMap((row): FormReviewRound[] => {
    if (!isRecord(row) || typeof row.round_id !== "string" || typeof row.season !== "string" ||
        typeof row.start_gameweek !== "number" || typeof row.end_gameweek !== "number" || typeof row.status !== "string" ||
        typeof row.source_title !== "string" || typeof row.source_url !== "string" || typeof row.created_at !== "string" ||
        !Array.isArray(row.options)) return [];
    const options = row.options.flatMap((option) => {
      if (!isRecord(option) || typeof option.player_name !== "string" || typeof option.club !== "string" ||
          typeof option.total_points !== "number" || !Array.isArray(option.gameweek_breakdown)) return [];
      const gameweek_breakdown = option.gameweek_breakdown.flatMap((week) => isRecord(week) && typeof week.gameweek === "number" && typeof week.points === "number"
        ? [{ gameweek: week.gameweek, points: week.points }] : []);
      return [{ player_name: option.player_name, club: option.club, total_points: option.total_points, gameweek_breakdown }];
    });
    return options.length === 4 ? [{ round_id: row.round_id, season: row.season, start_gameweek: row.start_gameweek,
      end_gameweek: row.end_gameweek, status: row.status, source_title: row.source_title, source_url: row.source_url,
      created_at: row.created_at, options }] : [];
  });
}

function parseCsv(text: string): FormRound[] {
  const records: string[][] = [];
  let record: string[] = [], field = "", quoted = false;
  const input = text.replace(/^\uFEFF/, "");
  for (let i = 0; i < input.length; i += 1) {
    const char = input[i];
    if (quoted && char === '"' && input[i + 1] === '"') { field += '"'; i += 1; }
    else if (char === '"') quoted = !quoted;
    else if (!quoted && char === ",") { record.push(field); field = ""; }
    else if (!quoted && (char === "\n" || char === "\r")) {
      if (char === "\r" && input[i + 1] === "\n") i += 1;
      record.push(field); if (record.some((cell) => cell.trim())) records.push(record); record = []; field = "";
    } else field += char;
  }
  if (quoted) throw new Error("CSV contains an unclosed quoted field.");
  record.push(field); if (record.some((cell) => cell.trim())) records.push(record);
  if (records.length < 2) throw new Error("CSV needs a header and at least one statistic row.");
  const headers = records[0].map((item) => item.trim().toLowerCase());
  const required = ["season", "start_gameweek", "end_gameweek", "round_key", "player_id", "player_name", "club", "gameweek", "minutes", "points"];
  const indexes = new Map(headers.map((item, index) => [item, index]));
  const missing = required.filter((item) => !indexes.has(item));
  if (missing.length) throw new Error(`CSV is missing columns: ${missing.join(", ")}.`);
  const groups = new Map<string, FormRound>();
  for (const row of records.slice(1)) {
    const get = (key: string) => row[indexes.get(key) ?? -1]?.trim() ?? "";
    const season = get("season"), start = Number(get("start_gameweek")), end = Number(get("end_gameweek"));
    const roundKey = get("round_key"), playerId = get("player_id"), playerName = get("player_name"), club = get("club");
    const gameweek = Number(get("gameweek")), minutes = Number(get("minutes")), points = Number(get("points"));
    const goals = get("goals") === "" ? null : Number(get("goals"));
    const assists = get("assists") === "" ? null : Number(get("assists"));
    if (!season || !roundKey || !playerId || !playerName || !club || !Number.isInteger(start) || !Number.isInteger(end) ||
        !Number.isInteger(gameweek) || !Number.isInteger(minutes) || !Number.isInteger(points) ||
        (goals !== null && !Number.isInteger(goals)) || (assists !== null && !Number.isInteger(assists))) throw new Error("CSV row has invalid season, player, Gameweek, or statistic values.");
    const key = JSON.stringify([season, start, end, roundKey]);
    const round = groups.get(key) ?? { season, start_gameweek: start, end_gameweek: end, options: [] };
    let option = round.options.find((item) => item.player_id === playerId);
    if (!option) { option = { player_id: playerId, player_name: playerName, club, gameweeks: [] }; round.options.push(option); }
    option.gameweeks.push({ gameweek, minutes, points, goals, assists });
    groups.set(key, round);
  }
  return [...groups.values()];
}

function parseImport(text: string, fileName: string): FormRound[] {
  const ext = fileName.toLowerCase().split(".").pop();
  if (ext === "csv") return parseCsv(text);
  if (ext !== "json") throw new Error("Choose a CSV or JSON file.");
  const data: unknown = JSON.parse(text);
  if (!isRecord(data) || !Array.isArray(data.rounds)) throw new Error("JSON must have a top-level rounds array.");
  return data.rounds as FormRound[];
}

function parseSeasonStatsImport(text: string, fileName: string): Record<string, unknown>[] {
  if (fileName.toLowerCase().endsWith(".json")) {
    const data: unknown = JSON.parse(text);
    if (Array.isArray(data)) return data.filter(isRecord);
    if (isRecord(data) && Array.isArray(data.records)) return data.records.filter(isRecord);
    throw new Error("JSON must contain a top-level records array.");
  }
  if (!fileName.toLowerCase().endsWith(".csv")) throw new Error("Choose a CSV or JSON file.");
  const lines = text.replace(/^\uFEFF/, "").split(/\r?\n/).filter((line) => line.trim());
  if (lines.length < 2) throw new Error("CSV needs a header and at least one statistic row.");
  const headers = lines[0].split(",").map((header) => header.trim());
  const required = ["season", "player_id", "player_name"];
  if (required.some((key) => !headers.includes(key))) throw new Error("CSV needs season, player_id, and player_name columns.");
  return lines.slice(1).map((line) => {
    const cells = line.split(",");
    return Object.fromEntries(headers.map((header, index) => [header, cells[index]?.trim() ?? ""]));
  });
}

function parseSeasonImports(value: unknown): SeasonImport[] | null {
  if (!Array.isArray(value)) return null;
  return value.flatMap((row): SeasonImport[] => isRecord(row) && typeof row.job_id === "string" && typeof row.source_title === "string" &&
    typeof row.source_url === "string" && typeof row.status === "string" && typeof row.verification_status === "string" &&
    typeof row.records_processed === "number" && typeof row.created_at === "string"
    ? [{ job_id: row.job_id, source_title: row.source_title, source_url: row.source_url, status: row.status,
      verification_status: row.verification_status, records_processed: row.records_processed, created_at: row.created_at,
      review_note: typeof row.review_note === "string" ? row.review_note : null }] : []);
}

export function QuestionAdminPage({ onAuth }: { onAuth: () => void }) {
  const [access, setAccess] = useState<"checking" | "allowed" | "denied">("checking");
  const [tab, setTab] = useState<Tab>("questions");
  const [questions, setQuestions] = useState<QuestionRecord[]>([]);
  const [formRounds, setFormRounds] = useState<FormReviewRound[]>([]);
  const [seasonImports, setSeasonImports] = useState<SeasonImport[]>([]);
  const [form, setForm] = useState<QuestionForm>(questionDefaults);
  const [editingId, setEditingId] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");
  const [sourceTitle, setSourceTitle] = useState("");
  const [sourceUrl, setSourceUrl] = useState("");

  const loadSeasonImports = useCallback(async () => {
    if (!supabase) return;
    const { data, error: loadError } = await supabase.rpc("fpl_admin_list_season_stats_imports", { p_limit: 200 });
    if (loadError) { setError(loadError.message); return; }
    const parsed = parseSeasonImports(data);
    if (!parsed) { setError("The server returned invalid season-stat import data."); return; }
    setSeasonImports(parsed);
  }, []);

  const loadQuestions = useCallback(async () => {
    if (!supabase) return;
    const { data, error: loadError } = await supabase.rpc("fpl_admin_list_questions", { p_limit: 300 });
    if (loadError) { setError(loadError.message); return; }
    const parsed = parseQuestions(data);
    if (!parsed) { setError("The server returned invalid question management data."); return; }
    setQuestions(parsed);
  }, []);

  const loadFormRounds = useCallback(async () => {
    if (!supabase) return;
    const { data, error: loadError } = await supabase.rpc("fpl_admin_list_form_finder_rounds", { p_limit: 200 });
    if (loadError) { setError(loadError.message); return; }
    const parsed = parseFormRounds(data);
    if (!parsed) { setError("The server returned invalid Form Finder review data."); return; }
    setFormRounds(parsed);
  }, []);

  useEffect(() => {
    let active = true;
    async function checkAccess() {
      if (!supabaseConfigured || !supabase) { if (active) setAccess("denied"); return; }
      const { data: userData, error: userError } = await supabase.auth.getUser();
      if (!active) return;
      if (userError || !userData.user) { if (userError) setError(userError.message); setAccess("denied"); return; }
      const { data, error: profileError } = await supabase.from("fpl_profiles").select("is_admin").eq("id", userData.user.id).maybeSingle();
      if (!active) return;
      if (profileError) { setError(profileError.message); setAccess("denied"); return; }
      if (data?.is_admin !== true) { setAccess("denied"); return; }
      setAccess("allowed");
      await Promise.all([loadQuestions(), loadFormRounds(), loadSeasonImports()]);
    }
    void checkAccess();
    return () => { active = false; };
  }, [loadFormRounds, loadQuestions, loadSeasonImports]);

  function resetForm() { setForm(questionDefaults); setEditingId(""); }
  function editQuestion(question: QuestionRecord) {
    const answerGroups = new Map<string, string[]>();
    for (const item of question.answers) {
      const aliases = answerGroups.get(item.canonical) ?? [];
      if (item.alias && item.alias !== item.canonical) aliases.push(item.alias);
      answerGroups.set(item.canonical, aliases);
    }
    setEditingId(question.id);
    setForm({ title: question.title, question_text: question.question_text, game_mode: question.game_mode,
      category: question.category, difficulty: question.difficulty, question_type: question.question_type,
      explanation: question.explanation ?? "", season: question.season ?? "", gameweek: question.gameweek?.toString() ?? "",
      time_limit: question.time_limit.toString(), options: question.options.join("\n"),
      answers: [...answerGroups.entries()].map(([canonical, aliases]) => [canonical, ...aliases].join("|" )).join("\n"),
      clues: question.clues.join("\n"), source_title: question.sources[0]?.title ?? "", source_url: question.sources[0]?.url ?? "", source_notes: "" });
  }

  async function saveQuestion(event: FormEvent) {
    event.preventDefault();
    if (!supabase) return;
    setBusy(true); setError(""); setMessage("");
    try {
      const source = new URL(form.source_url.trim());
      if (source.protocol !== "https:" || !form.source_title.trim()) throw new Error("Enter a source title and HTTPS URL.");
      const answers = form.answers.split(/\r?\n/).map((line) => line.split("|").map((part) => part.trim())).filter((parts) => parts[0]);
      const payload = {
        ...(editingId ? { id: editingId } : {}), title: form.title, question_text: form.question_text,
        game_mode: form.game_mode, category: form.category, difficulty: form.difficulty, question_type: form.question_type,
        explanation: form.explanation, season: form.season, gameweek: form.gameweek || null, time_limit: Number(form.time_limit),
        options: form.options.split(/\r?\n/).map((line) => line.trim()).filter(Boolean),
        answers: answers.map(([canonical, ...aliases]) => ({ canonical, aliases })),
        clues: form.clues.split(/\r?\n/).map((line) => line.trim()).filter(Boolean),
        sources: [{ title: form.source_title.trim(), url: source.toString(), type: "manual", notes: form.source_notes.trim(), is_primary: true }],
        submit_for_review: true,
      };
      const { error: saveError } = await supabase.rpc("fpl_admin_save_question", { p_payload: payload });
      if (saveError) throw new Error(saveError.message);
      setMessage("Question saved to the review queue. It cannot appear in games until approved.");
      resetForm(); await loadQuestions();
    } catch (cause) { setError(cause instanceof Error ? cause.message : "Question could not be saved."); }
    finally { setBusy(false); }
  }

  async function reviewQuestion(questionId: string, decision: "approved" | "rejected") {
    if (!supabase) return;
    const sourcesVerified = decision === "approved" && window.confirm("Have you opened the listed evidence and verified that it supports the answer?");
    if (decision === "approved" && !sourcesVerified) return;
    setBusy(true); setError(""); setMessage("");
    const { error: reviewError } = await supabase.rpc("fpl_admin_review_question", {
      p_question_id: questionId, p_decision: decision, p_note: null, p_sources_verified: sourcesVerified,
    });
    if (reviewError) setError(reviewError.message);
    else { setMessage(decision === "approved" ? "Question approved for play." : "Question rejected."); await loadQuestions(); }
    setBusy(false);
  }

  async function generateQuestions() {
    if (!supabase) return;
    setBusy(true); setError(""); setMessage("");
    const { data, error: generationError } = await supabase.rpc("fpl_admin_generate_goals_ratio_questions", { p_limit: 100 });
    if (generationError) setError(generationError.message);
    else if (!isRecord(data) || typeof data.candidates_created !== "number") setError("The server returned an invalid generation report.");
    else { setMessage(`Created ${data.candidates_created} statistical question draft${data.candidates_created === 1 ? "" : "s"} from verified season records.`); await loadQuestions(); }
    setBusy(false);
  }

  async function importFormFinder(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0]; event.target.value = "";
    if (!file || !supabase) return;
    setBusy(true); setError(""); setMessage("");
    try {
      const title = sourceTitle.trim(); const url = new URL(sourceUrl.trim());
      if (!title || url.protocol !== "https:") throw new Error("Enter a source title and HTTPS URL before importing.");
      const rounds = parseImport(await file.text(), file.name);
      if (!rounds.length || rounds.length > 50) throw new Error("Import between 1 and 50 rounds at a time.");
      const { data, error: importError } = await supabase.rpc("fpl_admin_import_form_finder_rounds", {
        p_payload: { source_title: title, source_url: url.toString(), rounds },
      });
      if (importError) throw new Error(importError.message);
      if (!isRecord(data) || typeof data.rounds_created !== "number") throw new Error("The server returned an invalid import report.");
      setMessage(`Processed ${String(data.rounds_processed)} rounds; created ${data.rounds_created}. New rounds remain pending review.`);
      await loadFormRounds();
    } catch (cause) { setError(cause instanceof Error ? cause.message : "Import failed."); }
    finally { setBusy(false); }
  }

  async function reviewFormRound(roundId: string, approved: boolean) {
    if (!supabase) return;
    const sourceVerified = approved && window.confirm("Have you checked the source and confirmed it supports every player's Gameweek points?");
    if (approved && !sourceVerified) return;
    setBusy(true); setError(""); setMessage("");
    const { error: reviewError } = await supabase.rpc("fpl_admin_review_form_finder_round", { p_round_id: roundId, p_approved: approved, p_note: null, p_source_verified: sourceVerified });
    if (reviewError) setError(reviewError.message);
    else { setMessage(approved ? "Form Finder round approved." : "Form Finder round rejected."); await loadFormRounds(); }
    setBusy(false);
  }

  async function importSeasonStats(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0]; event.target.value = "";
    if (!file || !supabase) return;
    setBusy(true); setError(""); setMessage("");
    try {
      const title = sourceTitle.trim(); const url = new URL(sourceUrl.trim());
      if (!title || url.protocol !== "https:") throw new Error("Enter a source title and HTTPS URL before importing.");
      const records = parseSeasonStatsImport(await file.text(), file.name);
      if (!records.length || records.length > 20000) throw new Error("Import between 1 and 20,000 player-season records at a time.");
      const { data, error: importError } = await supabase.rpc("fpl_admin_import_player_season_stats", {
        p_payload: { source_title: title, source_url: url.toString(), records },
      });
      if (importError) throw new Error(importError.message);
      if (!isRecord(data) || typeof data.records_processed !== "number") throw new Error("The server returned an invalid import report.");
      setMessage(`Imported ${data.records_processed} player-season records into the review queue.`);
      await loadSeasonImports();
    } catch (cause) { setError(cause instanceof Error ? cause.message : "Season-stat import failed."); }
    finally { setBusy(false); }
  }

  async function reviewSeasonImport(jobId: string, approved: boolean) {
    if (!supabase) return;
    const sourceVerified = approved && window.confirm("Have you checked the cited source and confirmed it supports the imported season statistics?");
    if (approved && !sourceVerified) return;
    setBusy(true); setError(""); setMessage("");
    const { error: reviewError } = await supabase.rpc("fpl_admin_review_season_stats_import", { p_job_id: jobId, p_approved: approved, p_note: null });
    if (reviewError) setError(reviewError.message);
    else { setMessage(approved ? "Season-stat import verified and made available to question generation." : "Season-stat import rejected."); await loadSeasonImports(); }
    setBusy(false);
  }

  if (access === "checking") return <section className="page-container"><div className="admin-notice">Checking administrator access…</div></section>;
  if (access === "denied") return <section className="page-container"><div className="page-title"><span className="eyebrow">QUESTION AND DATA MANAGEMENT</span><h1>Admin control center</h1></div><div className="admin-notice"><ShieldCheck /><h2>Administrator access required</h2><p>{!supabaseConfigured ? "Configure Supabase before opening data administration." : "Sign in with an administrator account to manage questions and historical data."}</p>{supabaseConfigured && <button className="primary" onClick={onAuth}>Sign in</button>}<p className="admin-help">An authorized project owner can set <code>fpl_profiles.is_admin</code> for the account in Supabase.</p>{error && <p className="admin-error" role="alert">{error}</p>}</div></section>;

  const pending = questions.filter((item) => item.status === "pending_review").length;
  const approved = questions.filter((item) => item.status === "approved").length;
  const formPending = formRounds.filter((item) => item.status === "pending_review").length;
  return <section className="page-container">
    <div className="page-title"><span className="eyebrow">VERIFIED FOOTBALL DATA WORKFLOW</span><h1>Admin control center</h1></div>
    <div className="admin-summary">
      <div><HelpCircle /><span>Questions</span><strong>{questions.length}</strong></div>
      <div><ShieldCheck /><span>Approved</span><strong>{approved}</strong></div>
      <div><Database /><span>Waiting review</span><strong>{pending + formPending}</strong></div>
    </div>
    <div className="admin-tabs"><button className={tab === "questions" ? "active" : ""} onClick={() => setTab("questions")}>Question bank</button><button className={tab === "form-finder" ? "active" : ""} onClick={() => setTab("form-finder")}>Form Finder data</button><button className={tab === "season-stats" ? "active" : ""} onClick={() => setTab("season-stats")}>Season statistics</button></div>
    {message && <p className="admin-success" role="status">{message}</p>}{error && <p className="admin-error" role="alert">{error}</p>}
    {tab === "questions" ? <>
      <form className="admin-import-card admin-question-editor" onSubmit={(event) => void saveQuestion(event)}>
        <div className="admin-round-list-heading"><div><span className="eyebrow">{editingId ? "EDIT QUESTION" : "QUESTION AUTHORING"}</span><h2>{editingId ? "Update question" : "Create a sourced question"}</h2></div>{editingId && <button type="button" className="secondary" onClick={resetForm}>Cancel edit</button>}</div>
        <div className="admin-form-grid">
          <label>Title<input required value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
          <label>Game mode<select value={form.game_mode} onChange={(e) => setForm({ ...form, game_mode: e.target.value })}><option value="trivia">FPL Knowledge</option><option value="name-10">Name 10</option><option value="who-am-i">Who Am I?</option><option value="price">Price Is Right</option><option value="higher-lower">Higher or Lower</option><option value="odd-one-out">Odd One Out</option></select></label>
          <label>Category<input required value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })} /></label>
          <label>Difficulty<select value={form.difficulty} onChange={(e) => setForm({ ...form, difficulty: e.target.value })}><option value="easy">Easy</option><option value="medium">Medium</option><option value="hard">Hard</option><option value="expert">Expert</option></select></label>
          <label>Question type<select value={form.question_type} onChange={(e) => setForm({ ...form, question_type: e.target.value })}><option value="multiple_choice">Multiple choice</option><option value="text">Text answer</option><option value="numeric">Numeric answer</option><option value="name_list">Name 10 answer list</option><option value="player_clues">Progressive player clues</option><option value="higher_lower">Higher or lower</option><option value="odd_one_out">Odd one out</option></select></label>
          <label>Time limit, seconds<input type="number" min="1" max="300" value={form.time_limit} onChange={(e) => setForm({ ...form, time_limit: e.target.value })} /></label>
          <label>Season (optional)<input value={form.season} onChange={(e) => setForm({ ...form, season: e.target.value })} /></label>
          <label>Gameweek (optional)<input type="number" min="1" max="38" value={form.gameweek} onChange={(e) => setForm({ ...form, gameweek: e.target.value })} /></label>
        </div>
        <label>Question wording<textarea required rows={3} value={form.question_text} onChange={(e) => setForm({ ...form, question_text: e.target.value })} /></label>
        <label>Explanation<textarea rows={2} value={form.explanation} onChange={(e) => setForm({ ...form, explanation: e.target.value })} /></label>
        <div className="admin-form-grid">
          <label>Options, one per line (four for choice questions)<textarea rows={5} value={form.options} onChange={(e) => setForm({ ...form, options: e.target.value })} /></label>
          <label>Correct answers; one per line. Add aliases with | separators<textarea required rows={5} value={form.answers} onChange={(e) => setForm({ ...form, answers: e.target.value })} placeholder={'Canonical answer|alias\nAnother answer'} /></label>
          <label>Progressive clues, one per line<textarea rows={5} value={form.clues} onChange={(e) => setForm({ ...form, clues: e.target.value })} /></label>
          <div className="admin-source-fields"><label>Source title<input required value={form.source_title} onChange={(e) => setForm({ ...form, source_title: e.target.value })} /></label><label>Source URL<input type="url" required value={form.source_url} onChange={(e) => setForm({ ...form, source_url: e.target.value })} /></label><label>Evidence notes<textarea rows={2} value={form.source_notes} onChange={(e) => setForm({ ...form, source_notes: e.target.value })} /></label></div>
        </div>
        <button className="primary" disabled={busy}><Save size={15} /> {busy ? "Saving…" : "Save to review queue"}</button>
      </form>
      <div className="admin-round-list"><div className="admin-round-list-heading"><h2>Question bank</h2><div><button className="secondary" onClick={() => void generateQuestions()} disabled={busy}><Database size={15} /> Generate from verified stats</button> <button className="secondary" onClick={() => void loadQuestions()} disabled={busy}><RefreshCw size={15} /> Refresh</button></div></div>
        {!questions.length ? <div className="admin-notice">No questions are available to this administrator yet.</div> : questions.map((question) => <article className="admin-round" key={question.id}>
          <div className="admin-round-header"><div><span className="category-pill">{question.game_mode} · {question.difficulty} · v{question.version}</span><strong className={`admin-status ${question.status}`}>{question.status.replace(/_/g, " ")}</strong></div><span>{question.category}</span></div>
          <h3>{question.title}</h3><p>{question.question_text}</p>
          <div className="admin-source-links">{question.sources.map((source) => <a key={`${source.title}-${source.url}`} href={source.url} target="_blank" rel="noreferrer">{source.title} · {source.verification_status} <ExternalLink size={12} /></a>)}</div>
          <div className="admin-review-actions"><button className="secondary" onClick={() => editQuestion(question)} disabled={busy}><Plus size={14} /> Edit</button>{question.status === "pending_review" && <><button className="primary" onClick={() => void reviewQuestion(question.id, "approved")} disabled={busy}><Check size={15} /> Verify and approve</button><button className="secondary" onClick={() => void reviewQuestion(question.id, "rejected")} disabled={busy}><X size={15} /> Reject</button></>}</div>
        </article>)}
      </div>
    </> : tab === "form-finder" ? <>
      <div className="admin-import-card">
        <div><span className="eyebrow">HISTORICAL GAMEWEEK DATA</span><h2>Import Form Finder rounds</h2></div>
        <p>Each player must have actual point rows for every Gameweek in the continuous range. Imported rounds remain unavailable until reviewed.</p>
        <label>Source title<input value={sourceTitle} onChange={(e) => setSourceTitle(e.target.value)} placeholder="Historical FPL dataset" /></label>
        <label>Source URL<input type="url" value={sourceUrl} onChange={(e) => setSourceUrl(e.target.value)} placeholder="https://…" /></label>
        <label className="admin-file-input"><FileUp size={17} /> {busy ? "Importing…" : "Choose CSV or JSON"}<input type="file" accept=".csv,.json,application/json,text/csv" disabled={busy} onChange={(event) => void importFormFinder(event)} /></label>
        <details><summary>Import format</summary>
          <p>JSON contains a rounds array. Each round needs season, start_gameweek, end_gameweek, and four options. Every option has player_id, player_name, club, and a gameweeks array with gameweek, minutes, points, and optional goals/assists.</p>
          <p>CSV columns: <code>season,start_gameweek,end_gameweek,round_key,player_id,player_name,club,gameweek,minutes,points,goals,assists</code>. Group four players and all consecutive Gameweeks with the same round_key.</p>
        </details>
      </div>
      <div className="admin-round-list"><div className="admin-round-list-heading"><h2>Imported round review</h2><button className="secondary" onClick={() => void loadFormRounds()} disabled={busy}><RefreshCw size={15} /> Refresh</button></div>
        {!formRounds.length ? <div className="admin-notice">No Form Finder data imported. Do not add placeholder statistics.</div> : formRounds.map((round) => <article className="admin-round" key={round.round_id}>
          <div className="admin-round-header"><div><span className="category-pill">{round.season} · GW{round.start_gameweek}–{round.end_gameweek}</span><strong className={`admin-status ${round.status}`}>{round.status.replace(/_/g, " ")}</strong></div><a href={round.source_url} target="_blank" rel="noreferrer">{round.source_title} <ExternalLink size={13} /></a></div>
          <div className="admin-round-options">{round.options.map((option) => <div key={option.player_name}><span>{option.player_name}<small>{option.club} · {option.gameweek_breakdown.map((item) => `GW${item.gameweek}: ${item.points}`).join(" · ")}</small></span><b>{option.total_points} pts</b></div>)}</div>
          {round.status === "pending_review" && <div className="admin-review-actions"><button className="primary" disabled={busy} onClick={() => void reviewFormRound(round.round_id, true)}><Check size={15} /> Approve</button><button className="secondary" disabled={busy} onClick={() => void reviewFormRound(round.round_id, false)}><X size={15} /> Reject</button></div>}
        </article>)}
      </div>
    </> : <>
      <div className="admin-import-card">
        <div><span className="eyebrow">SOURCED PLAYER HISTORY</span><h2>Import season statistics</h2></div>
        <p>Records are held for review before statistical question generation can use them. Reimports that match verified player-season data are blocked for a separate correction workflow.</p>
        <label>Source title<input value={sourceTitle} onChange={(e) => setSourceTitle(e.target.value)} placeholder="Official season statistics" /></label>
        <label>Source URL<input type="url" value={sourceUrl} onChange={(e) => setSourceUrl(e.target.value)} placeholder="https://…" /></label>
        <label className="admin-file-input"><FileUp size={17} /> {busy ? "Importing…" : "Choose CSV or JSON"}<input type="file" accept=".csv,.json,application/json,text/csv" disabled={busy} onChange={(event) => void importSeasonStats(event)} /></label>
        <details><summary>Import format</summary><p>JSON contains a <code>records</code> array. Each record needs <code>season</code> in YYYY/YY format, <code>player_id</code>, <code>player_name</code>, and one or more stats such as appearances, starts, minutes, goals, assists, or total_points.</p><p>CSV uses the same field names as its header. Optional blank statistic fields remain unknown, not zero.</p></details>
      </div>
      <div className="admin-round-list"><div className="admin-round-list-heading"><h2>Season-stat import review</h2><button className="secondary" onClick={() => void loadSeasonImports()} disabled={busy}><RefreshCw size={15} /> Refresh</button></div>
        {!seasonImports.length ? <div className="admin-notice">No season-stat imports yet.</div> : seasonImports.map((item) => <article className="admin-round" key={item.job_id}>
          <div className="admin-round-header"><div><span className="category-pill">{item.records_processed} records · {new Date(item.created_at).toLocaleDateString()}</span><strong className={`admin-status ${item.verification_status}`}>{item.verification_status.replace(/_/g, " ")}</strong></div><a href={item.source_url} target="_blank" rel="noreferrer">{item.source_title} <ExternalLink size={13} /></a></div>
          {item.review_note && <p>{item.review_note}</p>}
          {item.verification_status === "pending_review" && <div className="admin-review-actions"><button className="primary" disabled={busy} onClick={() => void reviewSeasonImport(item.job_id, true)}><Check size={15} /> Verify import</button><button className="secondary" disabled={busy} onClick={() => void reviewSeasonImport(item.job_id, false)}><X size={15} /> Reject</button></div>}
        </article>)}
      </div>
    </>}
  </section>;
}
