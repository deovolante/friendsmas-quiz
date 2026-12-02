import { useEffect, useState } from 'react'
import type { LbEntry, Question, Team } from '../lib/types'
import { useTicker } from '../lib/useGame'

export const LETTERS = ['A', 'B', 'C', 'D', 'E', 'F']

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
 */
export function Board({
  entries,
  highlightId,
  limit,
  animate = true,
  rowHeight,
}: {
  entries: LbEntry[]
  highlightId?: string | null
  limit?: number
  animate?: boolean
  rowHeight: string
}) {
  const shown = limit ? entries.slice(0, limit) : entries
  const [settled, setSettled] = useState(!animate)
  const key = shown.map((e) => `${e.id}:${e.score}`).join('|')

  useEffect(() => {
    if (!animate) return
    setSettled(false)
    const id = window.setTimeout(() => setSettled(true), 700)
    return () => window.clearTimeout(id)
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
        return (
          <li
            key={e.id}
            className={`board-row${e.id === highlightId ? ' me' : ''}`}
            style={{ transform: `translateY(calc(var(--row) * ${slot}))`, ['--c' as string]: e.colour ?? 'transparent' }}
          >
            <span className="board-rank">{settled ? e.rank : (e.prev_rank ?? e.rank)}</span>
            <span className="board-name">
              {e.colour && <i />}
              {e.name}
            </span>
            {settled && gained !== 0 && e.prev_score !== null && (
              <span className={`board-delta${gained < 0 ? ' down' : ''}`}>
                {gained > 0 ? '+' : ''}
                {gained.toLocaleString()}
              </span>
            )}
            <span className="board-score">{(settled ? e.score : (e.prev_score ?? 0)).toLocaleString()}</span>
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
