# FPL Arena

FPL Arena is an independent, fan-made Fantasy Premier League knowledge platform.

## Features

- FPL Knowledge, Name 10, Who Am I, Price is Right
- Higher or Lower, Odd One Out, Form Finder and live head-to-head matches
- Supabase sign-up/sign-in and named guest profiles
- Head-to-Head leaderboard for named guests and signed-in players, ranked by multiplayer points and matches played
- Local score history for guests
- Responsive desktop and mobile layouts

## Run locally

```powershell
npm.cmd install
npm.cmd run dev
```

Open the URL printed by Vite.

## Supabase setup

1. Create a Supabase project.
2. Copy `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` into `.env.local`.
3. Run `supabase/fpl_arena.sql` in the Supabase SQL editor.
4. Run `supabase/fpl_accounts_leaderboard.sql` in the Supabase SQL editor.
5. Run `supabase/fpl_question_bank.sql` in the Supabase SQL editor.
6. Run `supabase/fpl_football_data.sql` in the Supabase SQL editor.
7. Run `supabase/fpl_question_engine.sql` in the Supabase SQL editor.
8. Run `supabase/fpl_seed.sql` for the original starter records, then `supabase/fpl_question_bank_review.sql` to apply their source review and make the five checked multiple-choice questions available.
9. For the full current-season question bank, temporarily enable the `http` extension in the `extensions` schema. Run `supabase/fpl_current_season_question_import.sql` and `supabase/fpl_form_finder_current_season_import.sql`, then drop the extension after both imports finish.
10. Run `supabase/fpl_balanced_difficulty_rounds.sql` after the question imports to add calculation questions and balance five-question FPL Knowledge and Head-to-Head rounds: one easy, two medium, then two hard.
11. Run `supabase/fpl_signed_in_leaderboard.sql` to count completed signed-in Head-to-Head matches on the leaderboard.
12. Enable Email and Anonymous sign-ins in Supabase Authentication settings and configure the local/deployed site URL and redirect allow list.
13. Restart `npm.cmd run dev`.

Users can create an account from the Sign in button or choose a display name to create a persistent anonymous Supabase profile. Anonymous profiles are tied to the browser session and cannot be recovered if browser storage is cleared. Only completed Head-to-Head matches count toward the leaderboard; both named guest profiles and signed-in players can appear. It shows each public player's display name, match count, and points. Solo-game scores remain local.

Footer social links are shown only when their matching `VITE_SOCIAL_*` URL is configured. The newsletter form is shown only when `VITE_NEWSLETTER_ENDPOINT` is set to a real endpoint that accepts `POST { "email": "..." }` and returns HTTP 409 for duplicate subscriptions.

Head-to-head rooms use Supabase Realtime. Players can search the online matchmaking queue or use a private six-character room code. Both players need the same hosted app URL and an active internet connection. Each five-question match has one easy, two medium, and two hard questions, with a shared 15-second timer per question; the next question begins when both players answer or the timer expires. Correct answers start at 100 points and lose about 6 points per second (94 at one second, 70 at five seconds); timeouts and incorrect answers score zero. Signed-in players' verified match points and completed matches are stored for the leaderboard.

All single-player question games use the centralized question bank. Only approved questions can be selected; answer checks and scoring run in database functions. Question editors can add sources, accepted answers, options, and progressive clues, then send records to review. The current-season import scripts build questions from official FPL API values and attach the source URL and captured data to each record.

Form Finder uses continuous historical Gameweek records imported into Supabase. Each round contains four distinct players and actual points for every Gameweek in the range. The server computes totals, validates answers, enforces a 15-second deadline, and reveals the points breakdown after submission. The official FPL API import records each source and Gameweek breakdown and approves the source-checked rounds.

The football-data migration adds normalized tables for fixtures, player-club history, transfers, historical prices and ownership, season/Gameweek statistics, managers, records, source registry, data-import errors, and question quality/performance history. Dataset coverage depends on sourced records imported by an administrator; empty or unavailable statistics are not represented as zero.

The Admin page's **Season statistics** tab accepts sourced CSV or JSON records. JSON uses a top-level `records` array; each record needs `season` (`YYYY/YY`), `player_id`, and `player_name`, plus one or more optional numeric fields: `appearances`, `starts`, `minutes`, `goals`, `assists`, `non_penalty_goals`, `penalties`, `clean_sheets`, `goals_conceded`, `saves`, `bonus`, `yellow_cards`, `red_cards`, and `total_points`. CSV uses those names as columns. Blank fields stay unknown. Imports remain unverified until an administrator checks the source and approves them; the question generator only uses verified records. Replacing an already verified player-season record is blocked pending a dedicated correction workflow.

To enable the first administrator, create and confirm an account, then run this in the Supabase SQL editor with that account's email:

```sql
update public.fpl_profiles
set is_admin = true
where id = (
  select id from auth.users
  where lower(email) = lower('you@example.com')
);
```

In the Admin page, upload JSON or CSV data with a source title and HTTPS URL. JSON format:
The example below shows the required shape only; its player names and values are placeholders, not real data.

```json
{
  "rounds": [
    {
      "season": "2024/25",
      "gameweek": 12,
      "options": [
        { "player_id": 1, "player_name": "Player One", "club": "Club", "minutes": 90, "total_points": 12 },
        { "player_id": 2, "player_name": "Player Two", "club": "Club", "minutes": 90, "total_points": 8 },
        { "player_id": 3, "player_name": "Player Three", "club": "Club", "minutes": 90, "total_points": 5 },
        { "player_id": 4, "player_name": "Player Four", "club": "Club", "minutes": 90, "total_points": 3 }
      ]
    }
  ]
}
```

CSV columns are `season,gameweek,round_key,player_id,player_name,club,minutes,total_points`; each unique season/gameweek/round_key group must contain four players. Only import stats from sources that substantiate the values, and review each pending round before approving it.

## Source attribution and license

This repository is adapted from the original project copyright TomPast. The original material is licensed under [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/); this version has been modified into FPL Arena. The included `LICENSE` file retains the original attribution and terms.

## Production build

```powershell
npm.cmd run build
npm.cmd run preview
```
