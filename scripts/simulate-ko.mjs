// Plays the knockout spelling bee three times over the real RPCs with 13 fake
// players and checks lives, steals, the final, the type-off and the scores
// against outcomes worked out here.
//
//   npm run db            (in one terminal)
//   npm run simulate:ko   (in another)
//
// It replaces the questions and resets the game it is pointed at. Do not aim
// it at the real party game.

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
const ko = async (action, arg = null) => {
  const s = await hostState()
  return host('host_ko', { p_expected_step: s.state.step, p_action: action, p_arg: arg })
}
const player = (p) => rpc('get_state', { p_code: CODE, p_token: p.token })
const type = (p, text) => rpc('ko_submit', { p_code: CODE, p_token: p.token, p_text: text })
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

const NAMES = ['Alex', 'Bea', 'Callum', 'Dana', 'Eli', 'Freya', 'Gus', 'Hana', 'Idris', 'Jo', 'Kit', 'Lena', 'Mo']

// Words are made-up strings so that a leak check can search the public state for them.
const word = (tier, i, extra = {}) => ({
  tier,
  word: `zq${'abcde'[tier - 1]}word${'ghijklmnop'[i]}x`,
  pronunciation: 'say it',
  definition: 'a test word',
  sentence: 'A sentence.',
  ...extra,
})
const WORDS = []
for (let tier = 1; tier <= 5; tier++) for (let i = 0; i < 8; i++) WORDS.push(word(tier, i))
WORDS[8].accept = ['zqalternatex'] // first tier-2 word has a second accepted spelling
const QUESTIONS = {
  rounds: [
    { title: 'Spelling Bee', type: 'spelling_knockout', config: { time_limit: 3, typeoff_time_limit: 3 }, words: WORDS },
    { title: 'After', type: 'multiple_choice', mode: 'team', questions: [{ prompt: 'Q', options: ['A', 'B'], correct: 0 }] },
  ],
}
const POINTS = [200, 300, 400, 500, 600]

const lives = (s, p) => s.state.ko.players.find((x) => x.id === p.id)?.lives
const alive = (s) => s.state.ko.players.filter((x) => x.lives > 0).map((x) => x.id)
const leaked = (state, w) => JSON.stringify(state).toLowerCase().includes(w.toLowerCase())

async function main() {
  section('Setup')
  let hs = await host('host_reset_game')
  for (const g of hs.host.guests) await host('host_remove_guest', { p_guest: g.id })
  hs = await host('host_add_guests', { p_names: NAMES })
  const players = hs.host.guests.map((g, i) => ({ id: g.id, name: g.name, token: `sim-ko-token-${i}-${'x'.repeat(12)}` }))
  for (const p of players) await rpc('claim_name', { p_code: CODE, p_guest: p.id, p_token: p.token })
  const byId = Object.fromEntries(players.map((p) => [p.id, p]))

  check('import rejects a knockout round with a bad tier',
    (await fails(host('host_import_questions', { p_data: { rounds: [{ ...QUESTIONS.rounds[0], words: [...WORDS.slice(0, 5), { tier: 9, word: 'x' }] }] } }))) !== null)
  check('import rejects a knockout round with too few words',
    (await fails(host('host_import_questions', { p_data: { rounds: [{ ...QUESTIONS.rounds[0], words: WORDS.slice(0, 2) }] } }))) !== null)
  hs = await host('host_import_questions', { p_data: QUESTIONS })
  check('import loads the knockout round', hs.imported.rounds === 2 && hs.imported.words === 40 && hs.imported.questions === 1,
    JSON.stringify(hs.imported))
  check('setup lists it as a solo knockout round with its words',
    hs.host.rounds[0].type === 'spelling_knockout' && hs.host.rounds[0].mode === 'solo' && hs.host.rounds[0].words === 40)

  await host('host_shuffle', { p_team_count: 3 }) // lobby -> teams
  hs = await advance() // teams -> round intro
  check('round intro offers to start the bee', hs.state.phase === 'round_intro' && hs.state.round.type === 'spelling_knockout' && hs.host.next.kind === 'bee')
  const teamOf = Object.fromEntries(hs.state.guests.map((g) => [g.id, g.team_id]))
  const teamIds = hs.state.teams.map((t) => t.id)
  const jokerTeam = teamIds[1]
  check('no jokers on the knockout bee (a solo round)',
    (await fails(rpc('play_joker', { p_code: CODE, p_token: players.find((p) => teamOf[p.id] === jokerTeam).token }))) !== null)

  const pts = Object.fromEntries(players.map((p) => [p.id, 0]))

  // Plays one typed word. `wrong` and `silent` are players still in; everyone
  // else still in types it right. `ghosts` are knocked-out players who type it
  // right, in order. Closes by the host unless everyone still in has typed.
  async function heat({ wrong = [], silent = [], ghosts = [], ghostsFirst = false, expectPoints = true } = {}) {
    let s = await advance() // ready -> typing
    if (s.state.ko.stage !== 'typing') throw new Error(`expected typing, got ${s.state.ko.stage}`)
    const w = s.host.ko.word
    const tier = s.state.ko.tier
    const inIds = alive(s)
    const submitGhosts = async () => {
      for (const g of ghosts) {
        await type(g, w)
        await sleep(15)
      }
    }
    if (ghostsFirst) await submitGhosts()
    const typists = players.filter((p) => inIds.includes(p.id) && !silent.includes(p))
    // Wrong answers and all but one right answer first, so ghosts can still get in.
    const last = typists.filter((p) => !wrong.includes(p)).at(-1)
    for (const p of typists) {
      if (p === last) continue
      await type(p, wrong.includes(p) ? `${w}zz` : w)
    }
    if (!ghostsFirst) await submitGhosts()
    if (last) await type(last, ` ${w.toUpperCase()} `)
    s = await hostState()
    if (s.state.ko.stage === 'typing') s = await advance()
    if (expectPoints) for (const p of typists) if (!wrong.includes(p)) pts[p.id] += POINTS[tier - 1]
    return { s, w, tier }
  }

  // -------------------------------------------------------------------------
  section('Game 1: heats, steal, reinstatement, spoken final')
  hs = await advance()
  check('bee starts on a ready word with everyone on two lives',
    hs.state.phase === 'ko' && hs.state.ko.stage === 'ready' && hs.state.ko.mode === 'heat' && hs.state.ko.n === 1 &&
    hs.state.ko.tier === 1 && hs.state.ko.players.length === 13 && hs.state.ko.players.every((p) => p.lives === 2))
  check('remote shows the word, how to say it and a sentence', !!hs.host.ko.word && !!hs.host.ko.pronunciation && !!hs.host.ko.sentence)
  check('word is not in the public state before typing', !leaked(hs.state, hs.host.ko.word) && !leaked((await player(players[0])).state, hs.host.ko.word))
  check('nobody can type before the host opens it', (await fails(type(players[0], 'x'))) !== null)
  const w0 = hs.host.ko.word
  hs = await ko('swap')
  check('host can swap a word before opening it', hs.host.ko.word !== w0 && hs.state.ko.stage === 'ready')

  const [A, B, C, D, E] = players
  // Heat 1: A wrong, B silent (timer runs out).
  {
    let s = await advance()
    const w = s.host.ko.word
    check('typing opens with a countdown', s.state.ko.stage === 'typing' && s.state.ko.ends_ms - s.state.ko.started_ms === 3000)
    check('player is told they can type', (await player(A)).me.ko.can_type === true)
    await type(A, 'definately')
    check('a second entry is refused', (await fails(type(A, w))) !== null)
    check('TV shows who has locked in, not what', (await player(C)).state.ko.players.find((p) => p.id === A.id).locked === true && !leaked((await player(C)).state, 'definately'))
    for (const p of players.slice(2)) await type(p, p === C ? `  ${w.toUpperCase()} ` : w)
    s = await hostState()
    check('stays open while someone still in has not typed', s.state.ko.stage === 'typing' && s.host.ko.waiting.join() === B.name)
    await sleep(3500)
    s = await player(A)
    check('closes by itself when the timer ends', s.state.ko.stage === 'result')
    check('late entry is refused', (await fails(type(B, w))) !== null)
    const r = s.state.ko.result
    check('result reveals the word and the wrong spelling', r.word === w && r.entries.find((e) => e.guest_id === A.id).entry === 'definately' && r.entries.find((e) => e.guest_id === B.id).entry === null)
    check('wrong and silent players lose a life', lives(s, A) === 1 && lives(s, B) === 1 && lives(s, C) === 2 && r.lost.length === 2 && r.out.length === 0)
    check('case and spaces are ignored', r.entries.find((e) => e.guest_id === C.id).correct === true)
    for (const p of players.slice(2)) pts[p.id] += POINTS[0]
  }

  // Heat 2 (tier 2, first word has an alternative spelling when drawn): A and B out, C loses one.
  {
    hs = await advance() // -> ready
    check('second word is a tier up', hs.state.ko.stage === 'ready' && hs.state.ko.n === 2 && hs.state.ko.tier === 2)
    const { s } = await heat({ wrong: [A, C], silent: [B] })
    check('second miss knocks players out', lives(s, A) === 0 && lives(s, B) === 0 && lives(s, C) === 1 && s.state.ko.result.out.length === 2)
    check('knocked-out player may type along for a steal', (await player(A)).me.ko.lives === 0)
  }

  // Heat 3: D wrong; ghosts B then A both right. B is faster and steals.
  {
    await advance()
    // B is not credited for this word in `pts`, so the score check below
    // also proves a steal earns no points.
    const { s } = await heat({ wrong: [D], ghosts: [B, A] })
    check('fastest correct knocked-out player steals a life back', s.state.ko.result.back === B.id && lives(s, B) === 1 && lives(s, A) === 0, JSON.stringify(s.state.ko.result))
    check('the stealer is marked as having used it', s.state.ko.players.find((p) => p.id === B.id).redeemed === true)
  }

  // Heat 4: nobody still in is wrong, so a correct ghost gets nothing.
  {
    await advance()
    const { s } = await heat({ ghosts: [A] })
    check('no steal when everyone still in was right', s.state.ko.result.back === null && lives(s, A) === 0)
  }

  // Trim the field by hand to C, D, E on one life each.
  {
    hs = await ko('life_up', A.id)
    check('host can give a life back between words', lives(hs, A) === 1)
    hs = await ko('life_down', A.id)
    for (const p of players) {
      if ([C, D, E].includes(p)) {
        while (lives(await hostState(), p) > 1) await ko('life_down', p.id)
      } else {
        while (lives(await hostState(), p) > 0) await ko('life_down', p.id)
      }
    }
    hs = await hostState()
    check('host can take lives away between words', alive(hs).length === 3 && [C, D, E].every((p) => lives(hs, p) === 1))
  }

  // Heat 5: all three miss, so all three are reinstated.
  {
    await advance()
    const { s } = await heat({ wrong: [C, D, E] })
    check('a word that beats everyone left reinstates them', s.state.ko.result.reinstated === true && alive(s).length === 3 && s.state.ko.result.out.length === 0)
  }

  // Heat 6: E out, leaving C and D for the final.
  {
    await advance()
    const { s } = await heat({ wrong: [E] })
    check('two players left', alive(s).length === 2 && lives(s, E) === 0)
  }

  hs = await advance()
  check('two left starts the spoken final', hs.state.ko.stage === 'final' && hs.state.ko.mode === 'final' && hs.state.ko.fn === 1 &&
    hs.state.ko.attempt === 1 && [C.id, D.id].includes(hs.state.ko.speller_id) && hs.state.ko.finalists.length === 2)
  check('final word is private to the remote', !!hs.host.ko.word && !leaked(hs.state, hs.host.ko.word))
  check('typing is closed in the final', (await fails(type(C, 'x'))) !== null)
  check('next is refused until the host judges', (await fails(advance())) !== null)
  let speller = byId[hs.state.ko.speller_id]
  let other = speller === C ? D : C

  check('cannot phone the other finalist', (await fails(ko('friend', other.id))) !== null)
  hs = await ko('friend', A.id)
  check('phone a friend shows on the TV', hs.state.ko.friend.by === speller.id && hs.state.ko.friend.friend === A.id)
  check('only the friend is shown the word', (await player(A)).me.ko.friend_word.word === hs.host.ko.word && (await player(B)).me.ko.friend_word === null && (await player(speller)).me.ko.friend_word === null)
  check('one phone call each', (await fails(ko('friend', B.id))) !== null)
  hs = await ko('origin')
  check('language of origin gag shows on the TV', typeof hs.state.ko.origin === 'string' && hs.state.ko.origin.length > 5)

  const fw1 = hs.host.ko.word
  hs = await ko('wrong')
  check('a miss passes the same word to the other finalist, unrevealed', hs.state.ko.stage === 'final' && hs.state.ko.attempt === 2 && hs.state.ko.speller_id === other.id && hs.host.ko.word === fw1 && !leaked(hs.state, fw1))
  hs = await ko('wrong')
  check('both missing reveals the word and nobody goes out', hs.state.ko.stage === 'final_result' && hs.state.ko.result.outcome === 'both_wrong' && hs.state.ko.result.word === fw1)

  hs = await advance()
  check('the other finalist goes first on the next word', hs.state.ko.stage === 'final' && hs.state.ko.fn === 2 && hs.state.ko.speller_id === other.id && hs.state.ko.attempt === 1)
  {
    const step = hs.state.step
    const both = await Promise.all([
      host('host_ko', { p_expected_step: step, p_action: 'correct', p_arg: null }),
      host('host_ko', { p_expected_step: step, p_action: 'correct', p_arg: null }),
    ])
    check('a double tap on Correct only counts once', both.filter((x) => x.stale).length === 1)
    pts[other.id] += 500
  }
  hs = await hostState()
  check('a correct spelling is shown and play passes on', hs.state.ko.stage === 'final_result' && hs.state.ko.result.outcome === 'correct' && hs.state.ko.result.by === other.id)

  hs = await advance()
  check('third final word goes to the first finalist again', hs.state.ko.fn === 3 && hs.state.ko.speller_id === speller.id)
  hs = await ko('wrong')
  hs = await ko('correct')
  pts[other.id] += 500 + 1000
  pts[speller.id] += 500
  check('spelling the word the other missed wins the bee', hs.state.ko.stage === 'champion' && hs.state.ko.champion_id === other.id && hs.state.ko.runner_up_id === speller.id && hs.state.ko.how === 'spelled')

  hs = await advance()
  check('bee ends on the leaderboard', hs.state.phase === 'leaderboard' && !hs.state.ko)
  {
    const lb = hs.state.leaderboard
    const wrongPlayers = players.filter((p) => (lb.players.find((x) => x.id === p.id)?.score ?? 0) !== pts[p.id])
    check('every player score matches', wrongPlayers.length === 0, wrongPlayers.map((p) => `${p.name}: got ${lb.players.find((x) => x.id === p.id)?.score}, want ${pts[p.id]}`).join('; '))
    const wantTeam = (t) => {
      const members = players.filter((p) => teamOf[p.id] === t)
      const avg = Math.round(members.reduce((n, p) => n + pts[p.id], 0) / members.length)
      return avg
    }
    const wrongTeams = teamIds.filter((t) => lb.teams.find((x) => x.id === t).score !== wantTeam(t))
    check('each team gets its players\' average, doubled by a joker', wrongTeams.length === 0, wrongTeams.map((t) => `${lb.teams.find((x) => x.id === t).score} vs ${wantTeam(t)}`).join('; '))
  }
  hs = await advance()
  check('the quiz carries on to the next round', hs.state.phase === 'round_intro' && hs.state.round.title === 'After')

  // -------------------------------------------------------------------------
  section('Game 2: type-off')
  hs = await host('host_reset_game')
  check('reset clears the bee', hs.state.phase === 'lobby' && !hs.state.ko)
  await advance()
  await advance()
  hs = await advance()
  check('reset bee starts fresh with unused words', hs.state.ko.stage === 'ready' && hs.state.ko.n === 1 && hs.state.ko.players.every((p) => p.lives === 2) && hs.host.ko.words_left === 39)
  for (const p of players.slice(2)) {
    await ko('life_down', p.id)
    await ko('life_down', p.id)
  }
  await heat({ expectPoints: false })
  hs = await advance()
  check('straight to the final with two left', hs.state.ko.stage === 'final')
  hs = await ko('typeoff')
  check('host can call a type-off', hs.state.ko.stage === 'ready' && hs.state.ko.mode === 'typeoff' && hs.state.ko.tier === 5)
  hs = await advance()
  const tw = hs.host.ko.word
  check('only the finalists can type', (await fails(type(C, tw))) !== null && (await player(A)).me.ko.can_type === true)
  await type(B, `${tw.slice(0, -3)}qqq`)
  await type(A, `${tw.slice(0, -1)}y`)
  hs = await hostState()
  check('type-off closes when both are in', hs.state.ko.stage === 'result')
  {
    const r = hs.state.ko.result
    check('closest spelling wins the type-off', r.champion === A.id && r.entries[0].guest_id === A.id && r.entries[0].dist === 1 && r.entries[1].dist === 3, JSON.stringify(r))
  }
  hs = await advance()
  check('type-off winner is crowned', hs.state.ko.stage === 'champion' && hs.state.ko.champion_id === A.id && hs.state.ko.runner_up_id === B.id && hs.state.ko.how === 'typeoff')
  hs = await advance()
  check('champion and runner-up bonuses are paid', hs.state.leaderboard.players.find((x) => x.id === A.id).score === 1200 && hs.state.leaderboard.players.find((x) => x.id === B.id).score === 700)

  // -------------------------------------------------------------------------
  section('Game 3: last one standing, tied type-off, ending early')
  await host('host_reset_game')
  await advance()
  await advance()
  await advance()
  for (const p of players.slice(2)) {
    await ko('life_down', p.id)
    await ko('life_down', p.id)
  }
  await ko('life_down', A.id)
  await ko('life_down', B.id)
  await heat({ wrong: [B], expectPoints: false })
  hs = await advance()
  check('one player left wins without a final', hs.state.ko.stage === 'champion' && hs.state.ko.champion_id === A.id && hs.state.ko.runner_up_id === B.id && hs.state.ko.how === 'last_standing')

  await host('host_reset_game')
  await advance()
  await advance()
  await advance()
  for (const p of players.slice(2)) {
    await ko('life_down', p.id)
    await ko('life_down', p.id)
  }
  await heat({ expectPoints: false })
  await advance()
  await ko('typeoff')
  hs = await advance()
  await type(B, 'same')
  await sleep(20)
  await type(A, 'same')
  hs = await hostState()
  check('a tied type-off goes to the faster entry', hs.state.ko.result.champion === B.id)

  await host('host_reset_game')
  await advance()
  await advance()
  await advance()
  hs = await advance('skip')
  check('the bee can be ended early', hs.state.phase === 'leaderboard')

  // -------------------------------------------------------------------------
  section('Game 4: a steal on a word that beats everyone, repeated taps, skipped joker')
  await host('host_reset_game')
  await advance()
  await advance()
  await advance()
  let step = (await hostState()).state.step
  await Promise.all([
    fails(host('host_ko', { p_expected_step: step, p_action: 'life_down', p_arg: A.id })),
    fails(host('host_ko', { p_expected_step: step, p_action: 'life_down', p_arg: A.id })),
  ])
  hs = await hostState()
  check('a doubled "take a life" tap only takes one', lives(hs, A) === 1, `lives ${lives(hs, A)}`)
  check('a guest in the bee cannot be removed', (await fails(host('host_remove_guest', { p_guest: A.id }))) !== null)
  for (const p of players.slice(3)) {
    await ko('life_down', p.id)
    await ko('life_down', p.id)
  }
  await heat({ expectPoints: false }) // word 1: A, B and C all right
  await ko('life_down', B.id)
  await ko('life_down', C.id)
  await advance() // -> word 2, with A, B and C on one life each
  ;({ s: hs } = await heat({ wrong: [A, B, C], ghosts: [D], ghostsFirst: true, expectPoints: false }))
  check('a word that beats everyone left keeps them all in, even with a steal',
    hs.state.ko.result.reinstated === true && [A, B, C].every((p) => lives(hs, p) === 1), JSON.stringify(hs.state.ko.result))
  check('the stealer comes back as well, and nobody is crowned', hs.state.ko.result.back === D.id && lives(hs, D) === 1 && alive(hs).length === 4)
  hs = await advance()
  check('the bee carries on to the next word', hs.state.ko.stage === 'ready' && hs.state.ko.champion_id == null, hs.state.ko.stage)

  await host('host_reset_game')
  await advance()
  hs = await advance() // round intro
  const skipTeam = hs.state.teams[0].id
  const skipToken = players.find((p) => hs.state.guests.find((g) => g.id === p.id).team_id === skipTeam).token
  hs = await advance('skip')
  check('skipping the bee moves on to the team round', hs.state.phase === 'round_intro' && hs.state.round.title === 'After')
  await rpc('play_joker', { p_code: CODE, p_token: skipToken })
  hs = await advance('skip')
  check('skipping a round hands back a joker played on it',
    hs.state.phase === 'awards' && hs.state.teams.find((t) => t.id === skipTeam).joker_used === false)

  console.log(`\n${passed} passed, ${failures.length} failed`)
  if (failures.length) {
    for (const f of failures) console.log(`  - ${f}`)
    process.exit(1)
  }
}

main().catch((e) => {
  console.error(e)
  process.exit(1)
})
