import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import QRCode from 'qrcode'
import { gameCode, rpc } from '../lib/api'
import { useEmojiFeed } from '../lib/fx'
import { isMuted, setMuted, sfx, unlock } from '../lib/sound'
import { getItem, setItem } from '../lib/storage'
import { isOptionKind, jokerAllowed, nameStandings, type GameState, type Snapshot } from '../lib/types'
import { useGame, useTicker } from '../lib/useGame'
import { Board, LETTERS, Snow, TeamChip, fmtValue, modeBlurb, useRemaining, useWakeLock, wordSize } from '../components/common'
import { Backdrop, Confetti, Stamp, Wipe, useScene } from '../components/show'
import { KoTv } from './Knockout'

interface Floater {
  id: number
  e: string
  n: string
  left: number
}

export default function Tv() {
  const code = useMemo(gameCode, [])
  const fetcher = useCallback(() => rpc<Snapshot>('get_state', { p_code: code, p_token: null }), [code])
  const { snap, error, now, refresh } = useGame(code, fetcher)
  const [askSecret, setAskSecret] = useState(false)
  const [flash, setFlash] = useState<string | null>(null)
  const [started, setStarted] = useState(false)
  const [floaters, setFloaters] = useState<Floater[]>([])
  const stepRef = useRef(0)
  useWakeLock()
  stepRef.current = snap?.state.step ?? 0

  const note = useCallback((m: string) => {
    setFlash(m)
    window.setTimeout(() => setFlash(null), 2500)
  }, [])

  // Backup control from the laptop keyboard. Needs the host secret, entered
  // once behind a password field (the TV mirrors this screen).
  useEffect(() => {
    const send = async (action: string) => {
      const secret = getItem(`fq:host:${code}`)
      if (!secret) return setAskSecret(true)
      try {
        await rpc('host_advance', { p_code: code, p_secret: secret, p_expected_step: stepRef.current, p_action: action })
        refresh()
      } catch (e) {
        const message = e instanceof Error ? e.message : String(e)
        note(message)
        if (message === 'Wrong host secret.') setAskSecret(true)
      }
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.repeat || (e.target as HTMLElement)?.tagName === 'INPUT') return
      const k = e.key.toLowerCase()
      if (e.key === 'ArrowRight' || e.key === ' ' || e.key === 'Enter') {
        e.preventDefault()
        if (!started) {
          unlock()
          setStarted(true)
        } else void send('next')
      } else if (k === 'c') void send('close')
      else if (k === 'h') setAskSecret(true)
      else if (k === 'f') void document.documentElement.requestFullscreen?.().catch(() => {})
      else if (k === 'm') {
        setMuted(!isMuted())
        note(isMuted() ? 'Sound off' : 'Sound on')
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [code, refresh, started, note])

  useEmojiFeed(code, (e, n) => {
    sfx.pop()
    const id = Date.now() + Math.random()
    setFloaters((f) => [...f.slice(-24), { id, e, n, left: 4 + Math.random() * 88 }])
    window.setTimeout(() => setFloaters((f) => f.filter((x) => x.id !== id)), 4200)
  })

  useTvSounds(snap?.state ?? null, now)
  const { shown, wipe } = useScene(snap?.state ?? null)

  if (!snap) {
    return (
      <main className="tv center">
        <h1 className="display tv-title">Friendsmas Quiz</h1>
        <p className="tv-sub">{error ? `Can't reach the game: ${error}` : 'Loading…'}</p>
      </main>
    )
  }

  const state = shown ?? snap.state
  const snowy = state.phase === 'lobby' || state.phase === 'awards' || state.ko?.stage === 'champion'

  return (
    <main className="tv">
      <Backdrop />
      {snowy && <Snow />}
      <TvScreen state={state} code={code} now={now} />
      {wipe > 0 && <Wipe key={wipe} n={wipe} />}
      <div className="floaters" aria-hidden="true">
        {floaters.map((f) => (
          <span key={f.id} style={{ left: `${f.left}%` }}>
            {f.e}
            <small>{f.n}</small>
          </span>
        ))}
      </div>
      {flash && <div className="tv-flash">{flash}</div>}
      {!started && (
        <button
          className="tv-start"
          onClick={() => {
            unlock()
            sfx.fanfare()
            setStarted(true)
          }}
        >
          <span className="display">Tap to start</span>
          <small>This switches the sound on. Then press F for full screen.</small>
        </button>
      )}
      {askSecret && (
        <form
          className="tv-secret"
          onSubmit={(e) => {
            e.preventDefault()
            const v = new FormData(e.currentTarget).get('s')
            if (typeof v === 'string' && v) setItem(`fq:host:${code}`, v)
            setAskSecret(false)
          }}
        >
          <label htmlFor="s">Host secret (for keyboard control)</label>
          <input id="s" name="s" type="password" autoFocus autoComplete="off" />
          <button className="btn primary">Save</button>
        </form>
      )}
    </main>
  )
}

/** Plays the TV's sounds off changes in the game state. */
function useTvSounds(state: GameState | null, now: () => number) {
  const open = state?.phase === 'question_open'
  const t = useTicker(now, !!open, 100)
  const q = state?.question ?? null
  const secs = open && q ? Math.ceil(Math.max(0, q.ends_ms - t) / 1000) : -1

  const lastSecs = useRef(-1)
  useEffect(() => {
    if (secs > 0 && secs !== lastSecs.current && lastSecs.current !== -1) {
      sfx.tick(secs <= 5)
      if (secs <= 5) sfx.heartbeat()
    }
    lastSecs.current = secs
  }, [secs])

  const answered = q?.answered ?? 0
  const lastAnswered = useRef(0)
  useEffect(() => {
    if (open && answered > lastAnswered.current) sfx.lock()
    lastAnswered.current = answered
  }, [answered, open])

  const joined = state?.guests.filter((g) => g.claimed).length ?? 0
  const lastJoined = useRef<number | null>(null)
  useEffect(() => {
    if (state?.phase === 'lobby' && lastJoined.current !== null && joined > lastJoined.current) sfx.pop()
    lastJoined.current = joined
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [joined])

  const phase = state?.phase
  const beeKey = state?.bee ? `${state.bee.turn}:${state.bee.stage}` : ''
  const lastKey = useRef<string | null>(null)
  useEffect(() => {
    if (!state) return
    const key = `${phase}|${beeKey}|${state.round?.id ?? ''}`
    const first = lastKey.current === null
    const changed = lastKey.current !== key
    lastKey.current = key
    if (first || !changed) return // no sound for the state we loaded into
    switch (phase) {
      case 'round_intro':
        sfx.fanfare()
        break
      case 'question_closed':
        sfx.timeUp()
        break
      // The reveal, the leaderboard and the awards play their own sounds,
      // in time with what they show.
      case 'bee':
        if (state.bee?.stage === 'speller') sfx.fanfare()
        else if (state.bee?.stage === 'judged') state.bee.correct ? sfx.sting() : sfx.wrong()
        break
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [phase, beeKey, state?.round?.id])
}

function TvScreen({ state, code, now }: { state: GameState; code: string; now: () => number }) {
  switch (state.phase) {
    case 'lobby':
      return <Lobby state={state} code={code} />
    case 'teams':
      return <Teams state={state} />
    case 'round_intro':
      return <RoundIntro key={state.round?.id} state={state} />
    case 'question_open':
    case 'question_closed':
    case 'reveal':
      return <QuestionView key={state.question?.id} state={state} now={now} />
    case 'bee':
      return <BeeView state={state} />
    case 'ko':
      return <KoTv state={state} now={now} />
    case 'leaderboard': {
      const solo = state.leaderboard.players.some((p) => p.score !== 0)
      return (
        <section className={`tv-boards${solo ? '' : ' single'}`}>
          <div>
            <p className="tv-eyebrow">The standings</p>
            <Board entries={state.leaderboard.teams} rowHeight="11vh" show sound />
          </div>
          {solo && (
            <div>
              <p className="tv-eyebrow">Top players</p>
              <Board entries={state.leaderboard.players} limit={6} rowHeight="9vh" show />
            </div>
          )}
        </section>
      )
    }
    case 'awards':
      return <Awards state={state} />
  }
}

function Lobby({ state, code }: { state: GameState; code: string }) {
  const local = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1'
  const origin = local && __LAN_HOST__ ? `${window.location.protocol}//${__LAN_HOST__}:${window.location.port}` : window.location.origin
  const url = `${origin}/play?g=${encodeURIComponent(code)}`
  const [qr, setQr] = useState('')
  useEffect(() => {
    QRCode.toDataURL(url, { margin: 1, width: 720, color: { dark: '#160c38', light: '#fff8e7' } })
      .then(setQr)
      .catch(() => setQr(''))
  }, [url])
  const joined = state.guests.filter((g) => g.claimed)
  return (
    <section className="tv-lobby">
      <div className="tv-lobby-left">
        <p className="tv-eyebrow">Saturday 5 December</p>
        <h1 className="display tv-title wobble">
          Friendsmas <em>Quiz</em>
        </h1>
        <p className="tv-sub">Scan to join, then tap your name.</p>
        <div className="joined">
          {joined.map((g) => (
            <span key={g.id} className="pop">
              {g.name}
            </span>
          ))}
        </div>
        <p className="tv-sub dim">
          {joined.length} of {state.guests.length} in
        </p>
      </div>
      <div className="tv-qr">
        <b className="sticker">Scan me!</b>
        {qr && <img src={qr} alt="QR code to join" />}
        <small>{url.replace(/^https?:\/\//, '')}</small>
      </div>
    </section>
  )
}

const SPIN_MS = 1600
const DEAL_MS = 280

/**
 * The team sheet. A shuffle (or arriving on this screen) plays out: every name
 * tumbles in the middle, then they are dealt one at a time into their teams,
 * team by team in turn. Moving one or two people by hand just pops them in.
 */
function Teams({ state }: { state: GameState }) {
  const sig = state.teams.map((t) => t.id).join() + '|' + state.guests.map((g) => `${g.id}:${g.team_id ?? ''}`).join()
  const prev = useRef<Map<string, string | null> | null>(null)
  const [deal, setDeal] = useState<{ order: string[]; shown: number; spinning: boolean } | null>(null)
  const [moved, setMoved] = useState<string[]>([])

  useEffect(() => {
    const cur = new Map(state.guests.map((g) => [g.id, g.team_id]))
    const old = prev.current
    prev.current = cur
    const changed = state.guests.filter((g) => !old || old.get(g.id) !== g.team_id).map((g) => g.id)
    if (changed.length === 0) return
    if (old && changed.length <= 2) {
      setMoved(changed)
      sfx.pop()
      return
    }
    // Deal round-robin across the teams so each fills up in turn.
    const byTeam = state.teams.map((t) => state.guests.filter((g) => g.team_id === t.id).map((g) => g.id))
    const order: string[] = []
    for (let i = 0; byTeam.some((l) => i < l.length); i++) for (const l of byTeam) if (i < l.length) order.push(l[i])
    if (order.length === 0) return
    setMoved([])
    setDeal({ order, shown: 0, spinning: true })
    const timers: number[] = []
    for (let i = 0; i < SPIN_MS / 130; i++) timers.push(window.setTimeout(() => sfx.tick(false), i * 130))
    timers.push(window.setTimeout(() => setDeal((d) => d && { ...d, spinning: false }), SPIN_MS))
    order.forEach((_, i) => {
      timers.push(window.setTimeout(() => {
        sfx.pop()
        setDeal((d) => d && { ...d, shown: i + 1 })
      }, SPIN_MS + (i + 1) * DEAL_MS))
    })
    timers.push(window.setTimeout(() => {
      sfx.fanfare()
      setDeal(null)
    }, SPIN_MS + (order.length + 1) * DEAL_MS + 300))
    return () => {
      // Interrupted (or run twice in development): forget this run so the
      // next one deals from the same starting point, and never leave the
      // sheet half dealt.
      timers.forEach((id) => window.clearTimeout(id))
      prev.current = old
      setDeal(null)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sig])

  const dealt = deal ? new Set(deal.order.slice(0, deal.shown)) : null
  const pool = deal ? deal.order.slice(deal.shown) : []
  const nameOf = (id: string) => state.guests.find((g) => g.id === id)?.name ?? ''

  return (
    <section className="tv-teams">
      <p className="tv-eyebrow">{deal ? 'Shuffling the teams…' : 'Find your team and pick a name on your phone'}</p>
      {deal && pool.length > 0 && (
        <div className={`shuffle-pool${deal.spinning ? ' spinning' : ''}`} aria-hidden="true">
          {pool.map((id, i) => (
            <span key={id} style={{ animationDelay: `${(i % 7) * -0.13}s` }}>
              {nameOf(id)}
            </span>
          ))}
        </div>
      )}
      <div className="team-grid" style={{ ['--n' as string]: Math.min(4, state.teams.length) }}>
        {state.teams.map((t) => (
          <article key={t.id} className="team-card" style={{ ['--c' as string]: t.colour }}>
            <h2>{t.name}</h2>
            <ul>
              {state.guests
                .filter((g) => g.team_id === t.id && (!dealt || dealt.has(g.id)))
                .map((g) => (
                  <li key={g.id} className={[g.claimed ? '' : 'absent', dealt || moved.includes(g.id) ? 'pop' : ''].join(' ')}>
                    {g.name}
                  </li>
                ))}
            </ul>
          </article>
        ))}
      </div>
    </section>
  )
}

function RoundIntro({ state }: { state: GameState }) {
  const r = state.round
  useEffect(() => {
    const id = window.setTimeout(() => sfx.slam(), 380)
    return () => window.clearTimeout(id)
  }, [])
  if (!r) return null
  const jokers = state.teams.filter((t) => r.jokers.includes(t.id))
  const blurb =
    r.type === 'team_names'
      ? 'Name your team on your phone. Then everyone ranks the other teams\' names. Best name scores most.'
      : r.type === 'spelling_bee'
      ? 'Stand-up spelling. Phones down. Pick easy, medium or hard.'
      : r.type === 'spelling_knockout'
        ? 'Everyone spells on their phone at once. Get one wrong and you lose a life. The last two spell it out loud.'
      : r.type === 'final_wager'
        ? 'One last question. Stake up to half your points on your phone.'
        : r.type === 'who_in_room'
          ? 'Vote for one of us. Score by siding with the room.'
          : r.type === 'closest_wins'
            ? `Type a number. Closest wins. ${r.mode === 'team' ? 'One guess per team.' : 'Everyone guesses.'}`
            : r.type === 'picture_reveal'
              ? `The picture sharpens as time runs out. Answer early for more. ${r.mode === 'team' ? 'One go per team.' : 'One go each.'}`
              : modeBlurb(r.mode).replace(/^(Team|Solo) round[.] /, '') // the badge already says which
  const badge =
    r.type === 'team_names' ? 'Everyone votes'
      : r.type === 'spelling_bee' ? 'Stand-up round'
      : r.type === 'spelling_knockout' ? 'Every speller for themselves'
      : r.type === 'final_wager' ? 'All or nothing'
      : r.mode === 'team' ? 'Team round' : 'Solo round'
  return (
    <section className="tv-center tv-intro">
      <p className="intro-stamp">
        Round {r.number} <small>of {state.round_count}</small>
      </p>
      <h1 className={`display tv-title intro-title${r.title.length > 18 ? ' long' : ''}`}>
        {r.title.split(' ').map((w, i) => (
          <span key={i} style={{ ['--i' as string]: i }}>
            {w}
          </span>
        ))}
      </h1>
      <p className={`intro-mode ${r.mode}`}>{badge}</p>
      {r.type === 'final_wager' && r.category && (
        <p className="tv-sub intro-line">
          Category: <b className="gold">{r.category}</b>
        </p>
      )}
      <p className="tv-sub intro-line">{blurb}</p>
      {r.type === 'team_names' ? (
        <TeamNameCards state={state} />
      ) : r.type === 'final_wager' ? (
        <div className="tv-results center intro-line">
          {state.teams.map((t) => (
            <span key={t.id} className={`tv-result${r.wagers_in.includes(t.id) ? '' : ' waiting'}`} style={{ ['--c' as string]: t.colour }}>
              <i />
              {t.name} <b>{r.wagers_in.includes(t.id) ? 'staked' : '…'}</b>
            </span>
          ))}
        </div>
      ) : (
        <>
          {r.question_count > 0 && <p className="tv-sub dim intro-line">{r.question_count} {r.question_count === 1 ? 'question' : 'questions'}</p>}
          {jokers.length > 0 && (
            <div className="tv-results center">
              {jokers.map((t) => (
                <span key={t.id} className="tv-result pop" style={{ ['--c' as string]: t.colour }}>
                  🃏 {t.name} <b>double points</b>
                </span>
              ))}
            </div>
          )}
          {jokerAllowed(r) && jokers.length === 0 && state.teams.some((t) => !t.joker_used) && (
            <p className="tv-sub dim">Jokers can be played now, from your phone.</p>
          )}
        </>
      )}
    </section>
  )
}

/** The teams' current names, big, for the team names round. */
function TeamNameCards({ state }: { state: GameState }) {
  return (
    <div className="name-cards" style={{ ['--n' as string]: Math.min(4, state.teams.length) }}>
      {state.teams.map((t) => (
        <span key={`${t.id}:${t.name}`} className="name-card pop" style={{ ['--c' as string]: t.colour }}>
          {t.name}
        </span>
      ))}
    </div>
  )
}

function hash(s: string): number {
  let h = 0
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) >>> 0
  return h
}

function QuestionView({ state, now }: { state: GameState; now: () => number }) {
  const q = state.question
  const open = state.phase === 'question_open'
  const { seconds, fraction } = useRemaining(q, now, open)
  const optionKind = !!q && isOptionKind(q.kind)

  // The reveal is staged here: a drum roll while the options flicker, then
  // the answer lands. Arriving straight into a reveal (a refresh) skips it.
  const [ready, setReady] = useState(state.phase === 'reveal')
  const [burst, setBurst] = useState(false)
  const [stamp, setStamp] = useState<{ text: string; tone: 'red' | 'green' } | null>(null)
  const lastPhase = useRef(state.phase)
  useEffect(() => {
    const was = lastPhase.current
    lastPhase.current = state.phase
    if (was === state.phase) return
    if (state.phase === 'question_closed' && was === 'question_open') {
      setStamp(q && q.answered >= q.expected ? { text: "Everyone's in!", tone: 'green' } : { text: "Time's up!", tone: 'red' })
      sfx.slam()
      const id = window.setTimeout(() => setStamp(null), 1500)
      return () => window.clearTimeout(id)
    }
    if (state.phase === 'reveal') {
      setStamp(null)
      const land = () => {
        setReady(true)
        setBurst(true)
        sfx.sting()
      }
      if (!optionKind) return land()
      sfx.drumroll(1.15)
      const id = window.setTimeout(land, 1200)
      return () => window.clearTimeout(id)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [state.phase])

  if (!q) return null
  const revealed = state.phase === 'reveal' && ready
  const suspense = state.phase === 'reveal' && !ready
  const isTeam = state.round?.mode === 'team'
  const total = Math.max(1, ...(q.spread?.map((s) => s.count) ?? [1]))
  const listenOnly = q.audio_cue && open
  const unit = q.unit ? ` ${q.unit}` : ''

  let pictureStyle: React.CSSProperties | undefined
  if (q.kind === 'picture_reveal') {
    const f = open ? fraction : 0
    if (state.round?.effect === 'zoom') {
      const h = hash(q.id)
      pictureStyle = { transform: `scale(${1 + f * 7})`, transformOrigin: `${20 + (h % 60)}% ${20 + ((h >> 8) % 60)}%` }
    } else {
      // Heavy blur all looks alike, so clear most of it early: the blur falls
      // with the square of the time left rather than in a straight line.
      pictureStyle = { filter: `blur(${(7 * f * f).toFixed(2)}vh)`, transform: `scale(${1 + f * 0.12})` }
    }
  }

  return (
    <section className={`tv-question kind-${q.kind}`}>
      <header className="tv-qhead">
        <span className="tv-eyebrow">
          {state.round?.title}
          {q.kind !== 'team_names' && ` · Question ${q.number} of ${state.round?.question_count}`}
          {q.voided && ' · VOIDED'}
        </span>
        <span className="tv-count">
          {open
            ? `${q.answered} of ${q.expected} ${isTeam ? 'teams' : 'players'} in`
            : revealed
              ? q.kind === 'team_names' ? 'The results' : 'The answer'
              : suspense
                ? 'And the answer is…'
              : q.kind === 'who_in_room' || q.kind === 'team_names'
                ? 'The votes are in'
                : 'Answers are in'}
        </span>
      </header>

      <div className="tv-prompt-row promptin">
        {q.kind === 'picture_reveal' && q.image && (
          <div className="tv-picture">
            <img src={q.image} alt="" style={pictureStyle} />
          </div>
        )}
        <h1 className="tv-prompt">
          {listenOnly && <span className="listen">♪ Listen…</span>}
          {q.prompt}
        </h1>
        {open && (
          <div className={`tv-clock${seconds <= 5 ? ' urgent' : ''}`} style={{ ['--f' as string]: fraction }}>
            <span key={seconds}>{seconds}</span>
          </div>
        )}
      </div>
      {open && seconds <= 5 && <div className="tv-danger" aria-hidden="true" />}
      {stamp && <Stamp text={stamp.text} tone={stamp.tone} />}
      {burst && <Confetti />}

      {isOptionKind(q.kind) && (
        <div className={`tv-options n${q.options.length}`}>
          {q.options.map((opt, i) => {
            const spread = q.spread?.find((s) => s.option === i)
            const cls = ['tv-option', `o${i}`, revealed ? (q.correct === i ? 'correct' : 'dim') : suspense ? 'roulette' : ''].join(' ')
            return (
              <div key={i} className={cls} style={{ ['--i' as string]: i }}>
                <span className="letter">{LETTERS[i]}</span>
                <span className="text">{opt}</span>
                {spread && (
                  <span className="spread">
                    {isTeam ? (
                      spread.team_ids.map((id) => <TeamChip key={id} team={state.teams.find((t) => t.id === id)} small />)
                    ) : (
                      <>
                        <i style={{ width: `${(spread.count / total) * 100}%` }} />
                        <b>{spread.count}</b>
                      </>
                    )}
                  </span>
                )}
              </div>
            )
          })}
        </div>
      )}

      {q.kind === 'who_in_room' && revealed && q.tally && (
        <ol className={`tv-tally${q.tally.length > 5 ? ' two' : ''}`} style={{ ['--rows' as string]: Math.ceil(q.tally.length / 2) }}>
          {q.tally.map((t, i) => (
            <li key={t.guest_id} className={Array.isArray(q.correct) && (q.correct as string[]).includes(t.guest_id) ? 'top' : ''} style={{ ['--w' as string]: `${(t.count / Math.max(1, q.tally![0].count)) * 100}%`, animationDelay: `${i * 0.12}s` }}>
              <span>{t.name}</span>
              <b>{t.count}</b>
            </li>
          ))}
        </ol>
      )}

      {q.kind === 'team_names' && !revealed && <TeamNameCards state={state} />}

      {q.kind === 'team_names' && revealed && (
        <ol className="tv-ranking names">
          {nameStandings(q).map((x, i, all) => {
            const t = state.teams.find((y) => y.id === x.team_id)
            return (
              <li key={x.team_id} className="pop" style={{ ['--c' as string]: t?.colour ?? 'var(--line)', animationDelay: `${(all.length - 1 - i) * 0.9}s` }}>
                <span>
                  {x.rank}. {t?.name}
                </span>
                <em>
                  {x.firsts} first-place {x.firsts === 1 ? 'vote' : 'votes'}
                </em>
                <b>+{x.points.toLocaleString()}</b>
              </li>
            )
          })}
        </ol>
      )}

      {q.kind === 'closest_wins' && !open && (
        <div className="tv-closest">
          {revealed && typeof q.correct === 'number' && (
            <p className="tv-truth">
              <b>{fmtValue(q.correct)}</b>
              {unit}
            </p>
          )}
          {revealed && q.ranking ? (
            <ol className="tv-ranking">
              {q.ranking.map((r, i) => {
                const t = state.teams.find((x) => x.id === r.team_id)
                return (
                  <li key={i} className="pop" style={{ ['--c' as string]: t?.colour ?? 'var(--line)', animationDelay: `${0.3 + i * 0.12}s` }}>
                    <span>{r.name}</span>
                    <em>{fmtValue(r.value)}</em>
                    <b>+{r.points.toLocaleString()}</b>
                  </li>
                )
              })}
            </ol>
          ) : (
            <div className="tv-guesses">
              {q.guesses?.map((g, i) => {
                const t = state.teams.find((x) => x.id === g.team_id)
                return (
                  <span key={i} className="pop" style={{ ['--c' as string]: t?.colour ?? 'var(--cream)', animationDelay: `${i * 0.08}s` }}>
                    {fmtValue(g.value)}
                    {t && <small>{t.name}</small>}
                  </span>
                )
              })}
            </div>
          )}
        </div>
      )}

      {revealed && q.results && q.kind !== 'closest_wins' && q.kind !== 'team_names' && (
        <footer className="tv-results">
          {q.results.map((r, i) => {
            const t = state.teams.find((x) => x.id === r.team_id)
            return (
              <span key={r.team_id} className={`tv-result pop${r.points > 0 ? ' won' : ''}`} style={{ ['--c' as string]: t?.colour, animationDelay: `${0.5 + i * 0.18}s` }}>
                <i />
                {t?.name}{' '}
                <b className={r.points < 0 ? 'neg' : ''}>
                  {r.points >= 0 ? '+' : '−'}
                  {Math.abs(r.points).toLocaleString()}
                </b>
                {q.kind === 'final_wager' && <small>staked {(r.stake ?? 0).toLocaleString()}</small>}
              </span>
            )
          })}
          {!isTeam && q.top && q.top.length > 0 && (
            <span className="tv-result top">Top: {q.top.map((x) => `${x.name} ${x.points}`).join(' · ')}</span>
          )}
        </footer>
      )}
    </section>
  )
}

function BeeView({ state }: { state: GameState }) {
  const bee = state.bee
  if (!bee) return null
  const team = state.teams.find((t) => t.id === bee.team_id)
  return (
    <section className="tv-center tv-bee" style={{ ['--c' as string]: team?.colour ?? 'var(--gold)' }}>
      <p className="tv-eyebrow">
        Spelling bee · turn {bee.turn} of {bee.total}
      </p>
      {bee.stage === 'judged' ? (
        <>
          {bee.correct && <Confetti count={50} />}
          <h1
            key="word"
            className={`display tv-word ${bee.correct ? 'right' : 'wrong'}`}
            style={{ fontSize: wordSize(bee.word ?? '') }}
          >
            {bee.word}
          </h1>
          <p className="tv-sub">
            {bee.correct ? '✓ Correct' : '✗ Not quite'} · {bee.speller_name}
          </p>
          <p className="tv-sub">
            <TeamChip team={team} /> <b className="gold">+{(bee.team_points ?? 0).toLocaleString()}</b>
          </p>
        </>
      ) : (
        <>
          <p className="tv-sub">{bee.stage === 'speller' ? 'Next to spell' : `Spelling a ${bee.difficulty} word`}</p>
          <h1 key={`${bee.turn}:${bee.speller_id}`} className="display tv-title tv-speller pop">{bee.speller_name ?? '…'}</h1>
          <p className="tv-sub">
            <TeamChip team={team} />
          </p>
          {bee.stage === 'speller' && <p className="tv-sub dim">Easy 300 · Medium 600 · Hard 1000</p>}
        </>
      )}
    </section>
  )
}

const AWARD_GAP_MS = 900

/**
 * The finale, played in stages: a drum roll, the winners with confetti, the
 * award cards one at a time, then the final table.
 */
function Awards({ state }: { state: GameState }) {
  const winners = state.leaderboard.teams.filter((t) => t.rank === 1)
  const champs = state.leaderboard.players.filter((p) => p.rank === 1 && p.score > 0)
  const cards = [
    ...(champs.length ? [{ key: 'solo', title: 'Solo champion', name: champs.map((c) => c.name).join(' & '), detail: `${champs[0].score.toLocaleString()} points` }] : []),
    ...(state.awards ?? []),
  ]
  const [stage, setStage] = useState(0)
  const n = cards.length
  useEffect(() => {
    sfx.drumroll(2.2)
    const timers = [
      window.setTimeout(() => {
        setStage(1)
        sfx.slam()
        sfx.fanfare(true)
      }, 2300),
      window.setTimeout(() => setStage(2), 5200),
      ...Array.from({ length: n }, (_, i) => window.setTimeout(() => sfx.lock(), 5200 + i * AWARD_GAP_MS + 150)),
      window.setTimeout(() => {
        setStage(3)
        sfx.fanfare()
      }, 5200 + n * AWARD_GAP_MS + 400),
    ]
    return () => timers.forEach((id) => window.clearTimeout(id))
    // Once, when the finale arrives: a later change to the cards must not replay it.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])
  return (
    <section className={`tv-awards s${stage}`}>
      {stage >= 1 && <Confetti mode="rain" count={90} />}
      <div className="tv-awards-top">
        <p className="tv-eyebrow">{stage === 0 ? 'And the Friendsmas champions are…' : 'Friendsmas champions'}</p>
        {stage === 0 ? (
          <h1 className="display tv-title await">🥁</h1>
        ) : (
          <h1 key="w" className="display tv-title gold winner">
            {winners.map((w) => w.name).join(' & ') || 'Nobody yet'}
          </h1>
        )}
        {winners[0] && (
          <p className="tv-sub later">
            {winners[0].score.toLocaleString()} points ·{' '}
            {state.guests
              .filter((g) => winners.some((w) => w.id === g.team_id))
              .map((g) => g.name)
              .join(', ')}
          </p>
        )}
      </div>
      <div className="award-grid">
        {cards.map((a, i) => (
          <article key={a.key} className="award" style={{ animationDelay: `${(i * AWARD_GAP_MS) / 1000}s` }}>
            <small>{a.title}</small>
            <b>{a.name}</b>
            <span>{a.detail}</span>
          </article>
        ))}
      </div>
      <div className="tv-final">
        <Board entries={state.leaderboard.teams} rowHeight="7vh" animate={false} />
      </div>
    </section>
  )
}
