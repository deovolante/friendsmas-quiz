// Every sound is synthesised with Web Audio, so there are no files to host or
// license. Browsers block audio until the page has been interacted with, which
// is why the TV starts with a "tap to start" step that calls unlock().

let ctx: AudioContext | null = null
let master: GainNode | null = null
let muted = false

export function unlock(): boolean {
  try {
    if (!ctx) {
      const AC: typeof AudioContext = window.AudioContext ?? (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext
      ctx = new AC()
      master = ctx.createGain()
      master.gain.value = 0.5
      master.connect(ctx.destination)
    }
    void ctx.resume()
    return true
  } catch {
    return false
  }
}

export function setMuted(m: boolean) {
  muted = m
}
export const isMuted = () => muted

function tone(freq: number, start: number, dur: number, type: OscillatorType = 'sine', vol = 0.5, slideTo?: number) {
  if (!ctx || !master || muted || ctx.state !== 'running') return
  const t = ctx.currentTime + start
  const osc = ctx.createOscillator()
  const gain = ctx.createGain()
  osc.type = type
  osc.frequency.setValueAtTime(freq, t)
  if (slideTo) osc.frequency.exponentialRampToValueAtTime(slideTo, t + dur)
  gain.gain.setValueAtTime(0.0001, t)
  gain.gain.exponentialRampToValueAtTime(vol, t + 0.012)
  gain.gain.exponentialRampToValueAtTime(0.0001, t + dur)
  osc.connect(gain).connect(master)
  osc.start(t)
  osc.stop(t + dur + 0.05)
}

/** A burst of filtered noise, for whooshes, thuds and drum rolls. */
function noise(start: number, dur: number, vol: number, from: number, to: number, q = 1) {
  if (!ctx || !master || muted || ctx.state !== 'running') return
  const t = ctx.currentTime + start
  const len = Math.max(1, Math.ceil(ctx.sampleRate * dur))
  const buf = ctx.createBuffer(1, len, ctx.sampleRate)
  const data = buf.getChannelData(0)
  for (let i = 0; i < len; i++) data[i] = Math.random() * 2 - 1
  const src = ctx.createBufferSource()
  src.buffer = buf
  const filter = ctx.createBiquadFilter()
  filter.type = 'bandpass'
  filter.Q.value = q
  filter.frequency.setValueAtTime(from, t)
  filter.frequency.exponentialRampToValueAtTime(to, t + dur)
  const gain = ctx.createGain()
  gain.gain.setValueAtTime(0.0001, t)
  gain.gain.exponentialRampToValueAtTime(vol, t + dur * 0.3)
  gain.gain.exponentialRampToValueAtTime(0.0001, t + dur)
  src.connect(filter).connect(gain).connect(master)
  src.start(t)
  src.stop(t + dur + 0.05)
}

export const sfx = {
  /** The wipe between scenes. */
  whoosh() {
    noise(0, 0.5, 0.4, 250, 3200, 0.8)
  },
  /** A title or stamp landing. */
  slam() {
    tone(150, 0, 0.28, 'sine', 0.7, 40)
    noise(0, 0.14, 0.35, 2200, 300, 0.7)
  },
  /** Suspense before a reveal; gets louder. */
  drumroll(dur = 1.2) {
    const n = Math.floor(dur / 0.045)
    for (let i = 0; i < n; i++) noise(i * 0.045, 0.05, 0.1 + 0.25 * (i / n), 1900, 800, 1.4)
    tone(90, 0, dur, 'triangle', 0.18, 140)
  },
  /** Under the last five seconds of a question. */
  heartbeat() {
    tone(75, 0, 0.16, 'sine', 0.8, 42)
    tone(75, 0.22, 0.2, 'sine', 0.55, 42)
  },
  /** Scores counting up on the leaderboard. */
  countUp(dur = 1) {
    for (let i = 0; i < 14; i++) tone(520 + i * 70, (i * dur) / 14, 0.06, 'square', 0.09)
  },
  /** Countdown tick; the last five seconds are higher and doubled. */
  tick(urgent: boolean) {
    if (urgent) {
      tone(1320, 0, 0.07, 'square', 0.22)
      tone(1320, 0.13, 0.07, 'square', 0.16)
    } else tone(880, 0, 0.05, 'triangle', 0.18)
  },
  timeUp() {
    tone(330, 0, 0.5, 'sawtooth', 0.25, 110)
  },
  /** Someone locked in an answer. */
  lock() {
    tone(660, 0, 0.09, 'sine', 0.3)
    tone(990, 0.07, 0.14, 'sine', 0.3)
  },
  /** The reveal sting. */
  sting() {
    for (const [i, f] of [392, 523.25, 659.25, 783.99].entries()) tone(f, i * 0.07, 0.9 - i * 0.1, 'triangle', 0.3)
    tone(1046.5, 0.3, 0.9, 'sine', 0.25)
  },
  wrong() {
    tone(196, 0, 0.35, 'sawtooth', 0.28, 98)
    tone(185, 0.05, 0.35, 'square', 0.14, 92)
  },
  /** Leaderboard changes, a new speller, the awards. */
  fanfare(long = false) {
    const notes = long ? [523.25, 523.25, 523.25, 659.25, 783.99, 659.25, 783.99, 1046.5] : [523.25, 659.25, 783.99, 1046.5]
    const gaps = long ? [0, 0.16, 0.32, 0.48, 0.72, 0.96, 1.12, 1.36] : [0, 0.12, 0.24, 0.4]
    notes.forEach((f, i) => {
      const last = i === notes.length - 1
      tone(f, gaps[i], last ? 1.1 : 0.2, 'sawtooth', 0.2)
      tone(f / 2, gaps[i], last ? 1.1 : 0.2, 'triangle', 0.22)
    })
  },
  /** The spelling bee's desk bell. */
  bell() {
    tone(2093, 0, 1.3, 'sine', 0.45)
    tone(4186, 0, 0.5, 'sine', 0.12)
    tone(6279, 0, 0.25, 'sine', 0.05)
  },
  pop() {
    tone(520, 0, 0.08, 'sine', 0.2, 880)
  },
}
