import { useCallback, useEffect, useMemo, useState } from 'react'
import { gameCode, rpc } from '../lib/api'
import { getItem, removeItem, setItem } from '../lib/storage'
import { ROUND_LABEL, type Act, type GameState, type HostInfo, type NameStanding, type RoundType, type Snapshot } from '../lib/types'
import { useGame } from '../lib/useGame'
import { Board, Confirm, LETTERS, TeamChip, TimerBar, fmtValue, useWakeLock } from '../components/common'
import { KoHostCard, koPrimary } from './Knockout'

type Tab = 'play' | 'people' | 'teams' | 'scores' | 'setup'

export default function Host() {
  const code = useMemo(gameCode, [])
  const [secret, setSecret] = useState(() => getItem(`fq:host:${code}`) ?? '')
  const [tab, setTab] = useState<Tab>('play')
  const [toast, setToast] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const fetcher = useCallback(() => rpc<Snapshot>('host_get_state', { p_code: code, p_secret: secret }), [code, secret])
  const { snap, error, lastOk, apply, now } = useGame(code, fetcher, secret !== '')
  useWakeLock()

  useEffect(() => {
    if (!toast) return
    const id = window.setTimeout(() => setToast(null), 5000)
    return () => window.clearTimeout(id)
  }, [toast])

  const act: Act = useCallback(
    async (fn, args = {}) => {
      setBusy(true)
      try {
        const s = await rpc<Snapshot>(fn, { p_code: code, p_secret: secret, ...args })
        apply(s)
        return s
      } catch (e) {
        setToast(e instanceof Error ? e.message : String(e))
        return null
      } finally {
        setBusy(false)
      }
    },
    [apply, code, secret],
  )

  const badSecret = error === 'Wrong host secret.'
  if (secret === '' || badSecret) {
    return (
      <main className="phone center">
        <form
          className="stack"
          onSubmit={(e) => {
            e.preventDefault()
            const v = String(new FormData(e.currentTarget).get('s') ?? '').trim()
            if (v) {
              setItem(`fq:host:${code}`, v)
              setSecret(v)
            }
          }}
        >
          <h1 className="display">Host remote</h1>
          <p className="muted">Game {code}. Enter the host secret.</p>
          {badSecret && <p className="warn">That secret was not right.</p>}
          <input className="input" name="s" type="password" autoComplete="off" autoFocus />
          <button className="btn primary big">Unlock</button>
        </form>
      </main>
    )
  }

  if (!snap || !snap.host) {
    return (
      <main className="phone center">
        <p className="muted">{error ? `Can't reach the game: ${error}` : 'Loading…'}</p>
      </main>
    )
  }

  const { state, host } = snap
  return (
    <main className="phone">
      {error && Date.now() - lastOk > 6000 && <div className="banner">Reconnecting…</div>}
      <nav className="tabs">
        {(['play', 'people', 'teams', 'scores', 'setup'] as Tab[]).map((t) => (
          <button key={t} className={tab === t ? 'on' : ''} onClick={() => setTab(t)}>
            {t}
            {t === 'people' && host.missing > 0 && <sup>{host.missing}</sup>}
          </button>
        ))}
      </nav>
      <section className="phone-body">
        {tab === 'play' && <PlayTab state={state} host={host} act={act} busy={busy} now={now} />}
        {tab === 'people' && <PeopleTab state={state} host={host} act={act} busy={busy} />}
        {tab === 'teams' && <TeamsTab state={state} host={host} act={act} busy={busy} />}
        {tab === 'scores' && <ScoresTab state={state} host={host} act={act} busy={busy} />}
        {tab === 'setup' && (
          <SetupTab
            state={state}
            host={host}
            act={act}
            busy={busy}
            code={code}
            say={setToast}
            forget={() => {
              removeItem(`fq:host:${code}`)
              setSecret('')
            }}
          />
        )}
      </section>
      {toast && (
        <div className="toast" role="alert" onClick={() => setToast(null)}>
          {toast}
        </div>
      )}
    </main>
  )
}

interface TabProps {
  state: GameState
  host: HostInfo
  act: Act
  busy: boolean
}

function PlayTab({ state, host, act, busy, now }: TabProps & { now: () => number }) {
  const step = state.step
  // The big button changes meaning at every step. Hold it for a moment after
  // each change so a slow double tap cannot fire the next stage as well.
  const [settling, setSettling] = useState(false)
  useEffect(() => {
    setSettling(true)
    const id = window.setTimeout(() => setSettling(false), 700)
    return () => window.clearTimeout(id)
  }, [step])
  const go = (action: string) => act('host_advance', { p_expected_step: step, p_action: action })
  const bee = (action: string, arg: string | null = null) => act('host_bee', { p_expected_step: step, p_action: action, p_arg: arg })
  const q = state.question
  const hq = host.question
  const next = host.next
  const b = state.bee
  const hb = host.bee
  const nameOf = (id: string) => host.guests.find((g) => g.id === id)?.name ?? '?'

  const nextLabel = () => {
    if (!next) return 'Next'
    if (next.kind === 'question') return 'Next question'
    if (next.kind === 'bee') return 'Start the spelling bee'
    if (next.kind === 'round') return `Next round: ${next.title}`
    return 'Go to awards'
  }

  let primary = ''
  let hint = ''
  switch (state.phase) {
    case 'lobby':
      primary = state.teams.length ? 'Show teams' : 'Shuffle teams'
      hint = `${state.guests.filter((g) => g.claimed).length} of ${state.guests.length} have joined.`
      break
    case 'teams':
      primary = 'Start the quiz'
      hint = 'Teams are on the TV. Give people a minute to pick names.'
      break
    case 'round_intro':
      primary = next?.kind === 'question' ? (state.round?.type === 'final_wager' ? 'Close stakes, open question' : state.round?.type === 'team_names' ? 'Lock names, open the vote' : 'Open first question') : nextLabel()
      hint = state.round?.type === 'team_names' ? 'Teams are naming themselves on their phones. Open the vote when they are ready.' : `Round ${state.round?.number}: ${state.round?.title} (${state.round ? ROUND_LABEL[state.round.type] : ''}, ${state.round?.mode})`
      break
    case 'question_open':
      primary = 'Close question now'
      break
    case 'question_closed':
      primary = 'Reveal the answer'
      hint = q?.kind === 'who_in_room' || q?.kind === 'team_names' ? 'TV says the votes are in.' : 'TV is showing how the answers were spread.'
      break
    case 'reveal':
      primary = 'Show leaderboard'
      break
    case 'leaderboard':
      primary = nextLabel()
      break
    case 'bee':
      if (b?.stage === 'judged') primary = b.turn >= b.total ? 'Finish the bee' : 'Next speller'
      break
    case 'ko':
      if (state.ko) primary = koPrimary(state.ko)
      break
    case 'awards':
      hint = 'That is the end of the quiz.'
      break
  }

  const answerLine = () => {
    if (!hq) return null
    if (hq.kind === 'closest_wins') {
      return (
        <p className="host-answer">
          Answer: <b>{typeof hq.correct === 'number' ? fmtValue(hq.correct) : '?'}</b> {hq.unit ?? ''}
        </p>
      )
    }
    if (hq.kind === 'team_names') {
      const st = Array.isArray(hq.correct) ? (hq.correct as unknown as NameStanding[]) : []
      const teamName = (id: string) => state.teams.find((t) => t.id === id)?.name ?? '?'
      return st.length ? (
        <ol className="host-options">
          {st.map((x) => (
            <li key={x.team_id}>
              <b>{x.rank}.</b> {teamName(x.team_id)} <em>+{x.points.toLocaleString()} · {x.firsts} first</em>
            </li>
          ))}
        </ol>
      ) : (
        <p className="host-answer">Everyone ranks the other teams' names. Points go to teams by rank.</p>
      )
    }
    if (hq.kind === 'who_in_room') {
      return (
        <p className="host-answer">
          {Array.isArray(hq.correct) && hq.correct.length ? (
            <>
              Most votes: <b>{(hq.correct as string[]).map(nameOf).join(' & ')}</b>
            </>
          ) : (
            'No right answer: the room decides.'
          )}
        </p>
      )
    }
    return (
      <ol className="host-options">
        {hq.options.map((o, i) => (
          <li key={i} className={i === hq.correct ? 'right' : ''}>
            <b>{LETTERS[i]}</b> {o}
            {i === hq.correct && <em> ✓</em>}
          </li>
        ))}
      </ol>
    )
  }

  return (
    <div className="stack">
      <div className="phase-line">
        <span className="eyebrow">{state.phase.replace('_', ' ')}</span>
        {state.round && (
          <span className="muted small">
            R{state.round.number}
            {q ? ` · Q${q.number}/${state.round.question_count}` : ''}
            {b ? ` · turn ${b.turn}/${b.total}` : ''} · {state.round.type === 'spelling_knockout' ? 'knockout' : state.round.mode}
          </span>
        )}
      </div>

      {q && hq && (
        <div className="card">
          {q.audio_cue && state.phase === 'question_open' && <p className="warn">♪ Play the clip now</p>}
          <p className="q-prompt small">{hq.prompt}</p>
          {answerLine()}
          {hq.host_notes && (
            <p className="notes">
              {/* Web addresses in a note become a tappable button that opens in a new tab. */}
              {hq.host_notes.split(/(https?:\/\/\S+)/).map((part: string, i: number) =>
                /^https?:\/\//.test(part)
                  ? <a key={i} className="note-link" href={part} target="_blank" rel="noopener noreferrer">Open link</a>
                  : part)}
            </p>
          )}
          {hq.voided && <p className="warn">This question has been voided.</p>}
          {state.phase === 'question_open' && (
            <>
              <TimerBar q={q} now={now} active />
              <p className="muted small">
                {q.answered} of {q.expected} in.
                {hq.waiting.length > 0 && ` Waiting on: ${hq.waiting.join(', ')}`}
              </p>
            </>
          )}
        </div>
      )}

      {state.phase === 'bee' && b && hb && (
        <div className="card">
          <div className="row between">
            <span>
              <b className="bee-speller">{b.speller_name ?? 'Nobody'}</b>
              <br />
              <TeamChip team={state.teams.find((t) => t.id === b.team_id)} small />
            </span>
            {b.stage === 'speller' && (
              <button className="btn tiny" disabled={busy} onClick={() => bee('reroll')}>
                Re-roll
              </button>
            )}
          </div>

          {b.stage === 'speller' && (
            <>
              <select value="" disabled={busy} onChange={(e) => e.target.value && bee('pick', e.target.value)} aria-label="Pick the speller by hand">
                <option value="">Pick someone else…</option>
                {hb.candidates.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}
                    {c.spelled ? ' (already spelled)' : ''}
                  </option>
                ))}
              </select>
              <p className="muted small">Ask them: easy, medium or hard? Then tap their choice.</p>
              <div className="row">
                {(['easy', 'medium', 'hard'] as const).map((d) => (
                  <button key={d} className="btn grow diff" disabled={busy || hb.remaining[d] === 0} onClick={() => bee('difficulty', d)}>
                    <span>{d}</span>
                    <small>
                      {hb.points[d]} · {hb.remaining[d]} left
                    </small>
                  </button>
                ))}
              </div>
            </>
          )}

          {b.stage === 'spelling' && (
            <>
              <p className="eyebrow">{b.difficulty} word · only you can see this</p>
              <p className="bee-word">{hb.word}</p>
              {hb.pronunciation && <p className="muted">Say it: {hb.pronunciation}</p>}
              {hb.definition && (
                <p>
                  <b>Definition:</b> {hb.definition}
                </p>
              )}
              {hb.sentence && (
                <p>
                  <b>In a sentence:</b> {hb.sentence}
                </p>
              )}
              <div className="row">
                <button className="btn grow judge yes" disabled={busy} onClick={() => bee('correct')}>
                  ✓ Correct
                </button>
                <button className="btn grow judge no" disabled={busy} onClick={() => bee('incorrect')}>
                  ✗ Incorrect
                </button>
              </div>
              <Confirm label="Swap for a different word" sure="Tap again: this word is then used up" className="btn tiny" disabled={busy || (b.difficulty ? hb.remaining[b.difficulty] === 0 : true)} onGo={() => bee('new_word')} />
            </>
          )}

          {b.stage === 'judged' && (
            <p className={b.correct ? 'host-answer' : 'warn'}>
              {hb.word}: {b.correct ? `correct, +${b.team_points}` : 'incorrect, no points'}. The TV is showing the word now.
            </p>
          )}
        </div>
      )}

      {state.phase === 'ko' && <KoHostCard state={state} host={host} act={act} busy={busy} now={now} />}

      {state.phase === 'round_intro' && host.wagers && (
        <div className="card">
          <b>Stakes (only you can see these)</b>
          <ul className="pairs">
            {host.wagers.map((w) => (
              <li key={w.team_id}>
                <span>{w.name}</span>
                <b>{w.amount === null ? 'not yet' : w.amount.toLocaleString()}</b>
              </li>
            ))}
          </ul>
        </div>
      )}
      {state.phase === 'round_intro' && state.round && state.round.jokers.length > 0 && (
        <p className="muted">Jokers played: {state.teams.filter((t) => state.round!.jokers.includes(t.id)).map((t) => t.name).join(', ')}</p>
      )}

      {hint && <p className="muted">{hint}</p>}

      {primary && (
        <button className="btn primary huge" disabled={busy || settling} onClick={() => go(state.phase === 'question_open' ? 'close' : 'next')}>
          {primary}
        </button>
      )}

      {state.phase === 'reveal' && (
        <button className="btn" disabled={busy || settling} onClick={() => go('skip')}>
          {nextLabel()} (skip leaderboard)
        </button>
      )}

      {next && !['question_open', 'lobby', 'teams', 'bee', 'ko'].includes(state.phase) && (
        <div className="card quiet">
          <span className="eyebrow">Up next</span>
          {next.kind === 'question' && (
            <p>
              {next.audio_cue && '♪ '}
              {next.prompt}
            </p>
          )}
          {next.kind === 'bee' && <p>Spelling bee turns</p>}
          {next.kind === 'round' && (
            <p>
              Round: {next.title} ({next.mode})
            </p>
          )}
          {next.kind === 'awards' && <p>Awards</p>}
        </div>
      )}

      <div className="row wrap">
        {state.phase === 'question_open' && (
          <Confirm label="Skip this question" sure="Tap again: discard it unscored" disabled={busy} onGo={() => go('skip')} />
        )}
        {state.phase === 'round_intro' && (
          <Confirm label="Skip this round" sure="Tap again to skip the round" disabled={busy} onGo={() => go('skip')} />
        )}
        {(state.phase === 'bee' || state.phase === 'ko') && (
          <Confirm label="End the bee early" sure="Tap again to end the bee" disabled={busy} onGo={() => go('skip')} />
        )}
        {q && hq && !hq.voided && ['question_closed', 'reveal', 'leaderboard'].includes(state.phase) && (
          <Confirm
            label="Void this question"
            sure="Tap again: remove its points"
            disabled={busy}
            onGo={() => act('host_void_question', { p_question: q.id })}
          />
        )}
      </div>
    </div>
  )
}

function PeopleTab({ state, host, act, busy }: TabProps) {
  const [name, setName] = useState('')
  const teamOf = (id: string | null) => state.teams.find((t) => t.id === id)
  return (
    <div className="stack">
      <p className="muted">
        {host.guests.length - host.missing} joined, <b>{host.missing} still missing</b>.
      </p>
      <form
        className="row"
        onSubmit={async (e) => {
          e.preventDefault()
          const names = name.split(/[\n,]/).map((s) => s.trim()).filter(Boolean)
          if (names.length && (await act('host_add_guests', { p_names: names }))) setName('')
        }}
      >
        <input className="input" placeholder="Add guest (commas for several)" value={name} onChange={(e) => setName(e.target.value)} />
        <button className="btn primary" disabled={busy || !name.trim()}>
          Add
        </button>
      </form>
      <ul className="people">
        {host.guests.map((g) => (
          <li key={g.id} className={g.claimed ? 'in' : 'out'}>
            <span className="who">
              <b>{g.name}</b>
              <TeamChip team={teamOf(g.team_id)} small />
              <small>{g.claimed ? 'joined' : 'not joined'}</small>
            </span>
            {g.claimed ? (
              <Confirm label="Release" sure="Free this name?" className="btn tiny" disabled={busy} onGo={() => act('host_release_claim', { p_guest: g.id })} />
            ) : (
              <Confirm label="Remove" sure="Remove guest?" className="btn tiny" disabled={busy} onGo={() => act('host_remove_guest', { p_guest: g.id })} />
            )}
          </li>
        ))}
      </ul>
    </div>
  )
}

function TeamsTab({ state, host, act, busy }: TabProps) {
  const [count, setCount] = useState(() => Number(host.config.team_count ?? 4))
  const [presentOnly, setPresentOnly] = useState(false)
  const [a, setA] = useState('')
  const [b, setB] = useState('')
  const canShuffle = state.phase === 'lobby' || state.phase === 'teams'
  const nameOf = (id: string) => host.guests.find((g) => g.id === id)?.name ?? '?'
  const violated = host.keep_apart.filter((k) => k.violated)

  return (
    <div className="stack">
      {canShuffle ? (
        <div className="card">
          <div className="row between">
            <span>Teams</span>
            <span className="stepper">
              <button className="btn tiny" onClick={() => setCount((c) => Math.max(2, c - 1))}>−</button>
              <b>{count}</b>
              <button className="btn tiny" onClick={() => setCount((c) => Math.min(8, c + 1))}>+</button>
            </span>
          </div>
          <label className="check">
            <input type="checkbox" checked={presentOnly} onChange={(e) => setPresentOnly(e.target.checked)} />
            Only shuffle people who have joined
          </label>
          <Confirm
            label={state.teams.length ? 'Re-shuffle teams' : 'Shuffle teams'}
            sure={state.teams.length ? 'Tap again: this reshuffles everyone' : 'Tap again to shuffle'}
            className="btn primary"
            disabled={busy}
            onGo={() => act('host_shuffle', { p_team_count: count, p_present_only: presentOnly })}
          />
        </div>
      ) : (
        <p className="muted">The quiz has started, so shuffling is off. You can still move people.</p>
      )}

      {host.shuffle_note && host.shuffle_note.length > 0 && (
        <p className="warn">Could not keep everyone apart. Together: {host.shuffle_note.map((p) => p.join(' + ')).join('; ')}</p>
      )}
      {violated.length > 0 && (
        <p className="warn">Keep-apart broken: {violated.map((k) => `${nameOf(k.a)} + ${nameOf(k.b)}`).join('; ')}</p>
      )}

      {state.teams.map((t) => (
        <div key={t.id} className="card team" style={{ ['--c' as string]: t.colour }}>
          <div className="row between">
            <b className="team-name">{t.name}</b>
            <button
              className="btn tiny"
              onClick={() => {
                const n = window.prompt('Team name', t.name)
                if (n && n.trim()) void act('host_rename_team', { p_team: t.id, p_name: n })
              }}
            >
              Rename
            </button>
          </div>
          <ul className="members">
            {host.guests
              .filter((g) => g.team_id === t.id)
              .map((g) => (
                <li key={g.id} className={g.claimed ? '' : 'absent'}>
                  <span>{g.name}</span>
                  <select value={t.id} disabled={busy} onChange={(e) => act('host_move_guest', { p_guest: g.id, p_team: e.target.value || null })} aria-label={`Move ${g.name}`}>
                    {state.teams.map((x) => (
                      <option key={x.id} value={x.id}>
                        {x.id === t.id ? 'Move…' : `→ ${x.name}`}
                      </option>
                    ))}
                  </select>
                </li>
              ))}
          </ul>
        </div>
      ))}

      {state.teams.length > 0 && host.guests.some((g) => !g.team_id) && (
        <div className="card">
          <b>No team yet</b>
          <ul className="members">
            {host.guests
              .filter((g) => !g.team_id)
              .map((g) => (
                <li key={g.id} className={g.claimed ? '' : 'absent'}>
                  <span>{g.name}</span>
                  <select value="" disabled={busy} onChange={(e) => e.target.value && act('host_move_guest', { p_guest: g.id, p_team: e.target.value })} aria-label={`Assign ${g.name}`}>
                    <option value="">Assign…</option>
                    {state.teams.map((x) => (
                      <option key={x.id} value={x.id}>
                        {x.name}
                      </option>
                    ))}
                  </select>
                </li>
              ))}
          </ul>
        </div>
      )}

      <div className="card">
        <b>Keep apart</b>
        <ul className="pairs">
          {host.keep_apart.map((k) => (
            <li key={k.a + k.b} className={k.violated ? 'bad' : ''}>
              <span>
                {nameOf(k.a)} + {nameOf(k.b)}
              </span>
              <button className="btn tiny" disabled={busy} onClick={() => act('host_set_keep_apart', { p_a: k.a, p_b: k.b, p_on: false })}>
                ✕
              </button>
            </li>
          ))}
          {host.keep_apart.length === 0 && <li className="muted">No pairs yet.</li>}
        </ul>
        <div className="row">
          <select value={a} onChange={(e) => setA(e.target.value)} aria-label="First person">
            <option value="">Person…</option>
            {host.guests.map((g) => (
              <option key={g.id} value={g.id}>{g.name}</option>
            ))}
          </select>
          <select value={b} onChange={(e) => setB(e.target.value)} aria-label="Second person">
            <option value="">Person…</option>
            {host.guests.filter((g) => g.id !== a).map((g) => (
              <option key={g.id} value={g.id}>{g.name}</option>
            ))}
          </select>
          <button
            className="btn primary"
            disabled={busy || !a || !b || a === b}
            onClick={async () => {
              if (await act('host_set_keep_apart', { p_a: a, p_b: b, p_on: true })) {
                setA('')
                setB('')
              }
            }}
          >
            Add
          </button>
        </div>
      </div>
    </div>
  )
}

function ScoresTab({ state, host, act, busy }: TabProps) {
  const [target, setTarget] = useState('')
  const [points, setPoints] = useState('')
  const [reason, setReason] = useState('')
  const n = /^\s*[-+−]?\d+\s*$/.test(points) ? parseInt(points.replace('−', '-'), 10) : NaN
  return (
    <div className="stack">
      <p className="muted small">As last shown on the TV. Updates at each reveal, void or adjustment.</p>
      <Board entries={state.leaderboard.teams} rowHeight="3rem" animate={false} />
      <div className="card">
        <b>Add or subtract points</b>
        <select value={target} onChange={(e) => setTarget(e.target.value)} aria-label="Team or player">
          <option value="">Team or player…</option>
          <optgroup label="Teams">
            {state.teams.map((t) => (
              <option key={t.id} value={`t:${t.id}`}>{t.name}</option>
            ))}
          </optgroup>
          <optgroup label="Players">
            {host.guests.map((g) => (
              <option key={g.id} value={`g:${g.id}`}>{g.name}</option>
            ))}
          </optgroup>
        </select>
        <div className="row">
          <input className="input" inputMode="text" autoCapitalize="off" autoCorrect="off" placeholder="Points, e.g. 250 or -100" value={points} onChange={(e) => setPoints(e.target.value)} />
        </div>
        <input className="input" placeholder="Reason" maxLength={80} value={reason} onChange={(e) => setReason(e.target.value)} />
        <button
          className="btn primary"
          disabled={busy || !target || !Number.isFinite(n) || n === 0}
          onClick={async () => {
            const [kind, id] = target.split(':')
            const ok = await act('host_adjust_score', {
              p_team: kind === 't' ? id : null,
              p_guest: kind === 'g' ? id : null,
              p_points: n,
              p_reason: reason,
            })
            if (ok) {
              setPoints('')
              setReason('')
            }
          }}
        >
          Apply
        </button>
      </div>
      <p className="eyebrow">Players</p>
      <Board entries={state.leaderboard.players} rowHeight="2.6rem" animate={false} />
    </div>
  )
}

function SetupTab({ state, host, act, busy, code, say, forget }: TabProps & { code: string; say: (m: string) => void; forget: () => void }) {
  const [text, setText] = useState('')
  const canImport = state.phase === 'lobby' || state.phase === 'teams'
  const origin = window.location.origin

  const doImport = async (raw: string) => {
    let data: unknown
    try {
      data = JSON.parse(raw)
    } catch (e) {
      return say(`That is not valid JSON: ${e instanceof Error ? e.message : e}`)
    }
    const s = await act('host_import_questions', { p_data: data })
    if (s?.imported) {
      say(`Imported ${s.imported.rounds} rounds, ${s.imported.questions} questions, ${s.imported.words} spelling words.`)
      setText('')
    }
  }

  return (
    <div className="stack">
      <div className="card">
        <b>Questions</b>
        {host.rounds.length === 0 && <p className="warn">No questions loaded yet.</p>}
        <ol className="rounds">
          {host.rounds.map((r) => (
            <li key={r.id}>
              {r.title}{' '}
              <small>
                {ROUND_LABEL[r.type as RoundType] ?? r.type} · {r.type === 'spelling_bee' || r.type === 'spelling_knockout' ? `${r.words} words` : `${r.mode} · ${r.questions} q`}
              </small>
            </li>
          ))}
        </ol>
        {canImport ? (
          <>
            <label className="btn">
              Load questions.json
              <input
                type="file"
                accept=".json,application/json"
                hidden
                onChange={async (e) => {
                  const f = e.target.files?.[0]
                  e.target.value = ''
                  if (f) await doImport(await f.text())
                }}
              />
            </label>
            <textarea className="input" rows={4} placeholder="…or paste the JSON here" value={text} onChange={(e) => setText(e.target.value)} />
            <button className="btn primary" disabled={busy || !text.trim()} onClick={() => doImport(text)}>
              Import pasted JSON
            </button>
            <p className="muted small">Importing replaces the whole question set.</p>
          </>
        ) : (
          <p className="muted small">Reset the game to import a new question set.</p>
        )}
      </div>

      <div className="card">
        <b>Screens</b>
        <p className="small mono">TV: {origin}/tv?g={code}</p>
        <p className="small mono">Players: {origin}/play?g={code}</p>
        <p className="muted small">On the laptop: F for full screen, → or Space for next, C to close a question, H to enter the host secret.</p>
      </div>

      <div className="card">
        <b>Danger zone</b>
        <Confirm
          label="Reset game to lobby"
          sure="Tap again: wipes all scores and answers"
          className="btn danger"
          disabled={busy}
          onGo={() => act('host_reset_game')}
        />
        <p className="muted small">Keeps guests, joined phones, teams and questions.</p>
        <button className="btn" onClick={forget}>
          Lock this remote
        </button>
      </div>
    </div>
  )
}
