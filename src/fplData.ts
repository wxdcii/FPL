export type GameMode = "name-10" | "who-am-i" | "price" | "trivia" | "head-to-head" | "captains-call" | "higher-lower" | "odd-one-out";

export type TriviaQuestion = {
  id: string;
  question: string;
  options: string[];
  answer: string;
  explanation: string;
  category: string;
  difficulty: "Beginner" | "Intermediate" | "Advanced";
};

export const triviaQuestions: TriviaQuestion[] = [
  {
    id: "trivia-1",
    question: "Who is the Premier League all-time leading goalscorer?",
    options: ["Wayne Rooney", "Alan Shearer", "Harry Kane", "Thierry Henry"],
    answer: "Alan Shearer",
    explanation: "Alan Shearer scored 260 Premier League goals.",
    category: "Premier League History",
    difficulty: "Beginner",
  },
  {
    id: "trivia-2",
    question: "Which FPL record does Erling Haaland hold?",
    options: ["Most assists", "Most points in a debut FPL season", "Most clean sheets", "Most hat-tricks"],
    answer: "Most points in a debut FPL season",
    explanation: "Haaland scored 272 FPL points in the 2022/23 season.",
    category: "Player Records",
    difficulty: "Intermediate",
  },
  {
    id: "trivia-3",
    question: "How many points does a clean sheet earn for a starting goalkeeper?",
    options: ["2", "4", "6", "8"],
    answer: "4",
    explanation: "A starting goalkeeper earns 4 points for a clean sheet.",
    category: "FPL Rules",
    difficulty: "Beginner",
  },
  {
    id: "trivia-4",
    question: "Which player holds the record for most Premier League assists?",
    options: ["Cesc Fabregas", "Kevin De Bruyne", "Ryan Giggs", "Mesut Ozil"],
    answer: "Ryan Giggs",
    explanation: "Ryan Giggs holds the Premier League assists record with 162.",
    category: "Premier League History",
    difficulty: "Advanced",
  },
  {
    id: "trivia-5",
    question: "How many substitutes can be used in a Premier League match?",
    options: ["3", "4", "5", "6"],
    answer: "5",
    explanation: "Premier League teams may use up to five substitutions in a match.",
    category: "FPL Rules",
    difficulty: "Beginner",
  },
];

export const nameTenQuestions = [
  {
    id: "name-1",
    title: "Name 10 Premier League clubs",
    prompt: "Name 10 clubs that have won the Premier League.",
    answers: ["Manchester United", "Arsenal", "Chelsea", "Manchester City", "Leicester City", "Liverpool", "Blackburn Rovers"],
  },
];

export const priceQuestions = [
  { id: "price-1", player: "Mohamed Salah", season: "2022/23 starting price", answer: 13.0 },
  { id: "price-2", player: "Erling Haaland", season: "2022/23 starting price", answer: 11.5 },
  { id: "price-3", player: "Harry Kane", season: "2021/22 starting price", answer: 12.5 },
];

export const mysteryPlayers = [
  {
    name: "Jamie Vardy",
    clues: [
      "I began my professional senior career outside the Premier League.",
      "I won the Premier League Golden Boot.",
      "I scored in 11 consecutive Premier League matches.",
      "I was part of Leicester City's 2015/16 title-winning squad.",
      "I am a striker known for fast counter-attacks.",
    ],
    explanation: "Jamie Vardy won the Golden Boot and broke the Premier League scoring streak record.",
  },
];

export const higherLowerQuestions = [
  { id: "hl-1", first: "Mohamed Salah", firstValue: 344, second: "Jamie Vardy", secondValue: 242, category: "FPL points", season: "2018/19", correct: "Higher" },
  { id: "hl-2", first: "Son Heung-min", firstValue: 258, second: "Kevin De Bruyne", secondValue: 251, category: "FPL points", season: "2020/21", correct: "Higher" },
];

export const oddOneOutQuestions = [
  {
    id: "odd-1",
    players: ["Arsenal", "Chelsea", "Tottenham", "Leicester City"],
    answer: "Leicester City",
    explanation: "Arsenal, Chelsea and Tottenham are based in London; Leicester City is not.",
  },
];
