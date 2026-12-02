-- Friendsmas Quiz: schema.
-- Every table has RLS on and no write policies: clients only ever talk to the
-- security-definer RPCs in the next migration. The single thing anonymous
-- clients can read directly is game_state (the public state row), which is
-- what Realtime subscribes to.

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table public.games (
  id               uuid primary key default gen_random_uuid(),
  join_code        text not null unique,
  host_salt        text not null,
  host_secret_hash text not null,
  config           jsonb not null,
  phase            text not null default 'lobby'
                   check (phase in ('lobby','teams','round_intro','question_open',
                                    'question_closed','reveal','leaderboard','bee','awards')),
  step             integer not null default 0,   -- bumps on every phase change (idempotency key)
  round_id         uuid,
  question_id      uuid,
  q_started_at     timestamptz,
  q_ends_at        timestamptz,
  leaderboard      jsonb not null default '{"teams":[],"players":[]}'::jsonb,
  shuffle_note     jsonb,
  bee              jsonb,            -- live spelling-bee turn (word id stays server-side)
  created_at       timestamptz not null default now()
);

-- The public half of the game row (the brief's games.public_state). Kept in
-- its own table so the host secret hash never shares a row with anything
-- anonymous clients can select.
create table public.game_state (
  game_id    uuid primary key references public.games(id) on delete cascade,
  join_code  text not null unique,
  state      jsonb not null default '{}'::jsonb,
  version    bigint not null default 0,
  updated_at timestamptz not null default now()
);

create table public.teams (
  id         uuid primary key default gen_random_uuid(),
  game_id    uuid not null references public.games(id) on delete cascade,
  name       text not null,
  colour     text not null,
  sort       integer not null,
  joker_used boolean not null default false
);
create index teams_game_idx on public.teams(game_id);

create table public.guests (
  id           uuid primary key default gen_random_uuid(),
  game_id      uuid not null references public.games(id) on delete cascade,
  name         text not null,
  team_id      uuid references public.teams(id) on delete set null,
  device_token text,
  present      boolean not null default false,
  claimed_at   timestamptz
);
create unique index guests_game_name_idx on public.guests(game_id, lower(name));
create unique index guests_game_token_idx on public.guests(game_id, device_token) where device_token is not null;
create index guests_team_idx on public.guests(team_id);

create table public.keep_apart (
  game_id uuid not null references public.games(id) on delete cascade,
  guest_a uuid not null references public.guests(id) on delete cascade,
  guest_b uuid not null references public.guests(id) on delete cascade,
  primary key (guest_a, guest_b),
  check (guest_a < guest_b)
);
create index keep_apart_game_idx on public.keep_apart(game_id);
create index keep_apart_b_idx on public.keep_apart(guest_b);

create table public.rounds (
  id      uuid primary key default gen_random_uuid(),
  game_id uuid not null references public.games(id) on delete cascade,
  ord     integer not null,
  title   text not null,
  type    text not null,
  mode    text not null check (mode in ('team','solo')),
  config  jsonb not null default '{}'::jsonb
);
create index rounds_game_idx on public.rounds(game_id, ord);

create table public.questions (
  id         uuid primary key default gen_random_uuid(),
  game_id    uuid not null references public.games(id) on delete cascade,
  round_id   uuid not null references public.rounds(id) on delete cascade,
  seq        integer not null,                 -- order across the whole game
  prompt     text not null,
  payload    jsonb not null default '{}'::jsonb,  -- public, type-specific (options, image, audio_cue)
  correct    jsonb,                               -- never leaves the server before the reveal
  time_limit integer not null default 20 check (time_limit between 3 and 600),
  host_notes text,
  status     text not null default 'pending' check (status in ('pending','open','closed','skipped')),
  voided     boolean not null default false,
  opened_at  timestamptz
);
create index questions_round_idx on public.questions(round_id, seq);
create index questions_game_idx on public.questions(game_id, seq);

create table public.answers (
  id           uuid primary key default gen_random_uuid(),
  question_id  uuid not null references public.questions(id) on delete cascade,
  guest_id     uuid not null references public.guests(id) on delete cascade,
  team_id      uuid references public.teams(id) on delete set null,
  is_team_lock boolean not null default false,
  payload      jsonb not null,
  submitted_at timestamptz not null,
  elapsed_ms   integer not null,
  correct      boolean,
  points       integer not null default 0
);
-- One answer per player per question, and in team mode one lock-in per team.
create unique index answers_guest_idx on public.answers(question_id, guest_id);
create unique index answers_team_lock_idx on public.answers(question_id, team_id) where is_team_lock;
create index answers_guest_fk_idx on public.answers(guest_id);
create index answers_team_fk_idx on public.answers(team_id);

create table public.score_events (
  id          uuid primary key default gen_random_uuid(),
  game_id     uuid not null references public.games(id) on delete cascade,
  guest_id    uuid references public.guests(id) on delete cascade,
  team_id     uuid references public.teams(id) on delete cascade,
  question_id uuid references public.questions(id) on delete cascade,
  round_id    uuid references public.rounds(id) on delete cascade,
  points      integer not null,
  reason      text not null,
  created_at  timestamptz not null default now()
);
create index score_events_game_idx on public.score_events(game_id);
create index score_events_team_idx on public.score_events(team_id);
create index score_events_guest_idx on public.score_events(guest_id);
create index score_events_question_idx on public.score_events(question_id);
create index score_events_round_idx on public.score_events(round_id);

-- Spelling bee word pools. Private: a word only reaches the TV after judging.
create table public.spelling_words (
  id            uuid primary key default gen_random_uuid(),
  round_id      uuid not null references public.rounds(id) on delete cascade,
  difficulty    text not null check (difficulty in ('easy','medium','hard')),
  word          text not null,
  definition    text,
  sentence      text,
  pronunciation text,
  used          boolean not null default false
);
create index spelling_words_round_idx on public.spelling_words(round_id, difficulty);

-- One joker per team per game, played on a round intro.
create table public.jokers (
  team_id  uuid primary key references public.teams(id) on delete cascade,
  round_id uuid not null references public.rounds(id) on delete cascade
);
create index jokers_round_idx on public.jokers(round_id);

-- Final wager stakes, hidden until the reveal.
create table public.wagers (
  team_id  uuid not null references public.teams(id) on delete cascade,
  round_id uuid not null references public.rounds(id) on delete cascade,
  amount   integer not null check (amount >= 0),
  primary key (team_id, round_id)
);
create index wagers_round_idx on public.wagers(round_id);

alter table public.games        enable row level security;
alter table public.game_state   enable row level security;
alter table public.teams        enable row level security;
alter table public.guests       enable row level security;
alter table public.keep_apart   enable row level security;
alter table public.rounds       enable row level security;
alter table public.questions    enable row level security;
alter table public.answers      enable row level security;
alter table public.score_events enable row level security;
alter table public.spelling_words enable row level security;
alter table public.jokers       enable row level security;
alter table public.wagers       enable row level security;

revoke all on public.games, public.teams, public.guests, public.keep_apart, public.rounds,
              public.questions, public.answers, public.score_events, public.game_state,
              public.spelling_words, public.jokers, public.wagers
  from anon, authenticated;

grant select on public.game_state to anon, authenticated;
create policy "public state is readable" on public.game_state
  for select to anon, authenticated using (true);

alter publication supabase_realtime add table public.game_state;
