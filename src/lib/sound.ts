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

export const soundReady = () => ctx !== null && ctx.state === 'running'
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

export const sfx = {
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
