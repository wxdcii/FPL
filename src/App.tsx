import { FormEvent, useCallback, useEffect, useRef, useState } from "react";
import type { RealtimeChannel } from "@supabase/supabase-js";
import {
  ArrowLeft, BarChart3, ChevronRight, HelpCircle, Copy, Crown, Gauge,
  Goal, LogIn, Menu, Plus, Search, Share2, ShieldCheck, Trophy, Users, X,
} from "lucide-react";
import { supabase, supabaseConfigured } from "./lib/supabase";
import { CaptainsCallGame } from "./components/CaptainsCallGame";
import { QuestionAdminPage } from "./components/QuestionAdminPage";
import {
  GameMode, higherLowerQuestions, mysteryPlayers, nameTenQuestions, oddOneOutQuestions,
  priceQuestions, triviaQuestions,
} from "./fplData";

type View = "home" | "daily" | "games" | "multiplayer" | "leaderboards" | "profile" | "admin";
type Score = { id: string; mode: string; score: number; date: string; title: string };
type LeaderboardEntry = { rank_position: number; user_id: string; username: string; display_name: string; total_points: number; games_played: number; best_score: number };
type MultiplayerScore = { playerId: string; name: string; score: number; answered: number; finished: boolean };
type RoundSignal = { questionIndex: number; deadline: number };
type QueuePlayer = { queueId: string; name: string; queuedAt: number; status: "searching" };
type MatchFound = { queueIds: string[]; roomCode: string; hostId: string };
const MULTIPLAYER_QUESTION_SECONDS = 15;
const MULTIPLAYER_BASE_POINTS = 100;
const MULTIPLAYER_POINTS_LOST_PER_SECOND = 6;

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
    typeof match.hostId === "string" && match.queueIds.includes(match.hostId);
}

function isRoundSignal(payload: unknown): payload is RoundSignal {
  if (typeof payload !== "object" || payload === null) return false;
  const signal = payload as Record<string, unknown>;
  return typeof signal.questionIndex === "number" && Number.isInteger(signal.questionIndex) &&
    typeof signal.deadline === "number" && Number.isFinite(signal.deadline);
}

function isQueuePlayer(payload: unknown): payload is QueuePlayer {
  if (typeof payload !== "object" || payload === null) return false;
  const player = payload as Record<string, unknown>;
  return typeof player.queueId === "string" && typeof player.name === "string" &&
    typeof player.queuedAt === "number" && Number.isFinite(player.queuedAt) &&
    player.status === "searching";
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
  { id: "name-10", name: "Name 10", description: "Beat the clock and name ten verified answers.", duration: "60 sec", difficulty: "Expert", icon: HelpCircle },
  { id: "who-am-i", name: "Who Am I?", description: "Identify the mystery player from progressive clues.", duration: "5 clues", difficulty: "Advanced", icon: Search },
  { id: "price", name: "Price is Right", description: "Guess a player's FPL price as closely as possible.", duration: "3 rounds", difficulty: "Intermediate", icon: Gauge },
  { id: "trivia", name: "FPL Knowledge", description: "Answer verified FPL and Premier League questions.", duration: "5 rounds", difficulty: "All levels", icon: BarChart3 },
  { id: "head-to-head", name: "Head-to-Head", description: "Race a friend through five timed FPL questions.", duration: "5 × 15 sec", difficulty: "Competitive", icon: Users },
  { id: "captains-call", name: "Captain's Call", description: "Pick the highest-scoring player from verified historical Gameweeks.", duration: "5 × 15 sec", difficulty: "Competitive", icon: Crown },
  { id: "higher-lower", name: "Higher or Lower", description: "Compare verified FPL statistics and keep your streak.", duration: "Streak", difficulty: "Intermediate", icon: Trophy },
  { id: "odd-one-out", name: "Odd One Out", description: "Spot the one answer that breaks the pattern.", duration: "Quick fire", difficulty: "Intermediate", icon: ShieldCheck },
];

function readScores(): Score[] {
  try { return JSON.parse(localStorage.getItem("fpl-arena-scores") || "[]"); } catch { return []; }
}

function reportCloudError(message: string, error?: unknown) {
  if (error) console.error("FPL Arena cloud operation failed", error);
  window.dispatchEvent(new CustomEvent("fpl-cloud-error", { detail: message }));
}

async function saveScoreToCloud(mode: string, score: number) {
  if (!supabase) return;
  try {
    const { data, error: sessionError } = await supabase.auth.getSession();
    if (sessionError) {
      reportCloudError("Could not check your sign-in status. Your score is saved on this device.", sessionError);
      return;
    }
    if (!data.session) return;

    const { error } = await supabase.rpc("fpl_submit_score", { p_game_mode: mode, p_score: score });
    if (error) reportCloudError("Your score is saved on this device, but could not be added to your online account.", error);
  } catch (error) {
    reportCloudError("Your score is saved on this device, but could not be added to your online account.", error);
  }
}

function saveScore(mode: string, title: string, score: number) {
  const scores = readScores();
  scores.unshift({ id: crypto.randomUUID(), mode, title, score, date: new Date().toISOString() });
  localStorage.setItem("fpl-arena-scores", JSON.stringify(scores.slice(0, 100)));
  window.dispatchEvent(new Event("fpl-scores"));
  if (mode !== "captains-call") void saveScoreToCloud(mode, score);
}

export default function App() {
  const [view, setView] = useState<View>("home");
  const [game, setGame] = useState<GameMode | null>(null);
  const [menuOpen, setMenuOpen] = useState(false);
  const [authOpen, setAuthOpen] = useState(false);
  const [scores, setScores] = useState<Score[]>(readScores);
  const [sessionEmail, setSessionEmail] = useState("");
  const [cloudError, setCloudError] = useState("");

  useEffect(() => {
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
        else setSessionEmail(data.session?.user.email || "");
      }).catch((error: unknown) => reportCloudError("Could not check your sign-in status.", error));
      const { data } = supabase.auth.onAuthStateChange((_event, session) => {
        setSessionEmail(session?.user.email || "");
        setCloudError("");
      });
      return () => {
        window.removeEventListener("fpl-scores", refresh);
        window.removeEventListener("fpl-cloud-error", showCloudError);
        data.subscription.unsubscribe();
      };
    }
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
        <button className="brand" onClick={() => navigate("home")} aria-label="FPL Arena home">
          <span className="brand-mark"><Goal size={23} /></span>
          <span><strong>FPL ARENA</strong><small>THINK YOU KNOW FPL?</small></span>
        </button>
        <nav className={menuOpen ? "nav open" : "nav"} aria-label="Main navigation">
          {([["home", "Home"], ["daily", "Daily"], ["games", "Games"], ["multiplayer", "Multiplayer"], ["leaderboards", "Leaderboards"]] as [View, string][]).map(([key, label]) =>
            <button key={key} className={view === key ? "active" : ""} onClick={() => navigate(key)}>{label}</button>
          )}
        </nav>
        <div className="header-actions">
          <button className="play-shortcut" onClick={() => play("trivia")}><Plus size={16} /> Play</button>
          {sessionEmail
            ? <button className="profile-button" onClick={() => navigate("profile")} aria-label="Open profile">{sessionEmail.slice(0, 2).toUpperCase()}</button>
            : <button className="signin-button" onClick={() => setAuthOpen(true)}><LogIn size={15} /> Sign in</button>}
          <button className="menu-button" onClick={() => setMenuOpen(!menuOpen)} aria-label="Toggle menu">{menuOpen ? <X /> : <Menu />}</button>
        </div>
      </header>

      <main>
        {cloudError && <div className="app-alert" role="alert"><span>{cloudError}</span><button className="text-button" onClick={() => setCloudError("")}>Dismiss</button></div>}
        {game ? <GameShell mode={game} onExit={() => setGame(null)} /> :
          view === "home" ? <Home scores={scores} play={play} navigate={navigate} /> :
          view === "daily" ? <DailyPage play={play} scores={scores} /> :
          view === "games" ? <GamesPage play={play} /> :
          view === "multiplayer" ? <MultiplayerPage /> :
          view === "leaderboards" ? <LeaderboardPage /> :
          view === "profile" ? <ProfilePage scores={scores} onAuth={() => setAuthOpen(true)} onSignOut={signOut} email={sessionEmail} /> :
          <QuestionAdminPage onAuth={() => setAuthOpen(true)} />}
      </main>

      {view === "home" && <Footer navigate={navigate} />}
      {authOpen && <AuthModal onClose={() => setAuthOpen(false)} />}
    </div>
  );
}

function Home({ scores, play, navigate }: { scores: Score[]; play: (mode: GameMode) => void; navigate: (view: View) => void }) {
  const latest = scores[0];
  return (
    <>
      <section className="hero">
        <div className="pitch-lines" />
        <div className="hero-content">
          <div className="live-pill"><span /> ARENA LIVE · FPL KNOWLEDGE</div>
          <h1>THINK YOU KNOW FPL?</h1>
          <p>Test your Fantasy Premier League knowledge, challenge your friends and prove you're among the best.</p>
          <div className="hero-actions">
            <button className="primary" onClick={() => play("head-to-head")}>Play against an opponent <Users size={17} /></button>
            <button className="secondary" onClick={() => navigate("multiplayer")}>Challenge a friend <Users size={17} /></button>
          </div>
        </div>
        <div className="hero-stat">
          <span>YOUR PERSONAL BEST</span>
          <strong>{latest?.score ?? "—"}</strong>
          <small>{latest ? latest.title : "Complete a game to set one"}</small>
        </div>
      </section>

      <section className="section">
        <div className="section-heading"><div><span className="eyebrow">CHOOSE YOUR ARENA</span><h2>Game modes</h2></div></div>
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

function DailyPage({ play, scores }: { play: (mode: GameMode) => void; scores: Score[] }) {
  const completed = scores.find((score) => score.mode === "trivia");
  return (
    <section className="page-container">
      <div className="page-title"><span className="eyebrow">ONE CHALLENGE EVERY DAY</span><h1>Daily challenge</h1></div>
      <div className="daily-layout">
        <button className="daily-feature" onClick={() => play("trivia")}>
          <div className="daily-feature-top"><span>CHALLENGE #001</span><strong>NEW</strong></div>
          <h2>The 2022/23 Season</h2>
          <p>Five verified questions covering FPL history and Premier League records.</p>
          <div className="progress-dots"><span /><span /><span /><span /><span /></div>
          <strong className="daily-play">START CHALLENGE <ChevronRight size={18} /></strong>
        </button>
        <aside className="result-panel">
          <span className="eyebrow">YOUR RESULT</span>
          {completed ? <><strong className="big-score">{completed.score}</strong><span>Personal best</span></> : <><strong className="empty-score">—</strong><span>No attempt yet</span></>}
          <button className="secondary" onClick={() => navigator.share ? navigator.share({ title: "FPL Arena", url: location.href }) : navigator.clipboard.writeText(location.href)}><Share2 size={16} /> Share</button>
        </aside>
      </div>
    </section>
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

function MultiplayerPage() {
  const [playerName, setPlayerName] = useState(() => localStorage.getItem("fpl-arena-player-name") || "Manager");
  const [joinCode, setJoinCode] = useState("");
  const [activeRoom, setActiveRoom] = useState("");
  const [isHost, setIsHost] = useState(false);
  const [connection, setConnection] = useState<"idle" | "connecting" | "connected" | "error">("idle");
  const [queueStatus, setQueueStatus] = useState<"idle" | "searching">("idle");
  const [queueCount, setQueueCount] = useState(1);
  const [error, setError] = useState("");
  const [opponent, setOpponent] = useState<MultiplayerScore | null>(null);
  const [gameStarted, setGameStarted] = useState(false);
  const [questionIndex, setQuestionIndex] = useState(0);
  const [selected, setSelected] = useState<string | null>(null);
  const [score, setScore] = useState(0);
  const [lastPoints, setLastPoints] = useState(0);
  const [secondsLeft, setSecondsLeft] = useState(MULTIPLAYER_QUESTION_SECONDS);
  const [roundDeadline, setRoundDeadline] = useState(0);
  const [complete, setComplete] = useState(false);
  const playerId = useState(() => crypto.randomUUID())[0];
  const channelRef = useRef<RealtimeChannel | null>(null);
  const queueChannelRef = useRef<RealtimeChannel | null>(null);
  const proposedMatchRef = useRef("");
  const queueId = useState(() => crypto.randomUUID())[0];
  const resolvedQuestionRef = useRef(false);
  const lastAdvancedRoundRef = useRef(-1);
  const scoreRef = useRef(score);
  const scoreSavedRef = useRef(false);
  scoreRef.current = score;
  const questions = triviaQuestions;
  const question = questions[questionIndex];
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

  const advanceRound = useCallback((roundIndex: number) => {
    if (lastAdvancedRoundRef.current === roundIndex) return;
    const channel = channelRef.current;
    if (!channel) {
      setError("Your live room connection was lost. Rejoin the room to continue.");
      return;
    }
    lastAdvancedRoundRef.current = roundIndex;
    const nextIndex = roundIndex + 1;
    if (nextIndex >= questions.length) {
      setComplete(true);
      setGameStarted(false);
      sendScore({ playerId, name: playerName.trim(), score: scoreRef.current, answered: questions.length, finished: true });
      void channel.send({ type: "broadcast", event: "match-complete", payload: { questionIndex: nextIndex } })
        .then((status) => {
          if (status !== "ok") setError("The match result could not be sent to your opponent.");
        })
        .catch(() => setError("The match result could not be sent to your opponent."));
      return;
    }

    const signal = { questionIndex: nextIndex, deadline: Date.now() + MULTIPLAYER_QUESTION_SECONDS * 1000 };
    setQuestionIndex(nextIndex);
    setRoundDeadline(signal.deadline);
    setSecondsLeft(MULTIPLAYER_QUESTION_SECONDS);
    setSelected(null);
    setLastPoints(0);
    resolvedQuestionRef.current = false;
    void channel.send({ type: "broadcast", event: "round-start", payload: signal })
      .then((status) => {
        if (status !== "ok") setError("The next question could not be synchronized with your opponent.");
      })
      .catch(() => setError("The next question could not be synchronized with your opponent."));
  }, [playerId, playerName, questions.length, sendScore]);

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
        if (!resolvedQuestionRef.current) {
          resolvedQuestionRef.current = true;
          setSelected("__timeout__");
          setLastPoints(0);
          sendScore({ playerId, name: playerName.trim(), score: scoreRef.current, answered: questionIndex + 1, finished: false });
        }
        if (isHost) advanceRound(questionIndex);
      }
    }, 100);
    return () => window.clearInterval(interval);
  }, [advanceRound, complete, gameStarted, isHost, playerId, playerName, questionIndex, roundDeadline, sendScore]);

  useEffect(() => {
    if (isHost && gameStarted && !complete && selected !== null && opponent && opponent.answered >= questionIndex + 1) {
      advanceRound(questionIndex);
    }
  }, [advanceRound, complete, gameStarted, isHost, opponent, questionIndex, selected]);

  useEffect(() => {
    if (!complete || scoreSavedRef.current) return;
    scoreSavedRef.current = true;
    saveScore("head-to-head", "Head-to-Head", score);
  }, [complete, score]);

  function connectToRoom(code: string, host: boolean) {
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
    setOpponent(null);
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
    setActiveRoom(code);
    setIsHost(host);

    const channel = supabase.channel(`fpl-arena:${code}`, {
      config: { broadcast: { self: false }, presence: { key: playerId } },
    });
    channelRef.current = channel;
    channel
      .on("presence", { event: "sync" }, () => {
        const other = Object.values(channel.presenceState()).flat()
          .find((presence) => presence.playerId !== playerId);
        if (!other) {
          setOpponent(null);
          return;
        }
        setOpponent((current) => ({
          playerId: String(other.playerId),
          name: typeof other.name === "string" ? other.name : "Opponent",
          score: current?.playerId === other.playerId ? current.score : 0,
          answered: current?.playerId === other.playerId ? current.answered : 0,
          finished: current?.playerId === other.playerId ? current.finished : false,
        }));
      })
      .on("broadcast", { event: "player-score" }, ({ payload }) => {
        if (isMultiplayerScore(payload) && payload.playerId !== playerId) setOpponent(payload);
      })
      .on("broadcast", { event: "game-start" }, ({ payload }) => {
        if (!isRoundSignal(payload) || payload.questionIndex !== 0) return;
        lastAdvancedRoundRef.current = -1;
        resolvedQuestionRef.current = false;
        setQuestionIndex(0);
        setRoundDeadline(payload.deadline);
        setSecondsLeft(MULTIPLAYER_QUESTION_SECONDS);
        setSelected(null);
        setGameStarted(true);
      })
      .on("broadcast", { event: "round-start" }, ({ payload }) => {
        if (!isRoundSignal(payload) || payload.questionIndex <= 0 || payload.questionIndex >= questions.length) return;
        resolvedQuestionRef.current = false;
        setQuestionIndex(payload.questionIndex);
        setRoundDeadline(payload.deadline);
        setSecondsLeft(MULTIPLAYER_QUESTION_SECONDS);
        setSelected(null);
        setLastPoints(0);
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
              else { setConnection("error"); setError("Could not join this room. Please try again."); }
            })
            .catch(() => { setConnection("error"); setError("Could not join this room. Please try again."); });
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
          setConnection("error");
          setError("Could not connect to the live room. Check your connection and try again.");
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
    if (queueChannelRef.current) return;

    setError("");
    setQueueCount(1);
    setQueueStatus("searching");
    proposedMatchRef.current = "";
    const channel = supabase.channel("fpl-arena:matchmaking", {
      config: { presence: { key: queueId } },
    });
    queueChannelRef.current = channel;

    channel
      .on("broadcast", { event: "match-found" }, ({ payload }) => {
        if (!isMatchFound(payload) || !payload.queueIds.includes(queueId) || queueChannelRef.current !== channel) return;
        queueChannelRef.current = null;
        proposedMatchRef.current = "";
        setQueueStatus("idle");
        void channel.unsubscribe();
        connectToRoom(payload.roomCode, payload.hostId === queueId);
      })
      .on("presence", { event: "sync" }, () => {
        if (queueChannelRef.current !== channel) return;
        const players = Object.values(channel.presenceState())
          .flat()
          .filter(isQueuePlayer)
          .sort((left, right) => left.queuedAt - right.queuedAt || left.queueId.localeCompare(right.queueId));
        setQueueCount(players.length);
        const playerIndex = players.findIndex((player) => player.queueId === queueId);
        if (playerIndex < 0) return;
        const partner = playerIndex % 2 === 0 ? players[playerIndex + 1] : players[playerIndex - 1];
        if (!partner) return;

        const queueIds = [queueId, partner.queueId].sort();
        const roomCode = getMatchRoomCode(queueIds);
        if (proposedMatchRef.current === roomCode) return;
        proposedMatchRef.current = roomCode;
        void channel.send({
          type: "broadcast",
          event: "match-found",
          payload: { queueIds, roomCode, hostId: queueIds[0] } satisfies MatchFound,
        }).then((status) => {
          if (status !== "ok") {
            proposedMatchRef.current = "";
            setError("Could not confirm an online match. Still searching for an opponent.");
          }
        }).catch(() => {
          proposedMatchRef.current = "";
          setError("Could not confirm an online match. Still searching for an opponent.");
        });
      })
      .subscribe((status) => {
        if (status === "SUBSCRIBED") {
          void channel.track({ queueId, name: playerName.trim(), queuedAt: Date.now(), status: "searching" })
            .then((result) => {
              if (result !== "ok") {
                queueChannelRef.current = null;
                setQueueStatus("idle");
                setError("Could not join online matchmaking. Please try again.");
                void channel.unsubscribe();
              }
            })
            .catch(() => {
              queueChannelRef.current = null;
              setQueueStatus("idle");
              setError("Could not join online matchmaking. Please try again.");
              void channel.unsubscribe();
            });
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
          queueChannelRef.current = null;
          setQueueStatus("idle");
          setError("Online matchmaking could not connect. Check your connection and try again.");
          void channel.unsubscribe();
        }
      });
  }

  function cancelSearch() {
    void queueChannelRef.current?.unsubscribe();
    queueChannelRef.current = null;
    proposedMatchRef.current = "";
    setQueueStatus("idle");
  }

  function chooseAnswer(option: string) {
    if (selected !== null || resolvedQuestionRef.current) return;
    const deadline = roundDeadline;
    if (Date.now() >= deadline) {
      resolvedQuestionRef.current = true;
      setSelected("__timeout__");
      setLastPoints(0);
      sendScore({ playerId, name: playerName.trim(), score, answered: questionIndex + 1, finished: false });
      return;
    }
    const elapsedSeconds = (Date.now() - (deadline - MULTIPLAYER_QUESTION_SECONDS * 1000)) / 1000;
    resolvedQuestionRef.current = true;
    const correct = option === question.answer;
    const earned = correct
      ? Math.max(0, MULTIPLAYER_BASE_POINTS - Math.round(elapsedSeconds * MULTIPLAYER_POINTS_LOST_PER_SECOND))
      : 0;
    const nextScore = score + earned;
    setSelected(option);
    setLastPoints(earned);
    setScore(nextScore);
    sendScore({ playerId, name: playerName.trim(), score: nextScore, answered: questionIndex + 1, finished: false });
  }

  async function copyRoomCode() {
    try {
      await navigator.clipboard.writeText(activeRoom);
    } catch {
      setError("Could not copy the room code. Select and copy it manually.");
    }
  }

  function startMatch() {
    const channel = channelRef.current;
    if (!channel || !opponent) return;
    const signal = { questionIndex: 0, deadline: Date.now() + MULTIPLAYER_QUESTION_SECONDS * 1000 };
    void channel.send({ type: "broadcast", event: "game-start", payload: signal })
      .then((status) => {
        if (status === "ok") {
          lastAdvancedRoundRef.current = -1;
          resolvedQuestionRef.current = false;
          scoreSavedRef.current = false;
          setQuestionIndex(0);
          setRoundDeadline(signal.deadline);
          setSecondsLeft(MULTIPLAYER_QUESTION_SECONDS);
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
    setOpponent(null);
    setGameStarted(false);
    setError("");
  }

  return (
    <section className="page-container">
      <div className="page-title"><span className="eyebrow">REAL-TIME COMPETITION</span><h1>Head-to-head</h1></div>
      <label className="multiplayer-name">Your display name<input value={playerName} maxLength={24} disabled={Boolean(activeRoom)} onChange={(event) => { setPlayerName(event.target.value); localStorage.setItem("fpl-arena-player-name", event.target.value); }} /></label>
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
      </> : <div className="multiplayer-room">
        <div className="multiplayer-room-top">
          <div><span className={`connection-indicator ${connection}`}>{connection === "connected" ? "LIVE" : connection === "connecting" ? "CONNECTING" : "DISCONNECTED"}</span><h2>Room {activeRoom}</h2></div>
          <button className="secondary" onClick={copyRoomCode}><Copy size={16} /> Copy invite code</button>
          <button className="text-button" onClick={leaveRoom}>Leave</button>
        </div>
        {!gameStarted ? <div className="multiplayer-lobby">
          <div className="players-ready">
            <div><span>{playerName.trim() || "You"}{isHost ? " · HOST" : ""}</span><b>{connection === "connected" ? "Ready" : "Connecting…"}</b></div><i>VS</i>
            <div><span>{opponent?.name || "OPPONENT"}</span><b className={opponent ? "" : "waiting"}>{opponent ? "Ready" : "Waiting to join"}</b></div>
          </div>
          <p>Share the code with your friend. Both players need to keep this page open.</p>
          <p>Scoring: correct answers start at 100 and lose 6 points per second (94 at 1 second, 70 at 5). Incorrect answers and timeouts earn 0.</p>
          {isHost ? <button className="primary" disabled={!opponent || connection !== "connected"} onClick={startMatch}>Start match</button> : <p className="lobby-hint">The host will start the match when you are both ready.</p>}
        </div> : complete ? <div className="multiplayer-result">
          <span className="eyebrow">MATCH COMPLETE</span><h2>{!opponent?.finished ? "You finished!" : score > (opponent?.score ?? 0) ? "You won!" : score === (opponent?.score ?? 0) ? "It's a draw!" : "Good game!"}</h2>
          {!opponent?.finished && <p className="multiplayer-result-note">Waiting for your opponent to finish their questions.</p>}
          <div className="multiplayer-final-scores"><div><span>{playerName.trim() || "You"}</span><strong>{score}</strong></div><i>VS</i><div><span>{opponent?.name || "Opponent"}{opponent?.finished ? "" : " · still playing"}</span><strong>{opponent?.score ?? 0}</strong></div></div>
          <button className="secondary" onClick={leaveRoom}>Leave room</button>
        </div> : <div className="multiplayer-game">
          <div className="multiplayer-scoreboard">
            <div><span>YOU · {playerName.trim()}</span><strong>{score}</strong><small>{questionIndex + (selected ? 1 : 0)} / {questions.length} answered</small></div>
            <i>VS</i>
            <div><span>{opponent?.name || "OPPONENT"}</span><strong>{opponent?.score ?? 0}</strong><small>{opponent?.answered ?? 0} / {questions.length} answered</small></div>
          </div>
          <div className="question-card">
            <div className="timer" role="timer" aria-label={`${secondsLeft} seconds remaining`}><span>TIME LEFT</span><strong>{secondsLeft}s</strong></div>
            <div className="question-progress"><span>QUESTION {questionIndex + 1} OF {questions.length}</span><b>{Math.round((questionIndex / questions.length) * 100)}%</b><div><i style={{ width: `${((questionIndex + 1) / questions.length) * 100}%` }} /></div></div>
            <span className="category-pill">{question.category}</span><h2>{question.question}</h2>
            <div className="option-grid">{question.options.map((option) => <button key={option} className={selected ? option === question.answer ? "correct" : option === selected ? "incorrect" : "" : ""} onClick={() => chooseAnswer(option)} disabled={selected !== null}>{option}</button>)}</div>
            {selected && <div className="answer-explanation">
              <strong>{selected === "__timeout__" ? "Time's up · +0 points" : selected === question.answer ? `Correct · +${lastPoints} points` : "Not quite · +0 points"}</strong>
              <p>{question.explanation}</p>
              <p>{opponent && opponent.answered >= questionIndex + 1 ? "Both answers are in. Moving to the next question…" : "Waiting for your opponent to answer, or for the timer to end."}</p>
            </div>}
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
      <div className="page-title"><span className="eyebrow">GLOBAL RANKINGS</span><h1>Leaderboards</h1></div>
      <div className="leaderboard">
        <div className="leaderboard-header"><span>Rank</span><span>Manager · games played</span><span>Total points</span></div>
        {loading ? <div className="empty-leaderboard"><p>Loading online rankings…</p></div> :
          error ? <div className="empty-leaderboard"><Trophy /><h3>Leaderboard unavailable</h3><p>{error}</p><button className="secondary" onClick={() => setRefreshKey((key) => key + 1)}>Try again</button></div> :
          entries.length ? entries.map((entry) => <div className="leaderboard-row" key={entry.user_id}><strong>#{entry.rank_position}</strong><span><b>{entry.display_name}</b><small>{entry.games_played} {entry.games_played === 1 ? "game" : "games"} · best {entry.best_score}</small></span><b>{entry.total_points}</b></div>) :
            <div className="empty-leaderboard"><Trophy /><h3>No scores yet</h3><p>Sign in and finish a game to join the global leaderboard.</p></div>}
      </div>
    </section>
  );
}

function ProfilePage({ scores, onAuth, onSignOut, email }: { scores: Score[]; onAuth: () => void; onSignOut: () => void; email: string }) {
  const total = scores.reduce((sum, score) => sum + score.score, 0);
  return (
    <section className="page-container profile-page">
      <div className="profile-hero"><div className="large-avatar">{email ? email.slice(0, 2).toUpperCase() : "G"}</div><div><span className="eyebrow">FPL ARENA MANAGER</span><h1>{email ? email.split("@")[0] : "Guest manager"}</h1><p>{email || "Sign in to save your profile"}</p></div>{email ? <button className="secondary" onClick={onSignOut}>Sign out</button> : <button className="primary" onClick={onAuth}><LogIn size={16} /> Sign in</button>}</div>
      <div className="profile-stats"><div><span>Games played</span><strong>{scores.length}</strong></div><div><span>Total score</span><strong>{total}</strong></div><div><span>Personal best</span><strong>{scores[0]?.score ?? 0}</strong></div><div><span>Daily streak</span><strong>{scores.length ? 1 : 0}</strong></div></div>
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
      {mode === "trivia" ? <TriviaGame /> :
       mode === "name-10" ? <NameTenGame /> :
       mode === "who-am-i" ? <WhoGame /> :
       mode === "price" ? <PriceGame /> :
       mode === "higher-lower" ? <HigherLowerGame /> :
       mode === "odd-one-out" ? <OddOneOutGame /> :
       mode === "captains-call" ? <CaptainsCallGame onComplete={(score) => saveScore("captains-call", "Captain's Call", score)} /> : null}
    </section>
  );
}

function TriviaGame() {
  const [index, setIndex] = useState(0);
  const [score, setScore] = useState(0);
  const [selected, setSelected] = useState<string | null>(null);
  const [complete, setComplete] = useState(false);
  const question = triviaQuestions[index];
  function choose(option: string) {
    if (selected) return;
    setSelected(option);
    if (option === question.answer) setScore((value) => value + 100);
  }
  function next() {
    if (index === triviaQuestions.length - 1) {
      const final = score + (selected === question.answer ? 0 : 0);
      setComplete(true); saveScore("trivia", "FPL Knowledge", final);
    } else { setIndex(index + 1); setSelected(null); }
  }
  if (complete) return <ResultCard score={score} title="FPL Knowledge" onRestart={() => { setIndex(0); setScore(0); setSelected(null); setComplete(false); }} />;
  return (
    <div className="question-card">
      <div className="question-progress"><span>QUESTION {index + 1} OF {triviaQuestions.length}</span><b>{(index / triviaQuestions.length) * 100}%</b><div><i style={{ width: `${((index + 1) / triviaQuestions.length) * 100}%` }} /></div></div>
      <span className="category-pill">{question.category}</span><h2>{question.question}</h2>
      <div className="option-grid">{question.options.map((option) => <button key={option} className={selected ? option === question.answer ? "correct" : option === selected ? "incorrect" : "" : ""} onClick={() => choose(option)} disabled={Boolean(selected)}>{option}</button>)}</div>
      {selected && <div className="answer-explanation"><strong>{selected === question.answer ? "Correct" : "Incorrect"}</strong><p>{question.explanation}</p><button className="primary" onClick={next}>{index === triviaQuestions.length - 1 ? "View result" : "Next question"} <ChevronRight size={16} /></button></div>}
    </div>
  );
}

function ResultCard({ score, title, onRestart }: { score: number; title: string; onRestart: () => void }) {
  return (
    <div className="result-card"><span className="result-trophy"><Trophy /></span><span className="eyebrow">CHALLENGE COMPLETE</span><h2>{title}</h2><strong className="result-score">{score}</strong><p>points</p><div className="result-actions"><button className="primary" onClick={onRestart}>Play again</button><button className="secondary" onClick={() => navigator.share ? navigator.share({ title: "FPL Arena", text: `I scored ${score} in ${title}!` }) : navigator.clipboard.writeText(`I scored ${score} in ${title}!`)}><Share2 size={16} /> Share result</button></div></div>
  );
}

function NameTenGame() {
  const item = nameTenQuestions[0];
  const [entries, setEntries] = useState<string[]>([]);
  const [value, setValue] = useState("");
  const [seconds, setSeconds] = useState(60);
  useEffect(() => { if (!seconds) return; const timer = window.setInterval(() => setSeconds((s) => Math.max(0, s - 1)), 1000); return () => window.clearInterval(timer); }, [seconds]);
  function submit(event: FormEvent) {
    event.preventDefault();
    const normalized = value.trim().toLowerCase();
    const match = item.answers.find((answer) => answer.toLowerCase() === normalized);
    if (match && !entries.includes(match)) setEntries([...entries, match]);
    setValue("");
  }
  return (
    <div className="name-ten-card"><div className="timer"><span>TIME LEFT</span><strong>{seconds}s</strong></div><h2>{item.prompt}</h2><form onSubmit={submit}><input value={value} onChange={(e) => setValue(e.target.value)} placeholder="Type a club name" disabled={!seconds} /><button className="primary" disabled={!seconds}>Submit</button></form><div className="answer-slots">{Array.from({ length: 10 }, (_, i) => <div className={entries[i] ? "filled" : ""} key={i}>{entries[i] || i + 1}</div>)}</div>{(!seconds || entries.length === 10) && <div className="answer-explanation"><strong>{entries.length} correct</strong><p>Accepted answers: {item.answers.join(", ")}</p><button className="primary" onClick={() => saveScore("name-10", "Name 10", entries.length * 100)}>Save score</button></div>}</div>
  );
}

function WhoGame() {
  const [clue, setClue] = useState(0);
  const [guess, setGuess] = useState("");
  const [result, setResult] = useState("");
  const item = mysteryPlayers[0];
  function submit(event: FormEvent) { event.preventDefault(); if (guess.trim().toLowerCase() === item.name.toLowerCase()) setResult("correct"); else setResult("incorrect"); }
  return (
    <div className="question-card"><span className="category-pill">MYSTERY PLAYER</span><h2>Who Am I?</h2><div className="mystery-silhouette"><Goal /></div><div className="clue-list">{item.clues.slice(0, clue + 1).map((text, i) => <div key={text}><span>{i + 1}</span><p>{text}</p></div>)}</div>{clue < item.clues.length - 1 && <button className="secondary" onClick={() => setClue(clue + 1)}>Reveal clue · {100 - clue * 20} pts</button>}<form className="guess-form" onSubmit={submit}><input value={guess} onChange={(e) => setGuess(e.target.value)} placeholder="Player name" /><button className="primary">Submit</button></form>{result && <div className="answer-explanation"><strong>{result === "correct" ? "Correct" : "Not quite"} — Jamie Vardy</strong><p>{item.explanation}</p><button className="primary" onClick={() => saveScore("who-am-i", "Who Am I?", result === "correct" ? 100 - clue * 20 : 0)}>Save result</button></div>}</div>
  );
}

function PriceGame() {
  const [index, setIndex] = useState(0);
  const [guess, setGuess] = useState("");
  const [answer, setAnswer] = useState<number | null>(null);
  const [total, setTotal] = useState(0);
  const item = priceQuestions[index];
  function submit(event: FormEvent) { event.preventDefault(); const value = Number(guess); setAnswer(value); const diff = Math.abs(value - item.answer); const points = diff === 0 ? 100 : diff <= 0.1 ? 80 : diff <= 0.2 ? 60 : diff <= 0.3 ? 40 : diff <= 0.5 ? 20 : 0; setTotal(total + points); }
  function next() { if (index === priceQuestions.length - 1) { saveScore("price", "Price is Right", total); setIndex(0); setAnswer(null); setGuess(""); setTotal(0); } else { setIndex(index + 1); setAnswer(null); setGuess(""); } }
  return (
    <div className="question-card"><span className="category-pill">{item.season}</span><h2>What was {item.player}'s starting FPL price?</h2><form className="price-form" onSubmit={submit}><span>£</span><input type="number" step="0.1" value={guess} onChange={(e) => setGuess(e.target.value)} disabled={answer !== null} /><span>m</span><button className="primary" disabled={answer !== null}>Submit</button></form>{answer !== null && <div className="answer-explanation"><strong>Verified answer: £{item.answer.toFixed(1)}m</strong><p>Your guess: £{answer.toFixed(1)}m · difference £{Math.abs(answer - item.answer).toFixed(1)}m</p><button className="primary" onClick={next}>{index === priceQuestions.length - 1 ? "Save score" : "Next price"}</button></div>}</div>
  );
}

function HigherLowerGame() {
  const [index, setIndex] = useState(0);
  const [streak, setStreak] = useState(0);
  const [revealed, setRevealed] = useState(false);
  const [correct, setCorrect] = useState(false);
  const item = higherLowerQuestions[index];
  function choose(choice: "Higher" | "Lower") { const result = (item.correct === "Higher" && choice === "Higher") || (item.correct === "Lower" && choice === "Lower"); setCorrect(result); setStreak(result ? streak + 1 : 0); setRevealed(true); }
  function next() { if (index === higherLowerQuestions.length - 1) saveScore("higher-lower", "Higher or Lower", streak * 100); setIndex((index + 1) % higherLowerQuestions.length); setRevealed(false); }
  return (
    <div className="higher-card"><div className="streak"><span>CURRENT STREAK</span><strong>{streak}</strong></div><span className="category-pill">{item.category} · {item.season}</span><div className="versus"><div><span>{item.first}</span><strong>{revealed ? item.firstValue : "?"}</strong></div><b>VS</b><div><span>{item.second}</span><strong>{revealed ? item.secondValue : "?"}</strong></div></div>{!revealed ? <div className="higher-actions"><button onClick={() => choose("Higher")}>Higher</button><button onClick={() => choose("Lower")}>Lower</button></div> : <div className="answer-explanation"><strong>{correct ? "Correct streak" : "Streak ended"}</strong><button className="primary" onClick={next}>Next comparison</button></div>}</div>
  );
}

function OddOneOutGame() {
  const item = oddOneOutQuestions[0];
  const [selected, setSelected] = useState<string | null>(null);
  return (
    <div className="question-card"><span className="category-pill">PATTERN QUESTION</span><h2>Which club is the odd one out?</h2><div className="option-grid">{item.players.map((player) => <button key={player} className={selected ? player === item.answer ? "correct" : player === selected ? "incorrect" : "" : ""} onClick={() => setSelected(player)} disabled={Boolean(selected)}>{player}</button>)}</div>{selected && <div className="answer-explanation"><strong>{selected === item.answer ? "Correct" : "Incorrect"}</strong><p>{item.explanation}</p><button className="primary" onClick={() => saveScore("odd-one-out", "Odd One Out", selected === item.answer ? 100 : 0)}>Save result</button></div>}</div>
  );
}

function AuthModal({ onClose }: { onClose: () => void }) {
  const [mode, setMode] = useState<"signin" | "signup">("signin");
  const [displayName, setDisplayName] = useState("");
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
            data: { display_name: displayName.trim() },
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
      <form className="auth-modal" onSubmit={submit}>
        <button type="button" className="modal-close" onClick={onClose} aria-label="Close"><X /></button>
        <span className="brand-mark"><Goal /></span>
        <h2 id="auth-title">{mode === "signup" ? "Create your account" : "Sign in to FPL Arena"}</h2>
        <p>Save your scores and compete on the global leaderboard.</p>
        {mode === "signup" && <label>Display name<input value={displayName} onChange={(event) => setDisplayName(event.target.value)} minLength={2} maxLength={30} autoComplete="nickname" required /></label>}
        <label>Email<input type="email" value={email} onChange={(event) => setEmail(event.target.value)} autoComplete="email" required /></label>
        <label>Password<input type="password" value={password} onChange={(event) => setPassword(event.target.value)} minLength={8} autoComplete={mode === "signup" ? "new-password" : "current-password"} required /></label>
        {message && <div className="auth-message" role="status">{message}</div>}
        <button className="primary" type="submit" disabled={submitting}>{submitting ? "Please wait…" : mode === "signup" ? "Create account" : "Sign in"}</button>
        <button className="auth-mode-toggle" type="button" onClick={() => { setMode(mode === "signin" ? "signup" : "signin"); setMessage(""); }}>
          {mode === "signup" ? "Already have an account? Sign in" : "New to FPL Arena? Create an account"}
        </button>
        <button className="auth-guest-button" type="button" onClick={onClose}>Play as guest</button>
      </form>
    </div>
  );
}

function Footer({ navigate }: { navigate: (view: View) => void }) {
  return (
    <footer><div className="footer-brand"><div className="brand"><span className="brand-mark"><Goal /></span><span><strong>FPL ARENA</strong><small>THINK YOU KNOW FPL?</small></span></div><p>Independent fan-made FPL knowledge platform.</p></div><div className="footer-links"><button onClick={() => navigate("daily")}>Daily challenge</button><button onClick={() => navigate("games")}>Game rules</button><button onClick={() => navigate("leaderboards")}>Leaderboards</button><button onClick={() => navigate("admin")}>Admin</button></div><div className="footer-legal"><p>Not affiliated with or endorsed by the Premier League or Fantasy Premier League.</p><span>© 2026 FPL Arena</span></div></footer>
  );
}
