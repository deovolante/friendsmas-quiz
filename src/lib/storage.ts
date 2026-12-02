// localStorage can throw (private mode, blocked storage). Fall back to memory
// so the game still works for the life of the tab.
const memory = new Map<string, string>()

export function getItem(key: string): string | null {
  try {
    const v = window.localStorage.getItem(key)
    if (v !== null) return v
  } catch {
    /* fall through */
  }
  return memory.get(key) ?? null
}

export function setItem(key: string, value: string): void {
  memory.set(key, value)
  try {
    window.localStorage.setItem(key, value)
  } catch {
    /* memory only */
  }
}

export function removeItem(key: string): void {
  memory.delete(key)
  try {
    window.localStorage.removeItem(key)
  } catch {
    /* ignore */
  }
}

function randomToken(): string {
  try {
    // randomUUID is missing on plain-http origins and older phones.
    const c: Crypto = globalThis.crypto
    if (typeof c.randomUUID === 'function') return c.randomUUID()
    const bytes = new Uint8Array(16)
    c.getRandomValues(bytes)
    return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
  } catch {
    return `${Date.now().toString(16)}-${Math.random().toString(16).slice(2)}-${Math.random().toString(16).slice(2)}`
  }
}

/** The per-device identity for one game. Created on first use. */
export function deviceToken(code: string): string {
  const key = `fq:token:${code}`
  let token = getItem(key)
  if (!token) {
    token = randomToken()
    setItem(key, token)
  }
  return token
}
