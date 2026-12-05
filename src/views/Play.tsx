import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { gameCode, rpc } from '../lib/api'
import { EMOJIS, useEmojiSender } from '../lib/fx'
import { deviceToken } from '../lib/storage'
import { isOptionKind, jokerAllowed, nameStandings, type GameState, type Me, type Snapshot, type Team } from '../lib/types'
import { useGame, useTicker } from '../lib/useGame'
import { Board, LETTERS, TeamChip, TimerBar, fmtValue, modeBlurb, ordinal, useArmed, useWakeLock } from '../components/common'
import { KoPhone } from './Knockout'

function buzz(pattern: number | number[]) {
  try {
    navigator.vibrate?.(pattern)
  } catch {
    /* not supported */
  }
}

// Declared once: a new function on every render would restart the ticker's
// effect each time and can spin React into an update loop.
const wallClock = () => Date.now()

/** Reads a typed guess. "1,500" is fifteen hundred; "1,5" is one and a half. */
function parseGuess(raw: string): number {
  const t = raw.trim()
  if (t === '') return NaN
  const thousands = /^-?[0-9]{1,3}(,[0-9]{3})+([.][0-9]+)?$/.test(t)
  return Number(thousands ? t.replace(/,/g, '') : t.replace(',', '.'))
}

export default function Play() {
  const code = useMemo(gameCode, [])
  const token = useMemo(() => deviceToken(code), [code])
  const fetcher = useCallback(() => rpc<Snapshot>('get_state', { p_code: code, p_token: token }), [code, token])
  const { snap, error, lastOk, apply, now } = useGame(code, fetcher)
  const [toast, setToast] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const clock = useTicker(wallClock, true, 1000)
  // Keep the phone awake while the quiz is running, not in the lobby or after.
  const phase = snap?.state.phase
  useWakeLock(phase !== undefined && phase !== 'lobby' && phase !== 'awards')

  useEffect(() => {
    if (!toast) return
    const id = window.setTimeout(() => setToast(null), 4000)
    return () => window.clearTimeout(id)
  }, [toast])

  const act = useCallback(
    async (fn: string, args: Record<string, unknown>) => {
      setBusy(true)
      try {
        apply(await rpc<Snapshot>(fn, { p_code: code, ...args }))
        return true
      } catch (e) {
        setToast(e instanceof Error ? e.message : String(e))
        return false
      } finally {
        setBusy(false)
      }
    },
    [apply, code],
  )

  if (!snap) {
    return (
      <main className="phone center">
        <h1 className="display">Friendsmas Quiz</h1>
        <p className="muted">{error ? `Can't reach the game: ${error}` : 'Finding the game…'}</p>
      </main>
    )
  }

  const { state } = snap
  const me = snap.me ?? null
  const team = me ? state.teams.find((t) => t.id === me.team_id) : null
  const offline = lastOk > 0 && clock - lastOk > 8000

  return (
    <main className="phone" style={{ ['--team' as string]: team?.colour ?? 'var(--gold)' }}>
      {offline && <div className="banner">Reconnecting…</div>}
      {me && (
        <header className="phone-head">
          <strong>{me.name}</strong>
          <TeamChip team={team} small />
        </header>
      )}
      <section className="phone-body">
        {!me ? (
          <PickName state={state} busy={busy} onPick={(id) => act('claim_name', { p_guest: id, p_token: token })} />
        ) : (
          <Screen state={state} me={me} team={team ?? null} now={now} busy={busy} act={act} token={token} />
        )}
      </section>
      {me && state.phase !== 'question_open' && state.ko?.stage !== 'typing' && <EmojiBar code={code} name={me.name} />}
      {toast && (
        <div className="toast" role="alert" onClick={() => setToast(null)}>
          {toast}
        </div>
      )}
    </main>
  )
}

function EmojiBar({ code, name }: { code: string; name: string }) {
  const send = useEmojiSender(code, name)
  const [cool, setCool] = useState(false)
  return (
    <footer className={`emoji-bar${cool ? ' cool' : ''}`} aria-label="Send a reaction to the TV">
      {EMOJIS.map((e) => (
        <button
          key={e}
          disabled={cool}
          onClick={() => {
            if (send(e)) {
              buzz(15)
              setCool(true)
              window.setTimeout(() => setCool(false), 1200)
            }
          }}
        >
          {e}
        </button>
      ))}
    </footer>
  )
}

function PickName({ state, busy, onPick }: { state: GameState; busy: boolean; onPick: (id: string) => void }) {
  const [chosen, setChosen] = useState<string | null>(null)
  const guest = state.guests.find((g) => g.id === chosen)

  if (guest && !guest.claimed) {
    return (
      <div className="stack center grow">
        <p className="muted">You are</p>
        <h1 className="display huge">{guest.name}</h1>
        <button className="btn primary big" disabled={busy} onClick={() => onPick(guest.id)}>
          Yes, that's me
        </button>
        <button className="btn ghost" onClick={() => setChosen(null)}>
          Not me, go back
        </button>
      </div>
    )
  }

  return (
    <div className="stack">
      <h1 className="display">Who are you?</h1>
      <p className="muted">Tap your name to join.</p>
      <div className="name-grid">
        {state.guests.map((g) => (
          <button key={g.id} className="name-btn" disabled={g.claimed} onClick={() => setChosen(g.id)}>
            {g.name}
            {g.claimed && <small>joined</small>}
          </button>
        ))}
      </div>
      {state.guests.length === 0 && <p className="muted">The host hasn't added the guest list yet.</p>}
      <p className="muted small">Name missing or already taken? Ask John.</p>
    </div>
  )
}

interface ScreenProps {
  state: GameState
  me: Me
  team: Team | null
  now: () => number
  busy: boolean
  token: string
  act: (fn: string, args: Record<string, unknown>) => Promise<boolean>
}

function Screen(p: ScreenProps) {
  const { state, me, team } = p
  switch (state.phase) {
    case 'lobby':
      return (
        <div className="stack center grow">
          <h1 className="display">You're in, {me.name}.</h1>
          <p className="muted">Watch the TV. Teams are coming up.</p>
          <button className="btn ghost" disabled={p.busy} onClick={() => p.act('release_my_claim', { p_token: p.token })}>
            I'm not {me.name}
          </button>
        </div>
      )
    case 'teams':
      return <TeamScreen {...p} />
    case 'round_intro':
      return <RoundIntro {...p} />
    case 'question_open':
    case 'question_closed':
    case 'reveal':
      return <QuestionScreen {...p} />
    case 'bee':
      return <BeeScreen {...p} />
    case 'ko':
      return <KoPhone state={state} me={me} now={p.now} busy={p.busy} token={p.token} act={p.act} />
    case 'leaderboard':
    case 'awards': {
      const mine = state.leaderboard.players.find((x) => x.id === me.guest_id)
      const myTeam = state.leaderboard.teams.find((x) => x.id === me.team_id)
      const myAwards = (state.awards ?? []).filter((a) => a.name === me.name)
      return (
        <div className="stack">
          <p className="eyebrow">{state.phase === 'awards' ? 'Final scores' : 'Standings'}</p>
          <div className="rank-cards">
            {myTeam && (
              <div className="rank-card">
                <small>{team?.name}</small>
                <b>{ordinal(myTeam.rank)}</b>
                <span>{myTeam.score.toLocaleString()}</span>
              </div>
            )}
            {mine && (
              <div className="rank-card">
                <small>You</small>
                <b>{ordinal(mine.rank)}</b>
                <span>{mine.score.toLocaleString()}</span>
              </div>
            )}
          </div>
          {myAwards.map((a) => (
            <div key={a.key} className="result good">
              <b>{a.title}</b>
              <span>That's you. {a.detail}.</span>
            </div>
          ))}
          <Board entries={state.leaderboard.teams} highlightId={me.team_id} rowHeight="3.4rem" />
        </div>
      )
    }
  }
}

function TeamNameForm({ busy, act, token, label }: Pick<ScreenProps, 'busy' | 'act' | 'token'> & { label: string }) {
  const [name, setName] = useState('')
  return (
    <form
      className="stack tight"
      onSubmit={async (e) => {
        e.preventDefault()
        if (await act('set_team_name', { p_token: token, p_name: name })) setName('')
      }}
    >
      <label className="muted" htmlFor="tn">
        {label}
      </label>
      <input id="tn" className="input" maxLength={24} placeholder="New team name" value={name} onChange={(e) => setName(e.target.value)} />
      <button className="btn primary" disabled={busy || name.trim().length < 2}>
        Set team name
      </button>
    </form>
  )
}

function TeamScreen({ state, me, team, busy, act, token }: ScreenProps) {
  if (!team) {
    return (
      <div className="stack center grow">
        <h1 className="display">Hang on, {me.name}.</h1>
        <p className="muted">You'll be put on a team in a moment.</p>
      </div>
    )
  }
  const mates = state.guests.filter((g) => g.team_id === team.id)
  return (
    <div className="stack">
      <p className="eyebrow">Your team</p>
      <h1 className="display team-title">{team.name}</h1>
      <ul className="mates">
        {mates.map((g) => (
          <li key={g.id} className={g.claimed ? '' : 'absent'}>
            {g.name}
            {g.id === me.guest_id && ' (you)'}
          </li>
        ))}
      </ul>
      <TeamNameForm busy={busy} act={act} token={token} label="Find your teammates and pick a team name. Anyone on the team can set it." />
    </div>
  )
}

function RoundIntro({ state, me, team, busy, act, token }: ScreenProps) {
  const round = state.round
  const [armed, arm, disarm] = useArmed()
  const [stake, setStake] = useState<number | null>(null)
  if (!round) return null
  const jokerOn = !!team && round.jokers.includes(team.id)
  const wager = me.wager

  if (round.type === 'final_wager' && wager) {
    const value = stake ?? wager.amount ?? 0
    return (
      <div className="stack grow">
        <p className="eyebrow">Final wager</p>
        <h1 className="display">{round.category ?? round.title}</h1>
        <p className="muted">
          One question left. {team?.name} has {wager.score.toLocaleString()} points and can stake up to {wager.max.toLocaleString()}.
          Get it right and you win the stake. Get it wrong and you lose it.
        </p>
        <div className="card">
          <div className="stake-num">{value.toLocaleString()}</div>
          <input
            type="range"
            min={0}
            max={wager.max}
            step={Math.max(1, Math.round(wager.max / 100))}
            value={value}
            onChange={(e) => setStake(Number(e.target.value))}
            aria-label="Stake"
          />
          <div className="row">
            {[0, 0.5, 1].map((f) => (
              <button key={f} className="btn tiny grow" onClick={() => setStake(Math.floor(wager.max * f))}>
                {f === 0 ? 'Nothing' : f === 1 ? 'Maximum' : 'Half of max'}
              </button>
            ))}
          </div>
          <button className="btn primary big" disabled={busy} onClick={() => act('set_wager', { p_token: token, p_amount: value })}>
            Stake {value.toLocaleString()} for the team
          </button>
        </div>
        <p className={wager.amount === null ? 'warn' : 'muted'}>
          {wager.amount === null
            ? 'Your team has not staked yet. No stake means nothing to win or lose.'
            : `Current stake: ${wager.amount.toLocaleString()}. Any teammate can change it until the question opens.`}
        </p>
      </div>
    )
  }

  if (round.type === 'team_names') {
    return (
      <div className="stack grow">
        <p className="eyebrow">Round {round.number}</p>
        <h1 className="display">{round.title}</h1>
        <p className="muted">Come up with the best team name you can. Then everyone ranks the other teams' names, and the best name scores most.</p>
        {team ? (
          <>
            <p className="eyebrow">Your team is called</p>
            <h2 className="display team-title">{team.name}</h2>
            <TeamNameForm busy={busy} act={act} token={token} label="Anyone on the team can change it until the vote opens." />
          </>
        ) : (
          <p className="muted">You'll be put on a team in a moment.</p>
        )}
      </div>
    )
  }

  return (
    <div className="stack center grow">
      <p className="eyebrow">Round {round.number}</p>
      <h1 className="display">{round.title}</h1>
      <p className="muted">{round.type === 'spelling_bee'
          ? 'Phones down for this one. Spellers will be called up.'
          : round.type === 'spelling_knockout'
            ? 'Keep your phone out. John reads a word, everyone types it. Get one wrong and you lose a life.'
            : modeBlurb(round.mode)}</p>
      {jokerOn && (
        <div className="result good">
          <b>Joker played</b>
          <span>{team?.name} scores double this round.</span>
        </div>
      )}
      {!jokerOn && me.joker_available && team && jokerAllowed(round) && (
        <>
          <button
            className={`btn big${armed ? ' armed' : ''}`}
            disabled={busy}
            onClick={async () => {
              if (!armed) return arm()
              disarm()
              await act('play_joker', { p_token: token })
            }}
          >
            {armed ? 'Tap again to play it' : '🃏 Play our joker on this round'}
          </button>
          <p className="muted small">One joker per team, per game. It doubles your team's points for this round.</p>
        </>
      )}
    </div>
  )
}

function BeeScreen({ state, me }: ScreenProps) {
  const bee = state.bee
  if (!bee) return null
  const spellerTeam = state.teams.find((t) => t.id === bee.team_id)
  const mine = bee.speller_id === me.guest_id
  return (
    <div className="stack center grow">
      <p className="eyebrow">
        Spelling bee · turn {bee.turn} of {bee.total}
      </p>
      {bee.stage === 'judged' ? (
        <>
          <h1 className="display huge spelled">{bee.word}</h1>
          <div className={`result ${bee.correct ? 'good' : 'bad'}`}>
            <b>{bee.correct ? 'Correct' : 'Not quite'}</b>
            <span>
              {bee.speller_name} · +{(bee.team_points ?? 0).toLocaleString()} for {spellerTeam?.name}
            </span>
          </div>
        </>
      ) : mine ? (
        <>
          <h1 className="display huge">You're up!</h1>
          <p className="muted">
            {bee.stage === 'speller' ? 'Stand up and tell John: easy, medium or hard.' : `Spell your ${bee.difficulty} word out loud. Take your time.`}
          </p>
        </>
      ) : (
        <>
          <h1 className="display">{bee.speller_name}</h1>
          <TeamChip team={spellerTeam} />
          <p className="muted">{bee.stage === 'speller' ? 'is choosing a difficulty.' : `is spelling a ${bee.difficulty} word. No helping!`}</p>
        </>
      )}
    </div>
  )
}

function QuestionScreen({ state, me, team, now, busy, act, token }: ScreenProps) {
  const q = state.question
  const isTeam = state.round?.mode === 'team'
  const [picked, setPicked] = useState<number | null>(null)
  const [vote, setVote] = useState<string | null>(null)
  const [num, setNum] = useState('')
  const [ranking, setRanking] = useState<string[]>([])
  const [autoLocked, setAutoLocked] = useState(false)
  const autoSent = useRef<string | null>(null)
  const qid = q?.id
  useEffect(() => {
    setPicked(null)
    setVote(null)
    setNum('')
    setRanking([])
    setAutoLocked(false)
  }, [qid])

  const open = state.phase === 'question_open'
  const locked = me.answer

  // Hold the answer back for a moment on multiple-choice reveals, so phones
  // don't beat the TV's drum roll. Then splash the result across the screen.
  const [ready, setReady] = useState(state.phase === 'reveal')
  const [splash, setSplash] = useState(false)
  const holdMs = q && isOptionKind(q.kind) ? 1250 : 0
  useEffect(() => {
    if (state.phase !== 'reveal') {
      setReady(false)
      setSplash(false)
      return
    }
    if (ready) return
    const timers = [
      window.setTimeout(() => {
        setReady(true)
        setSplash(true)
      }, holdMs),
      window.setTimeout(() => setSplash(false), holdMs + 1900),
    ]
    return () => timers.forEach((id) => window.clearTimeout(id))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [state.phase, qid])
  const phase = state.phase === 'reveal' && !ready ? 'question_closed' : state.phase
  const otherTeams = state.teams.filter((t) => t.id !== me.team_id)

  // Auto lock-in: a choice made but not sent is sent just before time runs
  // out, so it still counts. (Solo multiple choice already sends on the tap.)
  const t = useTicker(now, open && !locked, 200)
  const msLeft = q ? q.ends_ms - t : Infinity
  useEffect(() => {
    if (!q || !open || locked || !me.eligible || autoSent.current === q.id || msLeft > 900) return
    const guess = parseGuess(num)
    let payload: Record<string, unknown> | null = null
    if (isOptionKind(q.kind) && isTeam && picked !== null) payload = { choice: picked }
    else if (q.kind === 'who_in_room' && vote) payload = { guest_id: vote }
    else if (q.kind === 'closest_wins' && Number.isFinite(guess)) payload = { value: guess }
    else if (q.kind === 'team_names' && ranking.length > 0)
      payload = { order: [...ranking, ...otherTeams.map((x) => x.id).filter((id) => !ranking.includes(id))] }
    if (!payload) return
    autoSent.current = q.id
    setAutoLocked(true)
    void act('submit_answer', { p_token: token, p_question: q.id, p_payload: payload })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [msLeft <= 900, open, locked])
  const lockedKey = locked ? JSON.stringify(locked.payload) : null
  useEffect(() => {
    if (lockedKey) buzz(60)
  }, [lockedKey, qid])
  const resultKnown = me.result !== null && phase === 'reveal'
  useEffect(() => {
    if (resultKnown && me.result) buzz(me.result.points > 0 ? [40, 60, 40] : 200)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [resultKnown, qid])

  if (!q) return null

  const submit = (payload: Record<string, unknown>) => act('submit_answer', { p_token: token, p_question: q.id, p_payload: payload })
  const forTeam = isTeam ? ` for ${team?.name ?? 'the team'}` : ''
  const nameOf = (id: string | undefined) => state.guests.find((g) => g.id === id)?.name ?? '?'
  const unit = q.unit ? ` ${q.unit}` : ''

  const teamName = (id: string) => state.teams.find((x) => x.id === id)?.name ?? '?'
  const lockedLabel = !locked
    ? ''
    : q.kind === 'team_names'
      ? (locked.payload.order ?? []).map((id, i) => `${i + 1}. ${teamName(id)}`).join('  ')
      : q.kind === 'who_in_room'
      ? nameOf(locked.payload.guest_id)
      : q.kind === 'closest_wins'
        ? `${fmtValue(locked.payload.value ?? 0)}${unit}`
        : LETTERS[locked.payload.choice ?? 0]

  let status: React.ReactNode = null
  const mine = nameStandings(q).find((x) => x.team_id === me.team_id)
  if (phase === 'reveal' && q.kind === 'team_names') {
    status = (
      <div className={`result ${mine && mine.points > 0 ? 'good' : 'locked'}`}>
        <b>{mine ? `${team?.name ?? 'Your team'} came ${ordinal(mine.rank)}` : 'The votes are in'}</b>
        <span>{mine ? `+${mine.points.toLocaleString()} for the team · ${mine.firsts} first-place ${mine.firsts === 1 ? 'vote' : 'votes'}` : ''}</span>
      </div>
    )
  } else if (phase === 'reveal' && me.result) {
    const pts = me.result.points
    const good = pts > 0
    const headline = !locked
      ? 'No answer'
      : q.kind === 'closest_wins'
        ? `The answer was ${typeof q.correct === 'number' ? fmtValue(q.correct) : '?'}${unit}`
        : q.kind === 'who_in_room'
          ? me.result.correct ? 'You read the room' : 'The room disagreed'
          : me.result.correct ? 'Correct' : 'Not this time'
    status = (
      <div className={`result ${good ? 'good' : locked && pts === 0 && q.kind === 'closest_wins' ? 'locked' : 'bad'}`}>
        <b>{headline}</b>
        <span>
          {pts >= 0 ? '+' : '−'}
          {Math.abs(pts).toLocaleString()}
          {forTeam}
          {locked && q.kind !== 'multiple_choice' && q.kind !== 'music' && q.kind !== 'picture_reveal' && q.kind !== 'final_wager' ? ` · you said ${lockedLabel}` : ''}
        </span>
      </div>
    )
  } else if (locked) {
    status = (
      <div className="result locked">
        <b>
          {autoLocked && locked.by_me ? 'Locked in automatically' : q.kind === 'who_in_room' || q.kind === 'team_names' ? 'Voted' : 'Locked in'}: {lockedLabel}
        </b>
        <span>
          {autoLocked && locked.by_me
            ? 'Time ran out, so your choice was sent for you.'
            : isTeam
              ? locked.by_me ? 'You locked it in for the team' : `${locked.by_name} locked it in`
              : 'Waiting for the reveal'}
        </span>
      </div>
    )
  } else if (!me.eligible) {
    status = (
      <div className="result locked">
        <b>You joined mid-question</b>
        <span>You're in from the next one.</span>
      </div>
    )
  } else if (!open) {
    status = (
      <div className="result locked">
        <b>Time's up</b>
        <span>{isTeam ? 'Your team did not lock in.' : 'No answer this time.'}</span>
      </div>
    )
  }

  const canTap = open && !locked && me.eligible && !busy
  const numValue = parseGuess(num)

  return (
    <div className="stack grow">
      <div className="q-meta">
        <span className="eyebrow">
          {state.round?.title} · {q.number}/{state.round?.question_count}
        </span>
        <TimerBar q={q} now={now} active={open} />
      </div>
      <h2 className="q-prompt">{q.prompt}</h2>
      {splash && me.result && q.kind !== 'team_names' && (
        <div className={`splash ${me.result.points > 0 ? 'good' : 'bad'}`} aria-hidden="true">
          <b>
            {me.result.points > 0 ? '+' : me.result.points < 0 ? '−' : ''}
            {Math.abs(me.result.points).toLocaleString()}
          </b>
          <span>{me.result.points > 0 ? (isTeam ? 'Nice one, team!' : 'Nice one!') : me.result.points < 0 ? 'Ouch.' : locked ? 'Not this time' : 'No answer'}</span>
        </div>
      )}
      {q.kind === 'picture_reveal' && open && !locked && <p className="muted small">Watch the TV. The sooner you're right, the more it's worth. One go only.</p>}
      {status}

      {isOptionKind(q.kind) && (
        <>
          <div className="options">
            {q.options.map((opt, i) => {
              const isCorrect = phase === 'reveal' && q.correct === i
              const isMine = locked?.payload.choice === i
              const cls = [
                'option',
                `o${i}`,
                picked === i ? 'picked' : '',
                isMine ? 'mine' : '',
                phase === 'reveal' ? (isCorrect ? 'correct' : 'dim') : locked && !isMine ? 'dim' : '',
              ].join(' ')
              return (
                <button
                  key={i}
                  className={cls}
                  disabled={!canTap}
                  aria-label={`${LETTERS[i]}: ${opt}`}
                  onClick={() => {
                    if (isTeam) setPicked(i)
                    else {
                      buzz(20)
                      void submit({ choice: i })
                    }
                  }}
                >
                  <span className="letter">{LETTERS[i]}</span>
                  <span className="text">{opt}</span>
                </button>
              )
            })}
          </div>
          {isTeam && canTap && (
            <button className="btn primary big sticky" disabled={picked === null} onClick={() => picked !== null && submit({ choice: picked })}>
              {picked === null ? 'Pick an answer' : `Lock in ${LETTERS[picked]}${forTeam}`}
            </button>
          )}
        </>
      )}

      {q.kind === 'who_in_room' && canTap && (
        <>
          <div className="name-grid vote">
            {state.guests
              .filter((g) => g.claimed)
              .map((g) => (
                <button key={g.id} className={`name-btn${vote === g.id ? ' chosen' : ''}`} onClick={() => setVote(g.id)}>
                  {g.name}
                </button>
              ))}
          </div>
          <button className="btn primary big sticky" disabled={!vote} onClick={() => vote && submit({ guest_id: vote })}>
            {vote ? `Vote for ${nameOf(vote)}` : 'Pick someone'}
          </button>
        </>
      )}
      {q.kind === 'who_in_room' && phase === 'reveal' && q.tally && (
        <ol className="tally">
          {q.tally.map((t) => (
            <li key={t.guest_id} className={Array.isArray(q.correct) && (q.correct as string[]).includes(t.guest_id) ? 'top' : ''}>
              <span>{t.name}</span>
              <b>{t.count}</b>
            </li>
          ))}
        </ol>
      )}

      {q.kind === 'team_names' && canTap && (
        <>
          <p className="muted small">Tap the names from best to worst. Your own team isn't on the list. Tap again to undo.</p>
          <div className="rank-list">
            {otherTeams.map((x) => {
              const at = ranking.indexOf(x.id)
              return (
                <button
                  key={x.id}
                  className={`name-btn rank-btn${at >= 0 ? ' ranked' : ''}`}
                  style={{ ['--c' as string]: x.colour }}
                  onClick={() => setRanking((r) => (at >= 0 ? r.slice(0, at) : [...r, x.id]))}
                >
                  <b>{at >= 0 ? at + 1 : ''}</b>
                  {x.name}
                </button>
              )
            })}
          </div>
          <button
            className="btn primary big sticky"
            disabled={ranking.length < otherTeams.length}
            onClick={() => submit({ order: ranking })}
          >
            {ranking.length < otherTeams.length ? `Rank ${otherTeams.length - ranking.length} more` : 'Lock in my ranking'}
          </button>
        </>
      )}

      {q.kind === 'closest_wins' && canTap && (
        <form
          className="stack tight"
          onSubmit={(e) => {
            e.preventDefault()
            if (Number.isFinite(numValue)) void submit({ value: numValue })
          }}
        >
          <input
            className="input number"
            inputMode="decimal"
            autoComplete="off"
            placeholder={q.unit ? `Your guess (${q.unit})` : 'Your guess'}
            value={num}
            onChange={(e) => setNum(e.target.value.replace(/[^0-9.,-]/g, ''))}
          />
          <button className="btn primary big" disabled={!Number.isFinite(numValue)}>
            {Number.isFinite(numValue) ? `Lock in ${fmtValue(numValue)}${unit}${forTeam}` : 'Type a number'}
          </button>
          {isTeam && <p className="muted small">One guess for the whole team. Agree first.</p>}
        </form>
      )}
    </div>
  )
}
