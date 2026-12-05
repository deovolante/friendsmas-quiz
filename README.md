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
- A phone that locks, refreshes or changes network rejoins as the same player with the same score. Phones, the remote and the TV keep their screens awake while the quiz is running.
- A spelling still being typed when the clock runs out is sent as it stands.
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
| `spelling_knockout` | n/a | No questions. `words: [{ tier, word, accept, pronunciation, definition, sentence }]`, where `tier` runs 1 (easy) to 5 (impossible) and `accept` lists other spellings to mark right. See below. |
| `final_wager` | always team | `category` on the round, and exactly one multiple-choice question |
| `team_names` | n/a | No questions. Optional `prompt` and `time_limit` (default 60). See below. |

Optional on any question: `time_limit` in seconds (default 20, closest wins 30) and `host_notes` (shown only on the remote).

Pictures go in `public/images/` and are referenced as `/images/your-file.jpg`. They are part of the site, so adding one means deploying again.

Words needed for the bee: teams × spellers per team turns in total, and any difficulty can be picked every turn, so keep a few spare per tier. A swapped word is used up.

## Team names round

Put `{ "title": "Name your team", "type": "team_names" }` first in the questions file.

- **Naming.** Teams can name themselves on the Teams screen and again while this round is introduced. Two teams can't have the same name. Names lock when you open the vote.
- **Voting.** Everyone ranks the other teams' names on their phone, best first. Their own team isn't on the list.
- **Reveal.** The TV shows the standings from last place up, with first-place votes. Points go to teams only.

## Other behaviour

- After a shuffle, the TV deals the names into the teams one by one, with sound. Moving one person by hand just pops their name in.
- A choice that hasn't been locked in is sent automatically just before the timer ends (team answers, "who in this room" votes, closest-wins numbers and team names rankings). In a team round, the first teammate's answer to arrive counts.
- Picture reveal: the blur clears faster at the start and slows towards the end.
- The TV puts on a show around the game (all of it is screen-only, in `src/components/show.tsx` and the end of `src/styles.css`): a colour wipe between scenes, round title cards, a red pulse and heartbeat for the last five seconds, a "Time's up!" stamp, a drum roll before a multiple-choice answer lands, confetti, a leaderboard that fills from last place up and counts the scores, and a staged finale. Every sound follows the TV's mute (**M**).
- Phones hold a multiple-choice result back for about a second so they don't beat the TV's drum roll, then flash the points across the screen.

## Knockout spelling bee

`content/spelling-knockout.json` holds the full round with its 73 words. Copy the round object into your questions file where you want it to fall in the quiz.

- **Heats.** You read the word and its sentence from the remote, then tap **Open typing**. Everyone still in types it on their phone at once, on a built-in keyboard so autocorrect cannot help. It closes when they are all in or after 25 seconds. A wrong or missing spelling costs one of two lives. The TV then shows the word and every wrong attempt.
- **Words get harder**: one easy, two medium, two hard, two very hard, then impossible.
- **Steal.** Players who are out keep typing. If someone still in gets a word wrong, the fastest knocked-out player to spell it right comes back with one life. Once per player, and not on impossible words.
- If a word beats everyone left, they all stay in (and a steal on that word still counts).
- **Final.** With two left, phones go down and they spell aloud while you tap **Correct** or **Wrong**. It is sudden death: a miss only counts if the other finalist then spells that same word. Each finalist can phone a friend once (pick the friend on the remote: their phone shows the word, they give one letter and may lie). **Language of origin** puts a made-up etymology on the TV.
- **Type-off.** After five final words with no winner, or whenever you tap **Settle it with a type-off**, the finalists both type one last word. Closest spelling wins and the faster entry breaks a tie. The same happens if more than two are still in after ten heats.
- **Fix lives** on the remote, between words, undoes a ruling you disagree with.

Round `config` can change `lives` (2), `time_limit` (25), `tier_words` (`[1,2,2,2]`), `max_words` (10), `final_tiers` (`[3,4,4,5,5]`) and the points below. The defaults are in `private.ko_cfg()` in the knockout migration.

## Scoring

All values live in one config object per game (`games.config`, defaults in `private.default_config()` in the functions migration).

- Multiple choice and music: 500 for correct, plus up to 500 for speed, falling to zero over the time limit.
- Picture reveal: 1000 down to 300 across the timer for a correct answer.
- Who in this room: 500 to everyone who voted for the most-voted guest (ties all count).
- Closest wins: 1000 for the closest down to 0 for the furthest, by rank. Ties share the better score.
- Spelling bee: easy 300, medium 600, hard 1000, to the speller and to their team.
- Knockout spelling bee: 200, 300, 400, 500 or 600 per word typed right while still in, by tier. 500 per word spelled aloud in the final. 1000 to the champion and 500 to the runner-up. Each team gets the average of what its players earned.
- Final wager: stake 0 to 50% of the team's score. Right wins the stake, wrong or no answer loses it.
- Team rounds score for the team. Solo rounds score for the player, and the team gets the average of its present members (a non-answer counts as zero).
- Joker: one per team per game, played from a phone on a round intro. Doubles that team's points for the round. Team rounds only: not on solo rounds (including the knockout bee and the team names round) or the final wager.
- Team names: 1000 for the best-ranked name down to 0 for the last, by rank. Ties share the better score. A team's place is its average placing across everyone's ballots, so team size doesn't matter. Change the top score with `games.config.team_names.max`.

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

`npm run simulate:ko` does the same for the knockout spelling bee (68 checks: lives, steals, reinstatement, the spoken final, phone a friend, type-offs, repeated taps and the scores).

To click through the screens against the local database without touching `.env.local`, copy `.env.localdb.example` to `.env.localdb` and run `npm run dev -- --mode localdb`.

### How it fits together

- All game logic is Postgres functions in `supabase/migrations`. Clients never write to tables; every table has row-level security on.
- `game_state.state` is the single public source of truth. It is rebuilt after every change and every screen renders purely from it, so a refresh always lands in the right place. Answers, spelling words and stakes are only copied into it at the reveal.
- Screens subscribe to that row over Realtime and also poll `get_state`, immediately on unlock or reconnect.
- Host actions that move the game on carry the step number they were tapped on, so a double tap or a retry is ignored. The remote also holds its big button for a moment after each step.
- Speed is measured on the server clock.

### Changing the database

Edit the files in `supabase/migrations` and test locally with `npm run db` and `npm run simulate`. The hosted project was loaded from those same files; apply later changes to it as new migrations.
