// Drives a full game with 20 fake players over the real RPCs and checks the
// results against scores worked out independently here.
//
//   Local:   npm run db        (in one terminal)
//            npm run simulate  (in another)
//   Hosted:  SUPABASE_URL=... SUPABASE_KEY=... GAME_CODE=SIM HOST_SECRET=... npm run simulate
//
// It resets the game it is pointed at. Do not aim it at the real party game
// once people have started joining.

const URL = (process.env.SUPABASE_URL ?? 'http://localhost:18321').replace(/\/$/, '')
const KEY = process.env.SUPABASE_KEY ?? 'local'
const CODE = process.env.GAME_CODE ?? 'XMAS'
const SECRET = process.env.HOST_SECRET ?? 'rehearsal'

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

async function rpc(fn, args) {
  const res = await fetch(`${URL}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: KEY, Authorization: `Bearer ${KEY}` },
    body: JSON.stringify(args),
  })
  const body = await res.json().catch(() => null)
  if (!res.ok) throw new Error(body?.message ?? `${res.status} ${res.statusText}`)
  return body
}
const host = (fn, extra = {}) => rpc(fn, { p_code: CODE, p_secret: SECRET, ...extra })
const hostState = () => host('host_get_state')
const advance = async (action = 'next') => {
  const s = await hostState()
  return host('host_advance', { p_expected_step: s.state.step, p_action: action })
}
const player = (p) => rpc('get_state', { p_code: CODE, p_token: p.token })
const answer = (p, questionId, choice) =>
  rpc('submit_answer', { p_code: CODE, p_token: p.token, p_question: questionId, p_payload: { choice } })
const fails = async (promise) => {
  try {
    await promise
    return null
  } catch (e) {
    return e.message
  }
}

let passed = 0
const failures = []
function check(name, ok, detail = '') {
  if (ok) {
    passed++
    console.log(`  ok    ${name}`)
  } else {
    failures.push(name)
    console.log(`  FAIL  ${name}${detail ? `  -> ${detail}` : ''}`)
  }
}
const section = (t) => console.log(`\n${t}`)

const NAMES = ['Alex', 'Bea', 'Callum', 'Dana', 'Eli', 'Freya', 'Gus', 'Hana', 'Idris', 'Jo',
  'Kit', 'Lena', 'Mo', 'Nina', 'Omar', 'Priya', 'Quinn', 'Rosa', 'Sam', 'Tess']

const mc = (prompt, correct, time_limit = 20) => ({ prompt, options: ['A', 'B', 'C', 'D'], correct, time_limit })
const QUESTIONS = {
  rounds: [
    { title: 'Team warm-up', type: 'multiple_choice', mode: 'team',
      questions: [mc('T1', 1), mc('T2', 0), mc('T3 (short)', 2, 3), mc('T4 (skipped)', 3)] },
    { title: 'Solo sprint', type: 'multiple_choice', mode: 'solo',
      questions: [mc('S1', 3), mc('S2', 0), mc('S3 (short)', 1, 3)] },
    { title: 'Name that tune', type: 'music', mode: 'solo', questions: [mc('M1', 2)] },
  ],
}

// The scoring rules, written out again here so the server is checked against
// an independent calculation rather than against itself.
const mcPoints = (correct, elapsedMs, limitS) =>
  correct ? 500 + Math.round(500 * Math.max(0, 1 - elapsedMs / (limitS * 1000))) : 0

const picturePoints = (correct, elapsedMs, limitS) =>
  correct ? Math.round(1000 - 700 * Math.min(1, elapsedMs / (limitS * 1000))) : 0
const BEE_POINTS = { easy: 300, medium: 600, hard: 1000 }

// What the sim itself did at the spelling bee, so those points are checked
// against known outcomes: [{ guest_id, team_id, points, joker }]
const beeLog = []

/** Points per answer for one question, by the rules in the brief. */
function scoreQuestion(exp, q) {
  const answers = exp.answers.filter((a) => a.question_id === q.id)
  const out = new Map()
  if (q.type === 'who_in_room') {
    const tally = {}
    for (const a of answers) tally[a.payload.guest_id] = (tally[a.payload.guest_id] ?? 0) + 1
    const most = Math.max(0, ...Object.values(tally))
    for (const a of answers) out.set(a, tally[a.payload.guest_id] === most ? 500 : 0)
  } else if (q.type === 'closest_wins') {
    const diffs = answers.map((a) => Math.abs(a.payload.value - q.correct))
    answers.forEach((a, i) => {
      const rank = 1 + diffs.filter((d) => d < diffs[i]).length // ties share the better rank
      out.set(a, answers.length === 1 ? 1000 : Math.round((1000 * (answers.length - rank)) / (answers.length - 1)))
    })
  } else if (q.type === 'final_wager') {
    for (const a of answers) {
      const stake = exp.wagers.find((w) => w.team_id === a.team_id && w.round_id === q.round_id)?.amount ?? 0
      out.set(a, a.payload.choice === q.correct ? stake : -stake)
    }
  } else if (q.type === 'picture_reveal') {
    for (const a of answers) out.set(a, picturePoints(a.payload.choice === q.correct, a.elapsed_ms, q.time_limit))
  } else {
    for (const a of answers) out.set(a, mcPoints(a.payload.choice === q.correct, a.elapsed_ms, q.time_limit))
  }
  return { answers, pts: (a) => out.get(a) }
}

function expectedTotals(exp) {
  const teams = Object.fromEntries(exp.teams.map((t) => [t.id, 0]))
  const players = Object.fromEntries(exp.guests.map((g) => [g.id, 0]))
  const hasJoker = (teamId, roundId) => exp.jokers.some((j) => j.team_id === teamId && j.round_id === roundId)

  for (const q of exp.questions) {
    if (q.voided || q.status !== 'closed') continue
    const { answers, pts } = scoreQuestion(exp, q)
    const forTeam = Object.fromEntries(exp.teams.map((t) => [t.id, 0]))
    if (q.mode === 'team') {
      for (const a of answers.filter((a) => a.is_team_lock)) forTeam[a.team_id] += pts(a)
      if (q.type === 'final_wager') {
        // A team that staked but never locked in loses its stake.
        for (const w of exp.wagers.filter((w) => w.round_id === q.round_id)) {
          if (!answers.some((a) => a.team_id === w.team_id)) forTeam[w.team_id] -= w.amount
        }
      }
    } else {
      for (const a of answers) players[a.guest_id] += pts(a)
      for (const t of exp.teams) {
        const members = exp.guests.filter((g) => g.team_id === t.id && g.present && g.claimed_ms <= q.opened_ms)
        if (!members.length) continue
        const sum = members.reduce((n, g) => {
          const a = answers.find((x) => x.guest_id === g.id)
          return n + (a ? pts(a) : 0)
        }, 0)
        forTeam[t.id] += Math.round(sum / members.length)
      }
    }
    for (const t of exp.teams) {
      const mult = q.type !== 'final_wager' && hasJoker(t.id, q.round_id) ? 2 : 1
      teams[t.id] += forTeam[t.id] * mult
    }
  }
  for (const turn of beeLog) {
    players[turn.guest_id] += turn.points
    teams[turn.team_id] += turn.points * (turn.joker ? 2 : 1)
  }
  for (const e of exp.score_events.filter((e) => e.reason.startsWith('adjust'))) {
    if (e.team_id) teams[e.team_id] += e.points
    if (e.guest_id) players[e.guest_id] += e.points
  }
  return { teams, players }
}

async function checkTotals(label) {
  const exp = await host('host_export')
  const want = expectedTotals(exp)
  const teamDiff = exp.teams.filter((t) => want.teams[t.id] !== exp.team_totals[t.id])
  const playerDiff = exp.guests.filter((g) => want.players[g.id] !== exp.player_totals[g.id])
  check(`${label}: team totals match the independent calculation`, teamDiff.length === 0,
    teamDiff.map((t) => `${t.name} server ${exp.team_totals[t.id]} expected ${want.teams[t.id]}`).join('; '))
  check(`${label}: player totals match the independent calculation`, playerDiff.length === 0,
    playerDiff.map((g) => `${g.name} server ${exp.player_totals[g.id]} expected ${want.players[g.id]}`).join('; '))
  return exp
}

const word = (w) => ({ word: w, definition: `definition of ${w}`, sentence: `a sentence with ${w}`, pronunciation: w })
const QUESTIONS_2 = {
  rounds: [
    { title: 'Picture this', type: 'picture_reveal', mode: 'team', config: { effect: 'blur' },
      questions: [{ ...mc('Who is this?', 2), image: '/images/sample.svg' }] },
    { title: 'Who in this room', type: 'who_in_room',
      questions: [{ prompt: 'Most likely to miss their flight?' }, { prompt: 'Most likely to nap by 9pm?' }] },
    { title: 'Closest wins (teams)', type: 'closest_wins', mode: 'team',
      questions: [{ prompt: 'How many?', answer: 100, unit: 'things' }] },
    { title: 'Closest wins (solo)', type: 'closest_wins', mode: 'solo',
      questions: [{ prompt: 'How far?', answer: 50 }] },
    { title: 'Spelling bee', type: 'spelling_bee', config: { spellers_per_team: 2 },
      words: {
        easy: ['tinsel', 'sleigh', 'holly'].map(word),
        medium: ['poinsettia', 'frankincense', 'mistletoe'].map(word),
        hard: ['wassail', 'yuletide', 'myrrh', 'epiphany'].map(word),
      } },
    { title: 'Final wager', type: 'final_wager', category: 'Christmas films',
      questions: [mc('The last one', 1)] },
  ],
}
const BEE_WORDS = Object.values(QUESTIONS_2.rounds[4].words).flat().map((w) => w.word)

async function partTwo(players) {
  section('Part two: the other round types')
  const variant = (fn) => {
    const d = structuredClone(QUESTIONS_2)
    fn(d)
    return fails(host('host_import_questions', { p_data: d }))
  }
  await host('host_reset_game')
  check('import rejects a picture question with no image', (await variant((d) => delete d.rounds[0].questions[0].image)) !== null)
  check('import rejects "who in this room" as a team round', (await variant((d) => (d.rounds[1].mode = 'team'))) !== null)
  check('import rejects a closest-wins question with no number', (await variant((d) => (d.rounds[2].questions[0].answer = 'lots'))) !== null)
  check('import rejects a final wager with two questions', (await variant((d) => d.rounds[5].questions.push(mc('extra', 0)))) !== null)
  check('import rejects a spelling bee with no words', (await variant((d) => (d.rounds[4].words = {}))) !== null)
  let hs = await host('host_import_questions', { p_data: QUESTIONS_2 })
  check('import loads 6 rounds, 6 questions, 10 spelling words',
    hs.imported.rounds === 6 && hs.imported.questions === 6 && hs.imported.words === 10, JSON.stringify(hs.imported))

  hs = await advance() // lobby -> teams (teams kept from part one)
  check('reset keeps the teams and the joined phones', hs.state.phase === 'teams' && hs.state.guests.filter((g) => g.claimed).length === 19)
  let st = hs.state
  const present = players.slice(0, 19)
  const teamIds = st.teams.map((t) => t.id)
  const members = teamIds.map((id) => present.filter((p) => st.guests.find((g) => g.id === p.id).team_id === id))
  const totals = async () => (await host('host_export')).team_totals

  // --- Picture reveal, with a joker -------------------------------------
  hs = await advance()
  check('picture round intro', hs.state.phase === 'round_intro' && hs.state.round.type === 'picture_reveal')
  let v = await rpc('play_joker', { p_code: CODE, p_token: members[0][0].token })
  check('a team plays its joker on the round intro', v.state.round.jokers.includes(teamIds[0]) && v.me.joker_available === false)
  check('a team cannot play a second joker', (await fails(rpc('play_joker', { p_code: CODE, p_token: members[0][1].token }))) !== null)
  hs = await advance()
  let q = hs.state.question
  check('picture question carries its image and options', q.kind === 'picture_reveal' && q.image === '/images/sample.svg' && q.options.length === 4)
  await answer(members[0][0], q.id, 2)
  await sleep(2000)
  await answer(members[1][0], q.id, 2)
  await answer(members[2][0], q.id, 0)
  await advance('close')
  let exp = await host('host_export')
  const pic = (i) => exp.answers.find((a) => a.question_id === q.id && a.team_id === teamIds[i])
  check('picture: earlier correct answer scores more, between 300 and 1000',
    pic(0).points > pic(1).points && pic(0).points <= 1000 && pic(1).points >= 300 && pic(1).points <= 940, `${pic(0).points} vs ${pic(1).points}`)
  check('picture: wrong answer scores 0', pic(2).points === 0)
  check('joker doubles that team\'s points for the round', exp.team_totals[teamIds[0]] === pic(0).points * 2 && exp.team_totals[teamIds[1]] === pic(1).points)
  await advance(); await advance()
  await checkTotals('after the picture round')

  // --- Who in this room --------------------------------------------------
  hs = await advance()
  check('jokers can only be played on a round intro... and this is one', hs.state.phase === 'round_intro' && hs.state.round.type === 'who_in_room')
  check('no jokers on a solo round', (await fails(rpc('play_joker', { p_code: CODE, p_token: members[2][0].token }))) !== null)
  hs = await advance()
  q = hs.state.question
  check('nobody can vote for someone who is not here',
    (await fails(rpc('submit_answer', { p_code: CODE, p_token: present[0].token, p_question: q.id, p_payload: { guest_id: players[19].id } }))) !== null)
  const vote = (p, target) => rpc('submit_answer', { p_code: CODE, p_token: p.token, p_question: q.id, p_payload: { guest_id: target.id } })
  for (let i = 0; i < 19; i++) await vote(present[i], i < 10 ? present[0] : present[1])
  st = (await player(present[0])).state
  check('all votes in closes the question; the tally stays hidden until the reveal', st.phase === 'question_closed' && !('tally' in st.question) && !('correct' in st.question))
  hs = await advance()
  check('reveal shows the tally with the most-voted guest on top',
    hs.state.question.tally[0].name === 'Alex' && hs.state.question.tally[0].count === 10 && hs.state.question.correct.length === 1)
  exp = await host('host_export')
  const votes = exp.answers.filter((a) => a.question_id === q.id)
  check('everyone who voted with the majority scores 500, the rest 0',
    votes.filter((a) => a.points === 500).length === 10 && votes.filter((a) => a.points === 0).length === 9)
  await advance()
  hs = await advance()
  q = hs.state.question
  await vote(present[2], present[5]); await vote(present[3], present[5])
  await vote(present[4], present[6]); await vote(present[7], present[6])
  await advance('close')
  exp = await host('host_export')
  check('a tie for most votes: both sets of voters score',
    exp.answers.filter((a) => a.question_id === q.id && a.points === 500).length === 4)
  await advance(); await advance()
  await checkTotals('after who in this room')

  // --- Closest wins, team ------------------------------------------------
  await advance()
  hs = await advance()
  q = hs.state.question
  const guess = (p, value) => rpc('submit_answer', { p_code: CODE, p_token: p.token, p_question: q.id, p_payload: { value } })
  check('closest wins rejects a non-number', (await fails(guess(members[0][0], 'ninety'))) !== null)
  await guess(members[0][0], 90); await guess(members[1][0], 110); await guess(members[2][0], 150)
  v = await guess(members[3][0], 500)
  check('closed stage shows the guesses but not the answer', v.state.phase === 'question_closed' && v.state.question.guesses.length === 4 && !('correct' in v.state.question))
  exp = await host('host_export')
  const cw = (i) => exp.answers.find((a) => a.question_id === q.id && a.team_id === teamIds[i]).points
  check('closest wins: tie for closest shares 1000, then 333, furthest 0',
    cw(0) === 1000 && cw(1) === 1000 && cw(2) === 333 && cw(3) === 0, [cw(0), cw(1), cw(2), cw(3)].join())
  hs = await advance()
  check('reveal shows the true value and the ranking', hs.state.question.correct === 100 && hs.state.question.ranking.length === 4 && hs.state.question.unit === 'things')
  await advance()

  // --- Closest wins, solo ------------------------------------------------
  await advance()
  hs = await advance()
  q = hs.state.question
  const vals = [50, 49, 60, 0, 51]
  for (let i = 0; i < 5; i++) await guess(present[i], vals[i])
  await advance('close')
  exp = await host('host_export')
  const cs = present.slice(0, 5).map((p) => exp.answers.find((a) => a.question_id === q.id && a.guest_id === p.id).points)
  check('closest wins solo: 1000, 750, 250, 0, 750 by rank', cs.join() === '1000,750,250,0,750', cs.join())
  await advance(); await advance()
  await checkTotals('after closest wins')

  // --- Spelling bee --------------------------------------------------------
  hs = await advance()
  check('spelling bee intro', hs.state.phase === 'round_intro' && hs.state.round.type === 'spelling_bee' && hs.host.next.kind === 'bee')
  await rpc('play_joker', { p_code: CODE, p_token: members[1][0].token })
  hs = await advance()
  check('bee starts with a speller from the first team', hs.state.phase === 'bee' && hs.state.bee.stage === 'speller' &&
    hs.state.bee.turn === 1 && hs.state.bee.total === 8 && hs.state.bee.team_id === teamIds[0] && !!hs.state.bee.speller_name)
  const bee = (action, arg = null) => hostState().then((s) => host('host_bee', { p_expected_step: s.state.step, p_action: action, p_arg: arg }))
  const leaked = (state) => BEE_WORDS.filter((w) => JSON.stringify(state).includes(w))
  const first = hs.state.bee.speller_id
  hs = await bee('reroll')
  check('host can re-roll the speller', hs.state.bee.speller_id !== first && hs.state.bee.team_id === teamIds[0])
  hs = await bee('pick', members[0][0].id)
  check('host can pick the speller by hand', hs.state.bee.speller_id === members[0][0].id)
  check('host cannot judge before a difficulty is chosen', (await fails(bee('correct'))) !== null)

  const plan = ['hard', 'easy', 'medium', 'hard', 'easy', 'medium', 'hard', 'easy']
  const verdicts = [true, true, false, true, true, true, false, true]
  const seenWords = []
  const turnTeams = []
  const spellers = []
  let earlyLeak = false
  for (let t = 0; t < 8; t++) {
    hs = await hostState()
    if (hs.state.bee.turn !== t + 1 || hs.state.bee.stage !== 'speller') throw new Error(`bee out of step at turn ${t + 1}`)
    hs = await bee('difficulty', plan[t])
    if (leaked(hs.state).length) earlyLeak = true
    if (t === 0) {
      check('host remote shows the word, hint, definition and sentence', !!hs.host.bee.word && hs.host.bee.definition.includes(hs.host.bee.word) && !!hs.host.bee.sentence && !!hs.host.bee.pronunciation)
      const tv = await rpc('get_state', { p_code: CODE, p_token: null })
      check('the word is not on the TV or any phone while it is being spelled',
        leaked(tv.state).length === 0 && leaked((await player(present[3])).state).length === 0 && tv.state.bee.stage === 'spelling')
      const w1 = hs.host.bee.word
      hs = await bee('new_word')
      check('host can swap the word for another of the same difficulty', hs.host.bee.word !== w1)
      seenWords.push(w1)
    }
    const speller = hs.state.bee.speller_id, team = hs.state.bee.team_id
    seenWords.push(hs.host.bee.word)
    turnTeams.push(team); spellers.push(speller)
    const step = hs.state.step
    const action = verdicts[t] ? 'correct' : 'incorrect'
    const judged = await Promise.all([
      host('host_bee', { p_expected_step: step, p_action: action, p_arg: null }),
      host('host_bee', { p_expected_step: step, p_action: action, p_arg: null }),
    ])
    hs = await hostState()
    if (t === 0) {
      check('double-tapped verdict is only counted once', judged.filter((j) => j.stale).length === 1)
      check('after judging, the TV shows the word and the result',
        hs.state.bee.stage === 'judged' && hs.state.bee.word === hs.host.bee.word && hs.state.bee.correct === true && hs.state.bee.points === 1000)
      check('host must move on before changing the speller', (await fails(bee('reroll'))) !== null)
    }
    beeLog.push({ guest_id: speller, team_id: team, points: verdicts[t] ? BEE_POINTS[plan[t]] : 0, joker: team === teamIds[1] })
    hs = await advance()
  }
  check('the word never reached the public state before judging', !earlyLeak)
  check('eight turns, two per team, in rotation', teamIds.every((id) => turnTeams.filter((x) => x === id).length === 2) && turnTeams.slice(0, 4).join() === teamIds.join())
  check('no word was used twice', new Set(seenWords).size === seenWords.length, seenWords.join())
  check('each team sent two different spellers', teamIds.every((id) => new Set(spellers.filter((_, i) => turnTeams[i] === id)).size === 2))
  check('after the last turn comes the leaderboard', hs.state.phase === 'leaderboard' && hs.state.bee === null)
  exp = await checkTotals('after the spelling bee')
  const spell = exp.score_events.filter((e) => e.reason === 'spelling')
  check('spelling points go to the speller and the team in full', spell.length === 6 && spell.every((e) => e.guest_id && e.team_id))
  check('the bee joker doubled team points only', exp.score_events.filter((e) => e.reason === 'joker' && !e.question_id).every((e) => e.team_id === teamIds[1] && !e.guest_id))

  // --- Final wager ---------------------------------------------------------
  hs = await advance()
  check('final wager intro shows the category', hs.state.phase === 'round_intro' && hs.state.round.type === 'final_wager' && hs.state.round.category === 'Christmas films')
  const before = await totals()
  v = await player(members[0][0])
  const max0 = Math.floor(before[teamIds[0]] * 0.5)
  check('phone shows the most the team may stake (half its score)', v.me.wager.max === max0 && v.me.wager.amount === null, `${v.me.wager.max} vs ${max0}`)
  const stake = (p, amount) => rpc('set_wager', { p_code: CODE, p_token: p.token, p_amount: amount })
  check('a stake over the limit is refused', (await fails(stake(members[0][0], max0 + 1))) !== null)
  check('no jokers on the final wager', (await fails(rpc('play_joker', { p_code: CODE, p_token: members[2][0].token }))) !== null)
  await stake(members[0][0], 10)
  await stake(members[0][1], max0) // a teammate changes it
  await stake(members[1][0], 100)
  v = await stake(members[2][0], 0)
  check('TV knows who has staked but not how much',
    v.state.round.wagers_in.length === 3 && !JSON.stringify(v.state).includes('"amount"') && !JSON.stringify(v.state).includes('"stake"'))
  hs = await hostState()
  check('host can see the stakes', hs.host.wagers.find((w) => w.team_id === teamIds[0]).amount === max0)
  hs = await advance()
  q = hs.state.question
  check('stakes close when the question opens', (await fails(stake(members[3][0], 5))) !== null)
  await answer(members[0][0], q.id, 1)
  await answer(members[1][0], q.id, 0)
  await answer(members[2][0], q.id, 1)
  await advance('close')
  hs = await advance()
  const after = await totals()
  check('right answer wins the stake, wrong loses it, no stake no change',
    after[teamIds[0]] === before[teamIds[0]] + max0 && after[teamIds[1]] === before[teamIds[1]] - 100 &&
    after[teamIds[2]] === before[teamIds[2]] && after[teamIds[3]] === before[teamIds[3]],
    teamIds.map((id) => after[id] - before[id]).join())
  check('stakes are shown at the reveal', hs.state.question.results.find((r) => r.team_id === teamIds[0]).stake === max0)
  v = await player(members[1][0])
  check('phone shows the stake lost', v.me.result.points === -100 && v.me.result.correct === false)
  await advance()
  hs = await advance()
  check('awards', hs.state.phase === 'awards')
  const keys = hs.state.awards.map((a) => a.key)
  check('awards include spelling champion and most-voted guest', keys.includes('spelling') && keys.includes('voted'), keys.join())
  check('most-voted guest is Alex', hs.state.awards.find((a) => a.key === 'voted').name === 'Alex')
  const fin = await checkTotals('final (part two)')
  check('final leaderboard matches the audit totals', hs.state.leaderboard.teams.every((t) => t.score === fin.team_totals[t.id]))
  console.log('\nAwards:')
  for (const a of hs.state.awards) console.log(`  ${a.title}: ${a.name} (${a.detail})`)
}

async function partThree(players) {
  section('Part three: the team names round, and jokers on team rounds only')
  await host('host_reset_game')
  check('import rejects a team names round marked solo',
    (await fails(host('host_import_questions', { p_data: { rounds: [{ title: 'Names', type: 'team_names', mode: 'solo' }] } }))) !== null)
  let hs = await host('host_import_questions', { p_data: { rounds: [
    { title: 'Name your team', type: 'team_names', time_limit: 30 },
    { title: 'Solo after', type: 'multiple_choice', mode: 'solo', questions: [mc('X', 0)] },
  ] } })
  check('import loads the team names round as one question',
    hs.imported.rounds === 2 && hs.imported.questions === 2 && hs.host.rounds[0].type === 'team_names', JSON.stringify(hs.imported))

  hs = await advance() // lobby -> teams
  hs = await advance() // teams -> round intro
  check('team names round intro', hs.state.phase === 'round_intro' && hs.state.round.type === 'team_names')
  const present = players.slice(0, 19)
  const teamIds = hs.state.teams.map((t) => t.id)
  const teamOf = (p) => hs.state.guests.find((g) => g.id === p.id).team_id
  const members = teamIds.map((id) => present.filter((p) => teamOf(p) === id))
  check('no jokers on the team names round', (await fails(rpc('play_joker', { p_code: CODE, p_token: members[0][0].token }))) !== null)

  const setName = (p, name) => rpc('set_team_name', { p_code: CODE, p_token: p.token, p_name: name })
  for (let i = 0; i < teamIds.length; i++) await setName(members[i][0], `Sim Name ${i + 1}`)
  check('two teams cannot take the same name', (await fails(setName(members[1][0], 'sim name 1'))) !== null)
  let st = (await player(present[0])).state
  check('teams rename themselves on the round intro', teamIds.every((id, i) => st.teams.find((t) => t.id === id).name === `Sim Name ${i + 1}`))

  hs = await advance() // open the vote
  const q = hs.state.question
  check('the vote opens with the round time limit', hs.state.phase === 'question_open' && q.kind === 'team_names' && q.time_limit === 30)
  const vote = (p, order) => rpc('submit_answer', { p_code: CODE, p_token: p.token, p_question: q.id, p_payload: { order } })
  const others = (p) => teamIds.filter((t) => t !== teamOf(p))
  check('a ballot may not include your own team', (await fails(vote(present[0], teamIds))) !== null)
  check('a ballot must rank every other team', (await fails(vote(present[0], others(present[0]).slice(1)))) !== null)
  check('a ballot may not name a team twice', (await fails(vote(present[0], [...others(present[0]).slice(1), others(present[0])[1]]))) !== null)

  // Everyone ranks the other teams in team order, except team 1's members, who
  // put the last team first.
  const ballots = present.map((p) => {
    const o = others(p)
    return teamOf(p) === teamIds[0] ? [o[o.length - 1], ...o.slice(0, -1)] : o
  })
  for (let i = 0; i < present.length; i++) await vote(present[i], ballots[i])
  st = (await player(present[0])).state
  check('all ballots in closes the vote', st.phase === 'question_closed')

  // Independent scoring: average placing (1 for first, 0 for last), then
  // points by rank from 1000 down to 0, ties sharing the better rank.
  const avg = Object.fromEntries(teamIds.map((t) => {
    const s = ballots.filter((b) => b.includes(t)).map((b) => (b.length - 1 - b.indexOf(t)) / (b.length - 1))
    return [t, s.reduce((a, b) => a + b, 0) / s.length]
  }))
  const n = teamIds.length
  const want = Object.fromEntries(teamIds.map((t) => {
    const pos = 1 + teamIds.filter((u) => avg[u] > avg[t] + 1e-9).length
    return [t, Math.round(1000 * (n - pos) / (n - 1))]
  }))
  hs = await advance() // reveal
  const standings = hs.state.question.correct
  check('reveal lists every team with its points',
    Array.isArray(standings) && standings.length === n && standings.every((x) => x.points === want[x.team_id]),
    JSON.stringify(standings) + ' want ' + JSON.stringify(want))
  check('the results line matches', hs.state.question.results.every((r) => r.points === want[r.team_id]))
  const exp = await host('host_export')
  check('team totals are the round points', teamIds.every((t) => (exp.team_totals[t] ?? 0) === want[t]), JSON.stringify(exp.team_totals))
  check('nobody scores as a player', Object.values(exp.player_totals).every((v) => v === 0))
  const me0 = await player(present[0])
  check('a phone sees its own ballot after the reveal', me0.me.answer.payload.order.length === n - 1)

  await advance() // leaderboard
  hs = await advance() // next round intro
  check('next round is the solo round', hs.state.phase === 'round_intro' && hs.state.round.title === 'Solo after')
  check('no jokers on a solo round', (await fails(rpc('play_joker', { p_code: CODE, p_token: members[0][0].token }))) !== null)
  check('team names are locked after the naming round', (await fails(setName(members[0][0], 'Too late'))) !== null)
}

async function main() {
  console.log(`Simulating against ${URL}, game ${CODE}`)

  section('Setup')
  check('wrong host secret is rejected',
    (await fails(rpc('host_get_state', { p_code: CODE, p_secret: 'not-the-secret' }))) !== null)
  let hs = await host('host_reset_game')
  for (const k of hs.host.keep_apart) await host('host_set_keep_apart', { p_a: k.a, p_b: k.b, p_on: false })
  for (const g of hs.host.guests.filter((g) => g.claimed)) await host('host_release_claim', { p_guest: g.id })
  // Guests left by an earlier test run would throw the team sizes out.
  for (const g of hs.host.guests) await host('host_remove_guest', { p_guest: g.id })
  hs = await host('host_add_guests', { p_names: NAMES })
  hs = await host('host_add_guests', { p_names: ['alex', ' Bea '] })
  const guests = NAMES.map((n) => hs.host.guests.find((g) => g.name === n))
  check('20 guests on the list, duplicates ignored', hs.host.guests.length === 20 && guests.every(Boolean))

  const bad = structuredClone(QUESTIONS)
  bad.rounds[0].questions[0].correct = 7
  check('import rejects a bad file', (await fails(host('host_import_questions', { p_data: bad }))) !== null)
  hs = await host('host_import_questions', { p_data: QUESTIONS })
  check('import loads 3 rounds, 8 questions', hs.imported.rounds === 3 && hs.imported.questions === 8)

  section('Joining')
  const run = Date.now().toString(36)
  const players = guests.map((g, i) => ({ ...g, token: `sim-${run}-${String(i).padStart(2, '0')}-xxxxxxxx` }))
  const race = await Promise.allSettled([
    rpc('claim_name', { p_code: CODE, p_guest: players[0].id, p_token: players[0].token }),
    rpc('claim_name', { p_code: CODE, p_guest: players[0].id, p_token: `sim-${run}-intruder-xxxxxxxx` }),
  ])
  check('two phones claim one name: exactly one succeeds',
    race.filter((r) => r.status === 'fulfilled').length === 1,
    race.map((r) => r.status).join(','))
  if (race[0].status !== 'fulfilled') {
    // The intruder won the race; hand the name back to the real player.
    await host('host_release_claim', { p_guest: players[0].id })
    await rpc('claim_name', { p_code: CODE, p_guest: players[0].id, p_token: players[0].token })
  }
  for (const p of players.slice(1, 18)) await rpc('claim_name', { p_code: CODE, p_guest: p.id, p_token: p.token })
  check('a phone cannot take a second name',
    (await fails(rpc('claim_name', { p_code: CODE, p_guest: players[19].id, p_token: players[3].token }))) !== null)
  const again = await rpc('claim_name', { p_code: CODE, p_guest: players[3].id, p_token: players[3].token })
  check('re-claiming your own name is harmless', again.me?.guest_id === players[3].id)
  hs = await hostState()
  check('host sees 2 guests still missing', hs.host.missing === 2, `missing=${hs.host.missing}`)

  section('Team shuffle')
  const couples = [[0, 1], [2, 3], [4, 5], [6, 7], [8, 9]]
  for (const [a, b] of couples) await host('host_set_keep_apart', { p_a: players[a].id, p_b: players[b].id, p_on: true })
  const teamOf = (state, i) => state.guests.find((g) => g.id === players[i].id).team_id
  const sizes = (state) => state.teams.map((t) => state.guests.filter((g) => g.team_id === t.id).length)

  let balanced = true, apart = true, clean = true
  for (let i = 0; i < 15; i++) {
    hs = await host('host_shuffle', { p_team_count: 4, p_present_only: false })
    const sz = sizes(hs.state)
    if (Math.max(...sz) - Math.min(...sz) > 1 || sz.reduce((a, b) => a + b) !== 20) balanced = false
    if (couples.some(([a, b]) => teamOf(hs.state, a) === teamOf(hs.state, b))) apart = false
    if (hs.host.shuffle_note.length) clean = false
  }
  check('15 shuffles of 20 into 4: sizes differ by at most one', balanced)
  check('15 shuffles: no couple ever shares a team', apart && clean)
  hs = await host('host_shuffle', { p_team_count: 3, p_present_only: false })
  check('3 teams of 20 gives 7, 7, 6', sizes(hs.state).sort().join() === '6,7,7', sizes(hs.state).join())

  // Three people who must all be apart cannot fit in two teams.
  const tri = [[10, 11], [11, 12], [10, 12]]
  for (const [a, b] of tri) await host('host_set_keep_apart', { p_a: players[a].id, p_b: players[b].id, p_on: true })
  hs = await host('host_shuffle', { p_team_count: 2, p_present_only: false })
  check('impossible constraints are reported with the failing pair', hs.host.shuffle_note.length >= 1,
    JSON.stringify(hs.host.shuffle_note))
  check('...and teams stay balanced anyway', sizes(hs.state).join() === '10,10', sizes(hs.state).join())
  for (const [a, b] of tri) await host('host_set_keep_apart', { p_a: players[a].id, p_b: players[b].id, p_on: false })

  hs = await host('host_shuffle', { p_team_count: 4, p_present_only: true })
  check('present-only shuffle: 18 people as 5, 5, 4, 4', sizes(hs.state).sort().join() === '4,4,5,5', sizes(hs.state).join())
  check('present-only shuffle leaves absent guests unassigned',
    teamOf(hs.state, 18) === null && teamOf(hs.state, 19) === null)
  check('phase is now teams', hs.state.phase === 'teams')

  const home = teamOf(hs.state, 1)
  hs = await host('host_move_guest', { p_guest: players[1].id, p_team: teamOf(hs.state, 0) })
  check('manual move may break a pair, and the host is warned', hs.host.keep_apart.some((k) => k.violated))
  hs = await host('host_move_guest', { p_guest: players[1].id, p_team: home })
  check('moving back clears the warning', !hs.host.keep_apart.some((k) => k.violated))

  const named = await rpc('set_team_name', { p_code: CODE, p_token: players[0].token, p_name: '  The   Sprouts ' })
  check('a team names itself from a member phone',
    named.state.teams.find((t) => t.id === named.me.team_id).name === 'The Sprouts')

  let st = (await hostState()).state
  const byTeam = st.teams.map((t) => players.slice(0, 18).filter((p) => teamOf(st, players.indexOf(p)) === t.id))

  section('Round 1: team mode')
  const before = st.step
  const dbl = await Promise.all([
    host('host_advance', { p_expected_step: before, p_action: 'next' }),
    host('host_advance', { p_expected_step: before, p_action: 'next' }),
  ])
  st = (await hostState()).state
  check('host double-taps Next: the game advances once', st.step === before + 1 && st.phase === 'round_intro',
    `step ${before} -> ${st.step}, phase ${st.phase}`)
  check('one of the two taps was flagged stale', dbl.filter((d) => d.stale).length === 1)
  check('round intro hides the question', st.question === null && st.round.title === 'Team warm-up')

  // T1: on every team two members tap different answers at the same moment.
  hs = await advance()
  let q = hs.state.question
  check('T1 is open with no answer in the public state',
    hs.state.phase === 'question_open' && !('correct' in q) && !('spread' in q) && JSON.stringify(hs.state).indexOf('host_notes') === -1)
  check('host privately sees the correct answer', hs.host.question.correct === 1)
  await sleep(300)
  await Promise.all(byTeam.flatMap((m) => [answer(m[0], q.id, 1), answer(m[1], q.id, 0)]))
  let exp = await host('host_export')
  const locks = exp.answers.filter((a) => a.question_id === q.id)
  check('simultaneous teammates: exactly one answer recorded per team',
    locks.length === 4 && new Set(locks.map((a) => a.team_id)).size === 4, `answers=${locks.length}`)
  const [v0, v1, v2] = await Promise.all([player(byTeam[0][0]), player(byTeam[0][1]), player(byTeam[0][2])])
  check('every teammate sees the same locked answer and who locked it',
    v0.me.answer && [v1, v2].every((v) => v.me.answer?.payload.choice === v0.me.answer.payload.choice && v.me.answer.by_name === v0.me.answer.by_name))
  check('result is hidden from phones until the reveal', v0.me.result === null)
  st = v0.state
  check('all teams locked in: question closes without waiting for the clock', st.phase === 'question_closed')
  check('closed stage shows the spread but not the answer', Array.isArray(st.question.spread) && !('correct' in st.question))
  hs = await advance()
  check('reveal shows the correct answer', hs.state.phase === 'reveal' && hs.state.question.correct === 1)
  const mine = await player(byTeam[0][0])
  const lock0 = locks.find((a) => a.team_id === mine.me.team_id)
  check('phone shows correct/incorrect and points after the reveal',
    mine.me.result.correct === (lock0.payload.choice === 1) && mine.me.result.points === lock0.points)
  check('a correct fast answer scores between 500 and 1000, a wrong one 0',
    locks.every((a) => (a.payload.choice === 1 ? a.points > 500 && a.points <= 1000 : a.points === 0)),
    locks.map((a) => a.points).join())
  hs = await advance()
  check('leaderboard phase', hs.state.phase === 'leaderboard')
  check('leaderboard is sorted and matches the scores',
    hs.state.leaderboard.teams.every((t, i, arr) => i === 0 || arr[i - 1].score >= t.score) &&
    hs.state.leaderboard.teams.every((t) => t.score === (locks.find((a) => a.team_id === t.id)?.points ?? 0)))
  await checkTotals('after T1')

  // T2: two teams answer, host closes early, then skips the leaderboard.
  hs = await advance()
  q = hs.state.question
  check('next question opens (T2)', hs.state.phase === 'question_open' && q.number === 2)
  await answer(byTeam[0][2], q.id, 0)
  await answer(byTeam[1][0], q.id, 3)
  hs = await hostState()
  check('host sees which teams are still to answer', hs.host.question.waiting.length === 2, JSON.stringify(hs.host.question.waiting))
  check('TV count shows 2 of 4 in', hs.state.question.answered === 2 && hs.state.question.expected === 4)
  hs = await advance('close')
  check('host can close early', hs.state.phase === 'question_closed')
  hs = await advance('skip')
  q = hs.state.question
  check('skip after a question jumps straight to the next one (T3)', hs.state.phase === 'question_open' && q.number === 3)

  // T3: three-second timer. One team answers; the clock closes it.
  await answer(byTeam[2][0], q.id, 2)
  await sleep(3700)
  const late = await answer(byTeam[3][0], q.id, 2)
  check('timer expiry closes the question with no host action', late.state.phase === 'question_closed')
  exp = await host('host_export')
  check('an answer after time is not recorded', exp.answers.filter((a) => a.question_id === q.id).length === 1)
  await advance()
  await advance()
  await checkTotals('after T3')

  // T4: skipped mid-question, so it must leave no trace.
  hs = await advance()
  q = hs.state.question
  await answer(byTeam[0][0], q.id, 3)
  hs = await advance('skip')
  exp = await host('host_export')
  check('skipping an open question discards it unscored',
    exp.answers.filter((a) => a.question_id === q.id).length === 0 &&
    exp.score_events.filter((e) => e.question_id === q.id).length === 0)
  check('end of round leads to the next round intro', hs.state.phase === 'round_intro' && hs.state.round.title === 'Solo sprint')

  section('Round 2: solo mode')
  hs = await advance()
  q = hs.state.question
  // S1: 16 of 18 answer; two deliberate early/late correct answers to check the speed bonus.
  await answer(players[0], q.id, 3)
  await sleep(1500)
  await answer(players[1], q.id, 3)
  for (let i = 2; i < 16; i++) await answer(players[i], q.id, i % 4)
  const dup = await answer(players[2], q.id, 3)
  check('one attempt only: a second tap does not change the answer', dup.me.answer.payload.choice === 2)
  st = (await hostState()).state
  check('S1 stays open while two players have not answered', st.phase === 'question_open' && st.question.answered === 16 && st.question.expected === 18)
  await advance('close')
  exp = await host('host_export')
  const s1 = exp.answers.filter((a) => a.question_id === q.id)
  const a0 = s1.find((a) => a.guest_id === players[0].id), a1 = s1.find((a) => a.guest_id === players[1].id)
  check('speed bonus: the earlier correct answer scores more', a0.points > a1.points && a1.points >= 500, `${a0.points} vs ${a1.points}`)
  check('speed is measured on the server clock', a1.elapsed_ms - a0.elapsed_ms >= 1400 && a1.elapsed_ms - a0.elapsed_ms < 2500, `${a1.elapsed_ms - a0.elapsed_ms}ms apart`)
  const s1Question = q.id
  hs = await advance()
  check('solo reveal lists the top scorers', hs.state.question.top.length === 3 && hs.state.question.top[0].points >= hs.state.question.top[1].points)
  await advance()
  exp = await checkTotals('after S1')
  const tm = exp.teams[0]
  const tmMembers = exp.guests.filter((g) => g.team_id === tm.id && g.present)
  const tmSum = tmMembers.reduce((n, g) => n + (s1.find((a) => a.guest_id === g.id)?.points ?? 0), 0)
  const tmEvent = exp.score_events.find((e) => e.question_id === q.id && e.team_id === tm.id && !e.guest_id)
  check('team receives the average of its present members (non-answer = 0)',
    (tmEvent?.points ?? 0) === Math.round(tmSum / tmMembers.length), `${tmEvent?.points} vs ${tmSum}/${tmMembers.length}`)

  // S2: a late joiner arrives mid-question.
  hs = await advance()
  q = hs.state.question
  const lateJoin = await rpc('claim_name', { p_code: CODE, p_guest: players[18].id, p_token: players[18].token })
  check('late joiner is put on a team automatically', lateJoin.me.team_id !== null)
  check('late joiner cannot score on the question in progress',
    (await fails(answer(players[18], q.id, 0))) !== null && lateJoin.me.eligible === false)
  for (let i = 0; i < 18; i++) await answer(players[i], q.id, i % 3 === 0 ? 0 : 1)
  st = (await player(players[18])).state
  check('question closes once everyone who was eligible has answered', st.phase === 'question_closed' && st.question.expected === 18)
  await advance()
  await advance()
  await checkTotals('after S2')

  // S3: three-second timer, late joiner now scores.
  hs = await advance()
  q = hs.state.question
  const lj = await answer(players[18], q.id, 1)
  check('late joiner scores from the next question', lj.me.answer?.payload.choice === 1 && lj.state.question.expected === 19)
  for (let i = 0; i < 4; i++) await answer(players[i], q.id, 1)
  // A phone that was locked for the whole question wakes up and polls.
  await sleep(3700)
  st = (await player(players[9])).state
  check('a phone waking after time lands on the closed question', st.phase === 'question_closed' && st.question.id === q.id)
  await advance()
  const ljResult = await player(players[18])
  check('late joiner sees their result', ljResult.me.result.correct === true && ljResult.me.result.points > 500)
  await advance()
  await checkTotals('after S3')

  section('Host overrides')
  const pre = await host('host_export')
  await host('host_void_question', { p_question: s1Question })
  exp = await checkTotals('after voiding S1')
  check('voiding removes that question from player scores',
    exp.player_totals[players[0].id] === pre.player_totals[players[0].id] - a0.points)
  hs = await host('host_adjust_score', { p_team: exp.teams[1].id, p_guest: null, p_points: 250, p_reason: 'best jumper' })
  hs = await host('host_adjust_score', { p_team: null, p_guest: players[5].id, p_points: -100, p_reason: 'heckling' })
  const exp2 = await checkTotals('after manual adjustments')
  check('adjustments land on the right team and player',
    exp2.team_totals[exp.teams[1].id] === exp.team_totals[exp.teams[1].id] + 250 &&
    exp2.player_totals[players[5].id] === exp.player_totals[players[5].id] - 100)
  check('leaderboard on screen reflects the overrides',
    hs.state.leaderboard.teams.every((t) => t.score === exp2.team_totals[t.id]) &&
    hs.state.leaderboard.players.every((p) => p.score === exp2.player_totals[p.id]))

  section('Round 3: music, then the end')
  hs = await advance()
  check('music round intro', hs.state.phase === 'round_intro' && hs.state.round.type === 'music')
  hs = await advance()
  q = hs.state.question
  check('music question carries the audio cue flag', q.audio_cue === true)
  for (let i = 0; i < 19; i++) await answer(players[i], q.id, i % 2 ? 2 : 0)
  const refreshed = await player(players[4])
  check('refresh mid-game: same player, same state', refreshed.me.guest_id === players[4].id && refreshed.me.answer.payload.choice === 0)
  await advance()
  await advance()
  hs = await advance()
  check('after the last question comes the awards', hs.state.phase === 'awards')
  const fin = await checkTotals('final')
  check('final leaderboards match the audit totals',
    hs.state.leaderboard.teams.every((t) => t.score === fin.team_totals[t.id]) &&
    hs.state.leaderboard.players.every((p) => p.score === fin.player_totals[p.id]))
  check('ranks run from 1 with no gaps except ties',
    hs.state.leaderboard.teams[0].rank === 1 && hs.state.leaderboard.players[0].rank === 1)

  console.log('\nFinal team scores:')
  for (const t of hs.state.leaderboard.teams) console.log(`  ${t.rank}. ${t.name.padEnd(16)} ${t.score}`)
  console.log('Top five players:')
  for (const p of hs.state.leaderboard.players.slice(0, 5)) console.log(`  ${p.rank}. ${p.name.padEnd(16)} ${p.score}`)

  await partTwo(players)
  await partThree(players)

  console.log(`\n${passed} passed, ${failures.length} failed`)
  if (failures.length) {
    for (const f of failures) console.log(`  - ${f}`)
    process.exit(1)
  }
}

main().catch((e) => {
  console.error('\nSimulation crashed:', e.message)
  process.exit(1)
})
