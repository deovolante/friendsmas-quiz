import { useEffect, useState } from 'react'
import type { LbEntry, Question, Team } from '../lib/types'
import { useTicker } from '../lib/useGame'
import { sfx } from '../lib/sound'
import { CountUp } from './show'

export const LETTERS = ['A', 'B', 'C', 'D', 'E', 'F']

/** A guessed or correct value (not a score). Four digits stay plain so a year reads 1992, not 1,992. */
export function fmtValue(n: number): string {
  return n.toLocaleString(undefined, { useGrouping: Math.abs(n) >= 10000 })
}

/** Font size that keeps a spelling word on one line of the TV. */
export function wordSize(word: string, cap = 20): string {
  return `min(${cap}vh, ${(84 / (Math.max(4, word.length) * 0.78)).toFixed(1)}vw)`
}

/** Stops the screen dimming or locking while this screen is showing. */
export function useWakeLock(active = true) {
  useEffect(() => {
    if (!active || !('wakeLock' in navigator)) return
    let lock: WakeLockSentinel | null = null
    let stopped = false
    const request = async () => {
      if (stopped || document.visibilityState !== 'visible') return
      try {
        lock = await navigator.wakeLock.request('screen')
        if (stopped) void lock.release()
      } catch {
        /* low battery or not allowed: the screen just behaves as normal */
      }
    }
    // The browser drops the lock whenever the page is hidden.
    document.addEventListener('visibilitychange', request)
    void request()
    return () => {
      stopped = true
      document.removeEventListener('visibilitychange', request)
      void lock?.release().catch(() => {})
    }
  }, [active])
}

/** True for three seconds after arm(), for buttons that need a second tap. */
export function useArmed(): [boolean, () => void, () => void] {
  const [armed, setArmed] = useState(false)
  useEffect(() => {
    if (!armed) return
    const id = window.setTimeout(() => setArmed(false), 3000)
    return () => window.clearTimeout(id)
  }, [armed])
  return [armed, () => setArmed(true), () => setArmed(false)]
}

/** A button that needs a second tap within three seconds. */
export function Confirm({ label, sure, onGo, className = 'btn', disabled }: { label: string; sure: string; onGo: () => void; className?: string; disabled?: boolean }) {
  const [armed, arm, disarm] = useArmed()
  return (
    <button
      className={`${className}${armed ? ' armed' : ''}`}
      disabled={disabled}
      onClick={() => {
        if (armed) {
          disarm()
          onGo()
        } else arm()
      }}
    >
      {armed ? sure : label}
    </button>
  )
}

/** Seconds left and the fraction of the timer remaining, on the server clock. */
export function useRemaining(q: Question | null, now: () => number, active: boolean) {
  const t = useTicker(now, active && !!q, 100)
  if (!q) return { seconds: 0, fraction: 0 }
  const left = Math.max(0, q.ends_ms - t)
  const total = Math.max(1, q.ends_ms - q.started_ms)
  return { seconds: Math.ceil(left / 1000), fraction: Math.min(1, left / total) }
}

export function TimerBar({ q, now, active }: { q: Question; now: () => number; active: boolean }) {
  const { seconds, fraction } = useRemaining(q, now, active)
  const urgent = active && seconds <= 5
  return (
    <div className={`timer${urgent ? ' urgent' : ''}`} role="timer" aria-label={`${seconds} seconds left`}>
      <div className="timer-track">
        <div className="timer-fill" style={{ transform: `scaleX(${active ? fraction : 0})` }} />
      </div>
      <span className="timer-num">{active ? seconds : 0}</span>
    </div>
  )
}

export function TeamChip({ team, small }: { team: Team | undefined | null; small?: boolean }) {
  if (!team) return null
  return (
    <span className={`chip${small ? ' small' : ''}`} style={{ ['--c' as string]: team.colour }}>
      <i />
      {team.name}
    </span>
  )
}

/**
 * Leaderboard whose rows slide from their previous rank to the new one.
 * Rows are absolutely positioned so a change of place is a transform.
 * With `show` (the TV) the rows arrive from last place up before they move,
 * the scores count up, and the leader gets a crown.
 */
export function Board({
  entries,
  highlightId,
  limit,
  animate = true,
  rowHeight,
  show = false,
  sound = false,
}: {
  entries: LbEntry[]
  highlightId?: string | null
  limit?: number
  animate?: boolean
  rowHeight: string
  show?: boolean
  sound?: boolean
}) {
  const shown = limit ? entries.slice(0, limit) : entries
  const [settled, setSettled] = useState(!animate)
  const key = shown.map((e) => `${e.id}:${e.score}`).join('|')
  const enterMs = show ? shown.length * 140 + 700 : 700
  const moved = shown.some((e) => e.prev_rank !== null && e.prev_rank !== e.rank)
  const scored = shown.some((e) => e.prev_score !== null && e.prev_score !== e.score)

  useEffect(() => {
    if (!animate) return
    setSettled(false)
    const timers = [
      window.setTimeout(() => {
        setSettled(true)
        if (!sound) return
        if (moved) sfx.whoosh()
        if (scored) sfx.countUp(1)
      }, enterMs),
    ]
    if (sound) timers.push(window.setTimeout(() => (moved ? sfx.fanfare() : sfx.pop()), enterMs + 1100))
    return () => timers.forEach((id) => window.clearTimeout(id))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key, animate])

  const final = new Map(shown.map((e, i) => [e.id, i]))
  const before = new Map(
    [...shown]
      .sort((a, b) => (a.prev_rank ?? a.rank + 100) - (b.prev_rank ?? b.rank + 100))
      .map((e, i) => [e.id, i]),
  )

  return (
    <ol className="board" style={{ height: `calc(${rowHeight} * ${shown.length})`, ['--row' as string]: rowHeight }}>
      {shown.map((e) => {
        const slot = (settled ? final : before).get(e.id) ?? 0
        const gained = e.score - (e.prev_score ?? 0)
        const lead = show && settled && e.rank === 1 && e.score > 0
        return (
          <li
            key={e.id}
            className={`board-row${e.id === highlightId ? ' me' : ''}${show ? ' enter' : ''}${lead ? ' lead' : ''}`}
            style={{
              transform: `translateY(calc(var(--row) * ${slot}))`,
              ['--c' as string]: e.colour ?? 'transparent',
              ['--d' as string]: `${(shown.length - 1 - (before.get(e.id) ?? 0)) * 0.14}s`,
            }}
          >
            <span className="board-rank">{settled ? e.rank : (e.prev_rank ?? e.rank)}</span>
            <span className="board-name">
              {e.colour && <i />}
              {lead && <span className="crown">👑</span>}
              {e.name}
            </span>
            {settled && gained !== 0 && e.prev_score !== null && (
              <span className={`board-delta${gained < 0 ? ' down' : ''}`}>
                {gained > 0 ? '+' : ''}
                {gained.toLocaleString()}
              </span>
            )}
            <span className="board-score">
              <CountUp from={e.prev_score ?? 0} to={e.score} run={settled} />
            </span>
          </li>
        )
      })}
    </ol>
  )
}

export function Snow() {
  return (
    <div className="snow" aria-hidden="true">
      {Array.from({ length: 28 }, (_, i) => (
        <span
          key={i}
          style={{
            left: `${(i * 37) % 100}%`,
            animationDuration: `${9 + ((i * 7) % 10)}s`,
            animationDelay: `${-((i * 3) % 12)}s`,
            opacity: 0.25 + ((i * 13) % 50) / 100,
            width: `${3 + (i % 4)}px`,
            height: `${3 + (i % 4)}px`,
          }}
        />
      ))}
    </div>
  )
}

export function modeBlurb(mode: 'team' | 'solo'): string {
  return mode === 'team'
    ? 'Team round. Talk it over, then one of you locks in for the whole team.'
    : 'Solo round. Everyone answers on their own phone.'
}

export function ordinal(n: number): string {
  const s = ['th', 'st', 'nd', 'rd']
  const v = n % 100
  return n + (s[(v - 20) % 10] || s[v] || s[0])
}
