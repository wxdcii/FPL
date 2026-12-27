import { FormEvent, useCallback, useEffect, useRef, useState } from "react";
import { ArrowRight, Check, Clock3, RotateCcw, Trophy, X } from "lucide-react";
import { GameMode } from "../fplData";
import { supabase } from "../lib/supabase";

type Option = { id: string; text: string };
type Clue = { number: number; text: string };
type QuestionRound = {
  questionIndex: number;
  totalRounds: number;
  questionId: string;
  gameMode: string;
  title: string;
  questionText: string;
  questionType: string;
  category: string;
  difficulty: string;
  explanation: string | null;
  timeLimit: number;
  season: string | null;
  gameweek: number | null;
  options: Option[];
  clues: Clue[];
  clueCount: number;
  remainingMs: number;
};
type AnswerResult = {
  isCorrect: boolean;
  timedOut: boolean;
  scoreAwarded: number;
  totalScore: number;
  streak: number;
  finished: boolean;
  correctAnswers: string[];
  explanation: string | null;
};
type Phase = "ready" | "loading" | "question" | "submitting" | "revealed" | "complete" | "error";

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function normalizeAnswer(value: string) {
  return value.toLowerCase().replace(/[^a-z0-9]+/g, "");
}

function parseRound(value: unknown): QuestionRound | null {
  if (!Array.isArray(value) || !isRecord(value[0])) return null;
  const row = value[0];
  if (typeof row.question_index !== "number" || typeof row.total_rounds !== "number" ||
      typeof row.question_id !== "string" || typeof row.game_mode !== "string" ||
      typeof row.title !== "string" || typeof row.question_text !== "string" ||
      typeof row.question_type !== "string" || typeof row.category !== "string" ||
      typeof row.difficulty !== "string" || typeof row.time_limit !== "number" || typeof row.clue_count !== "number" ||
      typeof row.remaining_ms !== "number" || !Array.isArray(row.options) || !Array.isArray(row.clues)) return null;
  const options = row.options.flatMap((item): Option[] => isRecord(item) && typeof item.id === "string" && typeof item.text === "string"
    ? [{ id: item.id, text: item.text }] : []);
  const clues = row.clues.flatMap((item): Clue[] => isRecord(item) && typeof item.number === "number" && typeof item.text === "string"
    ? [{ number: item.number, text: item.text }] : []);
  return {
    questionIndex: row.question_index,
    totalRounds: row.total_rounds,
    questionId: row.question_id,
    gameMode: row.game_mode,
    title: row.title,
    questionText: row.question_text,
    questionType: row.question_type,
    category: row.category,
    difficulty: row.difficulty,
    explanation: typeof row.explanation === "string" ? row.explanation : null,
    timeLimit: row.time_limit,
    season: typeof row.season === "string" ? row.season : null,
    gameweek: typeof row.gameweek === "number" ? row.gameweek : null,
    options,
    clues,
    clueCount: row.clue_count,
    remainingMs: Math.max(0, row.remaining_ms),
  };
}

function parseAnswer(value: unknown): AnswerResult | null {
  if (!Array.isArray(value) || !isRecord(value[0])) return null;
  const row = value[0];
  if (typeof row.is_correct !== "boolean" || typeof row.timed_out !== "boolean" ||
      typeof row.score_awarded !== "number" || typeof row.total_score !== "number" ||
      typeof row.streak !== "number" || typeof row.finished !== "boolean" || !Array.isArray(row.correct_answers)) return null;
  return {
    isCorrect: row.is_correct,
    timedOut: row.timed_out,
    scoreAwarded: row.score_awarded,
    totalScore: row.total_score,
    streak: row.streak,
    finished: row.finished,
    correctAnswers: row.correct_answers.filter((answer): answer is string => typeof answer === "string"),
    explanation: typeof row.explanation === "string" ? row.explanation : null,
  };
}

export function QuestionBankGame({ mode, onComplete }: { mode: GameMode; onComplete: (score: number) => void }) {
  const [phase, setPhase] = useState<Phase>("ready");
  const [sessionId, setSessionId] = useState("");
  const [round, setRound] = useState<QuestionRound | null>(null);
  const [answer, setAnswer] = useState("");
  const [result, setResult] = useState<AnswerResult | null>(null);
  const [deadline, setDeadline] = useState(0);
  const [secondsLeft, setSecondsLeft] = useState(0);
  const [visibleClues, setVisibleClues] = useState(1);
  const [clueSecondsLeft, setClueSecondsLeft] = useState(10);
  const [error, setError] = useState("");
  const [nameTenFeedback, setNameTenFeedback] = useState("");
  const answerLock = useRef(false);
  const completionLock = useRef(false);
  const completeRef = useRef(onComplete);
  completeRef.current = onComplete;

  const loadRound = useCallback(async (id: string) => {
    if (!supabase) return;
    setPhase("loading");
    const { data, error: loadError } = await supabase.rpc("fpl_get_question_round", { p_session_id: id });
    if (loadError) { setError(loadError.message); setPhase("error"); return; }
    const parsed = parseRound(data);
    if (!parsed) { setError("The server returned an invalid question round."); setPhase("error"); return; }
    setRound(parsed);
    setDeadline(Date.now() + parsed.remainingMs);
    setSecondsLeft(Math.ceil(parsed.remainingMs / 1000));
    setAnswer("");
    setResult(null);
    setNameTenFeedback("");
    setVisibleClues(1);
    setClueSecondsLeft(10);
    answerLock.current = false;
    setPhase("question");
  }, []);

  const submit = useCallback(async (submitted: string | string[] | null) => {
    if (!supabase || !sessionId || !round || answerLock.current) return;
    answerLock.current = true;
    setPhase("submitting");
    const { data, error: submitError } = await supabase.rpc("fpl_submit_question_answer", {
      p_session_id: sessionId,
      p_submitted_answer: submitted === null ? null : submitted,
    });
    if (submitError) { answerLock.current = false; setError(submitError.message); setPhase("error"); return; }
    const parsed = parseAnswer(data);
    if (!parsed) { answerLock.current = false; setError("The server returned an invalid answer result."); setPhase("error"); return; }
    if (mode === "name-10" && !parsed.timedOut && parsed.scoreAwarded < 1000) {
      setResult(parsed);
      setNameTenFeedback(parsed.scoreAwarded > 0
        ? `${parsed.correctAnswers.length} accepted so far — keep going.`
        : "Not accepted — keep going.");
      answerLock.current = false;
      setPhase("question");
      return;
    }
    setResult(parsed);
    setPhase("revealed");
    if (parsed.finished && !completionLock.current) {
      completionLock.current = true;
      completeRef.current(parsed.totalScore);
    }
  }, [mode, round, sessionId]);

  const revealClue = useCallback(async () => {
    if (!supabase || !sessionId || phase !== "question") return;
    const { data, error: clueError } = await supabase.rpc("fpl_reveal_question_clue", { p_session_id: sessionId });
    if (clueError) { setError(clueError.message); setPhase("error"); return; }
    if (!Array.isArray(data) || !isRecord(data[0]) || typeof data[0].clue_number !== "number" ||
        typeof data[0].clue_text !== "string" || typeof data[0].total_clues !== "number") {
      setError("The server returned an invalid clue."); setPhase("error"); return;
    }
    const clue = { number: data[0].clue_number, text: data[0].clue_text };
    setRound((current) => current ? { ...current, clues: [...current.clues, clue], clueCount: data[0].total_clues as number } : current);
    setVisibleClues((count) => count + 1);
    setClueSecondsLeft(10);
  }, [phase, sessionId]);

  useEffect(() => {
    if (phase !== "question" || mode !== "who-am-i" || !round || visibleClues >= round.clueCount) return;
    const timer = window.setInterval(() => setClueSecondsLeft((remaining) => Math.max(0, remaining - 1)), 1000);
    return () => window.clearInterval(timer);
  }, [mode, phase, round, visibleClues]);

  useEffect(() => {
    if (phase !== "question" || mode !== "who-am-i" || !round || visibleClues >= round.clueCount) return;
    const timer = window.setTimeout(() => void revealClue(), 10000);
    return () => window.clearTimeout(timer);
  }, [mode, phase, round, visibleClues, revealClue]);

  useEffect(() => {
    if (phase !== "question" || !deadline) return;
    const timer = window.setInterval(() => {
      const remaining = Math.max(0, deadline - Date.now());
      setSecondsLeft(Math.ceil(remaining / 1000));
      if (remaining <= 0) {
        window.clearInterval(timer);
        void submit(null);
      }
    }, 100);
    return () => window.clearInterval(timer);
  }, [deadline, phase, submit]);

  async function start() {
    if (!supabase) { setError("Supabase is not configured."); setPhase("error"); return; }
    setPhase("loading"); setError(""); setRound(null); setResult(null); setSessionId("");
    answerLock.current = false; completionLock.current = false;
    const { data, error: startError } = await supabase.rpc("fpl_start_question_game", { p_game_mode: mode, p_rounds: 5 });
    if (startError) { setError(startError.message); setPhase("error"); return; }
    if (typeof data !== "string") { setError("The server did not create a valid game session."); setPhase("error"); return; }
    setSessionId(data);
    await loadRound(data);
  }

  function submitForm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!answer.trim()) return;
    if (mode === "name-10") {
      const entries = answer.split(/[\n,;]/).map((entry) => entry.trim()).filter(Boolean).slice(0, 10);
      void submit(entries);
    } else void submit(answer.trim());
  }

  if (phase === "ready" || phase === "loading" || phase === "error") {
    return <div className="question-card question-bank-card">
      <span className="eyebrow">CENTRAL VERIFIED QUESTION BANK</span>
      <h2>{mode === "name-10" ? "Name 10" : mode === "who-am-i" ? "Who Am I?" : mode === "price" ? "Price Is Right" : mode === "higher-lower" ? "Higher or Lower" : mode === "odd-one-out" ? "Odd One Out" : "FPL Knowledge"}</h2>
      <p>Questions and scoring come from approved records in the shared database.</p>
      {phase === "error" && <div className="captains-call-error" role="alert">{error}</div>}
      <button className="primary" onClick={() => void start()} disabled={phase === "loading"}>
        {phase === "loading" ? "Loading approved questions…" : phase === "error" ? "Try again" : "Start game"}
      </button>
    </div>;
  }

  if (phase === "complete") return <div className="result-card">
    <span className="result-trophy"><Trophy /></span><span className="eyebrow">CHALLENGE COMPLETE</span>
    <h2>Final score</h2><strong className="result-score">{result?.totalScore ?? 0}</strong><p>Points recorded by the server.</p>
    <button className="primary" onClick={() => void start()}><RotateCcw size={16} /> Play again</button>
  </div>;

  if (!round) return null;
  const isNameTen = mode === "name-10";
  const isWho = mode === "who-am-i";
  const isPrice = mode === "price";
  const isChoice = round.options.length > 0 && !isNameTen && !isWho && !isPrice;
  const revealed = phase === "revealed";
  const nameTenEntries = isNameTen
    ? answer.split(/[\n,;]/).map((entry) => entry.trim()).filter(Boolean).slice(0, 10)
    : [];
  const nameTenCorrectAnswers: (string | null)[] = [];
  if (isNameTen && revealed && result) {
    const matched = new Set<string>();
    for (const entry of nameTenEntries) {
      const canonical = result.correctAnswers.find((correct) => {
        if (normalizeAnswer(correct) === normalizeAnswer(entry)) return true;
        const surname = correct.trim().split(/\s+/).pop() ?? "";
        const surnameMatches = result.correctAnswers.filter((candidate) =>
          normalizeAnswer(candidate.trim().split(/\s+/).pop() ?? "") === normalizeAnswer(surname));
        return surnameMatches.length === 1 && normalizeAnswer(surname) === normalizeAnswer(entry);
      }) ?? null;
      const key = canonical ? normalizeAnswer(canonical) : "";
      if (!canonical || matched.has(key)) nameTenCorrectAnswers.push(null);
      else {
        matched.add(key);
        nameTenCorrectAnswers.push(canonical);
      }
    }
  }
  const nameTenFoundCount = result ? Math.min(10, Math.max(0, Math.round(result.scoreAwarded / 100))) : 0;

  return <div className={isNameTen ? "question-card question-bank-card name-ten-question" : "question-card question-bank-card"}>
    <div className="question-progress"><span>QUESTION {round.questionIndex} OF {round.totalRounds}</span><strong>{secondsLeft}s <Clock3 size={14} /></strong><div><i style={{ width: `${Math.min(100, (secondsLeft / round.timeLimit) * 100)}%` }} /></div></div>
    <span className="category-pill">{round.category} · {round.difficulty}{round.season ? ` · ${round.season}` : ""}{round.gameweek ? ` · GW${round.gameweek}` : ""}</span>
    <h2>{round.questionText}</h2>
    {isNameTen && <div className="name-ten-answer-area">
      <div className="name-ten-answer-grid" aria-label="Ten answer slots">
        {Array.from({ length: 10 }, (_, index) => {
          const entry = nameTenEntries[index];
          const correctAnswer = nameTenCorrectAnswers[index];
          const isWrong = revealed && Boolean(entry) && !correctAnswer;
          const slotClass = correctAnswer ? "name-ten-slot correct" : isWrong ? "name-ten-slot wrong" : entry ? "name-ten-slot pending" : "name-ten-slot";
          const accessibleResult = correctAnswer ? "Correct: " + correctAnswer : isWrong ? "Incorrect answer" : entry ? "Answer entered" : "Empty answer slot";
          return <div key={index} className={slotClass} role="listitem" aria-label={"Answer " + (index + 1) + ": " + accessibleResult}>
            <span className="name-ten-slot-number">{index + 1}</span>
            <span className="name-ten-slot-answer">{correctAnswer || (isWrong ? "Incorrect" : "Premier League player")}</span>
            {revealed && entry && (correctAnswer ? <Check className="name-ten-slot-mark" size={16} aria-label="Correct" /> : <X className="name-ten-slot-mark" size={16} aria-label="Incorrect" />)}
          </div>;
        })}
      </div>
      <p className="name-ten-answer-count" aria-live="polite">{nameTenEntries.length} of 10 answers entered</p>
      {nameTenFeedback && <p className="name-ten-feedback" aria-live="polite">{nameTenFeedback}</p>}
    </div>}
    {isWho && <div className="who-clue-stage">
      <div className="who-clue-meta"><span>CLUE {round.clues[Math.min(visibleClues, round.clues.length) - 1]?.number ?? visibleClues} OF {round.clueCount}</span><strong>{visibleClues < round.clueCount && phase === "question" ? <>NEXT CLUE IN {clueSecondsLeft}s</> : "FINAL CLUE"}<small>{Math.max(20, 100 - (visibleClues - 1) * 20)} POINTS</small></strong></div>
      <div className="clue-list">{round.clues.slice(Math.max(0, visibleClues - 1), visibleClues).map((clue) => <div key={clue.number}><span>{clue.number}</span><p>{clue.text}</p></div>)}</div>
    </div>}
    {isChoice && <div className="option-grid">{round.options.map((option) => <button key={option.id} disabled={phase !== "question"} className={revealed && result?.correctAnswers.some((value) => value.toLowerCase() === option.text.toLowerCase()) ? "correct" : ""} onClick={() => void submit(option.text)}>{option.text}</button>)}</div>}
    {!isChoice && (!isNameTen || !revealed) && <form className={isPrice ? "price-form" : isNameTen ? "name-ten-form" : "guess-form"} onSubmit={submitForm}>
        {isPrice && <span>£</span>}
        {isNameTen ? <textarea aria-label="Enter Premier League player answers" rows={2} value={answer} onChange={(event) => setAnswer(event.target.value)} placeholder="Enter players, separated by commas or new lines" disabled={phase !== "question"} /> :
          <input type={isPrice ? "number" : "text"} step={isPrice ? "0.1" : undefined} value={answer} onChange={(event) => setAnswer(event.target.value)} placeholder={isPrice ? "Price in millions" : "Your answer"} disabled={phase !== "question"} />}
        {isPrice && <span>m</span>}
        <button className="primary" disabled={phase !== "question" || !answer.trim()}>Submit</button>
      </form>}
    {revealed && result && isNameTen ? <div className="answer-explanation name-ten-final-summary">
      <span className={nameTenFoundCount > 0 ? "name-ten-final-mark success" : "name-ten-final-mark miss"} aria-hidden="true">
        {nameTenFoundCount > 0 ? <Check size={19} /> : <X size={19} />}
      </span>
      <div><strong>{nameTenFoundCount} of 10 players found</strong><p>You earned {result.scoreAwarded} points.</p></div>
      <button className="primary" onClick={() => void start()}><RotateCcw size={16} /> Play again</button>
    </div> : revealed && result && <div className="answer-explanation">
      <strong>{result.timedOut ? "Time's up" : result.isCorrect ? "Correct" : "Not quite"}</strong>
      {result.correctAnswers.length > 0 && <p>Accepted answer{result.correctAnswers.length === 1 ? "" : "s"}: {result.correctAnswers.join(", ")}</p>}
      {result.explanation && <p>{result.explanation}</p>}
      <p>You earned {result.scoreAwarded} points{result.streak > 1 ? ` · ${result.streak} in a row` : ""}.</p>
      <button className="primary" onClick={() => result.finished ? setPhase("complete") : void loadRound(sessionId)}>{result.finished ? "View final score" : "Next question"} <ArrowRight size={16} /></button>
    </div>}
  </div>;
}
