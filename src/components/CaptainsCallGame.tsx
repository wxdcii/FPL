import { useCallback, useEffect, useRef, useState } from "react";
import { Clock3, Crown, RotateCcw, Trophy } from "lucide-react";
import { supabase } from "../lib/supabase";

type Option = { id: string; playerName: string; clubName: string };
type CurrentRound = {
  questionIndex: number;
  season: string;
  gameweek: number;
  sourceTitle: string;
  sourceUrl: string;
  remainingMs: number;
  options: Option[];
};
type RevealedOption = { optionId: string; playerName: string; points: number };
type AnswerResult = {
  isCorrect: boolean;
  timedOut: boolean;
  scoreAwarded: number;
  totalScore: number;
  streak: number;
  finished: boolean;
  correctPlayerNames: string[];
  actualPoints: RevealedOption[];
};
type Phase = "ready" | "loading" | "question" | "submitting" | "revealed" | "complete" | "error";

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function parseCurrentRound(value: unknown): CurrentRound | null {
  if (!Array.isArray(value) || !isRecord(value[0])) return null;
  const row = value[0];
  if (
    typeof row.question_index !== "number" ||
    typeof row.season !== "string" ||
    typeof row.gameweek !== "number" ||
    typeof row.source_title !== "string" ||
    typeof row.source_url !== "string" ||
    typeof row.remaining_ms !== "number" ||
    !Array.isArray(row.options)
  ) return null;

  const options = row.options.flatMap((item): Option[] => {
    if (!isRecord(item) || typeof item.id !== "string" || typeof item.playerName !== "string" || typeof item.clubName !== "string") return [];
    return [{ id: item.id, playerName: item.playerName, clubName: item.clubName }];
  });
  if (options.length !== 4) return null;

  return {
    questionIndex: row.question_index,
    season: row.season,
    gameweek: row.gameweek,
    sourceTitle: row.source_title,
    sourceUrl: row.source_url,
    remainingMs: Math.max(0, row.remaining_ms),
    options,
  };
}

function parseAnswerResult(value: unknown): AnswerResult | null {
  if (!Array.isArray(value) || !isRecord(value[0])) return null;
  const row = value[0];
  if (
    typeof row.is_correct !== "boolean" ||
    typeof row.timed_out !== "boolean" ||
    typeof row.score_awarded !== "number" ||
    typeof row.total_score !== "number" ||
    typeof row.streak !== "number" ||
    typeof row.finished !== "boolean" ||
    !Array.isArray(row.correct_player_names) ||
    !Array.isArray(row.actual_points)
  ) return null;

  const correctPlayerNames = row.correct_player_names.filter((name): name is string => typeof name === "string");
  const actualPoints = row.actual_points.flatMap((item): RevealedOption[] => {
    if (!isRecord(item) || typeof item.optionId !== "string" || typeof item.playerName !== "string" || typeof item.points !== "number") return [];
    return [{ optionId: item.optionId, playerName: item.playerName, points: item.points }];
  });
  if (actualPoints.length !== 4) return null;

  return {
    isCorrect: row.is_correct,
    timedOut: row.timed_out,
    scoreAwarded: row.score_awarded,
    totalScore: row.total_score,
    streak: row.streak,
    finished: row.finished,
    correctPlayerNames,
    actualPoints,
  };
}

export function CaptainsCallGame({ onComplete }: { onComplete: (score: number) => void }) {
  const [phase, setPhase] = useState<Phase>("ready");
  const [sessionId, setSessionId] = useState("");
  const [current, setCurrent] = useState<CurrentRound | null>(null);
  const [result, setResult] = useState<AnswerResult | null>(null);
  const [deadline, setDeadline] = useState(0);
  const [secondsLeft, setSecondsLeft] = useState(15);
  const [errorMessage, setErrorMessage] = useState("");
  const answerLock = useRef(false);
  const scoreSaved = useRef(false);
  const onCompleteRef = useRef(onComplete);
  onCompleteRef.current = onComplete;

  const loadCurrentRound = useCallback(async (id: string) => {
    if (!supabase) {
      setErrorMessage("Supabase is not configured for this project.");
      setPhase("error");
      return;
    }

    setPhase("loading");
    const { data, error } = await supabase.rpc("fpl_get_current_captain_call_round", { p_session_id: id });
    if (error) {
      setErrorMessage(error.message);
      setPhase("error");
      return;
    }

    const round = parseCurrentRound(data);
    if (!round) {
      setErrorMessage("The server returned an invalid Captain's Call round.");
      setPhase("error");
      return;
    }

    answerLock.current = false;
    setCurrent(round);
    setResult(null);
    setDeadline(Date.now() + round.remainingMs);
    setSecondsLeft(Math.ceil(round.remainingMs / 1000));
    setPhase("question");
  }, []);

  const submitAnswer = useCallback(async (optionId: string | null) => {
    if (!supabase || !sessionId || !current || answerLock.current) return;
    answerLock.current = true;
    setPhase("submitting");

    const { data, error } = await supabase.rpc("fpl_submit_captain_call_answer", {
      p_session_id: sessionId,
      p_option_id: optionId,
    });
    if (error) {
      answerLock.current = false;
      setErrorMessage(error.message);
      setPhase("error");
      return;
    }

    const answer = parseAnswerResult(data);
    if (!answer) {
      answerLock.current = false;
      setErrorMessage("The server returned an invalid answer result.");
      setPhase("error");
      return;
    }

    setResult(answer);
    setPhase("revealed");
    if (answer.finished && !scoreSaved.current) {
      scoreSaved.current = true;
      onCompleteRef.current(answer.totalScore);
    }
  }, [current, sessionId]);

  useEffect(() => {
    if (phase !== "question" || !deadline) return;
    const timer = window.setInterval(() => {
      const remaining = Math.max(0, deadline - Date.now());
      setSecondsLeft(Math.ceil(remaining / 1000));
      if (remaining === 0) {
        window.clearInterval(timer);
        void submitAnswer(null);
      }
    }, 100);
    return () => window.clearInterval(timer);
  }, [deadline, phase, submitAnswer]);

  async function startGame() {
    if (!supabase) {
      setErrorMessage("Supabase is not configured for this project.");
      setPhase("error");
      return;
    }

    setPhase("loading");
    setErrorMessage("");
    setSessionId("");
    setCurrent(null);
    setResult(null);
    scoreSaved.current = false;
    answerLock.current = false;

    const { data, error } = await supabase.rpc("fpl_start_captain_call");
    if (error) {
      setErrorMessage(error.message);
      setPhase("error");
      return;
    }
    if (typeof data !== "string") {
      setErrorMessage("The server did not create a valid Captain's Call session.");
      setPhase("error");
      return;
    }

    setSessionId(data);
    await loadCurrentRound(data);
  }

  if (phase === "ready" || phase === "loading" || phase === "error") {
    return (
      <div className="captains-call-card">
        <div className="captains-call-emblem"><Crown size={24} /></div>
        <span className="eyebrow">FIVE TIMED ROUNDS</span>
        <h2>Captain's Call</h2>
        <p>Pick which of four players earned the most FPL points in a verified historical Gameweek.</p>
        <div className="captains-call-rules">
          <span><Clock3 size={15} /> 15 seconds per round</span>
          <span><Trophy size={15} /> Speed and streak bonuses</span>
        </div>
        {phase === "error" && <div className="captains-call-error" role="alert">{errorMessage}</div>}
        {phase === "error" && errorMessage.includes("five approved") && (
          <p className="captains-call-hint">No invented match data is used. An administrator must import sourced historical stats and approve at least five rounds.</p>
        )}
        <button className="primary" onClick={() => void startGame()} disabled={phase === "loading"}>
          {phase === "loading" ? "Loading verified rounds…" : phase === "error" ? "Try again" : "Start Captain's Call"}
        </button>
      </div>
    );
  }

  if (phase === "complete") {
    const totalScore = result?.totalScore ?? 0;
    return (
      <div className="captains-call-card captains-call-result">
        <div className="captains-call-emblem"><Trophy size={24} /></div>
        <span className="eyebrow">CHALLENGE COMPLETE</span>
        <h2>Final score</h2>
        <strong className="captains-call-score">{totalScore}</strong>
        <p>Points recorded by the server.</p>
        <button className="primary" onClick={() => void startGame()}><RotateCcw size={16} /> Play again</button>
      </div>
    );
  }

  return (
    <div className="captains-call-card">
      {current && (
        <>
          <div className="captains-call-topline">
            <span>ROUND {current.questionIndex} OF 5 · {current.season} · GAMEWEEK {current.gameweek}</span>
            <strong className={secondsLeft <= 5 ? "urgent" : ""}><Clock3 size={15} /> {secondsLeft}s</strong>
          </div>
          <div className="captains-call-meter"><i style={{ width: `${Math.min(100, (secondsLeft / 15) * 100)}%` }} /></div>
          <h2>Who scored the most FPL points?</h2>
          <div className="captains-call-options">
            {current.options.map((option) => {
              const points = result?.actualPoints.find((item) => item.optionId === option.id);
              const correct = result?.correctPlayerNames.includes(option.playerName) ?? false;
              return (
                <button
                  key={option.id}
                  className={result ? correct ? "correct" : "revealed" : ""}
                  disabled={phase !== "question"}
                  onClick={() => void submitAnswer(option.id)}
                >
                  <span><strong>{option.playerName}</strong><small>{option.clubName}</small></span>
                  {points && <b>{points.points} pts</b>}
                </button>
              );
            })}
          </div>
          {result && <p className="captains-call-source">Source: <a href={current.sourceUrl} target="_blank" rel="noreferrer">{current.sourceTitle}</a></p>}
          {phase === "submitting" && <p className="captains-call-status" role="status">Checking your answer…</p>}
          {result && (
            <div className="answer-explanation">
              <strong>{result.timedOut ? "Time's up" : result.isCorrect ? "Correct call" : "Not this time"}</strong>
              <p>{result.correctPlayerNames.length > 1
                ? `It was a tie: ${result.correctPlayerNames.join(" and ")}.`
                : `${result.correctPlayerNames[0]} earned the most points.`}
                {" "}You earned {result.scoreAwarded} points{result.streak > 1 ? ` · ${result.streak} correct in a row` : ""}.</p>
              <button className="primary" onClick={() => result.finished ? setPhase("complete") : void loadCurrentRound(sessionId)}>
                {result.finished ? "View final score" : "Next round"}
              </button>
            </div>
          )}
        </>
      )}
    </div>
  );
}
