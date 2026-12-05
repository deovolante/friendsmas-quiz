// The knockout spelling bee: one file for its TV, phone and host-remote
// screens. Heats are typed by everyone at once on their phones; the final two
// spell aloud and the host judges.

import { useEffect, useRef, useState } from 'react'
import { sfx } from '../lib/sound'
import type { Act, GameState, HostInfo, Ko, KoEntry, Me } from '../lib/types'
import { useTicker } from '../lib/useGame'
import { Confirm, wordSize } from '../components/common'
import { Confetti } from '../components/show'

const TIERS = ['Easy', 'Medium', 'Hard', 'Very hard', 'Impossible']
const tierName = (t: number | null | undefined) => TIERS[(t ?? 1) - 1] ?? ''
const guestName = (state: GameState, id: string | null | undefined) => state.guests.find((g) => g.id === id)?.name ?? '?'
const aliveCount = (ko: Ko) => ko.players.filter((p) => p.lives > 0).length

function useCountdown(ko: Ko | null | undefined, now: () => number) {
  const active = ko?.stage === 'typing' && !!ko.ends_ms
  const t = useTicker(now, active, 100)
  if (!ko || !active || !ko.ends_ms || !ko.started_ms) return { seconds: 0, fraction: 0, leftMs: 0, active: false }
  const left = Math.max(0, ko.ends_ms - t)
  return { seconds: Math.ceil(left / 1000), fraction: Math.min(1, left / Math.max(1, ko.ends_ms - ko.started_ms)), leftMs: left, active: true }
}

function Lives({ lives, max }: { lives: number; max: number }) {
  return (
    <span className="ko-lives" aria-label={`${lives} of ${max} lives`}>
      {Array.from({ length: max }, (_, i) => (
        <i key={i} className={i < lives ? 'on' : ''} />
      ))}
    </span>
  )
}

function heading(ko: Ko): string {
  if (ko.mode === 'typeoff') return 'Spelling bee · type-off'
  if (ko.mode === 'final') return `Spelling bee · the final · word ${ko.fn} of ${ko.fmax}`
  return `Spelling bee · word ${ko.n} · ${tierName(ko.tier)}`
}

// ---------------------------------------------------------------------------
// TV
// ---------------------------------------------------------------------------

/** Sounds for the TV, played off changes in the bee's state. */
function useKoSounds(ko: Ko | null, seconds: number) {
  const lastSecs = useRef(-1)
  useEffect(() => {
    if (seconds > 0 && seconds !== lastSecs.current && lastSecs.current !== -1) sfx.tick(seconds <= 5)
    lastSecs.current = seconds
  }, [seconds])

  const locked = ko?.players.filter((p) => p.locked).length ?? 0
  const lastLocked = useRef(0)
  useEffect(() => {
    if (ko?.stage === 'typing' && locked > lastLocked.current) sfx.lock()
    lastLocked.current = locked
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [locked])

  const key = ko ? `${ko.stage}:${ko.mode}:${ko.n}:${ko.fn}:${ko.attempt}:${ko.friend?.friend ?? ''}:${ko.origin ?? ''}` : ''
  const lastKey = useRef<string | null>(null)
  useEffect(() => {
    const first = lastKey.current === null
    const changed = lastKey.current !== key
    lastKey.current = key
    if (!ko || first || !changed) return // no sound for the state we loaded into
    switch (ko.stage) {
      case 'ready':
        sfx.pop()
        break
      case 'result':
        if (ko.mode === 'typeoff') sfx.sting()
        else if (ko.result?.lost?.length) sfx.bell()
        else sfx.sting()
        break
      case 'final':
        if (ko.friend || ko.origin) sfx.pop()
        else if (ko.attempt === 2) sfx.bell()
        else sfx.fanfare()
        break
      case 'final_result':
        ko.result?.outcome === 'correct' ? sfx.sting() : sfx.bell()
        break
      case 'champion':
        sfx.fanfare(true)
        break
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key])
}

function Roster({ ko, typing }: { ko: Ko; typing?: boolean }) {
  const pool = ko.mode === 'typeoff' ? ko.players.filter((p) => ko.finalists.includes(p.id)) : ko.players
  return (
    <ul className="ko-roster">
      {pool.map((p) => {
        const out = p.lives === 0
        return (
          <li key={p.id} className={`${out ? 'out' : ''}${typing && p.locked ? ' locked' : ''}`}>
            <span>{p.name}</span>
            {ko.mode !== 'typeoff' && (out ? <small>out</small> : <Lives lives={p.lives} max={ko.lives_max} />)}
            {typing && p.locked && <b>✓</b>}
          </li>
        )
      })}
    </ul>
  )
}

export function KoTv({ state, now }: { state: GameState; now: () => number }) {
  const ko = state.ko ?? null
  const { seconds, fraction, active } = useCountdown(ko, now)
  useKoSounds(ko, active ? seconds : -1)
  if (!ko) return null
  const name = (id: string | null | undefined) => guestName(state, id)
  const r = ko.result
  const anyOut = ko.players.some((p) => p.lives === 0 && !p.redeemed)

  if (ko.stage === 'champion') {
    return (
      <section className="tv-center ko-tv">
        <Confetti mode="rain" count={90} />
        <p className="tv-eyebrow">Spelling bee champion</p>
        <h1 className="display tv-title gold pop">{name(ko.champion_id)}</h1>
        {r?.word && ko.how !== 'last_standing' && (
          <p className="tv-sub">
            {ko.how === 'typeoff' ? 'Closest on' : 'Won it on'} <b className="gold ko-caps">{r.word}</b>
          </p>
        )}
        {ko.how === 'last_standing' && <p className="tv-sub">Last speller standing.</p>}
        {ko.runner_up_id && <p className="tv-sub dim">Runner-up: {name(ko.runner_up_id)}</p>}
      </section>
    )
  }

  if (ko.stage === 'final' || ko.stage === 'final_result') {
    return (
      <section className="tv-center ko-tv">
        <p className="tv-eyebrow">{heading(ko)}</p>
        {ko.stage === 'final_result' && r ? (
          <>
            <h1 key={r.word} className={`display tv-word ${r.outcome === 'correct' ? 'right' : 'wrong'}`} style={{ fontSize: wordSize(r.word) }}>
              {r.word}
            </h1>
            <p className="tv-sub">{r.outcome === 'correct' ? `✓ ${name(r.by)} spelled it. Over to ${name(ko.finalists.find((f) => f !== r.by))}.` : '✗ Neither of them got it. Both stay in.'}</p>
          </>
        ) : (
          <>
            <p className="tv-sub">{ko.attempt === 2 ? `${name(ko.finalists.find((f) => f !== ko.speller_id))} missed it. Spell it right and you win.` : 'Sudden death. Say it, spell it, say it.'}</p>
            <div className="ko-duel">
              {ko.finalists.map((id) => (
                <div key={id} className={`ko-finalist${id === ko.speller_id ? ' up' : ''}`}>
                  <h2 className="display">{name(id)}</h2>
                  <small>{id === ko.speller_id ? (ko.attempt === 2 ? 'to steal the win' : 'spelling now') : 'waiting'}</small>
                </div>
              ))}
            </div>
            {ko.friend && (
              <p key="friend" className="ko-banner pop">
                📞 {name(ko.friend.by)} is phoning <b>{name(ko.friend.friend)}</b> for one letter. {name(ko.friend.friend)} is allowed to lie.
              </p>
            )}
            {ko.origin && (
              <p key={ko.origin} className="ko-banner pop">
                Language of origin: {ko.origin}
              </p>
            )}
          </>
        )}
      </section>
    )
  }

  if (ko.stage === 'result' && r) {
    const entries = r.entries ?? []
    if (ko.mode === 'typeoff') {
      return (
        <section className="ko-tv ko-result">
          <p className="tv-eyebrow">{heading(ko)}</p>
          <h1 className="display tv-word right" style={{ fontSize: wordSize(r.word, 16) }}>
            {r.word}
          </h1>
          <ul className="ko-attempts wide">
            {entries.map((e, i) => (
              <li key={e.guest_id} className={`pop${e.guest_id === r.champion ? ' best' : ''}`} style={{ animationDelay: `${0.4 + i * 0.5}s` }}>
                <b className="ko-caps">{e.entry ?? 'no answer'}</b>
                <span>{name(e.guest_id)}</span>
                <small>{e.dist == null ? '' : e.dist === 0 ? 'spot on' : `${e.dist} ${e.dist === 1 ? 'letter' : 'letters'} off`}</small>
              </li>
            ))}
          </ul>
          {!r.champion && <p className="tv-sub">Nobody typed anything. Go again.</p>}
        </section>
      )
    }
    const wrong = entries.filter((e) => !e.correct)
    const right = entries.length - wrong.length
    return (
      <section className="ko-tv ko-result">
        <p className="tv-eyebrow">{heading(ko)}</p>
        <h1 className="display tv-word right" style={{ fontSize: wordSize(r.word, 16) }}>
          {r.word}
        </h1>
        <p className="tv-sub">
          {wrong.length === 0 ? 'Everybody got it.' : `${right} got it right`}
          {right > 0 && r.points ? ` · +${r.points} each` : ''}
        </p>
        {/* Everyone's spelling is shown: the misses first, then the ones who got it. */}
        {entries.length > 0 && (
          <ul className={`ko-attempts${entries.length > 6 ? ' many' : ''}`}>
            {[...wrong, ...entries.filter((e) => e.correct)].map((e: KoEntry, i) => (
              <li key={e.guest_id} className={`pop${e.correct ? ' best' : ''}`} style={{ animationDelay: `${0.3 + i * 0.18}s` }}>
                <b className="ko-caps">{e.entry ?? 'no answer'}</b>
                <span>{name(e.guest_id)}</span>
                {e.correct
                  ? <small>✓</small>
                  : <small className={r.out?.includes(e.guest_id) ? 'gone' : ''}>{r.out?.includes(e.guest_id) ? 'OUT' : '−1 life'}</small>}
              </li>
            ))}
          </ul>
        )}
        {r.back && <p className="ko-banner pop">🎉 {name(r.back)} was fastest from the sidelines and steals a life back.</p>}
        {r.reinstated && <p className="ko-banner pop">That word beat everyone left, so they all stay in.</p>}
      </section>
    )
  }

  // ready or typing
  const typing = ko.stage === 'typing'
  return (
    <section className="ko-tv ko-live">
      <p className="tv-eyebrow">{heading(ko)}</p>
      <div className="ko-stage">
        {typing ? (
          <>
            <div className={`tv-clock${seconds <= 5 ? ' urgent' : ''}`} style={{ ['--f' as string]: fraction }}>
              <span>{seconds}</span>
            </div>
            <div>
              <h1 className="display tv-title">Spell it!</h1>
              <p className="tv-sub">{ko.mode === 'typeoff' ? 'Closest spelling wins. Faster breaks a tie.' : 'Type it on your phone and lock it in.'}</p>
            </div>
          </>
        ) : (
          <div>
            <h1 className="display tv-title">Listen…</h1>
            <p className="tv-sub">{ko.mode === 'typeoff' ? 'One word to settle it. Closest spelling wins.' : `${aliveCount(ko)} still in. Phones ready.`}</p>
          </div>
        )}
      </div>
      <Roster ko={ko} typing={typing} />
      {ko.mode === 'heat' && ko.steal_open && anyOut && <p className="tv-sub dim">Knocked out? Type it anyway. If someone slips, the fastest right spelling steals a life back.</p>}
    </section>
  )
}

// ---------------------------------------------------------------------------
// Phone
// ---------------------------------------------------------------------------

const ROWS = ['qwertyuiop', 'asdfghjkl', 'zxcvbnm']

/** Our own keyboard, so the phone's autocorrect and suggestions cannot help. */
function Keys({ value, onChange, disabled }: { value: string; onChange: (v: string) => void; disabled: boolean }) {
  return (
    <div className="ko-keys" aria-label="Keyboard">
      {ROWS.map((row, i) => (
        <div key={row} className="ko-keyrow">
          {row.split('').map((ch) => (
            <button key={ch} type="button" disabled={disabled} onClick={() => value.length < 40 && onChange(value + ch)}>
              {ch}
            </button>
          ))}
          {i === 2 && (
            <button type="button" className="wide" disabled={disabled || value === ''} onClick={() => onChange(value.slice(0, -1))} aria-label="Delete">
              ⌫
            </button>
          )}
        </div>
      ))}
    </div>
  )
}

/** A word on the phone, sized so it never wraps mid-word. */
function PhoneWord({ word }: { word: string }) {
  return (
    <h1 className="display spelled ko-phoneword" style={{ fontSize: `min(3.2rem, ${(84 / (Math.max(4, word.length) * 0.8)).toFixed(1)}vw)` }}>
      {word}
    </h1>
  )
}

interface PhoneProps {
  state: GameState
  me: Me
  now: () => number
  busy: boolean
  token: string
  act: (fn: string, args: Record<string, unknown>) => Promise<boolean>
}

export function KoPhone({ state, me, now, busy, token, act }: PhoneProps) {
  const ko = state.ko ?? null
  const mine = me.ko ?? null
  const [draft, setDraft] = useState('')
  const wordKey = ko ? `${ko.mode}:${ko.n}` : ''
  useEffect(() => setDraft(''), [wordKey])
  const { seconds, fraction, leftMs, active } = useCountdown(ko, now)

  // Someone still typing when the clock runs out gets what they have typed
  // sent for them, just before the server closes the word.
  const typingNow = active && !!mine?.can_type && mine.entry === null
  const autoSent = useRef('')
  useEffect(() => {
    if (!typingNow || leftMs > 350 || draft === '' || busy || autoSent.current === wordKey) return
    autoSent.current = wordKey
    void act('ko_submit', { p_token: token, p_text: draft })
  }, [typingNow, leftMs, draft, busy, wordKey, act, token])

  if (!ko || !mine) return null
  const name = (id: string | null | undefined) => guestName(state, id)
  const r = ko.result
  const out = mine.player && mine.lives === 0
  const status = mine.player && ko.mode === 'heat' && (
    <p className="ko-status">
      {out ? 'You are out' : 'Your lives'} {!out && <Lives lives={mine.lives} max={ko.lives_max} />}
    </p>
  )

  if (mine.friend_word) {
    return (
      <div className="stack center grow">
        <p className="eyebrow">📞 {mine.friend_word.for_name} is phoning you</p>
        <PhoneWord word={mine.friend_word.word} />
        <p className="muted">They get to ask you for one letter. Tell the truth or lie, your call. Keep this screen to yourself.</p>
      </div>
    )
  }

  if (ko.stage === 'champion') {
    const won = ko.champion_id === me.guest_id
    return (
      <div className="stack center grow">
        <p className="eyebrow">Spelling bee champion</p>
        <h1 className="display huge">{won ? 'You!' : name(ko.champion_id)}</h1>
        {ko.runner_up_id && <p className="muted">Runner-up: {name(ko.runner_up_id)}</p>}
      </div>
    )
  }

  if (ko.stage === 'final' || ko.stage === 'final_result') {
    const inFinal = ko.finalists.includes(me.guest_id)
    const up = ko.speller_id === me.guest_id
    return (
      <div className="stack center grow">
        <p className="eyebrow">The final · word {ko.fn} of {ko.fmax}</p>
        {ko.stage === 'final_result' && r ? (
          <>
            <PhoneWord word={r.word} />
            <div className={`result ${r.outcome === 'correct' ? 'good' : 'bad'}`}>
              <b>{r.outcome === 'correct' ? `${name(r.by)} spelled it` : 'Neither got it'}</b>
              <span>{r.outcome === 'correct' ? 'The other finalist is up next.' : 'Both stay in.'}</span>
            </div>
          </>
        ) : up ? (
          <>
            <h1 className="display huge">You're up!</h1>
            <p className="muted">
              Phone down. Say it, spell it out loud, say it again.
              {ko.attempt === 2 ? ' Get it right and you win.' : ''}
            </p>
            <p className="muted small">{ko.players.find((p) => p.id === me.guest_id)?.friend_used ? 'You have used your phone a friend.' : 'You can ask John to phone a friend, once.'}</p>
          </>
        ) : (
          <>
            <h1 className="display">{name(ko.speller_id)}</h1>
            <p className="muted">{inFinal ? 'is spelling. If they miss, the same word comes to you.' : 'is spelling. No helping!'}</p>
          </>
        )}
      </div>
    )
  }

  if (ko.stage === 'result' && r) {
    const entry = r.entries?.find((e) => e.guest_id === me.guest_id)
    const lost = r.lost?.includes(me.guest_id)
    const back = r.back === me.guest_id
    return (
      <div className="stack center grow">
        <p className="eyebrow">{ko.mode === 'typeoff' ? 'Type-off' : `Word ${ko.n} · ${tierName(ko.tier)}`}</p>
        <PhoneWord word={r.word} />
        {ko.mode === 'typeoff' ? (
          <div className={`result ${r.champion === me.guest_id ? 'good' : 'bad'}`}>
            <b>{r.champion ? (r.champion === me.guest_id ? 'You were closest!' : `${name(r.champion)} was closest`) : 'Nobody answered'}</b>
            {entry?.entry && <span>You typed “{entry.entry}”.</span>}
          </div>
        ) : back ? (
          <div className="result good">
            <b>You stole a life back!</b>
            <span>Fastest right spelling from the sidelines. You're in again.</span>
          </div>
        ) : entry ? (
          <div className={`result ${entry.correct ? 'good' : 'bad'}`}>
            <b>{entry.correct ? `Correct${r.points ? ` · +${r.points}` : ''}` : r.out?.includes(me.guest_id) ? "That's you out" : r.reinstated && lost ? 'Wrong, but so was everyone' : 'Wrong: one life gone'}</b>
            <span>{entry.entry ? `You typed “${entry.entry}”.` : 'You did not lock anything in.'}</span>
          </div>
        ) : (
          mine.entry && <p className="muted">You typed “{mine.entry}”.</p>
        )}
        {status}
      </div>
    )
  }

  if (ko.stage === 'typing') {
    if (mine.entry !== null) {
      return (
        <div className="stack center grow">
          <p className="eyebrow">Locked in</p>
          <PhoneWord word={mine.entry} />
          <p className="muted">No changing it now. Watch the TV.</p>
        </div>
      )
    }
    if (mine.can_type) {
      const send = () => act('ko_submit', { p_token: token, p_text: draft })
      return (
        <div className="stack grow ko-type">
          <p className="eyebrow">
            {ko.mode === 'typeoff' ? 'Type-off · closest wins' : out ? 'Steal chance · fastest right spelling' : `Word ${ko.n} · ${tierName(ko.tier)}`}
          </p>
          <div className={`timer${active && seconds <= 5 ? ' urgent' : ''}`} role="timer">
            <div className="timer-track">
              <div className="timer-fill" style={{ transform: `scaleX(${fraction})` }} />
            </div>
            <span className="timer-num">{seconds}</span>
          </div>
          <div className={`ko-entry${draft ? '' : ' empty'}`}>{draft || 'spell it'}</div>
          <Keys value={draft} onChange={setDraft} disabled={busy} />
          <button className="btn primary big" disabled={busy || draft.length === 0} onClick={send}>
            Lock it in
          </button>
        </div>
      )
    }
  }

  return (
    <div className="stack center grow">
      <p className="eyebrow">{ko.mode === 'typeoff' ? 'Type-off' : `Word ${ko.n} · ${tierName(ko.tier)}`}</p>
      <h1 className="display">{ko.stage === 'typing' ? 'Watch the TV' : 'Listen to John'}</h1>
      <p className="muted">
        {!mine.player
          ? 'You joined after the bee started, so sit this one out.'
          : ko.stage === 'typing'
            ? 'You are not spelling this one.'
            : out && ko.steal_open && !mine.redeemed
              ? 'You are out, but type the next word anyway. If someone slips, the fastest right spelling steals a life back.'
              : out
                ? 'You are out. Heckle responsibly.'
                : 'He is about to read the word. Typing opens straight after.'}
      </p>
      {status}
    </div>
  )
}

// ---------------------------------------------------------------------------
// Host remote
// ---------------------------------------------------------------------------

/** Label for the remote's big button, or '' when the host must judge instead. */
export function koPrimary(ko: Ko): string {
  switch (ko.stage) {
    case 'ready':
      return ko.mode === 'typeoff' ? 'Open the type-off' : 'Open typing'
    case 'typing':
      return 'Close typing now'
    case 'result': {
      if (ko.mode === 'typeoff') return ko.result?.champion ? 'Crown the champion' : 'Try another word'
      const alive = aliveCount(ko)
      if (alive <= 1) return 'Crown the champion'
      if (alive === 2) return 'Start the final'
      return ko.n >= ko.max_words ? 'Settle it with a type-off' : 'Next word'
    }
    case 'final':
      return ''
    case 'final_result':
      return (ko.fn ?? 0) >= ko.fmax ? 'Settle it with a type-off' : 'Next word'
    case 'champion':
      return 'Show leaderboard'
  }
}

export function KoHostCard({ state, host, act, busy, now }: { state: GameState; host: HostInfo; act: Act; busy: boolean; now: () => number }) {
  const ko = state.ko ?? null
  const hk = host.ko ?? null
  const [showLives, setShowLives] = useState(false)
  const { seconds, active } = useCountdown(ko, now)
  if (!ko || !hk) return null
  const send = (action: string, arg: string | null = null) => act('host_ko', { p_expected_step: state.step, p_action: action, p_arg: arg })
  const name = (id: string | null | undefined) => guestName(state, id)
  const r = ko.result
  const speller = ko.players.find((p) => p.id === ko.speller_id)
  const showWord = ko.stage === 'ready' || ko.stage === 'typing' || ko.stage === 'final'
  const canFixLives = ko.mode === 'heat' && (ko.stage === 'ready' || ko.stage === 'result')

  return (
    <div className="card">
      <div className="row between">
        <b className="bee-speller">
          {ko.mode === 'typeoff' ? 'Type-off' : ko.mode === 'final' ? `Final · word ${ko.fn}/${ko.fmax}` : `Word ${ko.n} · ${tierName(ko.tier)}`}
        </b>
        <span className="muted small">
          {aliveCount(ko)} in · {hk.words_left} words left
        </span>
      </div>

      {showWord && (
        <>
          <p className="eyebrow">Only you can see this</p>
          <p className="bee-word">{hk.word}</p>
          {hk.accept.length > 0 && <p className="muted small">Also right: {hk.accept.join(', ')}</p>}
          {hk.pronunciation && <p className="muted">Say it: {hk.pronunciation}</p>}
          {hk.definition && (
            <p>
              <b>Meaning:</b> {hk.definition}
            </p>
          )}
          {hk.sentence && (
            <p>
              <b>In a sentence:</b> {hk.sentence}
            </p>
          )}
        </>
      )}

      {ko.stage === 'ready' && <p className="muted small">Read the word and the sentence out loud, then open typing. Keep repeating it while they type.</p>}

      {ko.stage === 'typing' && (
        <p className="host-answer">
          {active ? `${seconds}s left. ` : ''}
          {hk.waiting.length ? `Waiting on: ${hk.waiting.join(', ')}` : 'Everyone is in.'}
        </p>
      )}

      {ko.stage === 'result' && r && (
        <p className="host-answer">
          {r.word}:{' '}
          {ko.mode === 'typeoff'
            ? r.champion
              ? `${name(r.champion)} was closest.`
              : 'nobody answered.'
            : `${r.lost?.length ? `${r.lost.map(name).join(', ')} lost a life` : 'nobody lost a life'}${r.out?.length ? `; out: ${r.out.map(name).join(', ')}` : ''}${r.back ? `; ${name(r.back)} stole a life back` : ''}${r.reinstated ? '; everyone left missed it, so they all stay in' : ''}.`}
        </p>
      )}

      {ko.stage === 'final' && (
        <>
          <p>
            <b className="bee-speller">{name(ko.speller_id)}</b> is spelling aloud.
            {ko.attempt === 2 && <span className="warn"> Same word, to win.</span>}
          </p>
          <div className="row">
            <button className="btn grow judge yes" disabled={busy} onClick={() => send('correct')}>
              ✓ Correct
            </button>
            <button className="btn grow judge no" disabled={busy} onClick={() => send('wrong')}>
              ✗ Wrong
            </button>
          </div>
          <div className="row wrap">
            {speller && !speller.friend_used && (
              <select value="" disabled={busy} onChange={(e) => e.target.value && send('friend', e.target.value)} aria-label="Phone a friend">
                <option value="">📞 Phone a friend…</option>
                {host.guests
                  .filter((g) => g.present && !ko.finalists.includes(g.id))
                  .map((g) => (
                    <option key={g.id} value={g.id}>
                      {g.name}
                    </option>
                  ))}
              </select>
            )}
            <button className="btn tiny" disabled={busy} onClick={() => send('origin')}>
              Language of origin
            </button>
          </div>
          {ko.friend && <p className="muted small">{name(ko.friend.friend)}'s phone is showing the word. They give one letter, and may lie.</p>}
          {ko.origin && <p className="muted small">On the TV: {ko.origin}</p>}
        </>
      )}

      {ko.stage === 'final_result' && r && (
        <p className={r.outcome === 'correct' ? 'host-answer' : 'warn'}>
          {r.word}: {r.outcome === 'correct' ? `${name(r.by)} got it.` : 'both missed. Nobody goes out.'}
        </p>
      )}

      {ko.stage === 'champion' && (
        <p className="host-answer">
          Champion: {name(ko.champion_id)}
          {ko.runner_up_id ? `. Runner-up: ${name(ko.runner_up_id)}` : ''}.
        </p>
      )}

      <div className="row wrap">
        {(ko.stage === 'ready' || (ko.stage === 'final' && ko.attempt === 1)) && (
          <button className="btn tiny" disabled={busy || hk.words_left === 0} onClick={() => send('swap')}>
            Swap this word
          </button>
        )}
        {(ko.stage === 'final' || ko.stage === 'final_result') && (
          <Confirm label="Settle it with a type-off" sure="Tap again: both type one word" className="btn tiny" disabled={busy} onGo={() => send('typeoff')} />
        )}
        {canFixLives && (
          <button className="btn tiny" onClick={() => setShowLives((v) => !v)}>
            {showLives ? 'Hide lives' : 'Fix lives'}
          </button>
        )}
      </div>

      {canFixLives && showLives && (
        <ul className="pairs">
          {ko.players.map((p) => (
            <li key={p.id}>
              <span>{p.name}</span>
              <span className="row">
                <button className="btn tiny" disabled={busy || p.lives === 0} onClick={() => send('life_down', p.id)} aria-label={`Take a life from ${p.name}`}>
                  −
                </button>
                <Lives lives={p.lives} max={ko.lives_max} />
                <button className="btn tiny" disabled={busy || p.lives >= ko.lives_max} onClick={() => send('life_up', p.id)} aria-label={`Give ${p.name} a life`}>
                  +
                </button>
              </span>
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}
