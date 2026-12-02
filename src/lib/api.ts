import { createClient } from '@supabase/supabase-js'

function resolveUrl(raw: string | undefined): string | undefined {
  if (!raw) return raw
  try {
    const u = new URL(raw)
    const here = window.location.hostname
    // Local stand-in backend: a phone on the wifi must call the laptop, not itself.
    if ((u.hostname === 'localhost' || u.hostname === '127.0.0.1') && here !== 'localhost' && here !== '127.0.0.1') {
      u.hostname = here
      return u.origin
    }
  } catch {
    /* leave as given */
  }
  return raw
}

const url = resolveUrl(import.meta.env.VITE_SUPABASE_URL as string | undefined)
const key = import.meta.env.VITE_SUPABASE_KEY as string | undefined

export const configured = Boolean(url && key)

export const supabase = createClient(url ?? 'http://localhost', key ?? 'missing', {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  realtime: { params: { eventsPerSecond: 20 } },
})

/** Calls a Postgres function and throws its message on failure. */
export async function rpc<T>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.rpc(fn, args)
  if (error) throw new Error(error.message || 'Something went wrong')
  return data as T
}

/** Join code from ?g=, else the build-time default. */
export function gameCode(): string {
  const fromUrl = new URLSearchParams(window.location.search).get('g')
  return (fromUrl || (import.meta.env.VITE_GAME_CODE as string | undefined) || 'XMAS').trim().toUpperCase()
}
