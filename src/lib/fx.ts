import { useEffect, useRef } from 'react'
import { supabase } from './api'

// Emoji reactions travel over Realtime broadcast: nothing is written to the
// database, and if the socket is down they are simply dropped.

export const EMOJIS = ['🎄', '😂', '👏', '🔥', '😱', '🥶']
const MIN_GAP_MS = 1200

/** Player side: returns a rate-limited send function. */
export function useEmojiSender(code: string, name: string) {
  const last = useRef(0)
  const channel = useRef<ReturnType<typeof supabase.channel> | null>(null)
  useEffect(() => {
    const ch = supabase.channel(`fx:${code}`, { config: { broadcast: { self: false } } })
    ch.subscribe()
    channel.current = ch
    return () => {
      channel.current = null
      void supabase.removeChannel(ch)
    }
  }, [code])

  return (emoji: string): boolean => {
    const now = Date.now()
    if (now - last.current < MIN_GAP_MS || !EMOJIS.includes(emoji)) return false
    last.current = now
    void channel.current?.send({ type: 'broadcast', event: 'emoji', payload: { e: emoji, n: name } })?.catch?.(() => {})
    return true
  }
}

/** TV side: calls back for each reaction, dropping floods from one sender. */
export function useEmojiFeed(code: string, onEmoji: (emoji: string, name: string) => void) {
  const cb = useRef(onEmoji)
  cb.current = onEmoji
  useEffect(() => {
    const seen = new Map<string, number>()
    const ch = supabase
      .channel(`fx:${code}`)
      .on('broadcast', { event: 'emoji' }, ({ payload }) => {
        const e = String(payload?.e ?? '')
        const n = String(payload?.n ?? '').slice(0, 30)
        if (!EMOJIS.includes(e)) return
        const now = Date.now()
        if (now - (seen.get(n) ?? 0) < MIN_GAP_MS - 200) return
        seen.set(n, now)
        cb.current(e, n)
      })
      .subscribe()
    return () => {
      void supabase.removeChannel(ch)
    }
  }, [code])
}
