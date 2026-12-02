export type Phase =
  | 'lobby'
  | 'teams'
  | 'round_intro'
  | 'question_open'
  | 'question_closed'
  | 'reveal'
  | 'leaderboard'
  | 'bee'
  | 'awards'

export type RoundType =
  | 'multiple_choice'
  | 'music'
  | 'picture_reveal'
  | 'who_in_room'
  | 'closest_wins'
  | 'spelling_bee'
  | 'final_wager'

export type Difficulty = 'easy' | 'medium' | 'hard'

export interface Team {
  id: string
  name: string
  colour: string
  joker_used: boolean
}

export interface Guest {
  id: string
  name: string
  team_id: string | null
  claimed: boolean
}

export interface LbEntry {
  id: string
  name: string
  colour?: string
  team_id?: string | null
  score: number
  rank: number
  prev_rank: number | null
  prev_score: number | null
}

export interface Round {
  id: string
  title: string
  type: RoundType
  mode: 'team' | 'solo'
  number: number
  question_count: number
  category: string | null
  effect: 'blur' | 'zoom'
  jokers: string[]
  wagers_in: string[]
}

export interface Question {
  id: string
  kind: RoundType
  prompt: string
  options: string[]
  image: string | null
  unit: string | null
  audio_cue: boolean
  time_limit: number
  number: number
  started_ms: number
  ends_ms: number
  answered: number
  expected: number
  answered_ids: string[]
  voided: boolean
  // from question_closed onwards
  spread?: { option: number; count: number; team_ids: string[] }[]
  guesses?: { value: number; team_id: string | null }[]
  // from reveal onwards. A number for option and closest-wins questions,
  // a list of guest ids for "who in this room".
  correct?: number | string[] | null
  results?: { team_id: string; points: number; correct?: boolean; answered?: boolean; by_name?: string | null; stake?: number | null }[]
  top?: { guest_id: string; name: string; points: number }[]
  ranking?: { name: string; team_id: string | null; value: number; points: number }[]
  tally?: { guest_id: string; name: string; count: number }[]
}

export interface Bee {
  turn: number
  total: number
  stage: 'speller' | 'spelling' | 'judged'
  team_id: string | null
  speller_id: string | null
  speller_name: string | null
  difficulty: Difficulty | null
  // only once judged
  word?: string
  correct?: boolean
  points?: number
  team_points?: number
}

export interface Award {
  key: string
  title: string
  name: string
  detail: string
}

export interface GameState {
  game_id: string
  join_code: string
  phase: Phase
  step: number
  teams: Team[]
  guests: Guest[]
  leaderboard: { teams: LbEntry[]; players: LbEntry[] }
  round_count: number
  round: Round | null
  question: Question | null
  bee: Bee | null
  awards: Award[] | null
}

export interface AnswerPayload {
  choice?: number
  guest_id?: string
  value?: number
}

export interface Me {
  guest_id: string
  name: string
  team_id: string | null
  eligible: boolean
  joker_available: boolean
  wager: { max: number; score: number; amount: number | null } | null
  answer: { payload: AnswerPayload; by_name: string; by_me: boolean } | null
  result: { correct: boolean | null; points: number } | null
}

export interface HostGuest extends Guest {
  present: boolean
}

export interface HostInfo {
  guests: HostGuest[]
  missing: number
  keep_apart: { a: string; b: string; violated: boolean }[]
  rounds: { id: string; title: string; type: string; mode: string; questions: number; words: number }[]
  shuffle_note: [string, string][] | null
  config: Record<string, unknown>
  question: {
    id: string
    kind: RoundType
    prompt: string
    options: string[]
    correct: number | string[] | null
    unit: string | null
    host_notes: string | null
    voided: boolean
    waiting: string[]
  } | null
  bee: {
    word: string | null
    definition: string | null
    sentence: string | null
    pronunciation: string | null
    remaining: Record<Difficulty, number>
    points: Record<Difficulty, number>
    candidates: { id: string; name: string; spelled: boolean }[]
  } | null
  wagers: { team_id: string; name: string; amount: number | null }[] | null
  next:
    | { kind: 'question'; prompt: string; audio_cue: boolean; host_notes: string | null }
    | { kind: 'round'; title: string; mode: string; type: string }
    | { kind: 'bee' }
    | { kind: 'awards' }
    | null
}

export interface Snapshot {
  state: GameState
  server_ms: number
  me?: Me | null
  host?: HostInfo
  stale?: boolean
  imported?: { rounds: number; questions: number; words: number }
}

export const OPTION_KINDS: RoundType[] = ['multiple_choice', 'music', 'picture_reveal', 'final_wager']
export const isOptionKind = (k: RoundType) => OPTION_KINDS.includes(k)

export const ROUND_LABEL: Record<RoundType, string> = {
  multiple_choice: 'Multiple choice',
  music: 'Music',
  picture_reveal: 'Picture reveal',
  who_in_room: 'Who in this room',
  closest_wins: 'Closest wins',
  spelling_bee: 'Spelling bee',
  final_wager: 'Final wager',
}
