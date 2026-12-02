import { useCallback, useEffect, useRef, useState } from 'react'
import { supabase } from './api'
import type { Snapshot } from './types'

const POLL_MS = 2500 // with Realtime connected
const POLL_FALLBACK_MS = 1000 // while it is not

/**
 * Keeps one screen in step with the server. Realtime gives the fast path;
 * polling, tab-visible and back-online refreshes make sure a locked phone or
 * a dropped socket always catches up. Everything renders from `snap`.
 */
export function useGame(code: string, fetcher: () => Promise<Snapshot>, enabled = true) {
  const [snap, setSnap] = useState<Snapshot | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [lastOk, setLastOk] = useState(0)

  const fetcherRef = useRef(fetcher)
  fetcherRef.current = fetcher
  const issued = useRef(0) // request counter
  const applied = useRef(0) // newest request whose result we have shown
  const shownStep = useRef(0) // game step of the state on screen
  const offset = useRef(0) // server clock minus local clock
  const bestRtt = useRef(Infinity)

  const commit = useCallback((s: Snapshot, ticket: number, rtt?: number, mid?: number) => {
    if (ticket < applied.current) return // an older response arriving late
    applied.current = ticket
    shownStep.current = s.state.step
    if (rtt !== undefined && mid !== undefined && rtt <= bestRtt.current * 1.5 + 30) {
      // Trust the clock reading from the quickest round trips.
      bestRtt.current = Math.min(bestRtt.current, rtt)
      offset.current = s.server_ms - mid
    }
    setSnap(s)
    setError(null)
    setLastOk(Date.now())
  }, [])

  const refresh = useCallback(async () => {
    const ticket = ++issued.current
    const t0 = Date.now()
    try {
      const s = await fetcherRef.current()
      const t1 = Date.now()
      commit(s, ticket, t1 - t0, (t0 + t1) / 2)
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }, [commit])

  /**
   * Show the result of an action straight away, ahead of the next poll. An
   * action that was slow to come back can be behind a poll that has since
   * landed, so one from an earlier step is dropped.
   */
  const apply = useCallback(
    (s: Snapshot) => {
      if (s.state.step < shownStep.current) return
      commit(s, ++issued.current)
    },
    [commit],
  )

  useEffect(() => {
    if (!enabled) return
    let stopped = false
    let debounce: number | undefined

    const kick = () => {
      if (stopped) return
      window.clearTimeout(debounce)
      // A little jitter so twenty phones do not all refetch in the same instant.
      debounce = window.setTimeout(refresh, 40 + Math.random() * 160)
    }
    const onVisible = () => {
      if (document.visibilityState === 'visible') refresh()
    }

    refresh()
    let live = false
    let lastPoll = Date.now()
    const timer = window.setInterval(() => {
      if (document.visibilityState !== 'visible') return
      if (Date.now() - lastPoll < (live ? POLL_MS : POLL_FALLBACK_MS) - 50) return
      lastPoll = Date.now()
      refresh()
    }, 250)
    document.addEventListener('visibilitychange', onVisible)
    window.addEventListener('online', refresh)
    window.addEventListener('pageshow', refresh)
    window.addEventListener('focus', refresh)

    const channel = supabase
      .channel(`state:${code}`)
      .on(
        'postgres_changes',
        { event: 'UPDATE', schema: 'public', table: 'game_state', filter: `join_code=eq.${code}` },
        kick,
      )
      .subscribe((status) => {
        live = status === 'SUBSCRIBED'
      })

    return () => {
      stopped = true
      window.clearInterval(timer)
      window.clearTimeout(debounce)
      document.removeEventListener('visibilitychange', onVisible)
      window.removeEventListener('online', refresh)
      window.removeEventListener('pageshow', refresh)
      window.removeEventListener('focus', refresh)
      supabase.removeChannel(channel)
    }
  }, [code, enabled, refresh])

  /** Current time on the server's clock, in ms. */
  const now = useCallback(() => Date.now() + offset.current, [])

  return { snap, error, lastOk, refresh, apply, now }
}

/** Re-renders on an interval while active, returning server time. */
export function useTicker(now: () => number, active: boolean, everyMs = 100): number {
  const [t, setT] = useState(() => now())
  useEffect(() => {
    if (!active) return
    setT(now())
    const id = window.setInterval(() => setT(now()), everyMs)
    return () => window.clearInterval(id)
  }, [now, active, everyMs])
  return active ? t : now()
}
