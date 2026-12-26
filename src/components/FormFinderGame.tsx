import { useCallback, useEffect, useRef, useState } from "react";
import { Clock3, RotateCcw, Trophy } from "lucide-react";
import { supabase } from "../lib/supabase";

type Option = { id: string; playerName: string; clubName: string };
type Breakdown = { gameweek: number; points: number; goals: number | null; assists: number | null };
type RevealedOption = { optionId: string; playerName: string; totalPoints: number; gameweeks: Breakdown[] };
type Round = {
  questionIndex: number;
  season: string;
  startGameweek: number;
  endGameweek: number;
  sourceTitle: string;
  sourceUrl: string;
  remainingMs: number;
  options: Option[];
};
type Result = {
  isCorrect: boolean;
  timedOut: boolean;
  scoreAwarded: number;
  totalScore: number;
  streak: number;
  finished: boolean;
  correctPlayerNames: string[];
  advantage: number;
  actualPoints: RevealedOption[];
};
type Phase = "ready" | "loading" | "question" | "submitting" | "revealed" | "complete" | "error";

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function parseRound(value: unknown): Round | null {
  if (!Array.isArray(value) || !isRecord(value[0])) return null;
  const row = value[0];
  if (typeof row.question_index !== "number" || typeof row.season !== "string" ||
      typeof row.start_gameweek !== "number" || typeof row.end_gameweek !== "number" ||
      typeof row.source_title !== "string" || typeof row.source_url !== "string" ||
      typeof row.remaining_ms !== "number" || !Array.isArray(row.options)) return null;
  const options = row.options.flatMap((item): Option[] => isRecord(item) && typeof item.id === "string" &&
    typeof item.playerName === "string" && typeof item.clubName === "string"
    ? [{ id: item.id, playerName: item.playerName, clubName: item.clubName }] : []);
  if (options.length !== 4) return null;
  return {
    questionIndex: row.question_index,
    season: row.season,
    startGameweek: row.start_gameweek,
    endGameweek: row.end_gameweek,
    sourceTitle: row.source_title,
    sourceUrl: row.source_url,
    remainingMs: Math.max(0, row.remaining_ms),
    options,
  };
}

function parseResult(value: unknown): Result | null {
  if (!Array.isArray(value) || !isRecord(value[0])) return null;
  const row = value[0];
  if (typeof row.is_correct !== "boolean" || typeof row.timed_out !== "boolean" ||
      typeof row.score_awarded !== "number" || typeof row.total_score !== "number" ||
      typeof row.streak !== "number" || typeof row.finished !== "boolean" ||
      typeof row.advantage !== "number" || !Array.isArray(row.correct_player_names) || !Array.isArray(row.actual_points)) return null;
  const actualPoints = row.actual_points.flatMap((item): RevealedOption[] => {
    if (!isRecord(item) || typeof item.optionId !== "string" || typeof item.playerName !== "string" ||
        typeof item.totalPoints !== "number" || !Array.isArray(item.gameweeks)) return [];
    const gameweeks = item.gameweeks.flatMap((week): Breakdown[] => isRecord(week) && typeof week.gameweek === "number" &&
      typeof week.points === "number" && (typeof week.goals === "number" || week.goals === null) &&
      (typeof week.assists === "number" || week.assists === null)
      ? [{ gameweek: week.gameweek, points: week.points, goals: week.goals, assists: week.assists }] : []);
    return [{ optionId: item.optionId, playerName: item.playerName, totalPoints: item.totalPoints, gameweeks }];
  });
  if (actualPoints.length !== 4) return null;
  return {
    isCorrect: row.is_correct,
    timedOut: row.timed_out,
    scoreAwarded: row.score_awarded,
    totalScore: row.total_score,
    streak: row.streak,
    finished: row.finished,
    correctPlayerNames: row.correct_player_names.filter((name): name is string => typeof name === "string"),
    advantage: row.advantage,
    actualPoints,
  };
}

export function FormFinderGame({ onComplete }: { onComplete: (score: number) => void }) {
  const [phase, setPhase] = useState<Phase>("ready");
  const [sessionId, setSessionId] = useState("");
  const [round, setRound] = useState<Round | null>(null);
  const [result, setResult] = useState<Result | null>(null);
  const [deadline, setDeadline] = useState(0);
  const [secondsLeft, setSecondsLeft] = useState(15);
  const [error, setError] = useState("");
  const answerLock = useRef(false);
  const completionLock = useRef(false);
  const onCompleteRef = useRef(onComplete);
  onCompleteRef.current = onComplete;

  const loadRound = useCallback(async (id: string) => {
    if (!supabase) return;
    setPhase("loading");
    const { data, error: loadError } = await supabase.rpc("fpl_get_current_form_finder_round", { p_session_id: id });
    if (loadError) { setError(loadError.message); setPhase("error"); return; }
    const parsed = parseRound(data);
    if (!parsed) { setError("The server returned an invalid Form Finder round."); setPhase("error"); return; }
    answerLock.current = false;
    setRound(parsed);
    setResult(null);
    setDeadline(Date.now() + parsed.remainingMs);
    setSecondsLeft(Math.ceil(parsed.remainingMs / 1000));
    setPhase("question");
  }, []);

  const submit = useCallback(async (optionId: string | null) => {
    if (!supabase || !sessionId || !round || answerLock.current) return;
    answerLock.current = true;
    setPhase("submitting");
    const { data, error: submitError } = await supabase.rpc("fpl_submit_form_finder_answer", {
      p_session_id: sessionId,
      p_option_id: optionId,
    });
    if (submitError) { answerLock.current = false; setError(submitError.message); setPhase("error"); return; }
    const parsed = parseResult(data);
    if (!parsed) { answerLock.current = false; setError("The server returned an invalid result."); setPhase("error"); return; }
    setResult(parsed);
    setPhase("revealed");
    if (parsed.finished && !completionLock.current) {
      completionLock.current = true;
      onCompleteRef.current(parsed.totalScore);
    }
  }, [round, sessionId]);

  useEffect(() => {
    if (phase !== "question" || !deadline) return;
    const timer = window.setInterval(() => {
      const remaining = Math.max(0, deadline - Date.now());
      setSecondsLeft(Math.ceil(remaining / 1000));
      if (remaining <= 0) { window.clearInterval(timer); void submit(null); }
    }, 100);
    return () => window.clearInterval(timer);
  }, [deadline, phase, submit]);

  async function start() {
    if (!supabase) { setError("Supabase is not configured."); setPhase("error"); return; }
    setPhase("loading"); setError(""); setRound(null); setResult(null); setSessionId("");
    answerLock.current = false; completionLock.current = false;
    const { data, error: startError } = await supabase.rpc("fpl_start_form_finder");
    if (startError) { setError(startError.message); setPhase("error"); return; }
    if (typeof data !== "string") { setError("The server did not create a valid Form Finder session."); setPhase("error"); return; }
    setSessionId(data);
    await loadRound(data);
  }

  if (phase === "ready" || phase === "loading" || phase === "error") return <div className="captains-call-card">
    <div className="captains-call-emblem"><Trophy size={24} /></div>
    <span className="eyebrow">FIVE HISTORICAL RUNS</span><h2>Form Finder</h2>
    <p>Pick the player who accumulated the most FPL points across a continuous run of Gameweeks.</p>
    <div className="captains-call-rules"><span><Clock3 size={15} /> 15 seconds per round</span><span><Trophy size={15} /> Server-scored rounds</span></div>
    {phase === "error" && <div className="captains-call-error" role="alert">{error}</div>}
    {phase === "error" && error.toLowerCase().includes("approved") && <p className="captains-call-hint">Form Finder needs five approved historical rounds with complete player totals. Import sourced statistics and approve the records in Data Admin.</p>}
    <button className="primary" onClick={() => void start()} disabled={phase === "loading"}>{phase === "loading" ? "Loading verified runs…" : phase === "error" ? "Try again" : "Start Form Finder"}</button>
  </div>;

  if (phase === "complete") return <div className="captains-call-card captains-call-result">
    <div className="captains-call-emblem"><Trophy size={24} /></div><span className="eyebrow">CHALLENGE COMPLETE</span>
    <h2>Final score</h2><strong className="captains-call-score">{result?.totalScore ?? 0}</strong><p>Points recorded by the server.</p>
    <button className="primary" onClick={() => void start()}><RotateCcw size={16} /> Play again</button>
  </div>;

  return <div className="captains-call-card form-finder-card">
    {round && <>
      <div className="captains-call-topline"><span>ROUND {round.questionIndex} OF 5 · HISTORICAL FPL RUN</span><strong className={secondsLeft <= 5 ? "urgent" : ""}><Clock3 size={15} /> {secondsLeft}s</strong></div>
      <div className="captains-call-meter"><i style={{ width: `${Math.min(100, (secondsLeft / 15) * 100)}%` }} /></div>
      <div className="form-finder-run-banner" aria-label={`${round.season} Gameweeks ${round.startGameweek} through ${round.endGameweek}`}>
        <span>{round.season} SEASON · {round.endGameweek - round.startGameweek + 1} GAMEWEEKS</span>
        <strong>GW{round.startGameweek}<i aria-hidden="true">–</i>{round.endGameweek}</strong>
        <small>Who scored the most FPL points across this run?</small>
      </div>
      <div className="captains-call-options">{round.options.map((option) => {
        const actual = result?.actualPoints.find((item) => item.optionId === option.id);
        const correct = result?.correctPlayerNames.includes(option.playerName) ?? false;
        return <button key={option.id} className={result ? correct ? "correct" : "revealed" : ""} disabled={phase !== "question"} onClick={() => void submit(option.id)}>
          <span><strong>{option.playerName}</strong><small>{option.clubName}</small></span>{actual && <b>{actual.totalPoints} pts</b>}
        </button>;
      })}</div>
      {result && <>
        <p className="captains-call-source">Source: <a href={round.sourceUrl} target="_blank" rel="noreferrer">{round.sourceTitle}</a></p>
        <div className="form-finder-breakdown">{result.actualPoints.map((player) => <div key={player.optionId}>
          <strong>{player.playerName} <span>{player.totalPoints} pts</span></strong>
          <small>{player.gameweeks.map((week) => `GW${week.gameweek}: ${week.points}`).join(" · ")}</small>
          <small>{player.gameweeks.some((week) => week.goals !== null || week.assists !== null)
            ? `Goals ${player.gameweeks.reduce((sum, week) => sum + (week.goals ?? 0), 0)} · Assists ${player.gameweeks.reduce((sum, week) => sum + (week.assists ?? 0), 0)}`
            : "Goals and assists unavailable in this imported dataset"}</small>
        </div>)}</div>
        <div className="answer-explanation"><strong>{result.timedOut ? "Time's up" : result.isCorrect ? "Great call" : "Not this time"}</strong>
          <p>{result.correctPlayerNames.length > 1 ? `It was tied: ${result.correctPlayerNames.join(" and ")}.` : `${result.correctPlayerNames[0]} led by ${result.advantage} points.`} You earned {result.scoreAwarded} points{result.streak > 1 ? ` · ${result.streak} correct in a row` : ""}.</p>
          <button className="primary" onClick={() => result.finished ? setPhase("complete") : void loadRound(sessionId)}>{result.finished ? "View final score" : "Next round"}</button>
        </div>
      </>}
      {phase === "submitting" && <p className="captains-call-status" role="status">Checking the historical totals…</p>}
    </>}
  </div>;
}
