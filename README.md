# FPL Arena

FPL Arena is an independent, fan-made Fantasy Premier League knowledge platform.

## Features

- Daily FPL challenge interface
- FPL Knowledge, Name 10, Who Am I, Price is Right
- Higher or Lower, Odd One Out, Captain's Call and live head-to-head matches
- Supabase sign-up/sign-in and cloud-saved scores for authenticated users
- Global leaderboard ranked by account points, with games played and best score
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
6. Run `supabase/fpl_seed.sql` if you want the starter records in the database. Those questions are intentionally marked `needs_research` and are not published to players.
7. Enable Email authentication in Supabase Authentication settings and configure the local/deployed site URL and redirect allow list.
8. Restart `npm.cmd run dev`.

Users can create an account from the Sign in button. Supabase may require email confirmation depending on the project's Email provider settings. Signed-in players' completed scores are stored in `fpl_sessions`; the leaderboard shows public profiles ranked by their total points. Guests can still play, but their scores stay on that device and are not listed globally.

Head-to-head rooms use Supabase Realtime. Players can search the online matchmaking queue or use a private six-character room code. Both players need the same hosted app URL and an active internet connection. Each of the five questions has a shared 15-second timer; the next question begins when both players answer or the timer expires. Correct answers start at 100 points and lose about 6 points per second (94 at one second, 70 at five seconds); timeouts and incorrect answers score zero. Room state is live only and is not stored as match history.

Captain's Call uses only historical player/Gameweek data imported into Supabase. Each answer is checked and scored by a database function; the 15-second deadline is server-enforced. Speed and correct-answer streak bonuses are applied server-side. Imported rounds stay pending review until an administrator checks the source and approves them. No sample historical statistics are generated.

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
