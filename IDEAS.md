# Ideas to build later

Noted 5 Dec 2026 during the live test. Ideas 1 to 5 were built and deployed on 5 Dec 2026; see the README for how they work.

## 1. Visual team shuffle on the TV

When the host shuffles teams on the remote (Teams tab), the TV shows it as it happens instead of just the final list.

- Names spin or shuffle in the middle of the screen, then fly one by one into their team columns.
- Teams fill up in turn so the room can cheer each pick.
- A re-shuffle runs the animation again. Moving one person by hand just slides that name across.
- Sound to go with it (drum roll, a "ding" per name), following the TV's mute setting.

## 2. Team naming competition (first thing in the game)

Before question 1, each team comes up with a team name, and everyone votes. It scores points like a normal round.

- **First in the running order**: it comes right after teams are made and before the first real question.
- **Entering names**: each team submits its name from a phone (one per team, or anyone on the team, with the last entry winning). The host can fix or type a name on the remote.
- **Voting**: everyone ranks the team names on their phone. Nobody can vote for their own team.
- **Points**: by rank, like Closest wins (for example 1000 for the top name down to 0 for the last, ties sharing the better score). Exact values go in the game config.
- **TV**: shows the names as they come in, then the voting, then the result from last place up to the winner.
- **After it**: the winning names become the team names for the rest of the game, on every screen.

Questions to settle:
- Does each team rank all the names, or just pick a favourite? (Asked for: rank.)
- Is there a time limit for coming up with names, or does the host move on when ready?
- Should it be a round type in `questions.json` (so it can be moved or left out), or always on?

## 3. Lock in a selection when the timer runs out

If someone has picked an answer but not pressed **Lock in** when time ends, their pick is sent automatically, as the spelling bee already does with a half-typed word.

Where this matters today (from `src/views/Play.tsx`):
- **Team multiple choice, music and picture reveal**: tapping an option only selects it, and a separate Lock in button sends it. A pick that wasn't locked in is lost.
- **Who in this room**: same: a name is selected, then Vote sends it.
- **Closest wins**: a number typed but not sent.
- Solo multiple choice already sends on the tap, so it's unaffected.

Things to decide:
- For a team question, whose pick counts if two teammates have different selections? Options: the most recent pick on the team, or the most common one.
- The phone has to send it just before the clock ends (or the database has to allow it a second or two late), so a slow connection doesn't lose it.
- The phone should show "Locked in automatically" so people know it counted.

## 4. Jokers on team rounds only

**Decided 5 Dec 2026: team rounds only.** No joker on any solo round or the final wager.

Today a joker can be played on any round except the final wager. On a solo round it doubles only the team's score (the average of its players); individual scores are not doubled. Anyone on the team can play it from their phone during the round intro.

In the party game that leaves these rounds open to a joker: Christmas classics, Picture this and Closest wins (team), and Quick fire, Who in this room, Name that tune and the Spelling Bee (solo).

Points for limiting it to team rounds:
- The team decides together on a team question, rather than betting on how each person does alone.
- Who in this room hands 500 to everyone who picks the most-voted guest, so a joker there is close to free points.

Points against:
- Only three rounds are left to choose from.
- On solo rounds a weaker team can bank on its one strong player, which some may enjoy.

Middle option (not chosen): block only Who in this room (and maybe the Spelling Bee).

To build: `play_joker` refuses when the round's mode is solo; the phone hides the joker button and the TV hides "Jokers can be played now" on solo round intros; update the joker line in the README.

## 5. Picture this: the blur clears too slowly

Feedback from the test: the photo stays blurred too long and feels odd.

How it works now (`src/views/Tv.tsx`, around line 385): the blur starts at 9vh and falls in a straight line to zero over the timer (20 seconds unless the question sets its own). Heavy blur looks much the same whether it's 9vh or 5vh, so for most of the timer the picture is an unreadable smudge, and it only becomes recognisable in the last few seconds.

Options:
- **Ease the curve** so most of the clearing happens early, e.g. blur = 9vh × (time left)², or a curve that drops quickly then slows near the end.
- **Start less blurred** (say 5–6vh instead of 9vh).
- **Reveal in steps** (e.g. 5 jumps), so each step is a clear "it got sharper" moment the room notices.
- **Shorter timer** for this round, via `time_limit` on the questions.

Points also fall over the timer (1000 to 300), so a faster reveal makes early answers easier. Check that still feels fair. Test on the real TV, since blur in vh depends on screen size.
