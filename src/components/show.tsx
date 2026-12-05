// Presentation-only pieces for the TV (and a couple for phones): the moving
// backdrop, the wipe between scenes, confetti, counting numbers. Nothing in
// here talks to the server or changes what the game state means.
import { useEffect, useMemo, useRef, useState } from 'react'
import { sfx } from '../lib/sound'
import type { GameState } from '../lib/types'

const PARTY = ['#ff5fa2', '#ffd23f', '#3ddc97', '#3bc9f5', '#fff8e7', '#ff4d6d']

/** Slow drifting blobs and shapes behind everything, so the TV is never still. */
export function Backdrop() {
  return (
    <div className="backdrop" aria-hidden="true">
      <b className="blob b1" />
      <b className="blob b2" />
      <b className="blob b3" />
      {Array.from({ length: 16 }, (_, i) => (
        <i
          key={i}
          className={`shape s${i % 4}`}
          style={{
            left: `${(i * 53 + 7) % 96}%`,
            top: `${(i * 31 + 11) % 92}%`,
            color: PARTY[i % PARTY.length],
            animationDuration: `${14 + ((i * 5) % 12)}s`,
            animationDelay: `${-((i * 3) % 14)}s`,
            fontSize: `${3 + (i % 3) * 1.5}vh`,
          }}
        />
      ))}
    </div>
  )
}

/** Which "scene" a state belongs to. A change of scene gets a wipe. */
function sceneOf(s: GameState): string {
  switch (s.phase) {
    case 'round_intro':
      return `intro:${s.round?.id ?? ''}`
    case 'question_open':
    case 'question_closed':
    case 'reveal':
      return `q:${s.question?.id ?? ''}`
    default:
      return s.phase
  }
}

const WIPE_COVER_MS = 340

/**
 * Holds the previous scene on screen for a moment while a wipe covers it, then
 * swaps to the new one underneath. Changes within a scene pass straight through.
 */
export function useScene(state: GameState | null): { shown: GameState | null; wipe: number } {
  const key = state ? sceneOf(state) : null
  const [shownKey, setShownKey] = useState(key)
  const held = useRef(state)
  const [wipe, setWipe] = useState(0)
  if (state && key === shownKey) held.current = state

  useEffect(() => {
    if (key === null || key === shownKey) return
    if (shownKey === null) {
      setShownKey(key)
      return
    }
    setWipe((n) => n + 1)
    sfx.whoosh()
    const id = window.setTimeout(() => setShownKey(key), WIPE_COVER_MS)
    return () => window.clearTimeout(id)
  }, [key, shownKey])

  return { shown: key === shownKey ? state : (held.current ?? state), wipe }
}

export function Wipe({ n }: { n: number }) {
  const c = [PARTY[n % 4], PARTY[(n + 1) % 4], PARTY[(n + 2) % 4]]
  return (
    <div className="wipe" aria-hidden="true">
      {c.map((colour, i) => (
        <i key={i} style={{ background: colour }} />
      ))}
    </div>
  )
}

/** Confetti: a one-off burst from the middle, or steady rain from the top. */
export function Confetti({ mode = 'burst', count = 80 }: { mode?: 'burst' | 'rain'; count?: number }) {
  const bits = useMemo(
    () =>
      Array.from({ length: count }, (_, i) => {
        const a = Math.random() * Math.PI * 2
        const d = 18 + Math.random() * 50
        return {
          colour: PARTY[i % PARTY.length],
          dx: Math.cos(a) * d,
          dy: Math.sin(a) * d * 0.8 - 18,
          left: Math.random() * 100,
          delay: Math.random(),
          dur: 3.5 + Math.random() * 4,
          w: 1 + Math.random() * 1.4,
          round: i % 5 === 0,
        }
      }),
    [count],
  )
  return (
    <div className={`confetti ${mode}`} aria-hidden="true">
      {bits.map((b, i) => (
        <i
          key={i}
          style={
            mode === 'burst'
              ? { background: b.colour, width: `${b.w}vh`, height: `${b.w * (b.round ? 1 : 1.8)}vh`, borderRadius: b.round ? '50%' : undefined, ['--dx' as string]: `${b.dx}vw`, ['--dy' as string]: `${b.dy}vh`, animationDelay: `${b.delay * 0.15}s` }
              : { background: b.colour, width: `${b.w}vh`, height: `${b.w * (b.round ? 1 : 1.8)}vh`, borderRadius: b.round ? '50%' : undefined, left: `${b.left}%`, ['--dx' as string]: `${b.dx * 0.15}vw`, animationDuration: `${b.dur}s`, animationDelay: `${-b.delay * 7}s` }
          }
        />
      ))}
    </div>
  )
}

/** A number that counts from `from` to `to` once `run` turns true. */
export function CountUp({ from, to, run, ms = 1000 }: { from: number; to: number; run: boolean; ms?: number }) {
  const [v, setV] = useState(run ? to : from)
  const first = useRef(true)
  useEffect(() => {
    const wasFirst = first.current
    first.current = false
    if (!run) return setV(from)
    if (wasFirst || from === to) return setV(to)
    const t0 = performance.now()
    let raf = 0
    const step = (t: number) => {
      const p = Math.min(1, (t - t0) / ms)
      setV(Math.round(from + (to - from) * (1 - Math.pow(1 - p, 3))))
      if (p < 1) raf = requestAnimationFrame(step)
    }
    raf = requestAnimationFrame(step)
    return () => cancelAnimationFrame(raf)
  }, [run, from, to, ms])
  return <>{v.toLocaleString()}</>
}

/** A big rubber stamp that slams onto the screen and flies off. */
export function Stamp({ text, tone = 'red' }: { text: string; tone?: 'red' | 'green' }) {
  return (
    <div className="tv-stamp" aria-hidden="true">
      <span className={tone}>{text}</span>
    </div>
  )
}
