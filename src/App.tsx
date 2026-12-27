import { FormEvent, useCallback, useEffect, useRef, useState } from "react";
import type { RealtimeChannel } from "@supabase/supabase-js";
import {
  ArrowLeft, ArrowUpRight, AtSign, BarChart3, Copy, Gauge,
  Goal, HelpCircle, Instagram, LogIn, Mail, Menu, MessageCircle, Music2, Search,
  Trophy, Users, X, Youtube, type LucideIcon,
} from "lucide-react";
import { supabase, supabaseConfigured } from "./lib/supabase";
import { QuestionAdminPage } from "./components/QuestionAdminPage";
import { QuestionBankGame } from "./components/QuestionBankGame";
import { GameMode } from "./fplData";

type View = "home" | "games" | "multiplayer" | "leaderboards" | "profile" | "admin";
type Score = { id: string; mode: string; score: number; date: string; title: string };
type LeaderboardEntry = { rank_position: number; user_id: string; username: string; display_name: string; total_points: number; games_played: number; best_score: number };
type MultiplayerScore = { playerId: string; name: string; score: number; answered: number; finished: boolean };
type RoundSignal = { questionIndex: number; deadline: number };
type MultiplayerQuestion = { question: string; category: string; options: { id: string; text: string }[]; remainingMs: number };
type MultiplayerAnswerResult = { isCorrect: boolean; timedOut: boolean; points: number; totalScore: number; correctAnswer: string; explanation: string };
type QueuePlayer = { queueId: string; name: string; queuedAt: number; status: "searching"; matches?: number; points?: number };
type MatchFound = { queueIds: string[]; roomCode: string; hostId: string; names: Record<string, string> };
const MULTIPLAYER_QUESTION_SECONDS = 15;

function isMultiplayerScore(payload: unknown): payload is MultiplayerScore {
  if (typeof payload !== "object" || payload === null) return false;
  const score = payload as Record<string, unknown>;
  return typeof score.playerId === "string" && typeof score.name === "string" &&
    typeof score.score === "number" && typeof score.answered === "number" &&
    typeof score.finished === "boolean";
}

function isMatchFound(payload: unknown): payload is MatchFound {
  if (typeof payload !== "object" || payload === null) return false;
  const match = payload as Record<string, unknown>;
  return Array.isArray(match.queueIds) && match.queueIds.length === 2 &&
    match.queueIds.every((queueId) => typeof queueId === "string") &&
    typeof match.roomCode === "string" && /^[A-Z0-9]{6}$/.test(match.roomCode) &&
    typeof match.hostId === "string" && match.queueIds.includes(match.hostId) &&
    typeof match.names === "object" && match.names !== null;
}

function isRoundSignal(payload: unknown): payload is RoundSignal {
  if (typeof payload !== "object" || payload === null) return false;
  const signal = payload as Record<string, unknown>;
  return typeof signal.questionIndex === "number" && Number.isInteger(signal.questionIndex) &&
    typeof signal.deadline === "number" && Number.isFinite(signal.deadline);
}

function parseMultiplayerQuestion(value: unknown): MultiplayerQuestion | null {
  if (!Array.isArray(value) || typeof value[0] !== "object" || value[0] === null) return null;
  const row = value[0] as Record<string, unknown>;
  if (typeof row.question_text !== "string" || typeof row.category !== "string" ||
      typeof row.remaining_ms !== "number" || !Array.isArray(row.options)) return null;
  const options = row.options.flatMap((option): MultiplayerQuestion["options"] => {
    if (typeof option !== "object" || option === null) return [];
    const item = option as Record<string, unknown>;
    return typeof item.id === "string" && typeof item.text === "string" ? [{ id: item.id, text: item.text }] : [];
  });
  return options.length === 4 ? { question: row.question_text, category: row.category, options, remainingMs: Math.max(0, row.remaining_ms) } : null;
}

function parseMultiplayerAnswer(value: unknown): MultiplayerAnswerResult | null {
  if (!Array.isArray(value) || typeof value[0] !== "object" || value[0] === null) return null;
  const row = value[0] as Record<string, unknown>;
  if (typeof row.is_correct !== "boolean" || typeof row.timed_out !== "boolean" ||
      typeof row.points_awarded !== "number" || typeof row.total_score !== "number" ||
      typeof row.correct_answer !== "string" || typeof row.explanation !== "string") return null;
  return { isCorrect: row.is_correct, timedOut: row.timed_out, points: row.points_awarded,
    totalScore: row.total_score, correctAnswer: row.correct_answer, explanation: row.explanation };
}

function isQueuePlayer(payload: unknown): payload is QueuePlayer {
  if (typeof payload !== "object" || payload === null) return false;
  const player = payload as Record<string, unknown>;
  return typeof player.queueId === "string" && typeof player.name === "string" &&
    typeof player.queuedAt === "number" && Number.isFinite(player.queuedAt) &&
    player.status === "searching" && player.queuedAt > Date.now() - 30_000;
}

function getMatchRoomCode(playerIds: string[]) {
  const pair = [...playerIds].sort().join(":");
  let hash = 2166136261;
  for (let index = 0; index < pair.length; index += 1) {
    hash = Math.imul(hash ^ pair.charCodeAt(index), 16777619);
  }
  return (hash >>> 0).toString(36).toUpperCase().padStart(6, "0").slice(-6);
}

const gameModes: { id: GameMode; name: string; description: string; duration: string; difficulty: string; icon: typeof Goal }[] = [
  { id: "name-10", name: "Name 10", description: "Name ten verified Premier League players before time runs out.", duration: "60 sec", difficulty: "Expert", icon: HelpCircle },
  { id: "who-am-i", name: "Who Am I?", description: "Identify a Premier League player from progressive clues.", duration: "5 clues", difficulty: "Advanced", icon: Search },
  { id: "price", name: "Price is Right", description: "Guess a player's Fantasy Premier League price.", duration: "3 rounds", difficulty: "Intermediate", icon: Gauge },
  { id: "head-to-head", name: "Head-to-Head", description: "Race a friend through timed FPL and Premier League questions.", duration: "5 × 15 sec", difficulty: "Competitive", icon: Users },
  { id: "higher-lower", name: "Higher or Lower", description: "Compare FPL points and Premier League stats, including per-90 rates.", duration: "Streak", difficulty: "Advanced", icon: Trophy },
];

function readScores(): Score[] {
  try { return JSON.parse(localStorage.getItem("fpl-arena-scores") || "[]"); } catch { return []; }
}

function reportCloudError(message: string, error?: unknown) {
  if (error) console.error("FPL Arena cloud operation failed", error);
  window.dispatchEvent(new CustomEvent("fpl-cloud-error", { detail: message }));
}

function recordLocalScore(mode: string, title: string, score: number) {
  const scores = readScores();
  scores.unshift({ id: crypto.randomUUID(), mode, title, score, date: new Date().toISOString() });
  localStorage.setItem("fpl-arena-scores", JSON.stringify(scores.slice(0, 100)));
  window.dispatchEvent(new Event("fpl-scores"));
}

export default function App() {
  const [view, setView] = useState<View>("home");
  const [game, setGame] = useState<GameMode | null>(null);
  const [menuOpen, setMenuOpen] = useState(false);
  const [authOpen, setAuthOpen] = useState(false);
  const [welcomeOpen, setWelcomeOpen] = useState(false);
  const [scores, setScores] = useState<Score[]>(readScores);
  const [sessionEmail, setSessionEmail] = useState("");
  const [sessionUserId, setSessionUserId] = useState("");
  const [sessionDisplayName, setSessionDisplayName] = useState("");
  const [cloudError, setCloudError] = useState("");

  useEffect(() => {
    const showWelcomeIfNeeded = () => {
      setWelcomeOpen(localStorage.getItem("fpl-arena-welcome-complete") !== "true");
    };
    const refresh = () => setScores(readScores());
    const showCloudError = (event: Event) => {
      const message = (event as CustomEvent<unknown>).detail;
      setCloudError(typeof message === "string" ? message : "A cloud operation failed.");
    };
    window.addEventListener("fpl-scores", refresh);
    window.addEventListener("fpl-cloud-error", showCloudError);
    if (supabase) {
      void supabase.auth.getSession().then(({ data, error }) => {
        if (error) reportCloudError("Could not check your sign-in status.", error);
        else {
          setSessionEmail(data.session?.user.email || "");
          setSessionUserId(data.session?.user.id || "");
          const displayName = data.session?.user.user_metadata?.display_name;
          setSessionDisplayName(typeof displayName === "string" ? displayName : "");
          if (data.session?.user.email) {
            localStorage.setItem("fpl-arena-welcome-complete", "true");
            setWelcomeOpen(false);
          } else showWelcomeIfNeeded();
        }
      }).catch((error: unknown) => {
        reportCloudError("Could not check your sign-in status.", error);
        showWelcomeIfNeeded();
      });
      const { data } = supabase.auth.onAuthStateChange((_event, session) => {
        setSessionEmail(session?.user.email || "");
        setSessionUserId(session?.user.id || "");
        const displayName = session?.user.user_metadata?.display_name;
        setSessionDisplayName(typeof displayName === "string" ? displayName : "");
        setCloudError("");
        if (session?.user.email) {
          localStorage.setItem("fpl-arena-welcome-complete", "true");
          setWelcomeOpen(false);
        } else showWelcomeIfNeeded();
      });
      return () => {
        window.removeEventListener("fpl-scores", refresh);
        window.removeEventListener("fpl-cloud-error", showCloudError);
        data.subscription.unsubscribe();
      };
    }
    showWelcomeIfNeeded();
    return () => {
      window.removeEventListener("fpl-scores", refresh);
      window.removeEventListener("fpl-cloud-error", showCloudError);
    };
  }, []);

  async function signOut() {
    if (!supabase) return;
    const { error } = await supabase.auth.signOut();
    if (error) reportCloudError("Could not sign out. Please try again.", error);
    else navigate("home");
  }

  async function continueAsGuest(name: string) {
    const guestName = name.trim() || "Manager";
    if (!supabase) throw new Error("Online guest profiles need the Supabase connection configured.");
    const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
    if (sessionError) throw new Error(sessionError.message);
    let userId = sessionData.session?.user.id;
    if (userId) {
      const { error: metadataError } = await supabase.auth.updateUser({ data: { display_name: guestName } });
      if (metadataError) throw new Error(metadataError.message);
    } else {
      const { data, error: signInError } = await supabase.auth.signInAnonymously({
        options: { data: { display_name: guestName } },
      });
      if (signInError) throw new Error(signInError.message);
      if (!data.user) throw new Error("Supabase did not create an online guest profile.");
      userId = data.user.id;
    }
    if (!userId) throw new Error("Could not identify your online guest profile.");
    const { data: profile, error: profileError } = await supabase.from("fpl_profiles")
      .update({ display_name: guestName }).eq("id", userId).select("id").maybeSingle();
    if (profileError) throw new Error(profileError.message);
    if (!profile) throw new Error("Your online profile is missing. Please finish the Supabase database setup and try again.");
    localStorage.setItem("fpl-arena-player-name", guestName);
    localStorage.setItem("fpl-arena-welcome-complete", "true");
    setWelcomeOpen(false);
  }

  function dismissWelcome() {
    localStorage.setItem("fpl-arena-welcome-complete", "true");
    setWelcomeOpen(false);
  }

  function navigate(next: View) {
    setView(next); setGame(null); setMenuOpen(false); window.scrollTo({ top: 0 });
  }

  function play(mode: GameMode) {
    if (mode === "head-to-head") {
      setGame(null); setView("multiplayer"); setMenuOpen(false); window.scrollTo({ top: 0 });
      return;
    }
    setGame(mode); setView("games"); setMenuOpen(false); window.scrollTo({ top: 0 });
  }

  return (
    <div className="arena-app">
      <header className="topbar">
        <nav id="main-navigation" className={menuOpen ? "nav open" : "nav"} aria-label="Main navigation">
          {([["home", "Home"], ["leaderboards", "Leaderboards"]] as [View, string][]).map(([key, label]) =>
            <button key={key} className={view === key ? "active" : ""} onClick={() => navigate(key)}>{label}</button>
          )}
          <a className="header-x-link" href="https://x.com/FPLhawamdeh" target="_blank" rel="noreferrer" aria-label="FPLhawamdeh on X" title="X / Twitter"><b>𝕏</b><span>@FPLhawamdeh</span></a>
        </nav>
        <div className="header-actions">
          {sessionUserId
            ? <button className="profile-button" onClick={() => navigate("profile")} aria-label="Open profile">{(sessionEmail || sessionDisplayName || "GM").slice(0, 2).toUpperCase()}</button>
            : <button className="signin-button" onClick={() => setAuthOpen(true)}><LogIn size={15} /> Sign in</button>}
          <button className="menu-button" onClick={() => setMenuOpen(!menuOpen)} aria-label={menuOpen ? "Close navigation menu" : "Open navigation menu"} aria-expanded={menuOpen} aria-controls="main-navigation">{menuOpen ? <X /> : <Menu />}</button>
        </div>
      </header>

      <main>
        {cloudError && <div className="app-alert" role="alert"><span>{cloudError}</span><button className="text-button" onClick={() => setCloudError("")}>Dismiss</button></div>}
        {game ? <GameShell mode={game} onExit={() => setGame(null)} /> :
          view === "home" ? <Home play={play} navigate={navigate} /> :
          view === "games" ? <GamesPage play={play} /> :
          view === "multiplayer" ? <MultiplayerPage userId={sessionUserId} /> :
          view === "leaderboards" ? <LeaderboardPage /> :
          view === "profile" ? <ProfilePage scores={scores} onAuth={() => setAuthOpen(true)} onSignOut={signOut} email={sessionEmail} displayName={sessionDisplayName} /> :
          <QuestionAdminPage onAuth={() => setAuthOpen(true)} />}
      </main>

      {!game && view !== "admin" && view !== "multiplayer" && <>
        <div className="pre-footer-band" aria-hidden="true" />
        <Footer navigate={navigate} play={play} />
      </>}
      {authOpen && <AuthModal onClose={() => setAuthOpen(false)} />}
      {welcomeOpen && !sessionEmail && <WelcomeModal onClose={dismissWelcome} onContinue={continueAsGuest} />}
    </div>
  );
}

function Home({ play, navigate }: { play: (mode: GameMode) => void; navigate: (view: View) => void }) {
  return (
    <>
      <section className="hero home-hero">
        <div className="hero-content home-hero-content">
          <div className="live-pill"><span /> FPL AND PREMIER LEAGUE QUIZ ARENA</div>
          <h1>FPL & PREMIER LEAGUE QUIZZES</h1>
          <p>Take on Fantasy Premier League and Premier League questions, challenge your friends and prove your football knowledge.</p>
          <div className="hero-actions">
            <button className="primary" onClick={() => play("head-to-head")}>Play against an opponent <Users size={17} /></button>
            <button className="secondary" onClick={() => navigate("multiplayer")}>Challenge a friend <Users size={17} /></button>
          </div>
        </div>
      </section>

      <section className="section home-game-section">
        <div className="section-heading"><div><span className="eyebrow">FPL & PREMIER LEAGUE CHALLENGES</span><h2>Choose your quiz</h2></div></div>
        <div className="game-grid">
          {gameModes.map((mode) => {
            const Icon = mode.icon;
            return (
              <button className="game-card" key={mode.id} onClick={() => play(mode.id)}>
                <div className="game-icon"><Icon /></div>
                <div className="game-card-copy"><h3>{mode.name}</h3><p>{mode.description}</p></div>
                <div className="game-card-meta"><span>{mode.difficulty}</span><span>{mode.duration}</span></div>
              </button>
            );
          })}
        </div>
      </section>
    </>
  );
}
function GamesPage({ play }: { play: (mode: GameMode) => void }) {
  return (
    <section className="page-container">
      <div className="page-title"><span className="eyebrow">PRACTICE & COMPETE</span><h1>Game arena</h1></div>
      <div className="game-grid large">
        {gameModes.map((mode) => {
          const Icon = mode.icon;
          return <button className="game-card" key={mode.id} onClick={() => play(mode.id)}><div className="game-icon"><Icon /></div><div className="game-card-copy"><h3>{mode.name}</h3><p>{mode.description}</p></div><div className="game-card-meta"><span>{mode.difficulty}</span><span>{mode.duration}</span></div></button>;
        })}
      </div>
    </section>
  );
}

function MultiplayerPage({ userId }: { userId: string }) {
  const [playerName, setPlayerName] = useState(() => localStorage.getItem("fpl-arena-player-name") || "Manager");
  const [joinCode, setJoinCode] = useState("");
  const [activeRoom, setActiveRoom] = useState("");
  const [isHost, setIsHost] = useState(false);
  const [connection, setConnection] = useState<"idle" | "connecting" | "connected" | "error">("idle");
  const [queueStatus, setQueueStatus] = useState<"idle" | "searching">("idle");
  const [queueCount, setQueueCount] = useState(1);
  const [error, setError] = useState("");
  const [opponent, setOpponent] = useState<MultiplayerScore | null>(null);
  const [matchIntro, setMatchIntro] = useState<{ name: string; matches: number; points: number; countdown: number } | null>(null);
  const [matchMode, setMatchMode] = useState<"private" | "online" | null>(null);
  const [matchmakingSeconds, setMatchmakingSeconds] = useState(0);
  const [gameStarted, setGameStarted] = useState(false);
  const [questionIndex, setQuestionIndex] = useState(0);
  const [selected, setSelected] = useState<string | null>(null);
  const [question, setQuestion] = useState<MultiplayerQuestion | null>(null);
  const [answerResult, setAnswerResult] = useState<MultiplayerAnswerResult | null>(null);
  const [answerBusy, setAnswerBusy] = useState(false);
  const [score, setScore] = useState(0);
  const [lastPoints, setLastPoints] = useState(0);
  const [secondsLeft, setSecondsLeft] = useState(MULTIPLAYER_QUESTION_SECONDS);
  const [roundDeadline, setRoundDeadline] = useState(0);
  const [complete, setComplete] = useState(false);
  const guestPlayerId = useState(() => crypto.randomUUID())[0];
  const playerId = userId || guestPlayerId;
  const channelRef = useRef<RealtimeChannel | null>(null);
  const queueChannelRef = useRef<RealtimeChannel | null>(null);
  const proposedMatchRef = useRef("");
  const matchmakingTimerRef = useRef<number | null>(null);
  const queueId = useState(() => crypto.randomUUID())[0];
  const resolvedQuestionRef = useRef(false);
  const lastAdvancedRoundRef = useRef(-1);
  const scoreRef = useRef(score);
  const scoreSavedRef = useRef(false);
  const autoStartedRef = useRef(false);
  const pendingOpponentRef = useRef<{ name: string; matches: number; points: number } | null>(null);
  scoreRef.current = score;
  const questionCount = 5;
  const loadQuestion = useCallback(async (roomCode: string, index: number, sharedDeadline?: number) => {
    if (!supabase) throw new Error("Multiplayer needs the Supabase connection configured for this app.");
    const { data, error: loadError } = await supabase.rpc("fpl_get_head_to_head_round", {
      p_room_code: roomCode, p_question_index: index,
    });
    if (loadError) throw new Error(loadError.message);
    const parsed = parseMultiplayerQuestion(data);
    if (!parsed) throw new Error("The server returned an invalid approved question.");
    const nextDeadline = sharedDeadline ?? Date.now() + parsed.remainingMs;
    setQuestion(parsed);
    setRoundDeadline(nextDeadline);
    setSecondsLeft(Math.max(0, Math.ceil((nextDeadline - Date.now()) / 1000)));
    setSelected(null);
    setLastPoints(0);
    setAnswerResult(null);
    setAnswerBusy(false);
    resolvedQuestionRef.current = false;
    return nextDeadline;
  }, []);

  useEffect(() => {
    if (queueStatus !== "searching") return;
    const timer = window.setInterval(() => setMatchmakingSeconds((seconds) => seconds + 1), 1000);
    return () => window.clearInterval(timer);
  }, [queueStatus]);
  const sendScore = useCallback((nextScore: MultiplayerScore) => {
    const channel = channelRef.current;
    if (!channel) {
      setError("Your live room connection was lost. Rejoin the room to continue.");
      return;
    }
    void channel.send({ type: "broadcast", event: "player-score", payload: nextScore })
      .then((status) => {
        if (status !== "ok") setError("Your score could not be sent to your opponent. Check the room connection.");
      })
      .catch(() => setError("Your score could not be sent to your opponent. Check the room connection."));
  }, []);

  function beginMatchIntro(roomCode: string, host: boolean, opponentName: string, matches = 0, points = 0) {
    queueChannelRef.current = null;
    proposedMatchRef.current = "";
    setQueueStatus("idle");
    setMatchMode("online");
    pendingOpponentRef.current = { name: opponentName || "Opponent", matches, points };
    setMatchIntro({ name: opponentName || "Opponent", matches, points, countdown: 3 });
    let countdown = 3;
    const countdownTimer = window.setInterval(() => {
      countdown -= 1;
      setMatchIntro((current) => current ? { ...current, countdown: Math.max(0, countdown) } : current);
      if (countdown <= 0) window.clearInterval(countdownTimer);
    }, 1000);
    window.setTimeout(() => {
      setMatchIntro(null);
      connectToRoom(roomCode, host, true);
    }, 3000);
  }

  const submitMultiplayerAnswer = useCallback(async (submitted: string | null) => {
    if (resolvedQuestionRef.current || !supabase || !activeRoom) return;
    resolvedQuestionRef.current = true;
    setAnswerBusy(true);
    setSelected(submitted ?? "__timeout__");
    const { data, error: submitError } = await supabase.rpc("fpl_submit_head_to_head_answer", {
      p_room_code: activeRoom,
      p_question_index: questionIndex,
      p_player_id: playerId,
      p_answer: submitted,
    });
    if (submitError) {
      resolvedQuestionRef.current = false;
      setAnswerBusy(false);
      setError(submitError.message);
      return;
    }
    const result = parseMultiplayerAnswer(data);
    if (!result) {
      resolvedQuestionRef.current = false;
      setAnswerBusy(false);
      setError("The server returned an invalid Head-to-Head answer.");
      return;
    }
    setAnswerResult(result);
    setLastPoints(result.points);
    setScore(result.totalScore);
    setAnswerBusy(false);
    sendScore({ playerId, name: playerName.trim(), score: result.totalScore, answered: questionIndex + 1, finished: false });
  }, [activeRoom, playerId, playerName, questionIndex, sendScore]);

  const advanceRound = useCallback(async (roundIndex: number) => {
    if (lastAdvancedRoundRef.current === roundIndex) return;
    const channel = channelRef.current;
    if (!channel) {
      setError("Your live room connection was lost. Rejoin the room to continue.");
      return;
    }
    lastAdvancedRoundRef.current = roundIndex;
    const nextIndex = roundIndex + 1;
    if (nextIndex >= questionCount) {
      setComplete(true);
      setGameStarted(false);
      sendScore({ playerId, name: playerName.trim(), score: scoreRef.current, answered: questionCount, finished: true });
      void channel.send({ type: "broadcast", event: "match-complete", payload: { questionIndex: nextIndex } })
        .then((status) => {
          if (status !== "ok") setError("The match result could not be sent to your opponent.");
        })
        .catch(() => setError("The match result could not be sent to your opponent."));
      return;
    }

    let deadline: number;
    try { deadline = await loadQuestion(activeRoom, nextIndex); }
    catch (cause) { setError(cause instanceof Error ? cause.message : "Could not load the next question."); return; }
    const signal = { questionIndex: nextIndex, deadline };
    setQuestionIndex(nextIndex);
    void channel.send({ type: "broadcast", event: "round-start", payload: signal })
      .then((status) => {
        if (status !== "ok") setError("The next question could not be synchronized with your opponent.");
      })
      .catch(() => setError("The next question could not be synchronized with your opponent."));
  }, [activeRoom, loadQuestion, playerId, playerName, questionCount, sendScore]);

  useEffect(() => () => {
    void channelRef.current?.unsubscribe();
    void queueChannelRef.current?.unsubscribe();
  }, []);

  useEffect(() => {
    if (!gameStarted || complete || roundDeadline === 0) return;
    const interval = window.setInterval(() => {
      const millisecondsLeft = roundDeadline - Date.now();
      const remaining = Math.max(0, Math.ceil(millisecondsLeft / 1000));
      setSecondsLeft(remaining);
      if (millisecondsLeft <= 0) {
        window.clearInterval(interval);
        if (!resolvedQuestionRef.current) void submitMultiplayerAnswer(null);
        if (isHost) advanceRound(questionIndex);
      }
    }, 100);
    return () => window.clearInterval(interval);
  }, [advanceRound, complete, gameStarted, isHost, questionIndex, roundDeadline, submitMultiplayerAnswer]);

  useEffect(() => {
    if (isHost && gameStarted && !complete && selected !== null && opponent && opponent.answered >= questionIndex + 1) {
      advanceRound(questionIndex);
    }
  }, [advanceRound, complete, gameStarted, isHost, opponent, questionIndex, selected]);

  useEffect(() => {
    if (!complete || scoreSavedRef.current) return;
    scoreSavedRef.current = true;
    recordLocalScore("head-to-head", "Head-to-Head", score);
  }, [complete, score]);

  function connectToRoom(code: string, host: boolean, autoStart = false) {
    void queueChannelRef.current?.unsubscribe();
    queueChannelRef.current = null;
    proposedMatchRef.current = "";
    setQueueStatus("idle");
    if (!supabase) {
      setError("Multiplayer needs the Supabase connection configured for this app.");
      return;
    }
    if (!playerName.trim()) {
      setError("Enter a display name before joining a room.");
      return;
    }

    void channelRef.current?.unsubscribe();
    setError("");
    setConnection("connecting");
    if (autoStart && pendingOpponentRef.current) {
      setOpponent({
        playerId: "opponent",
        name: pendingOpponentRef.current.name,
        score: 0,
        answered: 0,
        finished: false,
      });
    } else setOpponent(null);
    setGameStarted(false);
    setQuestionIndex(0);
    setSelected(null);
    setScore(0);
    setLastPoints(0);
    setSecondsLeft(MULTIPLAYER_QUESTION_SECONDS);
    setRoundDeadline(0);
    setComplete(false);
    resolvedQuestionRef.current = false;
    lastAdvancedRoundRef.current = -1;
    scoreSavedRef.current = false;
    autoStartedRef.current = false;
    setActiveRoom(code);
    setMatchMode(autoStart ? "online" : "private");
    setIsHost(host);

    const channel = supabase.channel(`fpl-arena:${code}`, {
      config: { broadcast: { self: false }, presence: { key: playerId } },
    });
    channelRef.current = channel;
    channel
      .on("presence", { event: "sync" }, () => {
        const other = Object.values(channel.presenceState<{ playerId: string; name?: string }>()).flat()
          .find((presence) => presence.playerId !== playerId);
        if (!other) {
          setOpponent((current) => current ? { ...current, answered: current.answered, finished: current.finished } : current);
          return;
        }
        setOpponent((current) => ({
          playerId: String(other.playerId),
          name: typeof other.name === "string" ? other.name : "Opponent",
          score: current && current.playerId === other.playerId ? current.score : 0,
          answered: current && current.playerId === other.playerId ? current.answered : 0,
          finished: current && current.playerId === other.playerId ? current.finished : false,
        }));
      })
      .on("broadcast", { event: "player-score" }, ({ payload }) => {
        if (!isMultiplayerScore(payload) || payload.playerId === playerId || !supabase) return;
        void supabase.rpc("fpl_get_head_to_head_score", { p_room_code: code, p_player_id: payload.playerId })
          .then(({ data, error: scoreError }) => {
            if (scoreError) { setError(scoreError.message); return; }
            if (!Array.isArray(data) || typeof data[0] !== "object" || data[0] === null) return;
            const row = data[0] as Record<string, unknown>;
            if (typeof row.total_score !== "number" || typeof row.answered !== "number" || typeof row.finished !== "boolean") return;
            setOpponent({ ...payload, score: row.total_score, answered: row.answered, finished: row.finished });
          });
      })
      .on("broadcast", { event: "game-start" }, ({ payload }) => {
        if (!isRoundSignal(payload) || payload.questionIndex !== 0) return;
        lastAdvancedRoundRef.current = -1;
        setQuestionIndex(0);
        void loadQuestion(code, 0, payload.deadline).then(() => setGameStarted(true))
          .catch((cause: unknown) => setError(cause instanceof Error ? cause.message : "Could not load the match question."));
      })
      .on("broadcast", { event: "round-start" }, ({ payload }) => {
        if (!isRoundSignal(payload) || payload.questionIndex <= 0 || payload.questionIndex >= questionCount) return;
        setQuestionIndex(payload.questionIndex);
        void loadQuestion(code, payload.questionIndex, payload.deadline)
          .catch((cause: unknown) => setError(cause instanceof Error ? cause.message : "Could not load the match question."));
      })
      .on("broadcast", { event: "match-complete" }, () => {
        setComplete(true);
        setGameStarted(false);
      })
      .subscribe((status) => {
        if (status === "SUBSCRIBED") {
          void channel.track({ playerId, name: playerName.trim(), role: host ? "host" : "guest" })
            .then((result) => {
              if (result === "ok") setConnection("connected");
              else setConnection("connected");
            })
            .catch(() => setConnection("connected"));
          if (autoStart && !autoStartedRef.current) {
            autoStartedRef.current = true;
            void (async () => {
              try {
                if (host) {
                  const deadline = await loadQuestion(code, 0);
                  lastAdvancedRoundRef.current = -1;
                  resolvedQuestionRef.current = false;
                  scoreSavedRef.current = false;
                  setQuestionIndex(0);
                  setSelected(null);
                  setScore(0);
                  setComplete(false);
                  setGameStarted(true);
                  void channel.send({ type: "broadcast", event: "game-start", payload: { questionIndex: 0, deadline } });
                } else {
                  window.setTimeout(() => {
                    if (!gameStarted) {
                      void (async () => {
                        try {
                          await loadQuestion(code, 0);
                          setGameStarted(true);
                        } catch (cause) {
                          setError(cause instanceof Error ? cause.message : "Could not prepare approved match questions.");
                        }
                      })();
                    }
                  }, 3000);
                }
              } catch (cause) {
                setError(cause instanceof Error ? cause.message : "Could not prepare approved match questions.");
              }
            })();
          }
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
          setConnection("connected");
          if (autoStart && !autoStartedRef.current) {
            autoStartedRef.current = true;
            void (async () => {
              try {
                await loadQuestion(code, 0);
                setGameStarted(true);
              } catch (cause) {
                setError(cause instanceof Error ? cause.message : "Could not prepare approved match questions.");
              }
            })();
          }
        }
      });
  }

  function createRoom() {
    const alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    const randomValues = crypto.getRandomValues(new Uint32Array(6));
    const code = Array.from(randomValues, (value) => alphabet[value % alphabet.length]).join("");
    connectToRoom(code, true);
  }

  function joinRoom() {
    const code = joinCode.trim().toUpperCase();
    if (!/^[A-Z0-9]{6}$/.test(code)) {
      setError("Room codes must be six letters or numbers.");
      return;
    }
    connectToRoom(code, false);
  }

  function searchForOpponent() {
    if (!supabase) {
      setError("Online matchmaking needs the Supabase connection configured for this app.");
      return;
    }
    if (!playerName.trim()) {
      setError("Enter a display name before searching.");
      return;
    }
    setError("");
    setQueueCount(1);
    setQueueStatus("searching");
    setMatchmakingSeconds(0);
    proposedMatchRef.current = "";
    let cancelled = false;
    const poll = async () => {
      if (cancelled) return;
      const { data, error: joinError } = await supabase.rpc("fpl_matchmaking_join", {
        p_queue_id: queueId,
        p_name: playerName.trim(),
        p_matches: 0,
        p_points: 0,
      });
      if (joinError) { setError(joinError.message); return; }
      if (!isRecord(data) || data.matched !== true) {
        setQueueCount(typeof data === "object" && data && typeof (data as Record<string, unknown>).queue_count === "number" ? (data as Record<string, unknown>).queue_count as number : 1);
        return;
      }
      cancelled = true;
      if (matchmakingTimerRef.current !== null) window.clearInterval(matchmakingTimerRef.current);
      matchmakingTimerRef.current = null;
      const partnerQueueId = data.partner_queue_id;
      const partnerName = typeof data.partner_name === "string" ? data.partner_name : "Opponent";
      const roomCode = typeof data.room_code === "string" ? data.room_code : getMatchRoomCode([queueId, String(partnerQueueId ?? "")]);
      beginMatchIntro(roomCode, data.host_id === queueId, partnerName, typeof data.partner_matches === "number" ? data.partner_matches : 0, typeof data.partner_points === "number" ? data.partner_points : 0);
    };
    void poll();
    matchmakingTimerRef.current = window.setInterval(() => void poll(), 700);
  }

  function cancelSearch() {
    void supabase?.rpc("fpl_matchmaking_cancel", { p_queue_id: queueId });
    if (matchmakingTimerRef.current !== null) window.clearInterval(matchmakingTimerRef.current);
    matchmakingTimerRef.current = null;
    queueChannelRef.current = null;
    proposedMatchRef.current = "";
    setQueueStatus("idle");
    setMatchmakingSeconds(0);
  }

  function chooseAnswer(option: string) {
    if (selected !== null || resolvedQuestionRef.current) return;
    void submitMultiplayerAnswer(option);
  }

  async function copyRoomCode() {
    try {
      await navigator.clipboard.writeText(activeRoom);
    } catch {
      setError("Could not copy the room code. Select and copy it manually.");
    }
  }

  async function startMatch() {
    const channel = channelRef.current;
    if (!channel || !opponent) return;
    let deadline: number;
    try { deadline = await loadQuestion(activeRoom, 0); }
    catch (cause) { setError(cause instanceof Error ? cause.message : "Could not prepare approved match questions."); return; }
    const signal = { questionIndex: 0, deadline };
    void channel.send({ type: "broadcast", event: "game-start", payload: signal })
      .then((status) => {
        if (status === "ok") {
          lastAdvancedRoundRef.current = -1;
          resolvedQuestionRef.current = false;
          scoreSavedRef.current = false;
          setQuestionIndex(0);
          setSelected(null);
          setScore(0);
          setComplete(false);
          setGameStarted(true);
        }
        else setError("Could not start the match. Check the room connection.");
      })
      .catch(() => setError("Could not start the match. Check the room connection."));
  }

  function leaveRoom() {
    void channelRef.current?.unsubscribe();
    channelRef.current = null;
    setActiveRoom("");
    setConnection("idle");
    setQueueStatus("idle");
    setMatchMode(null);
    setOpponent(null);
    setGameStarted(false);
    setError("");
  }

  return (
    <section className="page-container">
      {queueStatus === "searching" && !matchIntro && <div className="match-search-overlay" role="status" aria-live="polite">
        <div className="match-search-pattern">
          <h2 dir="rtl">بنذورّ علي منافس<span>...</span></h2>
          <p dir="rtl">إنت بمثل المعّرق، بندورّ علي لاعِب من أي محافظة، حتى محافظتك.</p>
          <button type="button" className="match-search-cancel" onClick={cancelSearch} dir="rtl">إلغاء الانتظار</button>
        </div>
      </div>}
      {matchIntro && <div className="match-intro-overlay" role="status" aria-live="polite">
        <div className="match-found-reference">
          <div className="match-found-header">
            <div><span>{playerName.trim() || "You"}</span><strong>Matches {0}</strong></div>
            <strong className="match-found-vs">VS</strong>
            <div><span>{matchIntro.name}</span><strong>Matches {matchIntro.matches}</strong></div>
          </div>
          <div className="match-found-stats">
            <div><strong>{0}</strong><span>Overall points</span></div>
            <div><strong>{matchIntro.points}</strong><span>Overall points</span></div>
          </div>
          <div className="match-found-countdown">
            <strong>{matchIntro.countdown || "0"}</strong>
            <span>Match starts in</span>
          </div>
        </div>
      </div>}
      {!gameStarted && <><div className="page-title"><span className="eyebrow">REAL-TIME COMPETITION</span><h1>Head-to-head</h1></div>
      <label className="multiplayer-name">Your display name<input value={playerName} maxLength={24} disabled={Boolean(activeRoom)} onChange={(event) => { setPlayerName(event.target.value); localStorage.setItem("fpl-arena-player-name", event.target.value); }} /></label></>}
      {error && <p className="multiplayer-error" role="alert">{error}</p>}
      {!activeRoom ? <>
        <div className="matchmaking-panel">
          <div className="matchmaking-copy"><span className="room-icon"><Search /></span><div><h2>Find an opponent online</h2><p>We’ll match you with the next manager looking for a game.</p></div></div>
          {queueStatus === "searching" ? <div className="matchmaking-actions"><span className="searching-indicator"><i /> Searching for an opponent… <small>{queueCount} {queueCount === 1 ? "manager" : "managers"} in queue</small></span><button className="secondary" onClick={cancelSearch}>Cancel search</button></div> : <button className="primary" onClick={searchForOpponent}>Find opponent</button>}
        </div>
        <div className="room-divider"><span>OR USE A ROOM CODE</span></div>
        <div className="room-layout">
        <div className="room-panel">
          <span className="room-icon"><Users /></span><h2>Create a private room</h2><p>Open a live match and share its code with a friend.</p>
          <button className="primary" onClick={createRoom} disabled={connection === "connecting" || queueStatus === "searching"}>Create room</button>
        </div>
        <div className="room-panel">
          <span className="room-icon"><ArrowLeft /></span><h2>Join a room</h2><p>Enter the six-character code from your opponent.</p>
          <div className="join-row"><input aria-label="Room code" value={joinCode} onChange={(event) => setJoinCode(event.target.value.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 6))} placeholder="ROOM CODE" maxLength={6} /><button className="secondary" disabled={joinCode.length !== 6 || connection === "connecting" || queueStatus === "searching"} onClick={joinRoom}>Join</button></div>
        </div>
      </div>
      </> : <div className={gameStarted ? "multiplayer-room in-match" : "multiplayer-room"}>
        {matchMode === "private" && !gameStarted && <div className="multiplayer-room-top">
          <div><span className={`connection-indicator ${connection}`}>{connection === "connected" ? "LIVE" : connection === "connecting" ? "CONNECTING" : "DISCONNECTED"}</span><h2>Room {activeRoom}</h2></div>
          <button className="secondary" onClick={copyRoomCode}><Copy size={16} /> Copy invite code</button>
          <button className="text-button" onClick={leaveRoom}>Leave</button>
        </div>}
        {!gameStarted && matchMode === "private" ? <div className="multiplayer-lobby">
          <div className="players-ready">
            <div><span>{playerName.trim() || "You"}{isHost ? " · HOST" : ""}</span><b>{connection === "connected" ? "Ready" : "Connecting…"}</b></div><i>VS</i>
            <div><span>{opponent?.name || "OPPONENT"}</span><b className={opponent ? "" : "waiting"}>{opponent ? "Ready" : "Waiting to join"}</b></div>
          </div>
          <p>Share the code with your friend. Both players need to keep this page open.</p>
          <p>Scoring: correct answers start at 100 and lose 6 points per second (94 at 1 second, 70 at 5). Incorrect answers and timeouts earn 0.</p>
          {isHost ? <button className="primary" disabled={!opponent || connection !== "connected"} onClick={startMatch}>Start match</button> : <p className="lobby-hint">The host will start the match when you are both ready.</p>}
        </div> : !gameStarted && matchMode === "online" ? null : complete ? <div className="match-result">
          <div className="match-result-trophy">🏆</div>
          <h2>{score > (opponent?.score ?? 0) ? "You won the match!" : score === (opponent?.score ?? 0) ? "It's a draw!" : "Good game!"}</h2>
          <p>{opponent?.finished ? "Match complete" : "Waiting for opponent"} · <strong>{score} - {opponent?.score ?? 0}</strong></p>
          <div className="match-result-summary">
            <div><span>Player</span><strong>{playerName.trim() || "You"}</strong></div>
            <div><span>Score</span><strong>{score}</strong></div>
            <div><span>Opponent</span><strong>{opponent?.name || "Opponent"}</strong></div>
          </div>
          <div className="match-arena-actions" aria-label="Match reactions">
            <button type="button">🔔</button><button type="button">♥</button><button type="button">😵‍💫</button><button type="button">🔥</button><button type="button">👏</button>
          </div>
          <h3>Challenge your friends?</h3>
          <div className="match-result-actions">
            <button type="button" className="secondary" onClick={leaveRoom}>Leave</button>
            <button type="button" className="primary" onClick={() => void startMatch()}>Challenge again</button>
          </div>
          <button type="button" className="secondary match-result-wide" onClick={() => startMatch()}>Restart match</button>
          <button type="button" className="secondary match-result-wide" onClick={copyRoomCode}>Share invite</button>
        </div> : <div className="multiplayer-game">
          <div className="match-arena-header">
            <div className="match-arena-player"><span>You</span><strong>{score}</strong></div>
            <div className="match-arena-versus"><span>Opponent</span><strong>{opponent?.name || "Finding…"}</strong></div>
            <div className="match-arena-player opponent"><span>Opponent score</span><strong>{opponent?.score ?? 0}</strong></div>
          </div>
          <div className="match-arena-progress">
            <span>QUESTION {questionIndex + 1} OF {questionCount}</span>
            <strong role="timer" aria-label={`${secondsLeft} seconds remaining`}>{secondsLeft}s</strong>
            <div><i style={{ width: `${((questionIndex + 1) / questionCount) * 100}%` }} /></div>
          </div>
          <div className="match-arena-question">
            {question ? <><span className="category-pill">{question.category}</span><h2>{question.question}</h2>
            <div className="option-grid">{question.options.map((option) => <button key={option.id} className={answerResult ? option.text === answerResult.correctAnswer ? "correct" : option.text === selected ? "incorrect" : "" : ""} onClick={() => chooseAnswer(option.text)} disabled={selected !== null || answerBusy}>{option.text}</button>)}</div></> : <p role="status">Loading this approved question…</p>}
            {answerBusy && <p className="multiplayer-result-note" role="status">Checking your answer…</p>}
            {selected && answerResult && <div className="answer-explanation">
              <strong>{answerResult.timedOut ? "Time's up · +0 points" : answerResult.isCorrect ? `Correct · +${lastPoints} points` : "Not quite · +0 points"}</strong>
              <p>{answerResult.explanation}</p>
              <p>{opponent && opponent.answered >= questionIndex + 1 ? "Both answers are in. Moving to the next question…" : "Waiting for your opponent to answer, or for the timer to end."}</p>
            </div>}
          </div>
          <div className="match-arena-actions" aria-label="Match reactions">
            <button type="button" aria-label="Notifications">🔔</button>
            <button type="button" aria-label="Heart">♥</button>
            <button type="button" aria-label="Laugh">😵‍💫</button>
            <button type="button" aria-label="Celebrate">🔥</button>
            <button type="button" aria-label="Applause">👏</button>
            <button type="button" className="match-arena-send" disabled={selected !== null || answerBusy}>{answerBusy ? "Checking…" : "Send"}</button>
          </div>
        </div>}
      </div>}
    </section>
  );
}

function isLeaderboardEntry(value: unknown): value is LeaderboardEntry {
  if (typeof value !== "object" || value === null) return false;
  const entry = value as Record<string, unknown>;
  return Number.isInteger(entry.rank_position) && typeof entry.user_id === "string" &&
    typeof entry.username === "string" && typeof entry.display_name === "string" &&
    Number.isInteger(entry.total_points) && Number.isInteger(entry.games_played) &&
    Number.isInteger(entry.best_score);
}

function LeaderboardPage() {
  const [entries, setEntries] = useState<LeaderboardEntry[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [refreshKey, setRefreshKey] = useState(0);
  const [signedIn, setSignedIn] = useState<boolean | null>(null);

  useEffect(() => {
    async function checkSession() {
      if (!supabase) { setSignedIn(false); return; }
      const { data } = await supabase.auth.getSession();
      const user = data.session?.user;
      const metadata = user?.app_metadata as Record<string, unknown> | undefined;
      const anonymous = Boolean((user as unknown as { is_anonymous?: boolean })?.is_anonymous ||
        metadata?.provider === "anonymous");
      setSignedIn(Boolean(user && !anonymous));
    }
    void checkSession();
  }, [refreshKey]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError("");

    async function loadLeaderboard() {
      if (!supabase) {
        setError("Online leaderboards need the Supabase connection configured.");
        setLoading(false);
        return;
      }

      try {
        const { data, error: queryError } = await supabase.rpc("fpl_get_leaderboard", { p_limit: 50 });
        if (queryError) throw queryError;
        if (!Array.isArray(data) || !data.every(isLeaderboardEntry)) {
          throw new Error("The leaderboard returned data in an unexpected format.");
        }
        if (active) setEntries(data);
      } catch (loadError) {
        console.error("Could not load FPL Arena leaderboard", loadError);
        if (active) setError("Could not load the online leaderboard. Check the database setup and try again.");
      } finally {
        if (active) setLoading(false);
      }
    }

    void loadLeaderboard();
    return () => { active = false; };
  }, [refreshKey]);

  return (
    <section className="page-container">
      <div className="page-title"><span className="eyebrow">HEAD-TO-HEAD RANKINGS</span><h1>Head-to-Head leaderboard</h1></div>
      <div className="leaderboard">
        <div className="leaderboard-header"><span>Rank</span><span>Player · matches played</span><span>Points</span></div>
        {!loading && signedIn !== true && <div className="leaderboard-signin-note"><span>Guest mode</span><p>Only signed-in, non-anonymous accounts can appear on the leaderboard.</p></div>}
        {loading ? <div className="empty-leaderboard"><p>Loading online rankings…</p></div> :
          error ? <div className="empty-leaderboard"><Trophy /><h3>Leaderboard unavailable</h3><p>{error}</p><button className="secondary" onClick={() => setRefreshKey((key) => key + 1)}>Try again</button></div> :
          entries.length ? entries.map((entry) => <div className="leaderboard-row" key={entry.user_id}><strong>#{entry.rank_position}</strong><span><b>{entry.display_name}</b><small>@{entry.username} · {entry.games_played} {entry.games_played === 1 ? "match played" : "matches played"}</small></span><b>{entry.total_points}</b></div>) :
            <div className="empty-leaderboard"><Trophy /><h3>No Head-to-Head scores yet</h3><p>Signed-in players will appear here after a multiplayer match.</p></div>}
      </div>
    </section>
  );
}

function ProfilePage({ scores, onAuth, onSignOut, email, displayName }: { scores: Score[]; onAuth: () => void; onSignOut: () => void; email: string; displayName: string }) {
  const total = scores.reduce((sum, score) => sum + score.score, 0);
  const signedInName = email ? email.split("@")[0] : displayName || "Guest manager";
  return (
    <section className="page-container profile-page">
      <div className="profile-hero"><div className="large-avatar">{signedInName.slice(0, 2).toUpperCase()}</div><div><span className="eyebrow">FPL ARENA MANAGER</span><h1>{signedInName}</h1><p>{email || (displayName ? "Guest profile · Head-to-Head leaderboard enabled" : "Sign in to save your profile")}</p></div>{email || displayName ? <button className="secondary" onClick={onSignOut}>Sign out</button> : <button className="primary" onClick={onAuth}><LogIn size={16} /> Sign in</button>}</div>
      <div className="profile-stats"><div><span>Games played</span><strong>{scores.length}</strong></div><div><span>Total score</span><strong>{total}</strong></div><div><span>Personal best</span><strong>{scores[0]?.score ?? 0}</strong></div></div>
      <div className="recent-results"><div className="section-heading"><h2>Recent results</h2></div>{scores.length ? scores.slice(0, 8).map((score) => <div className="result-row" key={score.id}><span>{score.title}</span><b>{score.score}</b><small>{new Date(score.date).toLocaleDateString()}</small></div>) : <div className="empty-leaderboard"><BarChart3 /><h3>No results recorded</h3></div>}</div>
    </section>
  );
}

function GameShell({ mode, onExit }: { mode: GameMode; onExit: () => void }) {
  const meta = gameModes.find((item) => item.id === mode)!;
  return (
    <section className="game-shell">
      <button className="game-back" onClick={onExit}><ArrowLeft size={16} /> Exit game</button>
      <div className="game-heading"><span>{meta.name}</span><h1>{meta.description}</h1></div>
      <QuestionBankGame mode={mode} onComplete={(score) => recordLocalScore(mode, meta.name, score)} />
    </section>
  );
}
function AuthModal({ onClose }: { onClose: () => void }) {
  const [mode, setMode] = useState<"signin" | "signup">("signin");
  const [displayName, setDisplayName] = useState("");
  const [username, setUsername] = useState("");
  const [gender, setGender] = useState("Female");
  const [country, setCountry] = useState("");
  const [avatar, setAvatar] = useState("🧕🏻");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [message, setMessage] = useState("");
  const [submitting, setSubmitting] = useState(false);

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!supabaseConfigured || !supabase) { setMessage("Supabase credentials are not configured."); return; }
    setSubmitting(true);
    setMessage("");
    try {
      if (mode === "signup") {
        const { data, error } = await supabase.auth.signUp({
          email: email.trim(),
          password,
          options: {
            data: {
              display_name: displayName.trim(),
              username: username.trim().replace(/^@/, "").toLowerCase(),
              gender,
              country: country.trim(),
              avatar,
            },
            emailRedirectTo: window.location.origin,
          },
        });
        if (error) { setMessage(error.message); return; }
        if (data.session) onClose();
        else setMessage("Account created. Check your email to confirm it, then sign in.");
      } else {
        const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
        if (error) { setMessage(error.message); return; }
        onClose();
      }
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "Authentication failed. Please try again.");
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <div className="modal-backdrop" role="dialog" aria-modal="true" aria-labelledby="auth-title">
      <form className={`auth-modal ${mode === "signup" ? "auth-modal-signup" : ""}`} onSubmit={submit}>
        <button type="button" className="modal-close" onClick={onClose} aria-label="Close"><X /></button>
        {mode === "signup" ? <div className="auth-pattern-header"><h2 id="auth-title">FPL <strong>ARENA</strong></h2><p>Create your account and join the leaderboard.</p></div> : <><span className="brand-mark"><Goal /></span><h2 id="auth-title">Sign in to FPL Arena</h2><p>Save your scores and compete on the global leaderboard.</p></>}
        {mode === "signup" && <>
          <label className="auth-field">Display name<input value={displayName} onChange={(event) => setDisplayName(event.target.value)} minLength={2} maxLength={30} autoComplete="nickname" required /></label>
          <div className="auth-two-columns">
            <label>Gender<select value={gender} onChange={(event) => setGender(event.target.value)}><option>Female</option><option>Male</option><option>Prefer not to say</option></select></label>
            <label>Country / region<input value={country} onChange={(event) => setCountry(event.target.value)} maxLength={40} placeholder="Your country" /></label>
          </div>
          <fieldset className="auth-avatar-picker"><legend>Choose avatar</legend><div>
            {["👩🏻‍🦱", "🧑🏽", "🧕🏻", "🧔🏽"].map((choice) => <button type="button" key={choice} className={avatar === choice ? "selected" : ""} onClick={() => setAvatar(choice)} aria-label={`Choose avatar ${choice}`}>{choice}</button>)}
          </div></fieldset>
          <label className="auth-field">Username<input value={username} onChange={(event) => setUsername(event.target.value.replace(/^@/, "").replace(/[^a-zA-Z0-9_.]/g, ""))} minLength={3} maxLength={20} placeholder="@username" required /></label>
        </>}
        <label>Email<input type="email" value={email} onChange={(event) => setEmail(event.target.value)} autoComplete="email" required /></label>
        <label>Password<input type="password" value={password} onChange={(event) => setPassword(event.target.value)} minLength={8} autoComplete={mode === "signup" ? "new-password" : "current-password"} required /></label>
        {message && <div className="auth-message" role="status">{message}</div>}
        <button className="primary" type="submit" disabled={submitting}>{submitting ? "Please wait…" : mode === "signup" ? "Create account" : "Sign in"}</button>
        <button className="auth-mode-toggle" type="button" onClick={() => { setMode(mode === "signin" ? "signup" : "signin"); setMessage(""); }}>
          {mode === "signup" ? "Already have an account? Sign in" : "New to FPL Arena? Create an account"}
        </button>
        {mode === "signin" && <button className="auth-guest-button" type="button" onClick={onClose}>Play as guest</button>}
      </form>
    </div>
  );
}

function WelcomeModal({ onClose, onContinue }: { onClose: () => void; onContinue: (name: string) => Promise<void> }) {
  const [name, setName] = useState(() => localStorage.getItem("fpl-arena-player-name") || "");
  const [error, setError] = useState("");
  const [signingIn, setSigningIn] = useState(false);
  const [joiningAsGuest, setJoiningAsGuest] = useState(false);

  async function continueAsGuest() {
    setJoiningAsGuest(true);
    setError("");
    try {
      await onContinue(name);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Could not create your guest profile.");
    } finally {
      setJoiningAsGuest(false);
    }
  }

  async function signInWithGoogle() {
    if (!supabase) {
      setError("Sign-in is unavailable until Supabase is configured.");
      return;
    }
    setSigningIn(true);
    setError("");
    try {
      const { error: signInError } = await supabase.auth.signInWithOAuth({
        provider: "google",
        options: { redirectTo: window.location.origin },
      });
      if (signInError) throw signInError;
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Google sign-in could not start.");
      setSigningIn(false);
    }
  }

  function saveName() {
    if (!name.trim()) {
      setError("Enter a display name first.");
      return;
    }
    void continueAsGuest();
  }

  return (
    <div className="modal-backdrop welcome-backdrop" role="dialog" aria-modal="true" aria-labelledby="welcome-title">
      <section className="welcome-modal">
        <button type="button" className="modal-close" onClick={onClose} aria-label="Close welcome dialog"><X /></button>
        <div className="welcome-brand">
          <span className="welcome-emblem"><Goal size={36} /></span>
          <div><span className="eyebrow">WELCOME TO</span><h2 id="welcome-title">FPL <strong>ARENA</strong></h2></div>
        </div>
        <p className="welcome-intro">Jump into football quizzes, challenge friends, and test your FPL knowledge.</p>
        <button className="primary welcome-guest-button" onClick={() => void continueAsGuest()} disabled={joiningAsGuest}>
          {joiningAsGuest ? "Creating guest profile…" : "Continue as guest"} <ArrowLeft size={17} />
        </button>
        <p className="welcome-note">Choose a display name for your online guest profile. Finish a Head-to-Head match to join the leaderboard.</p>
        <div className="welcome-divider"><span>OR CHOOSE A DISPLAY NAME</span></div>
        <div className="welcome-name-row">
          <input aria-label="Display name" value={name} onChange={(event) => { setName(event.target.value); setError(""); }}
            onKeyDown={(event) => { if (event.key === "Enter") saveName(); }} maxLength={24} placeholder="Your display name" autoComplete="nickname" />
          <button className="secondary" onClick={saveName} disabled={joiningAsGuest}>Save</button>
        </div>
        {error && <p className="welcome-error" role="alert">{error}</p>}
        <button className="welcome-google-button" onClick={() => void signInWithGoogle()} disabled={signingIn}>
          <span className="google-mark" aria-hidden="true">G</span>
          {signingIn ? "Connecting to Google…" : "Sign in with Google"}
        </button>
        <p className="welcome-privacy">Sign in to sync your profile and compete on the leaderboard. No email is shown publicly.</p>
      </section>
    </div>
  );
}

type FooterLinkItem = { label: string; onClick: () => void };

function FooterColumn({ title, items }: { title: string; items: FooterLinkItem[] }) {
  return (
    <section className="footer-column">
      <h2>{title}</h2>
      <ul>{items.map((item) => <li key={item.label}>
        <button type="button" className="footer-link" onClick={item.onClick}>
          <span>{item.label}</span><ArrowUpRight size={14} aria-hidden="true" />
        </button>
      </li>)}</ul>
    </section>
  );
}

function SocialLinks() {
  const links: { label: string; href: string; Icon: LucideIcon }[] = [
    { label: "Instagram", href: import.meta.env.VITE_SOCIAL_INSTAGRAM ?? "", Icon: Instagram },
    { label: "X", href: import.meta.env.VITE_SOCIAL_X ?? "https://x.com/FPLhawamdeh", Icon: AtSign },
    { label: "TikTok", href: import.meta.env.VITE_SOCIAL_TIKTOK ?? "", Icon: Music2 },
    { label: "YouTube", href: import.meta.env.VITE_SOCIAL_YOUTUBE ?? "", Icon: Youtube },
    { label: "Discord", href: import.meta.env.VITE_SOCIAL_DISCORD ?? "", Icon: MessageCircle },
  ].filter((link) => /^https:\/\//i.test(link.href));

  if (!links.length) return null;
  return <nav className="footer-social" aria-label="FPL Arena social media">
    {links.map(({ label, href, Icon }) => <a key={label} href={href} target="_blank" rel="noreferrer" aria-label={label} title={label}>
      {label === "X" ? <><b>𝕏</b><span>@FPLhawamdeh</span></> : <Icon size={18} aria-hidden="true" />}
    </a>)}
  </nav>;
}

function NewsletterForm({ endpoint }: { endpoint: string }) {
  const [email, setEmail] = useState("");
  const [state, setState] = useState<"idle" | "loading" | "success" | "duplicate" | "error">("idle");

  async function subscribe(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (state === "loading") return;
    setState("loading");
    try {
      const response = await fetch(endpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email: email.trim() }),
      });
      if (response.status === 409) { setState("duplicate"); return; }
      if (!response.ok) throw new Error("Subscription request failed");
      setEmail("");
      setState("success");
    } catch {
      setState("error");
    }
  }

  const message = state === "success" ? "You're on the list. Thanks for subscribing."
    : state === "duplicate" ? "That email is already subscribed."
    : state === "error" ? "We couldn't save your subscription. Please try again."
    : "";

  return <section className="footer-newsletter" aria-labelledby="footer-newsletter-title">
    <div>
      <span className="footer-overline">THE LATEST FROM THE ARENA</span>
      <h2 id="footer-newsletter-title">Stay Ahead of the Game.</h2>
      <p>Get football trivia, new challenges, platform updates and exclusive FPL ARENA news.</p>
    </div>
    <form onSubmit={(event) => void subscribe(event)}>
      <label className="sr-only" htmlFor="footer-newsletter-email">Email address</label>
      <div className="footer-newsletter-controls">
        <input id="footer-newsletter-email" type="email" autoComplete="email" placeholder="Your email address" value={email}
          onChange={(event) => { setEmail(event.target.value); if (state !== "loading") setState("idle"); }} required />
        <button type="submit" disabled={state === "loading"}>
          <Mail size={16} aria-hidden="true" />{state === "loading" ? "Subscribing…" : "Subscribe"}
        </button>
      </div>
      <p className={state === "error" ? "footer-newsletter-message error" : "footer-newsletter-message"} role="status" aria-live="polite">{message}</p>
    </form>
  </section>;
}

function Footer({ navigate, play }: { navigate: (view: View) => void; play: (mode: GameMode) => void }) {
  const year = new Date().getFullYear();
  return (
    <footer className="site-footer simple-footer">
      <div className="simple-footer-social">
        <a href="https://x.com/FPLhawamdeh" target="_blank" rel="noreferrer"><b>𝕏</b><span>@FPLhawamdeh</span></a>
      </div>
      <p>© {year} Ammar Alhawamdeh. All rights reserved.</p>
    </footer>
  );
}
