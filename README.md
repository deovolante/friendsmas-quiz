# Friendsmas Quiz

A live, host-led trivia game. Players join on their phones by QR code, the game runs on a TV, and the host controls it from his phone.

| Screen | Address | Who |
|---|---|---|
| TV | `/tv?g=XMAS` | Laptop, mirrored to the TV |
| Players | `/play?g=XMAS` | Everyone's phone (the QR code on the TV points here) |
| Host remote | `/host?g=XMAS` | John's phone |

The host secrets are in `host-secret.local` (git-ignored, on this machine only). There are two games on the hosted database: `XMAS` for the party and `SIM` for test runs.

## On the night

1. Open `/tv?g=XMAS` on the laptop, click **Tap to start** (this switches sound on), then press **F** for full screen.
2. Open `/host?g=XMAS` on your phone and enter the host secret.
3. **People** tab: check the guest list. The red badge counts who hasn't joined.
4. **Teams** tab: set keep-apart pairs and the number of teams, then shuffle. Re-shuffle or move people by hand if you like.
5. **Play** tab: the big button always does the next thing. The card above it shows what only you should see: the right answer, your notes, who hasn't answered, and during the spelling bee the word, how to say it, its definition and a sentence.

Laptop keyboard as a backup: **→** or **Space** next, **C** close the question, **M** mute, **H** enter the host secret (needed once for the keys to work).

Things worth knowing:

- A question closes by itself when the timer ends or when everyone has answered.
- Each question reveals in stages: how answers were spread, then the answer, then the leaderboard. "Skip leaderboard" on the reveal goes straight to the next question.
- A phone that locks, refreshes or changes network rejoins as the same player with the same score.
- Wrong name tapped, or a new phone: **People → Release**. Walk-ins: add them on the People tab; they are put on a team when they join.
- Someone who joins mid-question scores from the next one.
- **Void this question** removes its points. **Scores** tab adds or subtracts points with a reason.
- **Setup → Reset game** wipes scores and answers but keeps guests, joined phones, teams and questions. Use it after the rehearsal.

## Questions

Everything loads from one JSON file: **Setup → Load questions.json** on the host remote (or `node scripts/import.mjs your-file.json`). Importing replaces the whole set, and is only allowed before the quiz starts.

`content/questions.sample.json` has a working example of every round type. The shapes:

| Round `type` | `mode` | Each question needs |
|---|---|---|
| `multiple_choice` | `team` or `solo` | `prompt`, `options` (2 to 6), `correct` (counting from 0) |
| `music` | `team` or `solo` | Same as multiple choice. The TV says "Listen" and the remote reminds you to play the clip. |
| `picture_reveal` | `team` or `solo` | Same, plus `image`. Round `config.effect` is `blur` (default) or `zoom`. |
| `who_in_room` | always solo | `prompt` only |
| `closest_wins` | `team` or `solo` | `prompt`, `answer` (a number), optional `unit` |
| `spelling_bee` | n/a | No questions. `words: { easy: [], medium: [], hard: [] }`, each `{ word, pronunciation, definition, sentence }`. `config.spellers_per_team` defaults to 2. |
| `final_wager` | always team | `category` on the round, and exactly one multiple-choice question |

Optional on any question: `time_limit` in seconds (default 20, closest wins 30) and `host_notes` (shown only on the remote).

Pictures go in `public/images/` and are referenced as `/images/your-file.jpg`. They are part of the site, so adding one means deploying again.

Words needed for the bee: teams × spellers per team turns in total, and any difficulty can be picked every turn, so keep a few spare per tier. A swapped word is used up.

## Scoring

All values live in one config object per game (`games.config`, defaults in `private.default_config()` in the functions migration).

- Multiple choice and music: 500 for correct, plus up to 500 for speed, falling to zero over the time limit.
- Picture reveal: 1000 down to 300 across the timer for a correct answer.
- Who in this room: 500 to everyone who voted for the most-voted guest (ties all count).
- Closest wins: 1000 for the closest down to 0 for the furthest, by rank. Ties share the better score.
- Spelling bee: easy 300, medium 600, hard 1000, to the speller and to their team.
- Final wager: stake 0 to 50% of the team's score. Right wins the stake, wrong or no answer loses it.
- Team rounds score for the team. Solo rounds score for the player, and the team gets the average of its present members (a non-answer counts as zero).
- Joker: one per team per game, played from a phone on a round intro. Doubles that team's points for the round. Not allowed on the final wager.

## Development

```
npm install
npm run dev          # the app, against whatever .env.local points at
npm run build        # type-check and build
```

`.env.local` points at the hosted Supabase project (see `.env.example`). To work offline, copy `.env.localdb.example` over `.env.local` and run `npm run db`, which starts a real Postgres from Node (no Docker), applies `supabase/migrations`, and serves the same RPC endpoint on port 18321. The local database is wiped each time it stops and has no Realtime, so screens fall back to one-second polling.

### Simulation

`npm run simulate` plays a full game with 20 fake players over the real RPCs and checks the leaderboards against scores it works out independently (147 checks: joining races, shuffles, every round type, late joiners, timer expiry, voids, adjustments, jokers, wagers, awards).

It resets the game it is pointed at. By default that is the local database. To run it against the hosted `SIM` game:

```
SUPABASE_URL=https://guedurlxcjapcruirnmu.supabase.co SUPABASE_KEY=<publishable key> GAME_CODE=SIM HOST_SECRET=<SIM secret> npm run simulate
```

Never point it at `XMAS` once people have started joining.

### How it fits together

- All game logic is Postgres functions in `supabase/migrations`. Clients never write to tables; every table has row-level security on.
- `game_state.state` is the single public source of truth. It is rebuilt after every change and every screen renders purely from it, so a refresh always lands in the right place. Answers, spelling words and stakes are only copied into it at the reveal.
- Screens subscribe to that row over Realtime and also poll `get_state`, immediately on unlock or reconnect.
- Host actions carry the step number they were tapped on, so a double tap or a retry is ignored.
- Speed is measured on the server clock.

### Changing the database

Edit the files in `supabase/migrations` and test locally with `npm run db` and `npm run simulate`. The hosted project was loaded from those same files; apply later changes to it as new migrations.
