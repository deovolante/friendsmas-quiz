-- migration 20261202114006 schema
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
  step             integer not null default 0,
  round_id         uuid,
  question_id      uuid,
  q_started_at     timestamptz,
  q_ends_at        timestamptz,
  leaderboard      jsonb not null default '{"teams":[],"players":[]}'::jsonb,
  shuffle_note     jsonb,
  bee              jsonb,
  created_at       timestamptz not null default now()
);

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
  seq        integer not null,
  prompt     text not null,
  payload    jsonb not null default '{}'::jsonb,
  correct    jsonb,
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

create table public.jokers (
  team_id  uuid primary key references public.teams(id) on delete cascade,
  round_id uuid not null references public.rounds(id) on delete cascade
);
create index jokers_round_idx on public.jokers(round_id);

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

alter publication supabase_realtime add table public.game_state;;

-- migration 20261202114115 functions_1_state_and_scoring
create or replace function private.default_config() returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object(
    'team_count', 4,
    'multiple_choice', jsonb_build_object('base', 500, 'speed', 500),
    'picture_reveal',  jsonb_build_object('max', 1000, 'min', 300),
    'who_in_room',     jsonb_build_object('points', 500),
    'closest_wins',    jsonb_build_object('max', 1000),
    'spelling_bee',    jsonb_build_object('easy', 300, 'medium', 600, 'hard', 1000, 'spellers_per_team', 2),
    'final_wager',     jsonb_build_object('max_stake_pct', 50),
    'joker',           jsonb_build_object('multiplier', 2)
  )
$$;
create or replace function private.score_mc(p_cfg jsonb, p_correct boolean, p_elapsed_ms integer, p_limit_s integer)
returns integer language sql immutable set search_path = '' as $$
  select case when not coalesce(p_correct, false) then 0 else
    (p_cfg->'multiple_choice'->>'base')::int
    + round((p_cfg->'multiple_choice'->>'speed')::numeric
            * greatest(0, 1 - p_elapsed_ms::numeric / (p_limit_s * 1000)))::int
  end
$$;
create or replace function private.ms(p_ts timestamptz) returns bigint
language sql immutable set search_path = '' as $$
  select (extract(epoch from p_ts) * 1000)::bigint
$$;
create or replace function private.hash_secret(p_salt text, p_secret text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_salt || coalesce(p_secret, ''), 'UTF8')), 'hex')
$$;
create or replace function private.host_game(p_code text, p_secret text, p_lock boolean default true)
returns public.games
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  if p_lock then
    select * into g from games where join_code = upper(trim(p_code)) for update;
  else
    select * into g from games where join_code = upper(trim(p_code));
  end if;
  if not found then raise exception 'Game not found.'; end if;
  if g.host_secret_hash <> private.hash_secret(g.host_salt, p_secret) then
    raise exception 'Wrong host secret.';
  end if;
  return g;
end $$;
create or replace function private.snapshot_leaderboard(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare old jsonb; v_teams jsonb; v_players jsonb;
begin
  select leaderboard into old from games where id = p_game;
  with tot as (
    select t.id, t.name, t.colour, t.sort,
           coalesce((select sum(e.points) from score_events e where e.team_id = t.id), 0)::int as score
    from teams t where t.game_id = p_game
  ), ranked as (
    select tot.*, rank() over (order by score desc)::int as rnk from tot
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', r.id, 'name', r.name, 'colour', r.colour, 'score', r.score, 'rank', r.rnk,
           'prev_rank',  (select (o->>'rank')::int  from jsonb_array_elements(old->'teams') o where o->>'id' = r.id::text),
           'prev_score', (select (o->>'score')::int from jsonb_array_elements(old->'teams') o where o->>'id' = r.id::text)
         ) order by r.rnk, r.sort), '[]'::jsonb)
    into v_teams from ranked r;
  with tot as (
    select x.id, x.name, x.team_id,
           coalesce((select sum(e.points) from score_events e where e.guest_id = x.id), 0)::int as score
    from guests x
    where x.game_id = p_game
      and (x.present or exists (select 1 from score_events e where e.guest_id = x.id))
  ), ranked as (
    select tot.*, rank() over (order by score desc)::int as rnk from tot
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', r.id, 'name', r.name, 'team_id', r.team_id, 'score', r.score, 'rank', r.rnk,
           'prev_rank',  (select (o->>'rank')::int  from jsonb_array_elements(old->'players') o where o->>'id' = r.id::text),
           'prev_score', (select (o->>'score')::int from jsonb_array_elements(old->'players') o where o->>'id' = r.id::text)
         ) order by r.rnk, lower(r.name)), '[]'::jsonb)
    into v_players from ranked r;
  update games set leaderboard = jsonb_build_object('teams', v_teams, 'players', v_players) where id = p_game;
end $$;
create or replace function private.refresh_state(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; r rounds; q questions; w spelling_words;
  s jsonb; v_r jsonb; v_q jsonb; v_bee jsonb;
  v_is_team boolean := false; v_mc boolean := false;
  v_answered int; v_expected int; v_answered_ids jsonb;
  v_extra jsonb; v_results jsonb;
begin
  select * into g from games where id = p_game;
  if not found then return; end if;
  s := jsonb_build_object(
    'game_id', g.id, 'join_code', g.join_code, 'phase', g.phase, 'step', g.step,
    'teams', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', t.id, 'name', t.name, 'colour', t.colour, 'joker_used', t.joker_used) order by t.sort), '[]'::jsonb)
              from teams t where t.game_id = g.id),
    'guests', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', x.id, 'name', x.name, 'team_id', x.team_id, 'claimed', x.device_token is not null)
                order by lower(x.name)), '[]'::jsonb)
               from guests x where x.game_id = g.id),
    'leaderboard', g.leaderboard,
    'round_count', (select count(*) from rounds x where x.game_id = g.id),
    'round', null, 'question', null, 'bee', null, 'awards', null
  );
  if g.round_id is not null then
    select * into r from rounds where id = g.round_id;
    if found then
      v_is_team := r.mode = 'team';
      v_mc := private.is_mc(r.type);
      v_r := jsonb_build_object(
        'id', r.id, 'title', r.title, 'type', r.type, 'mode', r.mode,
        'number', (select count(*) from rounds x where x.game_id = g.id and x.ord <= r.ord),
        'question_count', (select count(*) from questions x where x.round_id = r.id),
        'category', r.config->>'category',
        'effect', coalesce(r.config->>'effect', 'blur'),
        'jokers', (select coalesce(jsonb_agg(j.team_id), '[]'::jsonb) from jokers j where j.round_id = r.id),
        'wagers_in', (select coalesce(jsonb_agg(wg.team_id), '[]'::jsonb) from wagers wg where wg.round_id = r.id));
      s := s || jsonb_build_object('round', v_r);
    end if;
  end if;
  if g.question_id is not null and v_r is not null then
    select * into q from questions where id = g.question_id;
    if found then
      if v_is_team then
        select count(*), coalesce(jsonb_agg(a.team_id), '[]'::jsonb) into v_answered, v_answered_ids
          from answers a where a.question_id = q.id and a.is_team_lock;
        select count(distinct x.team_id) into v_expected
          from guests x where x.game_id = g.id and x.present and x.team_id is not null
                          and x.claimed_at <= g.q_started_at;
      else
        select count(*), coalesce(jsonb_agg(a.guest_id), '[]'::jsonb) into v_answered, v_answered_ids
          from answers a where a.question_id = q.id;
        select count(*) into v_expected
          from guests x where x.game_id = g.id and x.present and x.claimed_at <= g.q_started_at;
      end if;
      v_q := jsonb_build_object(
        'id', q.id, 'kind', r.type, 'prompt', q.prompt,
        'options', coalesce(q.payload->'options', '[]'::jsonb),
        'image', q.payload->'image',
        'unit', q.payload->'unit',
        'audio_cue', coalesce((q.payload->>'audio_cue')::boolean, false),
        'time_limit', q.time_limit,
        'number', (select count(*) from questions x where x.round_id = q.round_id and x.seq <= q.seq),
        'started_ms', private.ms(g.q_started_at), 'ends_ms', private.ms(g.q_ends_at),
        'answered', v_answered, 'expected', v_expected, 'answered_ids', v_answered_ids,
        'voided', q.voided);
      if g.phase in ('question_closed', 'reveal', 'leaderboard') then
        if v_mc then
          select coalesce(jsonb_agg(jsonb_build_object(
                   'option', o.i,
                   'count', (select count(*) from answers a where a.question_id = q.id and (a.payload->>'choice')::int = o.i),
                   'team_ids', (select coalesce(jsonb_agg(a.team_id), '[]'::jsonb) from answers a
                                where a.question_id = q.id and a.is_team_lock and (a.payload->>'choice')::int = o.i)
                 ) order by o.i), '[]'::jsonb)
            into v_extra
            from generate_series(0, jsonb_array_length(coalesce(q.payload->'options', '[]'::jsonb)) - 1) as o(i);
          v_q := v_q || jsonb_build_object('spread', v_extra);
        elsif r.type = 'closest_wins' then
          select coalesce(jsonb_agg(jsonb_build_object(
                   'value', (a.payload->>'value')::numeric,
                   'team_id', case when v_is_team then a.team_id end)
                 order by (a.payload->>'value')::numeric), '[]'::jsonb)
            into v_extra from answers a where a.question_id = q.id;
          v_q := v_q || jsonb_build_object('guesses', v_extra);
        end if;
      end if;
      if g.phase in ('reveal', 'leaderboard') then
        if v_is_team then
          select coalesce(jsonb_agg(jsonb_build_object(
                   'team_id', t.id, 'points', coalesce(a.points, ev.pts, 0), 'correct', coalesce(a.correct, false),
                   'answered', a.id is not null, 'by_name', x.name,
                   'stake', (select wg.amount from wagers wg where wg.team_id = t.id and wg.round_id = r.id)
                 ) order by t.sort), '[]'::jsonb)
            into v_results
            from teams t
            left join answers a on a.question_id = q.id and a.team_id = t.id and a.is_team_lock
            left join guests x on x.id = a.guest_id
            left join lateral (select sum(e.points)::int as pts from score_events e
                                where e.question_id = q.id and e.team_id = t.id and e.reason = 'wager') ev on true
            where t.game_id = g.id;
        else
          select coalesce(jsonb_agg(jsonb_build_object(
                   'team_id', t.id,
                   'points', coalesce((select sum(e.points) from score_events e
                                       where e.question_id = q.id and e.team_id = t.id and e.guest_id is null), 0)
                 ) order by t.sort), '[]'::jsonb)
            into v_results from teams t where t.game_id = g.id;
        end if;
        v_q := v_q || jsonb_build_object(
          'correct', q.correct,
          'results', v_results,
          'top', (select coalesce(jsonb_agg(jsonb_build_object('guest_id', z.guest_id, 'name', z.name, 'points', z.points)
                                           order by z.points desc, z.elapsed_ms), '[]'::jsonb)
                  from (select a.guest_id, x.name, a.points, a.elapsed_ms
                        from answers a join guests x on x.id = a.guest_id
                        where a.question_id = q.id and a.points > 0 and not a.is_team_lock
                        order by a.points desc, a.elapsed_ms limit 3) z));
        if r.type = 'closest_wins' then
          select coalesce(jsonb_agg(jsonb_build_object(
                   'name', z.name, 'team_id', z.team_id, 'value', z.val, 'points', z.points)
                 order by z.diff, z.name), '[]'::jsonb)
            into v_extra
            from (select case when v_is_team then coalesce(t.name, x.name) else x.name end as name, a.team_id,
                         (a.payload->>'value')::numeric as val, a.points,
                         abs((a.payload->>'value')::numeric - (q.correct #>> '{}')::numeric) as diff
                    from answers a
                    join guests x on x.id = a.guest_id
                    left join teams t on t.id = a.team_id
                   where a.question_id = q.id
                   order by diff, x.name limit 8) z;
          v_q := v_q || jsonb_build_object('ranking', v_extra);
        elsif r.type = 'who_in_room' then
          select coalesce(jsonb_agg(jsonb_build_object('guest_id', z.gid, 'name', z.name, 'count', z.c)
                                    order by z.c desc, z.name), '[]'::jsonb)
            into v_extra
            from (select x.id as gid, x.name, count(*) as c
                    from answers a join guests x on x.id = (a.payload->>'guest_id')::uuid
                   where a.question_id = q.id
                   group by x.id, x.name order by count(*) desc, x.name limit 6) z;
          v_q := v_q || jsonb_build_object('tally', v_extra);
        end if;
      end if;
      s := s || jsonb_build_object('question', v_q);
    end if;
  end if;
  if g.phase = 'bee' and g.bee is not null then
    v_bee := jsonb_build_object(
      'turn', g.bee->'turn', 'total', g.bee->'total', 'stage', g.bee->>'stage',
      'team_id', g.bee->'team_id', 'speller_id', g.bee->'speller_id',
      'speller_name', (select x.name from guests x where x.id = (g.bee->>'speller_id')::uuid),
      'difficulty', g.bee->'difficulty');
    if g.bee->>'stage' = 'judged' then
      select * into w from spelling_words where id = (g.bee->>'word_id')::uuid;
      v_bee := v_bee || jsonb_build_object('word', w.word, 'correct', g.bee->'correct',
                                           'points', g.bee->'points', 'team_points', g.bee->'team_points');
    end if;
    s := s || jsonb_build_object('bee', v_bee);
  end if;
  if g.phase = 'awards' then
    s := s || jsonb_build_object('awards', private.build_awards(g.id));
  end if;
  update game_state
     set state = s, version = version + 1, updated_at = clock_timestamp()
   where game_id = g.id;
end $$;
create or replace function private.open_question(p_game uuid, p_question uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare q questions; v_start timestamptz := clock_timestamp();
begin
  select * into q from questions where id = p_question;
  update questions set status = 'open', opened_at = v_start where id = q.id;
  update games
     set phase = 'question_open', round_id = q.round_id, question_id = q.id,
         q_started_at = v_start, q_ends_at = v_start + make_interval(secs => q.time_limit),
         step = step + 1
   where id = p_game;
end $$;
create or replace function private.close_question(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; q questions; r rounds; v_max numeric; v_mult numeric;
begin
  select * into g from games where id = p_game;
  if g.phase <> 'question_open' then return; end if;
  select * into q from questions where id = g.question_id;
  select * into r from rounds where id = q.round_id;
  if r.type = 'who_in_room' then
    with tally as (
      select a.payload->>'guest_id' as gid, count(*) as c from answers a where a.question_id = q.id group by 1
    ), top as (
      select gid from tally where c = (select max(c) from tally)
    )
    update answers a
       set correct = (a.payload->>'guest_id') in (select gid from top),
           points = case when (a.payload->>'guest_id') in (select gid from top)
                         then (g.config->'who_in_room'->>'points')::int else 0 end
     where a.question_id = q.id;
    update questions
       set correct = (select coalesce(jsonb_agg(z.gid), '[]'::jsonb)
                        from (select a.payload->>'guest_id' as gid from answers a
                               where a.question_id = q.id and a.correct group by 1) z)
     where id = q.id;
  elsif r.type = 'closest_wins' then
    v_max := (g.config->'closest_wins'->>'max')::numeric;
    with d as (
      select a.id, abs((a.payload->>'value')::numeric - (q.correct #>> '{}')::numeric) as diff
        from answers a where a.question_id = q.id
    ), rk as (
      select d.id, rank() over (order by d.diff) as pos, count(*) over () as n from d
    )
    update answers a
       set correct = (rk.pos = 1),
           points = case when rk.n = 1 then v_max::int
                         else round(v_max * (rk.n - rk.pos)::numeric / (rk.n - 1))::int end
      from rk where a.id = rk.id;
  elsif r.type = 'final_wager' then
    update answers a
       set points = case when a.correct then coalesce(wg.amount, 0) else -coalesce(wg.amount, 0) end
      from answers a2
      left join wagers wg on wg.team_id = a2.team_id and wg.round_id = r.id
     where a.id = a2.id and a2.question_id = q.id;
    insert into score_events (game_id, team_id, question_id, round_id, points, reason)
    select g.id, wg.team_id, q.id, r.id, -wg.amount, 'wager'
      from wagers wg
     where wg.round_id = r.id and wg.amount > 0
       and not exists (select 1 from answers a where a.question_id = q.id and a.team_id = wg.team_id and a.is_team_lock);
  end if;
  if r.mode = 'team' then
    insert into score_events (game_id, team_id, question_id, round_id, points, reason)
    select g.id, a.team_id, q.id, r.id, a.points, 'question'
      from answers a
     where a.question_id = q.id and a.is_team_lock and a.team_id is not null and a.points <> 0;
  else
    insert into score_events (game_id, guest_id, question_id, round_id, points, reason)
    select g.id, a.guest_id, q.id, r.id, a.points, 'question'
      from answers a
     where a.question_id = q.id and a.points <> 0;
    insert into score_events (game_id, team_id, question_id, round_id, points, reason)
    select g.id, z.team_id, q.id, r.id, z.avg_points, 'question_average'
      from (select x.team_id, round(sum(coalesce(a.points, 0))::numeric / count(*))::int as avg_points
              from guests x
              left join answers a on a.question_id = q.id and a.guest_id = x.id
             where x.game_id = g.id and x.present and x.team_id is not null
               and x.claimed_at <= g.q_started_at
             group by x.team_id) z
     where z.avg_points <> 0;
  end if;
  if r.type <> 'final_wager' then
    v_mult := coalesce((g.config->'joker'->>'multiplier')::numeric, 2);
    insert into score_events (game_id, team_id, question_id, round_id, points, reason)
    select g.id, e.team_id, q.id, r.id, round(sum(e.points) * (v_mult - 1))::int, 'joker'
      from score_events e
      join jokers j on j.team_id = e.team_id and j.round_id = r.id
     where e.question_id = q.id and e.team_id is not null
     group by e.team_id
    having round(sum(e.points) * (v_mult - 1)) <> 0;
  end if;
  update questions set status = 'closed' where id = q.id;
  update games set phase = 'question_closed', step = step + 1 where id = g.id;
end $$;;

-- migration 20261202114207 functions_2_teams_and_readers
create or replace function private.advance_after(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_seq int := -1; v_ord int; v_next uuid;
begin
  select * into g from games where id = p_game;
  if g.question_id is not null then
    select seq into v_seq from questions where id = g.question_id;
  end if;
  select id into v_next from questions
   where round_id = g.round_id and seq > coalesce(v_seq, -1) order by seq limit 1;
  if v_next is not null then
    perform private.open_question(p_game, v_next);
    return;
  end if;
  select ord into v_ord from rounds where id = g.round_id;
  select id into v_next from rounds
   where game_id = p_game and ord > coalesce(v_ord, -1) order by ord limit 1;
  if v_next is not null then
    update games set phase = 'round_intro', round_id = v_next, question_id = null,
                     q_started_at = null, q_ends_at = null, step = step + 1
     where id = p_game;
    return;
  end if;
  perform private.snapshot_leaderboard(p_game);
  update games set phase = 'awards', question_id = null, q_started_at = null, q_ends_at = null,
                   step = step + 1
   where id = p_game;
end $$;
create or replace function private.auto_assign(p_guest uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare gu guests; v_team uuid;
begin
  select * into gu from guests where id = p_guest;
  if gu.team_id is not null then return; end if;
  select t.id into v_team
    from teams t
   where t.game_id = gu.game_id
   order by exists (select 1 from keep_apart k
                      join guests o on o.id = case when k.guest_a = gu.id then k.guest_b else k.guest_a end
                     where gu.id in (k.guest_a, k.guest_b) and o.team_id = t.id),
            (select count(*) from guests m where m.team_id = t.id and m.present),
            (select count(*) from guests m where m.team_id = t.id),
            random()
   limit 1;
  if v_team is not null then
    update guests set team_id = v_team where id = gu.id;
  end if;
end $$;
create or replace function private.shuffle_teams(p_game uuid, p_count integer, p_present_only boolean)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_palette text[] := array['#e23d4f','#f2c14e','#6fc3df','#f4f1e8','#f08a4b','#b98ee6','#5fd0a6','#f283b6'];
  v_names   text[] := array['Team Holly','Team Tinsel','Team Comet','Team Pudding','Team Bauble','Team Cracker','Team Mistletoe','Team Blitzen'];
  v_team_ids uuid[]; v_ids uuid[];
  n int; k int; v_base int; v_extra int; v_at_ceil int;
  v_sizes int[]; m jsonb; v_ok boolean := false;
  v_attempt int; x uuid; t int; v_best int; v_pick int[]; v_choice int; i int;
  v_failed jsonb;
begin
  k := greatest(2, least(8, coalesce(p_count, 4)));
  if (select count(*) from teams where game_id = p_game) <> k then
    delete from teams where game_id = p_game;
    insert into teams (game_id, name, colour, sort)
    select p_game, v_names[i2], v_palette[i2], i2 from generate_series(1, k) i2;
  end if;
  select array_agg(id order by sort) into v_team_ids from teams where game_id = p_game;
  update guests set team_id = null where game_id = p_game;
  select count(*) into n from guests where game_id = p_game and (present or not p_present_only);
  if n = 0 then return '[]'::jsonb; end if;
  v_base := n / k; v_extra := n % k;
  for v_attempt in 1..400 loop
    select array_agg(x2.id order by x2.deg desc, random()) into v_ids
      from (select gu.id,
                   (select count(*) from keep_apart ka where gu.id in (ka.guest_a, ka.guest_b)) as deg
              from guests gu
             where gu.game_id = p_game and (gu.present or not p_present_only)) x2;
    m := '{}'::jsonb; v_sizes := array_fill(0, array[k]); v_at_ceil := 0; v_ok := true;
    foreach x in array v_ids loop
      v_best := null; v_pick := '{}';
      for t in 1..k loop
        continue when v_sizes[t] > v_base
                   or (v_sizes[t] = v_base and (v_extra = 0 or v_at_ceil >= v_extra));
        continue when exists (
          select 1 from keep_apart ka
           where ka.game_id = p_game
             and ((ka.guest_a = x and m->>(ka.guest_b::text) = t::text)
               or (ka.guest_b = x and m->>(ka.guest_a::text) = t::text)));
        if v_best is null or v_sizes[t] < v_best then
          v_best := v_sizes[t]; v_pick := array[t];
        elsif v_sizes[t] = v_best then
          v_pick := v_pick || t;
        end if;
      end loop;
      if v_best is null then v_ok := false; exit; end if;
      v_choice := v_pick[1 + floor(random() * array_length(v_pick, 1))::int];
      m := m || jsonb_build_object(x::text, v_choice);
      v_sizes[v_choice] := v_sizes[v_choice] + 1;
      if v_sizes[v_choice] = v_base + 1 then v_at_ceil := v_at_ceil + 1; end if;
    end loop;
    exit when v_ok;
  end loop;
  if not v_ok then
    m := '{}'::jsonb; i := 0;
    foreach x in array v_ids loop
      m := m || jsonb_build_object(x::text, (i % k) + 1);
      i := i + 1;
    end loop;
  end if;
  update guests gu set team_id = v_team_ids[(m->>(gu.id::text))::int]
   where gu.game_id = p_game and m ? gu.id::text;
  select coalesce(jsonb_agg(jsonb_build_array(a.name, b.name)), '[]'::jsonb) into v_failed
    from keep_apart ka
    join guests a on a.id = ka.guest_a
    join guests b on b.id = ka.guest_b
   where ka.game_id = p_game and a.team_id is not null and a.team_id = b.team_id;
  return v_failed;
end $$;
create or replace function private.tick(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  select * into g from games where id = p_game;
  if g.phase = 'question_open' and clock_timestamp() > g.q_ends_at + interval '300 milliseconds' then
    select * into g from games where id = p_game for update;
    if g.phase = 'question_open' and clock_timestamp() > g.q_ends_at + interval '300 milliseconds' then
      perform private.close_question(p_game);
      perform private.refresh_state(p_game);
    end if;
  end if;
end $$;
create or replace function private.me_state(p_game uuid, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; r rounds; me jsonb; a answers; v_by text; v_team boolean; v_score int; v_pct numeric;
begin
  if p_token is null or p_token = '' then return null; end if;
  select * into g from games where id = p_game;
  select * into gu from guests where game_id = p_game and device_token = p_token;
  if not found then return null; end if;
  me := jsonb_build_object('guest_id', gu.id, 'name', gu.name, 'team_id', gu.team_id,
                           'answer', null, 'result', null, 'eligible', true, 'wager', null,
                           'joker_available', gu.team_id is not null
                             and not exists (select 1 from teams t where t.id = gu.team_id and t.joker_used));
  if g.round_id is not null then
    select * into r from rounds where id = g.round_id;
    if r.type = 'final_wager' and gu.team_id is not null then
      v_score := private.team_score(gu.team_id);
      v_pct := coalesce((g.config->'final_wager'->>'max_stake_pct')::numeric, 50);
      me := me || jsonb_build_object('wager', jsonb_build_object(
        'max', floor(greatest(0, v_score) * v_pct / 100)::int,
        'score', v_score,
        'amount', (select wg.amount from wagers wg where wg.team_id = gu.team_id and wg.round_id = r.id)));
    end if;
  end if;
  if g.question_id is not null then
    v_team := r.mode = 'team';
    me := me || jsonb_build_object('eligible',
      gu.claimed_at <= g.q_started_at and (not v_team or gu.team_id is not null));
    if v_team then
      select * into a from answers where question_id = g.question_id and team_id = gu.team_id and is_team_lock;
    else
      select * into a from answers where question_id = g.question_id and guest_id = gu.id;
    end if;
    if found then
      select name into v_by from guests where id = a.guest_id;
      me := me || jsonb_build_object('answer', jsonb_build_object(
        'payload', a.payload, 'by_name', v_by, 'by_me', a.guest_id = gu.id));
      if g.phase in ('reveal', 'leaderboard') then
        me := me || jsonb_build_object('result', jsonb_build_object('correct', a.correct, 'points', a.points));
      end if;
    elsif g.phase in ('reveal', 'leaderboard') then
      me := me || jsonb_build_object('result', jsonb_build_object('correct', false,
        'points', case when r.type = 'final_wager'
                       then -coalesce((select wg.amount from wagers wg where wg.team_id = gu.team_id and wg.round_id = r.id), 0)
                       else 0 end));
    end if;
  end if;
  return me;
end $$;
create or replace function public.get_state(p_code text, p_token text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_game uuid; v_state jsonb;
begin
  select id into v_game from games where join_code = upper(trim(p_code));
  if v_game is null then raise exception 'Game not found.'; end if;
  perform private.tick(v_game);
  select state into v_state from game_state where game_id = v_game;
  return jsonb_build_object(
    'state', v_state,
    'server_ms', private.ms(clock_timestamp()),
    'me', private.me_state(v_game, p_token));
end $$;
create or replace function private.host_state(p_game uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; q questions; r rounds; nq questions; w spelling_words; h jsonb; v_seq int := -1; v_waiting jsonb;
begin
  select * into g from games where id = p_game;
  h := jsonb_build_object(
    'guests', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', x.id, 'name', x.name, 'team_id', x.team_id,
                 'claimed', x.device_token is not null, 'present', x.present) order by lower(x.name)), '[]'::jsonb)
               from guests x where x.game_id = g.id),
    'missing', (select count(*) from guests x where x.game_id = g.id and x.device_token is null),
    'keep_apart', (select coalesce(jsonb_agg(jsonb_build_object(
                     'a', k.guest_a, 'b', k.guest_b,
                     'violated', exists (select 1 from guests ga join guests gb on gb.id = k.guest_b
                                          where ga.id = k.guest_a and ga.team_id is not null
                                            and ga.team_id = gb.team_id))), '[]'::jsonb)
                   from keep_apart k where k.game_id = g.id),
    'rounds', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', x.id, 'title', x.title, 'type', x.type, 'mode', x.mode,
                 'questions', (select count(*) from questions y where y.round_id = x.id),
                 'words', (select count(*) from spelling_words y where y.round_id = x.id)) order by x.ord), '[]'::jsonb)
               from rounds x where x.game_id = g.id),
    'shuffle_note', g.shuffle_note,
    'config', g.config,
    'question', null, 'next', null, 'bee', null, 'wagers', null);
  if g.question_id is not null then
    select * into q from questions where id = g.question_id;
    select * into r from rounds where id = q.round_id;
    v_seq := q.seq;
    if r.mode = 'team' then
      select coalesce(jsonb_agg(t.name order by t.sort), '[]'::jsonb) into v_waiting
        from teams t
       where t.game_id = g.id
         and exists (select 1 from guests x where x.team_id = t.id and x.present and x.claimed_at <= g.q_started_at)
         and not exists (select 1 from answers a where a.question_id = q.id and a.team_id = t.id and a.is_team_lock);
    else
      select coalesce(jsonb_agg(x.name order by lower(x.name)), '[]'::jsonb) into v_waiting
        from guests x
       where x.game_id = g.id and x.present and x.claimed_at <= g.q_started_at
         and not exists (select 1 from answers a where a.question_id = q.id and a.guest_id = x.id);
    end if;
    h := h || jsonb_build_object('question', jsonb_build_object(
      'id', q.id, 'kind', r.type, 'prompt', q.prompt, 'options', coalesce(q.payload->'options', '[]'::jsonb),
      'correct', q.correct, 'unit', q.payload->'unit',
      'host_notes', q.host_notes, 'voided', q.voided, 'waiting', v_waiting));
  end if;
  if g.phase = 'bee' and g.bee is not null then
    select * into w from spelling_words where id = (g.bee->>'word_id')::uuid;
    h := h || jsonb_build_object('bee', jsonb_build_object(
      'word', w.word, 'definition', w.definition, 'sentence', w.sentence, 'pronunciation', w.pronunciation,
      'remaining', (select jsonb_build_object(
                      'easy',   count(*) filter (where difficulty = 'easy'   and not used),
                      'medium', count(*) filter (where difficulty = 'medium' and not used),
                      'hard',   count(*) filter (where difficulty = 'hard'   and not used))
                    from spelling_words where round_id = g.round_id),
      'points', g.config->'spelling_bee',
      'candidates', (select coalesce(jsonb_agg(jsonb_build_object(
                       'id', x.id, 'name', x.name, 'spelled', (g.bee->'spelled') ? x.id::text)
                       order by lower(x.name)), '[]'::jsonb)
                     from guests x where x.team_id = (g.bee->>'team_id')::uuid and x.present)));
  end if;
  if g.round_id is not null then
    select * into r from rounds where id = g.round_id;
    if r.type = 'final_wager' then
      h := h || jsonb_build_object('wagers', (
        select coalesce(jsonb_agg(jsonb_build_object('team_id', t.id, 'name', t.name,
                 'amount', (select wg.amount from wagers wg where wg.team_id = t.id and wg.round_id = r.id))
                 order by t.sort), '[]'::jsonb)
          from teams t where t.game_id = g.id));
    end if;
    select * into nq from questions where round_id = g.round_id and seq > v_seq order by seq limit 1;
    if found and g.phase <> 'bee' then
      h := h || jsonb_build_object('next', jsonb_build_object('kind', 'question', 'prompt', nq.prompt,
        'audio_cue', coalesce((nq.payload->>'audio_cue')::boolean, false), 'host_notes', nq.host_notes));
    elsif g.phase = 'round_intro' and r.type = 'spelling_bee' then
      h := h || jsonb_build_object('next', jsonb_build_object('kind', 'bee'));
    else
      select * into r from rounds
       where game_id = g.id and ord > (select ord from rounds where id = g.round_id) order by ord limit 1;
      if found then
        h := h || jsonb_build_object('next', jsonb_build_object('kind', 'round', 'title', r.title, 'mode', r.mode, 'type', r.type));
      else
        h := h || jsonb_build_object('next', jsonb_build_object('kind', 'awards'));
      end if;
    end if;
  end if;
  return jsonb_build_object(
    'state', (select state from game_state where game_id = g.id),
    'server_ms', private.ms(clock_timestamp()),
    'host', h);
end $$;
create or replace function public.host_get_state(p_code text, p_secret text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret, false);
  perform private.tick(g.id);
  return private.host_state(g.id);
end $$;;

-- migration 20261202114258 functions_3_player_and_host_actions
create or replace function public.claim_name(p_code text, p_guest uuid, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; n int;
begin
  if p_token is null or length(p_token) < 16 or length(p_token) > 100 then
    raise exception 'Bad device token.';
  end if;
  select * into g from games where join_code = upper(trim(p_code));
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if found then
    if gu.id = p_guest then return public.get_state(p_code, p_token); end if;
    raise exception 'This phone is already playing as %. Ask the host to release it first.', gu.name;
  end if;
  update guests set device_token = p_token, present = true, claimed_at = clock_timestamp()
   where id = p_guest and game_id = g.id and device_token is null;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'That name has just been taken. Pick yours, or ask the host.'; end if;
  if exists (select 1 from teams where game_id = g.id) then
    perform private.auto_assign(p_guest);
  end if;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;
create or replace function public.release_my_claim(p_code text, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  select * into g from games where join_code = upper(trim(p_code));
  if not found then raise exception 'Game not found.'; end if;
  if g.phase <> 'lobby' then raise exception 'The game has started. Ask the host to release your name.'; end if;
  update guests set device_token = null, present = false, claimed_at = null
   where game_id = g.id and device_token = p_token;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, null);
end $$;
create or replace function public.set_team_name(p_code text, p_token text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; v_name text := left(trim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), 24);
begin
  select * into g from games where join_code = upper(trim(p_code));
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found or gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  if g.phase <> 'teams' then raise exception 'Team names are locked once the quiz starts.'; end if;
  if length(v_name) < 2 then raise exception 'That name is too short.'; end if;
  update teams set name = v_name where id = gu.team_id;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;
create or replace function public.submit_answer(p_code text, p_token text, p_question uuid, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_now timestamptz := clock_timestamp();
  g games; gu guests; q questions; r rounds;
  v_team boolean; v_choice int; v_correct boolean; v_elapsed int; v_points int := 0;
  v_payload jsonb; v_answered int; v_expected int;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found then raise exception 'Pick your name first.'; end if;
  if g.phase <> 'question_open' or g.question_id is distinct from p_question
     or v_now > g.q_ends_at + interval '250 milliseconds' then
    return public.get_state(p_code, p_token);
  end if;
  if gu.claimed_at > g.q_started_at then
    raise exception 'You joined mid-question. You are in from the next one.';
  end if;
  select * into q from questions where id = g.question_id;
  select * into r from rounds where id = q.round_id;
  v_team := r.mode = 'team';
  if v_team and gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  if p_payload is null then raise exception 'Bad answer.'; end if;
  v_elapsed := greatest(0, least(q.time_limit * 1000,
                 round(extract(epoch from (v_now - g.q_started_at)) * 1000)))::int;
  if private.is_mc(r.type) then
    if jsonb_typeof(p_payload->'choice') is distinct from 'number' then raise exception 'Bad answer.'; end if;
    v_choice := (p_payload->>'choice')::int;
    if v_choice < 0 or v_choice >= jsonb_array_length(q.payload->'options') then
      raise exception 'Bad answer.';
    end if;
    v_correct := v_choice = (q.correct #>> '{}')::int;
    v_payload := jsonb_build_object('choice', v_choice);
    v_points := case r.type
      when 'picture_reveal' then private.score_picture(g.config, v_correct, v_elapsed, q.time_limit)
      when 'final_wager' then 0
      else private.score_mc(g.config, v_correct, v_elapsed, q.time_limit) end;
  elsif r.type = 'who_in_room' then
    if not exists (select 1 from guests x where x.game_id = g.id and x.present
                    and x.id::text = p_payload->>'guest_id') then
      raise exception 'Pick someone who is here.';
    end if;
    v_payload := jsonb_build_object('guest_id', p_payload->>'guest_id');
  elsif r.type = 'closest_wins' then
    if jsonb_typeof(p_payload->'value') is distinct from 'number' then raise exception 'Enter a number.'; end if;
    v_payload := jsonb_build_object('value', p_payload->'value');
  else
    raise exception 'This round is not answered on phones.';
  end if;
  insert into answers (question_id, guest_id, team_id, is_team_lock, payload, submitted_at, elapsed_ms, correct, points)
  values (q.id, gu.id, gu.team_id, v_team, v_payload, v_now, v_elapsed, v_correct, v_points)
  on conflict do nothing;
  if v_team then
    select count(*) into v_answered from answers where question_id = q.id and is_team_lock;
    select count(distinct x.team_id) into v_expected from guests x
     where x.game_id = g.id and x.present and x.team_id is not null and x.claimed_at <= g.q_started_at;
  else
    select count(*) into v_answered from answers where question_id = q.id;
    select count(*) into v_expected from guests x
     where x.game_id = g.id and x.present and x.claimed_at <= g.q_started_at;
  end if;
  if v_expected > 0 and v_answered >= v_expected then
    perform private.close_question(g.id);
  end if;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;
create or replace function public.host_advance(p_code text, p_secret text, p_expected_step integer, p_action text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; r rounds; v_next uuid;
begin
  g := private.host_game(p_code, p_secret);
  if g.step <> p_expected_step then
    return private.host_state(g.id) || jsonb_build_object('stale', true);
  end if;
  if p_action = 'close' then
    perform private.close_question(g.id);
  elsif p_action = 'next' then
    case g.phase
      when 'lobby' then
        if not exists (select 1 from teams where game_id = g.id) then
          update games set shuffle_note = private.shuffle_teams(g.id, (g.config->>'team_count')::int, false)
           where id = g.id;
        end if;
        update games set phase = 'teams', step = step + 1 where id = g.id;
      when 'teams' then
        select id into v_next from rounds where game_id = g.id order by ord limit 1;
        if v_next is null then raise exception 'Import some questions first.'; end if;
        perform private.auto_assign(x.id) from guests x where x.game_id = g.id and x.present and x.team_id is null;
        perform private.snapshot_leaderboard(g.id);
        update games set phase = 'round_intro', round_id = v_next, question_id = null, step = step + 1
         where id = g.id;
      when 'round_intro' then
        select * into r from rounds where id = g.round_id;
        if r.type = 'spelling_bee' then
          perform private.bee_start(g.id);
        else
          perform private.advance_after(g.id);
        end if;
      when 'question_open' then
        perform private.close_question(g.id);
      when 'question_closed' then
        perform private.snapshot_leaderboard(g.id);
        update games set phase = 'reveal', step = step + 1 where id = g.id;
      when 'reveal' then
        update games set phase = 'leaderboard', step = step + 1 where id = g.id;
      when 'leaderboard' then
        perform private.advance_after(g.id);
      when 'bee' then
        if g.bee->>'stage' <> 'judged' then raise exception 'Judge the spelling first.'; end if;
        if (g.bee->>'turn')::int >= (g.bee->>'total')::int then
          perform private.bee_finish(g.id);
        else
          update games set bee = bee || jsonb_build_object('turn', (bee->>'turn')::int + 1), step = step + 1
           where id = g.id;
          perform private.bee_pick(g.id);
        end if;
      else
        null;
    end case;
  elsif p_action = 'skip' then
    case g.phase
      when 'round_intro' then
        select id into v_next from rounds
         where game_id = g.id and ord > (select ord from rounds where id = g.round_id) order by ord limit 1;
        if v_next is not null then
          update games set round_id = v_next, step = step + 1 where id = g.id;
        else
          perform private.snapshot_leaderboard(g.id);
          update games set phase = 'awards', step = step + 1 where id = g.id;
        end if;
      when 'question_open' then
        delete from answers where question_id = g.question_id;
        update questions set status = 'skipped' where id = g.question_id;
        perform private.advance_after(g.id);
      when 'question_closed', 'reveal', 'leaderboard' then
        perform private.snapshot_leaderboard(g.id);
        perform private.advance_after(g.id);
      when 'bee' then
        perform private.bee_finish(g.id);
      else
        null;
    end case;
  else
    raise exception 'Unknown action.';
  end if;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_shuffle(p_code text, p_secret text, p_team_count integer, p_present_only boolean default false)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_failed jsonb;
begin
  g := private.host_game(p_code, p_secret);
  if g.phase not in ('lobby', 'teams') then
    raise exception 'Teams can only be shuffled before the quiz starts. Move people by hand instead.';
  end if;
  v_failed := private.shuffle_teams(g.id, p_team_count, coalesce(p_present_only, false));
  update games
     set shuffle_note = v_failed,
         config = jsonb_set(config, '{team_count}', to_jsonb(greatest(2, least(8, coalesce(p_team_count, 4))))),
         phase = 'teams',
         step = step + (case when phase = 'lobby' then 1 else 0 end)
   where id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_move_guest(p_code text, p_secret text, p_guest uuid, p_team uuid)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  if p_team is not null and not exists (select 1 from teams where id = p_team and game_id = g.id) then
    raise exception 'No such team.';
  end if;
  update guests set team_id = p_team where id = p_guest and game_id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_rename_team(p_code text, p_secret text, p_team uuid, p_name text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_name text := left(trim(coalesce(p_name, '')), 24);
begin
  g := private.host_game(p_code, p_secret);
  if length(v_name) < 1 then raise exception 'Name is empty.'; end if;
  update teams set name = v_name where id = p_team and game_id = g.id;
  perform private.snapshot_leaderboard(g.id);
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_add_guests(p_code text, p_secret text, p_names text[])
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_id uuid; v_name text;
begin
  g := private.host_game(p_code, p_secret);
  foreach v_name in array coalesce(p_names, '{}') loop
    v_name := left(trim(regexp_replace(coalesce(v_name, ''), '\s+', ' ', 'g')), 30);
    continue when v_name = '';
    insert into guests (game_id, name) values (g.id, v_name)
    on conflict do nothing
    returning id into v_id;
  end loop;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_remove_guest(p_code text, p_secret text, p_guest uuid)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  if exists (select 1 from answers where guest_id = p_guest)
     or exists (select 1 from score_events where guest_id = p_guest) then
    raise exception 'This guest has already played, so they cannot be removed. Release their name instead.';
  end if;
  delete from guests where id = p_guest and game_id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_release_claim(p_code text, p_secret text, p_guest uuid)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  update guests set device_token = null, present = false where id = p_guest and game_id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_set_keep_apart(p_code text, p_secret text, p_a uuid, p_b uuid, p_on boolean)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_a uuid := least(p_a, p_b); v_b uuid := greatest(p_a, p_b);
begin
  g := private.host_game(p_code, p_secret);
  if p_a = p_b then raise exception 'Pick two different people.'; end if;
  if (select count(*) from guests where game_id = g.id and id in (p_a, p_b)) <> 2 then
    raise exception 'No such guest.';
  end if;
  if p_on then
    insert into keep_apart (game_id, guest_a, guest_b) values (g.id, v_a, v_b) on conflict do nothing;
  else
    delete from keep_apart where guest_a = v_a and guest_b = v_b;
  end if;
  return private.host_state(g.id);
end $$;
create or replace function public.host_void_question(p_code text, p_secret text, p_question uuid)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  if not exists (select 1 from questions where id = p_question and game_id = g.id) then
    raise exception 'No such question.';
  end if;
  if g.phase = 'question_open' and g.question_id = p_question then
    raise exception 'Close or skip the question first.';
  end if;
  delete from score_events where question_id = p_question;
  update questions set voided = true where id = p_question;
  if g.phase not in ('question_open', 'question_closed') then
    perform private.snapshot_leaderboard(g.id);
  end if;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;;

-- migration 20261202114354 functions_4_import_export_awards
create or replace function public.host_adjust_score(p_code text, p_secret text, p_team uuid, p_guest uuid, p_points integer, p_reason text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  if (p_team is null) = (p_guest is null) then raise exception 'Pick a team or a player.'; end if;
  if coalesce(p_points, 0) = 0 then raise exception 'Points cannot be zero.'; end if;
  if p_team is not null and not exists (select 1 from teams where id = p_team and game_id = g.id) then
    raise exception 'No such team.';
  end if;
  if p_guest is not null and not exists (select 1 from guests where id = p_guest and game_id = g.id) then
    raise exception 'No such guest.';
  end if;
  insert into score_events (game_id, team_id, guest_id, points, reason)
  values (g.id, p_team, p_guest, p_points, 'adjust: ' || left(coalesce(nullif(trim(p_reason), ''), 'host adjustment'), 80));
  if g.phase not in ('question_open', 'question_closed') then
    perform private.snapshot_leaderboard(g.id);
  end if;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_import_questions(p_code text, p_secret text, p_data jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; v_round jsonb; v_q jsonb; v_word jsonb; v_round_id uuid;
  v_ord int := 0; v_seq int := 0; v_qn int; v_words int := 0; v_wn int;
  v_type text; v_mode text; v_nopts int; v_correct int; v_limit int; v_diff text;
  v_payload jsonb; v_answer jsonb; v_cfg jsonb;
begin
  g := private.host_game(p_code, p_secret);
  if g.phase not in ('lobby', 'teams') then
    raise exception 'The quiz is under way. Reset the game before importing questions.';
  end if;
  if jsonb_typeof(p_data->'rounds') is distinct from 'array' then
    raise exception 'questions.json needs a top-level "rounds" array.';
  end if;
  delete from rounds where game_id = g.id;
  update teams set joker_used = false where game_id = g.id;
  for v_round in select * from jsonb_array_elements(p_data->'rounds') loop
    v_ord := v_ord + 1;
    v_type := coalesce(v_round->>'type', 'multiple_choice');
    if v_type not in ('multiple_choice', 'music', 'picture_reveal', 'who_in_room', 'closest_wins', 'spelling_bee', 'final_wager') then
      raise exception 'Round %: unknown type "%".', v_ord, v_type;
    end if;
    v_mode := coalesce(v_round->>'mode', case when v_type = 'who_in_room' then 'solo' else 'team' end);
    if v_type = 'spelling_bee' then v_mode := 'team'; end if;
    if v_mode not in ('team', 'solo') then
      raise exception 'Round %: mode must be "team" or "solo".', v_ord;
    end if;
    if v_type = 'who_in_room' and v_mode <> 'solo' then
      raise exception 'Round %: "who in this room" is always solo.', v_ord;
    end if;
    if v_type = 'final_wager' and v_mode <> 'team' then
      raise exception 'Round %: the final wager is always a team round.', v_ord;
    end if;
    if coalesce(trim(v_round->>'title'), '') = '' then
      raise exception 'Round % needs a title.', v_ord;
    end if;
    v_cfg := coalesce(v_round->'config', '{}'::jsonb);
    if v_round ? 'category' then v_cfg := v_cfg || jsonb_build_object('category', v_round->'category'); end if;
    insert into rounds (game_id, ord, title, type, mode, config)
    values (g.id, v_ord, trim(v_round->>'title'), v_type, v_mode, v_cfg)
    returning id into v_round_id;
    if v_type = 'spelling_bee' then
      v_wn := 0;
      foreach v_diff in array array['easy', 'medium', 'hard'] loop
        for v_word in select * from jsonb_array_elements(coalesce(v_round->'words'->v_diff, '[]'::jsonb)) loop
          if coalesce(trim(v_word->>'word'), '') = '' then
            raise exception 'Round %: a % spelling word is missing its "word".', v_ord, v_diff;
          end if;
          insert into spelling_words (round_id, difficulty, word, definition, sentence, pronunciation)
          values (v_round_id, v_diff, trim(v_word->>'word'), v_word->>'definition', v_word->>'sentence', v_word->>'pronunciation');
          v_wn := v_wn + 1;
        end loop;
      end loop;
      if v_wn = 0 then raise exception 'Round %: the spelling bee has no words.', v_ord; end if;
      v_words := v_words + v_wn;
      continue;
    end if;
    v_qn := 0;
    for v_q in select * from jsonb_array_elements(coalesce(v_round->'questions', '[]'::jsonb)) loop
      v_qn := v_qn + 1; v_seq := v_seq + 1;
      if coalesce(trim(v_q->>'prompt'), '') = '' then
        raise exception 'Round %, question %: missing prompt.', v_ord, v_qn;
      end if;
      v_payload := '{}'::jsonb; v_answer := null;
      if private.is_mc(v_type) then
        if jsonb_typeof(v_q->'options') is distinct from 'array' then
          raise exception 'Round %, question %: needs an "options" array.', v_ord, v_qn;
        end if;
        v_nopts := jsonb_array_length(v_q->'options');
        if v_nopts < 2 or v_nopts > 6 then
          raise exception 'Round %, question %: needs between 2 and 6 options.', v_ord, v_qn;
        end if;
        if jsonb_typeof(v_q->'correct') is distinct from 'number' then
          raise exception 'Round %, question %: "correct" must be the option number, counting from 0.', v_ord, v_qn;
        end if;
        v_correct := (v_q->>'correct')::int;
        if v_correct < 0 or v_correct >= v_nopts then
          raise exception 'Round %, question %: "correct" is % but options run 0 to %.', v_ord, v_qn, v_correct, v_nopts - 1;
        end if;
        if v_type = 'picture_reveal' and coalesce(v_q->>'image', '') = '' then
          raise exception 'Round %, question %: a picture question needs an "image".', v_ord, v_qn;
        end if;
        v_answer := to_jsonb(v_correct);
        v_payload := jsonb_build_object('options', v_q->'options',
                       'audio_cue', v_type = 'music' or coalesce((v_q->>'audio_cue')::boolean, false))
                     || case when v_q ? 'image' then jsonb_build_object('image', v_q->'image') else '{}'::jsonb end;
      elsif v_type = 'closest_wins' then
        if jsonb_typeof(v_q->'answer') is distinct from 'number' then
          raise exception 'Round %, question %: "answer" must be a number.', v_ord, v_qn;
        end if;
        v_answer := v_q->'answer';
        if v_q ? 'unit' then v_payload := jsonb_build_object('unit', v_q->'unit'); end if;
      end if;
      v_limit := coalesce((v_q->>'time_limit')::int, case when v_type = 'closest_wins' then 30 else 20 end);
      if v_limit < 3 or v_limit > 600 then
        raise exception 'Round %, question %: time_limit must be between 3 and 600 seconds.', v_ord, v_qn;
      end if;
      insert into questions (game_id, round_id, seq, prompt, payload, correct, time_limit, host_notes)
      values (g.id, v_round_id, v_seq, trim(v_q->>'prompt'), v_payload, v_answer, v_limit,
              nullif(trim(coalesce(v_q->>'host_notes', '')), ''));
    end loop;
    if v_qn = 0 then raise exception 'Round % has no questions.', v_ord; end if;
    if v_type = 'final_wager' and v_qn <> 1 then
      raise exception 'Round %: the final wager needs exactly one question.', v_ord;
    end if;
  end loop;
  update games set round_id = null, question_id = null, bee = null where id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id) || jsonb_build_object('imported',
    jsonb_build_object('rounds', v_ord, 'questions', v_seq, 'words', v_words));
end $$;
create or replace function public.host_reset_game(p_code text, p_secret text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  delete from answers where question_id in (select id from questions where game_id = g.id);
  delete from score_events where game_id = g.id;
  delete from jokers where team_id in (select id from teams where game_id = g.id);
  delete from wagers where team_id in (select id from teams where game_id = g.id);
  update spelling_words set used = false where round_id in (select id from rounds where game_id = g.id);
  update questions q set status = 'pending', voided = false, opened_at = null,
         correct = case when (select type from rounds r where r.id = q.round_id) = 'who_in_room' then null else q.correct end
   where q.game_id = g.id;
  update teams set joker_used = false where game_id = g.id;
  update games set phase = 'lobby', round_id = null, question_id = null, q_started_at = null, q_ends_at = null,
                   bee = null, leaderboard = '{"teams":[],"players":[]}'::jsonb, step = step + 1
   where id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.host_export(p_code text, p_secret text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret, false);
  return jsonb_build_object(
    'config', g.config,
    'questions', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', q.id, 'seq', q.seq, 'prompt', q.prompt, 'correct', q.correct, 'time_limit', q.time_limit,
        'status', q.status, 'voided', q.voided, 'opened_ms', private.ms(q.opened_at),
        'round_id', q.round_id, 'type', r.type, 'mode', r.mode) order by q.seq), '[]'::jsonb)
      from questions q join rounds r on r.id = q.round_id where q.game_id = g.id),
    'guests', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', x.id, 'name', x.name, 'team_id', x.team_id, 'present', x.present,
        'claimed_ms', private.ms(x.claimed_at)) order by lower(x.name)), '[]'::jsonb)
      from guests x where x.game_id = g.id),
    'teams', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.sort), '[]'::jsonb)
      from teams t where t.game_id = g.id),
    'jokers', (select coalesce(jsonb_agg(jsonb_build_object('team_id', j.team_id, 'round_id', j.round_id)), '[]'::jsonb)
      from jokers j join teams t on t.id = j.team_id where t.game_id = g.id),
    'wagers', (select coalesce(jsonb_agg(jsonb_build_object('team_id', wg.team_id, 'round_id', wg.round_id, 'amount', wg.amount)), '[]'::jsonb)
      from wagers wg join teams t on t.id = wg.team_id where t.game_id = g.id),
    'answers', (select coalesce(jsonb_agg(jsonb_build_object(
        'question_id', a.question_id, 'guest_id', a.guest_id, 'team_id', a.team_id,
        'is_team_lock', a.is_team_lock, 'payload', a.payload, 'elapsed_ms', a.elapsed_ms,
        'correct', a.correct, 'points', a.points) order by a.submitted_at), '[]'::jsonb)
      from answers a join questions q on q.id = a.question_id where q.game_id = g.id),
    'score_events', (select coalesce(jsonb_agg(jsonb_build_object(
        'guest_id', e.guest_id, 'team_id', e.team_id, 'question_id', e.question_id, 'round_id', e.round_id,
        'points', e.points, 'reason', e.reason) order by e.created_at), '[]'::jsonb)
      from score_events e where e.game_id = g.id),
    'team_totals', (select coalesce(jsonb_object_agg(t.id, private.team_score(t.id)), '{}'::jsonb)
      from teams t where t.game_id = g.id),
    'player_totals', (select coalesce(jsonb_object_agg(x.id, coalesce(
        (select sum(e.points) from score_events e where e.guest_id = x.id), 0)), '{}'::jsonb)
      from guests x where x.game_id = g.id));
end $$;
create or replace function private.score_picture(p_cfg jsonb, p_correct boolean, p_elapsed_ms integer, p_limit_s integer)
returns integer language sql immutable set search_path = '' as $$
  select case when not coalesce(p_correct, false) then 0 else
    round((p_cfg->'picture_reveal'->>'max')::numeric
          - ((p_cfg->'picture_reveal'->>'max')::numeric - (p_cfg->'picture_reveal'->>'min')::numeric)
            * least(1, p_elapsed_ms::numeric / (p_limit_s * 1000)))::int
  end
$$;
create or replace function private.is_mc(p_type text) returns boolean
language sql immutable set search_path = '' as $$
  select p_type in ('multiple_choice', 'music', 'picture_reveal', 'final_wager')
$$;
create or replace function private.team_score(p_team uuid) returns integer
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(sum(points), 0)::int from score_events where team_id = p_team
$$;
create or replace function private.build_awards(p_game uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v jsonb := '[]'::jsonb; rec record;
begin
  select x.name, round(avg(a.elapsed_ms))::int as ms, count(*) as n into rec
    from answers a
    join questions q on q.id = a.question_id
    join rounds r on r.id = q.round_id
    join guests x on x.id = a.guest_id
   where q.game_id = p_game and not q.voided and private.is_mc(r.type) and a.correct is true
   group by x.id, x.name having count(*) >= 2
   order by avg(a.elapsed_ms) limit 1;
  if found then
    v := v || jsonb_build_object('key', 'fastest', 'title', 'Fastest finger', 'name', rec.name,
      'detail', to_char(rec.ms / 1000.0, 'FM990.0') || 's on average across ' || rec.n || ' correct answers');
  end if;
  select x.name, round(avg(a.elapsed_ms))::int as ms, count(*) as n into rec
    from answers a
    join questions q on q.id = a.question_id
    join rounds r on r.id = q.round_id
    join guests x on x.id = a.guest_id
   where q.game_id = p_game and not q.voided and private.is_mc(r.type) and a.correct is false
   group by x.id, x.name having count(*) >= 2
   order by avg(a.elapsed_ms) limit 1;
  if found then
    v := v || jsonb_build_object('key', 'confident', 'title', 'Most confidently wrong', 'name', rec.name,
      'detail', rec.n || ' wrong answers in ' || to_char(rec.ms / 1000.0, 'FM990.0') || 's on average');
  end if;
  select x.name, sum(e.points)::int as pts into rec
    from score_events e join guests x on x.id = e.guest_id
   where e.game_id = p_game and e.reason = 'spelling'
   group by x.id, x.name having sum(e.points) > 0
   order by sum(e.points) desc, x.name limit 1;
  if found then
    v := v || jsonb_build_object('key', 'spelling', 'title', 'Spelling champion', 'name', rec.name,
      'detail', rec.pts || ' points at the bee');
  end if;
  select x.name, count(*) as n into rec
    from answers a
    join questions q on q.id = a.question_id
    join rounds r on r.id = q.round_id
    join guests x on x.id = (a.payload->>'guest_id')::uuid
   where q.game_id = p_game and r.type = 'who_in_room' and not q.voided
   group by x.id, x.name
   order by count(*) desc, x.name limit 1;
  if found then
    v := v || jsonb_build_object('key', 'voted', 'title', 'Most talked about', 'name', rec.name,
      'detail', rec.n || ' votes across the "who in this room" round');
  end if;
  return v;
end $$;
create or replace function private.bee_pick(p_game uuid, p_avoid uuid default null) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; b jsonb; v_teams uuid[]; v_team uuid; v_sp uuid;
begin
  select * into g from games where id = p_game;
  b := g.bee;
  select array_agg(id order by sort) into v_teams from teams where game_id = p_game;
  if v_teams is null then raise exception 'There are no teams yet.'; end if;
  v_team := v_teams[1 + ((b->>'turn')::int - 1) % array_length(v_teams, 1)];
  select x.id into v_sp from guests x
   where x.team_id = v_team and x.present and not (b->'spelled') ? x.id::text
     and x.id is distinct from p_avoid
   order by random() limit 1;
  if v_sp is null then
    select x.id into v_sp from guests x
     where x.team_id = v_team and x.present and x.id is distinct from p_avoid
     order by random() limit 1;
  end if;
  if v_sp is null then
    select x.id into v_sp from guests x where x.team_id = v_team and x.present order by random() limit 1;
  end if;
  update games
     set bee = b || jsonb_build_object('team_id', v_team, 'speller_id', v_sp, 'stage', 'speller',
                                       'difficulty', null, 'word_id', null, 'correct', null,
                                       'points', 0, 'team_points', 0)
   where id = p_game;
end $$;;

-- migration 20261202114431 functions_5_bee_joker_wager_grants
create or replace function private.bee_start(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; r rounds; v_per int; v_teams int;
begin
  select * into g from games where id = p_game;
  select * into r from rounds where id = g.round_id;
  select count(*) into v_teams from teams where game_id = p_game;
  v_per := greatest(1, coalesce((r.config->>'spellers_per_team')::int,
                                (g.config->'spelling_bee'->>'spellers_per_team')::int, 2));
  update games
     set phase = 'bee', question_id = null, q_started_at = null, q_ends_at = null,
         bee = jsonb_build_object('turn', 1, 'total', v_teams * v_per, 'spelled', '[]'::jsonb),
         step = step + 1
   where id = p_game;
  perform private.bee_pick(p_game);
end $$;
create or replace function private.bee_word(p_round uuid, p_difficulty text) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_id uuid;
begin
  select id into v_id from spelling_words
   where round_id = p_round and difficulty = p_difficulty and not used
   order by random() limit 1;
  if v_id is null then raise exception 'No % words left. Pick another difficulty.', p_difficulty; end if;
  update spelling_words set used = true where id = v_id;
  return v_id;
end $$;
create or replace function private.bee_finish(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform private.snapshot_leaderboard(p_game);
  update games set phase = 'leaderboard', bee = null, question_id = null, step = step + 1 where id = p_game;
end $$;
create or replace function public.host_bee(p_code text, p_secret text, p_expected_step integer, p_action text, p_arg text default null)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; b jsonb; v_stage text; gu guests; v_word uuid; v_points int; v_team_points int;
  v_ok boolean; v_mult numeric; v_speller uuid; v_team uuid;
begin
  g := private.host_game(p_code, p_secret);
  if g.phase <> 'bee' or g.bee is null then raise exception 'The spelling bee is not running.'; end if;
  if g.step <> p_expected_step then
    return private.host_state(g.id) || jsonb_build_object('stale', true);
  end if;
  b := g.bee;
  v_stage := b->>'stage';
  if p_action = 'reroll' then
    if v_stage <> 'speller' then raise exception 'Too late to change the speller.'; end if;
    perform private.bee_pick(g.id, (b->>'speller_id')::uuid);
  elsif p_action = 'pick' then
    if v_stage <> 'speller' then raise exception 'Too late to change the speller.'; end if;
    select * into gu from guests where id = p_arg::uuid and game_id = g.id;
    if not found or gu.team_id is null then raise exception 'That guest is not on a team.'; end if;
    update games set bee = b || jsonb_build_object('speller_id', gu.id, 'team_id', gu.team_id) where id = g.id;
  elsif p_action = 'difficulty' then
    if v_stage <> 'speller' then raise exception 'The difficulty is already chosen.'; end if;
    if b->>'speller_id' is null then raise exception 'Pick a speller first.'; end if;
    if p_arg not in ('easy', 'medium', 'hard') then raise exception 'Unknown difficulty.'; end if;
    v_word := private.bee_word(g.round_id, p_arg);
    update games
       set bee = b || jsonb_build_object('difficulty', p_arg, 'word_id', v_word, 'stage', 'spelling'),
           step = step + 1
     where id = g.id;
  elsif p_action = 'new_word' then
    if v_stage <> 'spelling' then raise exception 'There is no word to swap.'; end if;
    v_word := private.bee_word(g.round_id, b->>'difficulty');
    update games set bee = b || jsonb_build_object('word_id', v_word) where id = g.id;
  elsif p_action in ('correct', 'incorrect') then
    if v_stage <> 'spelling' then raise exception 'There is no spelling to judge.'; end if;
    v_ok := p_action = 'correct';
    v_speller := (b->>'speller_id')::uuid;
    v_team := (b->>'team_id')::uuid;
    v_points := case when v_ok then (g.config->'spelling_bee'->>(b->>'difficulty'))::int else 0 end;
    v_team_points := v_points;
    if v_points <> 0 then
      insert into score_events (game_id, guest_id, team_id, round_id, points, reason)
      values (g.id, v_speller, v_team, g.round_id, v_points, 'spelling');
      if exists (select 1 from jokers j where j.team_id = v_team and j.round_id = g.round_id) then
        v_mult := coalesce((g.config->'joker'->>'multiplier')::numeric, 2);
        insert into score_events (game_id, team_id, round_id, points, reason)
        values (g.id, v_team, g.round_id, round(v_points * (v_mult - 1))::int, 'joker');
        v_team_points := round(v_points * v_mult)::int;
      end if;
    end if;
    update games
       set bee = b || jsonb_build_object('stage', 'judged', 'correct', v_ok, 'points', v_points,
                                         'team_points', v_team_points,
                                         'spelled', (b->'spelled') || to_jsonb(v_speller::text)),
           step = step + 1
     where id = g.id;
    perform private.snapshot_leaderboard(g.id);
  else
    raise exception 'Unknown action.';
  end if;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;
create or replace function public.play_joker(p_code text, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; r rounds; n int;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found or gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  if g.phase <> 'round_intro' then raise exception 'Jokers can only be played while a round is being introduced.'; end if;
  select * into r from rounds where id = g.round_id;
  if r.type = 'final_wager' then raise exception 'No jokers on the final wager.'; end if;
  update teams set joker_used = true where id = gu.team_id and not joker_used;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Your team has already played its joker.'; end if;
  insert into jokers (team_id, round_id) values (gu.team_id, r.id);
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;
create or replace function public.set_wager(p_code text, p_token text, p_amount integer) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; r rounds; v_max int;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found or gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  select * into r from rounds where id = g.round_id;
  if g.phase <> 'round_intro' or r.type is distinct from 'final_wager' then
    raise exception 'Stakes are closed.';
  end if;
  v_max := floor(greatest(0, private.team_score(gu.team_id))
                 * coalesce((g.config->'final_wager'->>'max_stake_pct')::numeric, 50) / 100)::int;
  if p_amount is null or p_amount < 0 or p_amount > v_max then
    raise exception 'Your stake must be between 0 and %.', v_max;
  end if;
  insert into wagers (team_id, round_id, amount) values (gu.team_id, r.id, p_amount)
  on conflict (team_id, round_id) do update set amount = excluded.amount;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;
create or replace function public.admin_create_game(p_code text, p_secret text) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_id uuid; v_salt text := replace(gen_random_uuid()::text, '-', ''); v_code text := upper(trim(p_code));
begin
  if v_code !~ '^[A-Z0-9]{3,12}$' then raise exception 'Join code must be 3 to 12 letters or digits.'; end if;
  if length(coalesce(p_secret, '')) < 6 then raise exception 'Host secret must be at least 6 characters.'; end if;
  insert into games (join_code, host_salt, host_secret_hash, config)
  values (v_code, v_salt, private.hash_secret(v_salt, p_secret), private.default_config())
  on conflict (join_code) do update
    set host_salt = excluded.host_salt, host_secret_hash = excluded.host_secret_hash
  returning id into v_id;
  insert into game_state (game_id, join_code) values (v_id, v_code) on conflict do nothing;
  perform private.refresh_state(v_id);
  return v_id;
end $$;
revoke execute on all functions in schema private from public, anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function
  public.get_state(text, text),
  public.claim_name(text, uuid, text),
  public.release_my_claim(text, text),
  public.set_team_name(text, text, text),
  public.submit_answer(text, text, uuid, jsonb),
  public.host_get_state(text, text),
  public.host_advance(text, text, integer, text),
  public.host_shuffle(text, text, integer, boolean),
  public.host_move_guest(text, text, uuid, uuid),
  public.host_rename_team(text, text, uuid, text),
  public.host_add_guests(text, text, text[]),
  public.host_remove_guest(text, text, uuid),
  public.host_release_claim(text, text, uuid),
  public.host_set_keep_apart(text, text, uuid, uuid, boolean),
  public.host_void_question(text, text, uuid),
  public.host_adjust_score(text, text, uuid, uuid, integer, text),
  public.host_import_questions(text, text, jsonb),
  public.host_reset_game(text, text),
  public.host_export(text, text),
  public.host_bee(text, text, integer, text, text),
  public.play_joker(text, text),
  public.set_wager(text, text, integer)
to anon, authenticated;
grant execute on function public.admin_create_game(text, text) to service_role;;

-- migration 20261202145602 knockout_1_schema_and_helpers
alter table public.games drop constraint games_phase_check;
alter table public.games add constraint games_phase_check
  check (phase in ('lobby','teams','round_intro','question_open','question_closed',
                   'reveal','leaderboard','bee','ko','awards'));
alter table public.games add column ko jsonb;   -- live knockout state (word id stays server-side)

create table public.ko_words (
  id            uuid primary key default gen_random_uuid(),
  round_id      uuid not null references public.rounds(id) on delete cascade,
  tier          integer not null check (tier between 1 and 5),
  ord           integer not null,
  word          text not null,
  accept        text[] not null default '{}',   -- other spellings to mark right
  pronunciation text,
  definition    text,
  sentence      text,
  used          boolean not null default false
);
create index ko_words_round_idx on public.ko_words(round_id, tier);

create table public.ko_players (
  round_id    uuid not null references public.rounds(id) on delete cascade,
  guest_id    uuid not null references public.guests(id) on delete cascade,
  lives       integer not null,
  out_word    integer,                          -- the heat they went out on
  redeemed    boolean not null default false,   -- has used their steal
  friend_used boolean not null default false,
  primary key (round_id, guest_id)
);
create index ko_players_guest_idx on public.ko_players(guest_id);

create table public.ko_entries (
  word_id      uuid not null references public.ko_words(id) on delete cascade,
  guest_id     uuid not null references public.guests(id) on delete cascade,
  entry        text not null,
  submitted_at timestamptz not null,
  correct      boolean,
  primary key (word_id, guest_id)
);
create index ko_entries_guest_idx on public.ko_entries(guest_id);

alter table public.ko_words   enable row level security;
alter table public.ko_players enable row level security;
alter table public.ko_entries enable row level security;
revoke all on public.ko_words, public.ko_players, public.ko_entries from anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- Round settings: defaults, overridden by the round's own "config".
create function private.ko_cfg(p_round uuid) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'lives', 2,
    'time_limit', 25,               -- seconds to type a heat word
    'typeoff_time_limit', 40,
    'tier_words', '[1,2,2,2]'::jsonb, -- heats per tier before moving up; tier 5 after that
    'max_words', 10,                -- heats before a type-off settles it
    'steal_until_tier', 4,
    'points', '[200,300,400,500,600]'::jsonb,  -- per heat word spelled right, by tier
    'final_points', 500,            -- per word spelled aloud in the final
    'final_tiers', '[3,4,4,5,5]'::jsonb,       -- tier of each final word; then a type-off
    'champion', 1000,
    'runner_up', 500
  ) || coalesce((select r.config from rounds r where r.id = p_round), '{}'::jsonb)
$$;

-- Spellings are compared on letters only, ignoring case, spaces and hyphens.
create function private.ko_norm(p text) returns text
language sql immutable set search_path = '' as $$
  select lower(regexp_replace(coalesce(p, ''), '[^a-zA-Z]', '', 'g'))
$$;

-- Edit distance, for "closest spelling wins".
create function private.ko_lev(a text, b text) returns integer
language plpgsql immutable set search_path = '' as $$
declare la int := length(a); lb int := length(b); prev int[]; cur int[]; c int;
begin
  if la = 0 then return lb; end if;
  if lb = 0 then return la; end if;
  prev := array(select generate_series(0, lb));
  for i in 1..la loop
    cur := array[i];
    for j in 1..lb loop
      c := case when substr(a, i, 1) = substr(b, j, 1) then 0 else 1 end;
      cur := cur || least(prev[j + 1] + 1, cur[j] + 1, prev[j] + c);
    end loop;
    prev := cur;
  end loop;
  return prev[lb + 1];
end $$;

create function private.ko_tier(p_cfg jsonb, p_n integer) returns integer
language plpgsql immutable set search_path = '' as $$
declare v_sum int := 0; v_tier int := 0; v text;
begin
  for v in select jsonb_array_elements_text(p_cfg->'tier_words') loop
    v_tier := v_tier + 1;
    v_sum := v_sum + v::int;
    if p_n <= v_sum then return least(v_tier, 5); end if;
  end loop;
  return least(v_tier + 1, 5);
end $$;

-- An unused word from the tier (the nearest tier if that one has run dry).
-- Tiers 1 to 4 come out at random. Tier 5 comes out in list order, or from the
-- end of the list for a type-off, so the showpiece words are kept for last.
create function private.ko_pick(p_round uuid, p_tier integer, p_from_end boolean default false) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_id uuid;
begin
  select id into v_id from ko_words
   where round_id = p_round and not used
   order by abs(tier - p_tier), tier desc,
            case when tier = 5 then (case when p_from_end then -ord else ord end) end,
            random()
   limit 1;
  if v_id is null then raise exception 'The word list has run out. End the bee from the remote.'; end if;
  update ko_words set used = true where id = v_id;
  return v_id;
end $$;

create function private.ko_origin() returns text
language sql volatile set search_path = '' as $$
  select (array[
    'Late Latin, via your nan''s group chat.',
    'Old French, from a menu nobody could read.',
    'Ancient Greek, for "you should have studied".',
    'Middle English, back when spelling was optional.',
    'Old Norse, shouted from a longboat.',
    'Australian, shortened from a much longer word.',
    'Unknown. It was found written on a pub wall in 1840.',
    'Germanic, from two words welded together against their will.',
    'Italian, and it is always said with the hands.',
    'Latin, from "panicus", meaning to go blank on stage.'
  ])[1 + floor(random() * 10)::int]
$$;

revoke execute on all functions in schema private from public, anon, authenticated;;

-- migration 20261202145647 knockout_2_round_flow
-- Lines up the next word and shows "listen" on the TV. Nobody can type yet.
create function private.ko_next_word(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; k jsonb; cfg jsonb; v_n int; v_tier int; v_word uuid;
begin
  select * into g from games where id = p_game;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  v_n := coalesce((k->>'n')::int, 0) + 1;
  if k->>'mode' = 'typeoff' then
    v_tier := 5;
    v_word := private.ko_pick(g.round_id, 5, true);
  else
    v_tier := private.ko_tier(cfg, v_n);
    v_word := private.ko_pick(g.round_id, v_tier);
  end if;
  select tier into v_tier from ko_words where id = v_word;
  update games
     set ko = (k - 'result' - 'started_ms' - 'ends_ms')
              || jsonb_build_object('stage', 'ready', 'n', v_n, 'tier', v_tier, 'word_id', v_word),
         step = step + 1
   where id = p_game;
end $$;

create function private.ko_start(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; cfg jsonb; v_count int;
begin
  select * into g from games where id = p_game;
  cfg := private.ko_cfg(g.round_id);
  delete from ko_entries where word_id in (select id from ko_words where round_id = g.round_id);
  delete from ko_players where round_id = g.round_id;
  insert into ko_players (round_id, guest_id, lives)
  select g.round_id, x.id, greatest(1, (cfg->>'lives')::int) from guests x where x.game_id = g.id and x.present;
  get diagnostics v_count = row_count;
  if v_count < 2 then raise exception 'The spelling bee needs at least two players who have joined.'; end if;
  update games
     set phase = 'ko', question_id = null, q_started_at = null, q_ends_at = null,
         ko = jsonb_build_object('mode', 'heat', 'n', 0)
   where id = p_game;
  perform private.ko_next_word(p_game);
end $$;

create function private.ko_open(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; cfg jsonb; v_now bigint := private.ms(clock_timestamp()); v_limit int;
begin
  select * into g from games where id = p_game;
  cfg := private.ko_cfg(g.round_id);
  v_limit := case when g.ko->>'mode' = 'typeoff' then (cfg->>'typeoff_time_limit')::int else (cfg->>'time_limit')::int end;
  update games
     set ko = ko || jsonb_build_object('stage', 'typing', 'started_ms', v_now, 'ends_ms', v_now + v_limit * 1000),
         step = step + 1
   where id = p_game;
end $$;

-- Marks the word everyone has just typed. Caller holds the game row lock.
-- Does nothing unless typing is open, so it is safe to call twice.
create function private.ko_close(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; k jsonb; cfg jsonb; w ko_words; v_ok text[]; v_n int; v_tier int;
  v_lost uuid[]; v_out uuid[]; v_back uuid; v_reinstated boolean := false; v_any_wrong boolean;
  v_points int; v_entries jsonb; v_fin uuid[]; v_champ uuid; v_second uuid;
begin
  select * into g from games where id = p_game;
  if g.phase <> 'ko' or g.ko->>'stage' is distinct from 'typing' then return; end if;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  select * into w from ko_words where id = (k->>'word_id')::uuid;
  v_ok := array(select private.ko_norm(x) from unnest(array[w.word] || w.accept) x);
  update ko_entries set correct = private.ko_norm(entry) = any(v_ok) where word_id = w.id;
  v_n := (k->>'n')::int;
  v_tier := (k->>'tier')::int;

  if k->>'mode' = 'typeoff' then
    -- Closest spelling wins; the earlier entry breaks a tie.
    v_fin := array(select jsonb_array_elements_text(k->'finalists')::uuid);
    with d as (
      select e.guest_id, e.submitted_at,
             (select min(private.ko_lev(private.ko_norm(e.entry), o)) from unnest(v_ok) o) as dist
        from ko_entries e where e.word_id = w.id and e.guest_id = any(v_fin)
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'guest_id', x.id, 'entry', e.entry, 'correct', coalesce(e.correct, false), 'dist', d.dist)
             order by d.dist nulls last, d.submitted_at nulls last, lower(x.name)), '[]'::jsonb)
      into v_entries
      from guests x
      left join ko_entries e on e.word_id = w.id and e.guest_id = x.id
      left join d on d.guest_id = x.id
     where x.id = any(v_fin);
    if v_entries->0->>'dist' is not null then
      v_champ := (v_entries->0->>'guest_id')::uuid;
      v_second := (v_entries->1->>'guest_id')::uuid;
    end if;
    update games
       set ko = k || jsonb_build_object('stage', 'result',
                  'result', jsonb_build_object('word', w.word, 'entries', v_entries, 'champion', v_champ),
                  'champion', v_champ, 'runner_up', v_second, 'how', 'typeoff'),
           step = step + 1
     where id = p_game;
    return;
  end if;

  v_any_wrong := exists (
    select 1 from ko_players p
     where p.round_id = g.round_id and p.lives > 0
       and not exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = p.guest_id and e.correct));

  with upd as (
    update ko_players p
       set lives = p.lives - 1, out_word = case when p.lives - 1 = 0 then v_n end
     where p.round_id = g.round_id and p.lives > 0
       and not exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = p.guest_id and e.correct)
    returning p.guest_id, p.lives
  )
  select coalesce(array_agg(guest_id), '{}'), coalesce(array_agg(guest_id) filter (where lives = 0), '{}')
    into v_lost, v_out from upd;

  -- The steal: the fastest knocked-out player to get it right, when someone still in did not.
  if v_any_wrong and v_tier <= (cfg->>'steal_until_tier')::int then
    select p.guest_id into v_back
      from ko_players p
      join ko_entries e on e.word_id = w.id and e.guest_id = p.guest_id and e.correct
     where p.round_id = g.round_id and p.lives = 0 and not p.redeemed and p.out_word < v_n
     order by e.submitted_at limit 1;
    if v_back is not null then
      update ko_players set lives = 1, out_word = null, redeemed = true
       where round_id = g.round_id and guest_id = v_back;
    end if;
  end if;

  -- If that word wiped out everybody left, they all come back in.
  if not exists (select 1 from ko_players p where p.round_id = g.round_id and p.lives > 0) then
    update ko_players set lives = 1, out_word = null where round_id = g.round_id and out_word = v_n;
    v_reinstated := true;
    v_out := '{}';
  end if;

  v_points := coalesce((cfg->'points'->>(v_tier - 1))::int, 0);
  if v_points <> 0 then
    insert into score_events (game_id, guest_id, round_id, points, reason)
    select g.id, p.guest_id, g.round_id, v_points, 'spelling'
      from ko_players p
     where p.round_id = g.round_id and p.lives > 0 and p.guest_id is distinct from v_back
       and exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = p.guest_id and e.correct);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'guest_id', p.guest_id, 'entry', e.entry, 'correct', coalesce(e.correct, false)) order by lower(x.name)), '[]'::jsonb)
    into v_entries
    from ko_players p
    join guests x on x.id = p.guest_id
    left join ko_entries e on e.word_id = w.id and e.guest_id = p.guest_id
   where p.round_id = g.round_id and (p.lives > 0 or p.guest_id = any(v_lost));

  update games
     set ko = k || jsonb_build_object('stage', 'result', 'result', jsonb_build_object(
                'word', w.word, 'lost', to_jsonb(v_lost), 'out', to_jsonb(v_out), 'back', v_back,
                'reinstated', v_reinstated, 'points', v_points, 'entries', v_entries)),
         step = step + 1
   where id = p_game;
end $$;

-- Gives the next final word to whoever did not go first on the last one.
create function private.ko_final_word(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; k jsonb; cfg jsonb; v_fn int; v_tier int; v_word uuid; v_first text;
begin
  select * into g from games where id = p_game;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  v_fn := coalesce((k->>'fn')::int, 0) + 1;
  v_tier := coalesce((cfg->'final_tiers'->>(v_fn - 1))::int, 5);
  v_word := private.ko_pick(g.round_id, v_tier);
  v_first := case when k->>'first' = k->'finalists'->>0 then k->'finalists'->>1 else k->'finalists'->>0 end;
  select tier into v_tier from ko_words where id = v_word;
  update games
     set ko = (k - 'result' - 'friend' - 'origin')
              || jsonb_build_object('stage', 'final', 'mode', 'final', 'fn', v_fn, 'tier', v_tier, 'word_id', v_word,
                                    'first', v_first, 'speller', v_first, 'attempt', 1),
         step = step + 1
   where id = p_game;
end $$;

create function private.ko_crown(p_game uuid, p_champion uuid, p_runner_up uuid, p_how text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; cfg jsonb;
begin
  select * into g from games where id = p_game;
  cfg := private.ko_cfg(g.round_id);
  insert into score_events (game_id, guest_id, round_id, points, reason)
  select g.id, z.id, g.round_id, z.pts, 'spelling'
    from (values (p_champion, (cfg->>'champion')::int), (p_runner_up, (cfg->>'runner_up')::int)) z(id, pts)
   where z.id is not null and z.pts <> 0;
  update games
     set ko = ko || jsonb_build_object('stage', 'champion', 'champion', p_champion, 'runner_up', p_runner_up, 'how', p_how),
         step = step + 1
   where id = p_game;
end $$;

-- Ends the round. Each team gets the average of what its players earned, so
-- team size does not matter, and a joker tops that up.
create function private.ko_finish(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_mult numeric;
begin
  select * into g from games where id = p_game;
  insert into score_events (game_id, team_id, round_id, points, reason)
  select g.id, z.team_id, g.round_id, z.avg_points, 'spelling_average'
    from (select x.team_id,
                 round(sum(coalesce((select sum(e.points) from score_events e
                                      where e.round_id = g.round_id and e.guest_id = x.id and e.reason = 'spelling'), 0))::numeric
                       / count(*))::int as avg_points
            from ko_players p join guests x on x.id = p.guest_id
           where p.round_id = g.round_id and x.team_id is not null
           group by x.team_id) z
   where z.avg_points <> 0;

  v_mult := coalesce((g.config->'joker'->>'multiplier')::numeric, 2);
  insert into score_events (game_id, team_id, round_id, points, reason)
  select g.id, e.team_id, g.round_id, round(e.points * (v_mult - 1))::int, 'joker'
    from score_events e
    join jokers j on j.team_id = e.team_id and j.round_id = g.round_id
   where e.round_id = g.round_id and e.reason = 'spelling_average'
     and round(e.points * (v_mult - 1)) <> 0;

  perform private.snapshot_leaderboard(p_game);
  update games set phase = 'leaderboard', ko = null, question_id = null, step = step + 1 where id = p_game;
end $$;

-- The big button on the remote.
create function private.ko_next(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; k jsonb; cfg jsonb; v_alive uuid[]; v_runner uuid;
begin
  select * into g from games where id = p_game;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  case k->>'stage'
    when 'ready' then
      perform private.ko_open(p_game);
    when 'typing' then
      perform private.ko_close(p_game);
    when 'result' then
      if k->>'mode' = 'typeoff' then
        if k->>'champion' is not null then
          perform private.ko_crown(p_game, (k->>'champion')::uuid, (k->>'runner_up')::uuid, 'typeoff');
        else
          perform private.ko_next_word(p_game);   -- nobody typed anything: go again
        end if;
        return;
      end if;
      v_alive := array(select p.guest_id from ko_players p where p.round_id = g.round_id and p.lives > 0 order by random());
      if cardinality(v_alive) = 1 then
        -- A runner-up only if exactly one player fell on the last word.
        if jsonb_array_length(k->'result'->'out') = 1 then v_runner := (k->'result'->'out'->>0)::uuid; end if;
        perform private.ko_crown(p_game, v_alive[1], v_runner, 'last_standing');
      elsif cardinality(v_alive) = 2 then
        update games set ko = k || jsonb_build_object('finalists', to_jsonb(v_alive), 'fn', 0, 'first', v_alive[2]::text)
         where id = p_game;
        perform private.ko_final_word(p_game);
      elsif (k->>'n')::int >= (cfg->>'max_words')::int then
        update games set ko = k || jsonb_build_object('mode', 'typeoff', 'finalists', to_jsonb(v_alive)) where id = p_game;
        perform private.ko_next_word(p_game);
      else
        perform private.ko_next_word(p_game);
      end if;
    when 'final' then
      raise exception 'Judge the spelling first.';
    when 'final_result' then
      if (k->>'fn')::int >= jsonb_array_length(cfg->'final_tiers') then
        update games set ko = k || jsonb_build_object('mode', 'typeoff') where id = p_game;
        perform private.ko_next_word(p_game);
      else
        perform private.ko_final_word(p_game);
      end if;
    when 'champion' then
      perform private.ko_finish(p_game);
    else
      null;
  end case;
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;;

-- migration 20261202145714 knockout_3_screens_and_wrappers
create function private.ko_public(p_game uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; k jsonb; cfg jsonb;
begin
  select * into g from games where id = p_game;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  return jsonb_build_object(
    'stage', k->>'stage', 'mode', k->>'mode', 'n', k->'n', 'tier', k->'tier',
    'lives_max', cfg->'lives', 'max_words', cfg->'max_words',
    'steal_open', k->>'mode' = 'heat' and (k->>'tier')::int <= (cfg->>'steal_until_tier')::int,
    'started_ms', k->'started_ms', 'ends_ms', k->'ends_ms',
    'players', (select coalesce(jsonb_agg(jsonb_build_object(
                  'id', x.id, 'name', x.name, 'team_id', x.team_id, 'lives', p.lives,
                  'redeemed', p.redeemed, 'friend_used', p.friend_used,
                  'locked', exists (select 1 from ko_entries e
                                     where e.word_id = (k->>'word_id')::uuid and e.guest_id = x.id))
                  order by lower(x.name)), '[]'::jsonb)
                from ko_players p join guests x on x.id = p.guest_id where p.round_id = g.round_id),
    'finalists', coalesce(k->'finalists', '[]'::jsonb),
    'speller_id', k->'speller', 'attempt', k->'attempt',
    'fn', k->'fn', 'fmax', jsonb_array_length(cfg->'final_tiers'),
    'friend', k->'friend', 'origin', k->'origin',
    -- The word only ever appears inside a result.
    'result', case when k->>'stage' in ('result', 'final_result', 'champion') then k->'result' end,
    'champion_id', k->'champion', 'runner_up_id', k->'runner_up', 'how', k->'how');
end $$;

create function private.ko_me(p_game uuid, p_guest uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; k jsonb; cfg jsonb; p ko_players; e ko_entries; w ko_words; v_player boolean; v_can boolean := false; v_friend jsonb;
begin
  select * into g from games where id = p_game;
  if g.phase <> 'ko' or g.ko is null then return null; end if;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  select * into p from ko_players where round_id = g.round_id and guest_id = p_guest;
  v_player := found;
  select * into e from ko_entries where word_id = (k->>'word_id')::uuid and guest_id = p_guest;
  if k->>'stage' = 'typing' and e.guest_id is null and v_player then
    if k->>'mode' = 'typeoff' then
      v_can := (k->'finalists') ? p_guest::text;
    else
      v_can := p.lives > 0
            or (not p.redeemed and (k->>'tier')::int <= (cfg->>'steal_until_tier')::int);
    end if;
  end if;
  -- The friend being phoned is the only player who is shown the word.
  if k->>'stage' = 'final' and k->'friend'->>'friend' = p_guest::text then
    select * into w from ko_words where id = (k->>'word_id')::uuid;
    v_friend := jsonb_build_object('word', w.word,
      'for_name', (select x.name from guests x where x.id = (k->'friend'->>'by')::uuid));
  end if;
  return jsonb_build_object('player', v_player, 'lives', coalesce(p.lives, 0), 'redeemed', coalesce(p.redeemed, false),
                            'can_type', v_can, 'entry', e.entry, 'friend_word', v_friend);
end $$;

create function private.ko_host(p_game uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; k jsonb; w ko_words;
begin
  select * into g from games where id = p_game;
  k := g.ko;
  select * into w from ko_words where id = (k->>'word_id')::uuid;
  return jsonb_build_object(
    'word', w.word, 'accept', to_jsonb(coalesce(w.accept, '{}')), 'pronunciation', w.pronunciation,
    'definition', w.definition, 'sentence', w.sentence,
    'words_left', (select count(*) from ko_words x where x.round_id = g.round_id and not x.used),
    'waiting', (select coalesce(jsonb_agg(x.name order by lower(x.name)), '[]'::jsonb)
                  from ko_players p join guests x on x.id = p.guest_id
                 where p.round_id = g.round_id
                   and case when k->>'mode' = 'typeoff' then (k->'finalists') ? x.id::text else p.lives > 0 end
                   and not exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = x.id)));
end $$;

-- ---------------------------------------------------------------------------
-- Wrappers around the existing internals
-- ---------------------------------------------------------------------------

alter function private.refresh_state(uuid) rename to refresh_state_base;
create function private.refresh_state(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  perform private.refresh_state_base(p_game);
  select * into g from games where id = p_game;
  if g.phase = 'ko' and g.ko is not null then
    update game_state set state = state || jsonb_build_object('ko', private.ko_public(p_game)) where game_id = p_game;
  end if;
end $$;

alter function private.me_state(uuid, text) rename to me_state_base;
create function private.me_state(p_game uuid, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare me jsonb;
begin
  me := private.me_state_base(p_game, p_token);
  if me is null then return null; end if;
  return me || jsonb_build_object('ko', private.ko_me(p_game, (me->>'guest_id')::uuid));
end $$;

alter function private.host_state(uuid) rename to host_state_base;
create function private.host_state(p_game uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; r rounds; h jsonb;
begin
  h := private.host_state_base(p_game);
  select * into g from games where id = p_game;
  h := jsonb_set(h, '{host,rounds}', (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', x.id, 'title', x.title, 'type', x.type, 'mode', x.mode,
             'questions', (select count(*) from questions y where y.round_id = x.id),
             'words', (select count(*) from spelling_words y where y.round_id = x.id)
                    + (select count(*) from ko_words y where y.round_id = x.id)) order by x.ord), '[]'::jsonb)
      from rounds x where x.game_id = g.id));
  if g.round_id is not null then
    select * into r from rounds where id = g.round_id;
    if g.phase = 'round_intro' and r.type = 'spelling_knockout' then
      h := jsonb_set(h, '{host,next}', jsonb_build_object('kind', 'bee'));
    end if;
  end if;
  if g.phase = 'ko' and g.ko is not null then
    h := jsonb_set(h, '{host,ko}', private.ko_host(p_game));
  end if;
  return h;
end $$;

alter function private.tick(uuid) rename to tick_base;
create function private.tick(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  perform private.tick_base(p_game);
  select * into g from games where id = p_game;
  if g.phase = 'ko' and g.ko->>'stage' = 'typing'
     and private.ms(clock_timestamp()) > (g.ko->>'ends_ms')::bigint + 300 then
    select * into g from games where id = p_game for update;
    if g.phase = 'ko' and g.ko->>'stage' = 'typing'
       and private.ms(clock_timestamp()) > (g.ko->>'ends_ms')::bigint + 300 then
      perform private.ko_close(p_game);
      perform private.refresh_state(p_game);
    end if;
  end if;
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;;

-- migration 20261202145759 knockout_4_entry_points_and_grants
alter function public.host_advance(text, text, integer, text) set schema private;
alter function private.host_advance(text, text, integer, text) rename to host_advance_base;
create function public.host_advance(p_code text, p_secret text, p_expected_step integer, p_action text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; r rounds;
begin
  g := private.host_game(p_code, p_secret);
  if g.round_id is not null then select * into r from rounds where id = g.round_id; end if;
  if not (g.phase = 'ko'
          or (g.phase = 'round_intro' and r.type is not distinct from 'spelling_knockout' and p_action = 'next')) then
    return private.host_advance_base(p_code, p_secret, p_expected_step, p_action);
  end if;
  if g.step <> p_expected_step then
    return private.host_state(g.id) || jsonb_build_object('stale', true);
  end if;

  if g.phase = 'round_intro' then
    perform private.ko_start(g.id);
  elsif p_action = 'next' then
    perform private.ko_next(g.id);
  elsif p_action = 'close' then
    perform private.ko_close(g.id);
  elsif p_action = 'skip' then
    perform private.ko_finish(g.id);
  else
    raise exception 'Unknown action.';
  end if;

  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;

-- Host controls that are not "next":
--   correct | wrong            judge the finalist who is spelling aloud
--   friend <guest id>          the speller phones a friend (once each)
--   origin                     show a made-up language of origin on the TV
--   swap                       discard the current word for another
--   typeoff                    settle the final with a type-off now
--   life_up | life_down <guest id>   fix a ruling between heats
create function public.host_ko(p_code text, p_secret text, p_expected_step integer, p_action text, p_arg text default null)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; k jsonb; cfg jsonb; w ko_words; gu guests; p ko_players;
  v_stage text; v_speller uuid; v_other uuid; v_word uuid; v_max int;
begin
  g := private.host_game(p_code, p_secret);
  if g.phase <> 'ko' or g.ko is null then raise exception 'The spelling bee is not running.'; end if;
  if g.step <> p_expected_step then
    return private.host_state(g.id) || jsonb_build_object('stale', true);
  end if;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  v_stage := k->>'stage';
  select * into w from ko_words where id = (k->>'word_id')::uuid;

  if p_action in ('correct', 'wrong') then
    if v_stage <> 'final' then raise exception 'There is no spelling to judge.'; end if;
    v_speller := (k->>'speller')::uuid;
    v_other := (case when k->'finalists'->>0 = v_speller::text then k->'finalists'->>1 else k->'finalists'->>0 end)::uuid;
    if p_action = 'correct' then
      if (cfg->>'final_points')::int <> 0 then
        insert into score_events (game_id, guest_id, round_id, points, reason)
        values (g.id, v_speller, g.round_id, (cfg->>'final_points')::int, 'spelling');
      end if;
      if (k->>'attempt')::int = 2 then
        -- They spelled the word the other finalist missed: that wins it.
        update games set ko = k || jsonb_build_object('result',
                 jsonb_build_object('word', w.word, 'outcome', 'won', 'by', v_speller)) where id = g.id;
        perform private.ko_crown(g.id, v_speller, v_other, 'spelled');
      else
        update games
           set ko = k || jsonb_build_object('stage', 'final_result', 'result',
                      jsonb_build_object('word', w.word, 'outcome', 'correct', 'by', v_speller)),
               step = step + 1
         where id = g.id;
      end if;
    elsif (k->>'attempt')::int = 1 then
      -- A miss: the other finalist gets the same word, unrevealed.
      update games
         set ko = (k - 'friend') || jsonb_build_object('attempt', 2, 'speller', v_other),
             step = step + 1
       where id = g.id;
    else
      update games
         set ko = k || jsonb_build_object('stage', 'final_result', 'result',
                    jsonb_build_object('word', w.word, 'outcome', 'both_wrong')),
             step = step + 1
       where id = g.id;
    end if;

  elsif p_action = 'friend' then
    if v_stage <> 'final' then raise exception 'Phone a friend is for the final.'; end if;
    v_speller := (k->>'speller')::uuid;
    select * into p from ko_players where round_id = g.round_id and guest_id = v_speller;
    if p.friend_used then raise exception 'They have already phoned a friend.'; end if;
    select * into gu from guests where id = p_arg::uuid and game_id = g.id;
    if not found then raise exception 'Pick who they are phoning.'; end if;
    if (k->'finalists') ? gu.id::text then raise exception 'They cannot phone the other finalist.'; end if;
    update ko_players set friend_used = true where round_id = g.round_id and guest_id = v_speller;
    update games set ko = k || jsonb_build_object('friend', jsonb_build_object('by', v_speller, 'friend', gu.id))
     where id = g.id;

  elsif p_action = 'origin' then
    if v_stage <> 'final' then raise exception 'Language of origin is for the final.'; end if;
    update games set ko = k || jsonb_build_object('origin', private.ko_origin()) where id = g.id;

  elsif p_action = 'swap' then
    if not (v_stage = 'ready' or (v_stage = 'final' and (k->>'attempt')::int = 1)) then
      raise exception 'Too late to swap this word.';
    end if;
    v_word := private.ko_pick(g.round_id, w.tier, k->>'mode' = 'typeoff');
    update games set ko = (k - 'friend' - 'origin') || jsonb_build_object('word_id', v_word,
             'tier', (select tier from ko_words where id = v_word)) where id = g.id;

  elsif p_action = 'typeoff' then
    if v_stage not in ('final', 'final_result') then raise exception 'A type-off settles the final.'; end if;
    update games set ko = (k - 'friend' - 'origin') || jsonb_build_object('mode', 'typeoff') where id = g.id;
    perform private.ko_next_word(g.id);

  elsif p_action in ('life_up', 'life_down') then
    if k->>'mode' <> 'heat' or v_stage not in ('ready', 'result') then
      raise exception 'Lives can be changed between words, before the final.';
    end if;
    v_max := greatest(1, (cfg->>'lives')::int);
    update ko_players
       set lives = case when p_action = 'life_up' then least(v_max, lives + 1) else greatest(0, lives - 1) end
     where round_id = g.round_id and guest_id = p_arg::uuid;
    if not found then raise exception 'That guest is not in the bee.'; end if;
    update ko_players set out_word = case when lives > 0 then null else coalesce(out_word, (k->>'n')::int) end
     where round_id = g.round_id and guest_id = p_arg::uuid;

  else
    raise exception 'Unknown action.';
  end if;

  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;

-- A player locks in their spelling of the current word.
create function public.ko_submit(p_code text, p_token text, p_text text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; k jsonb; v_me jsonb; v_text text := trim(coalesce(p_text, '')); v_all boolean;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found then raise exception 'This phone has not joined the game.'; end if;
  k := g.ko;
  if g.phase <> 'ko' or k->>'stage' is distinct from 'typing'
     or private.ms(clock_timestamp()) > (k->>'ends_ms')::bigint + 500 then
    raise exception 'Too late: typing has closed.';
  end if;
  if length(v_text) < 1 or length(v_text) > 60 then raise exception 'Type the word first.'; end if;
  if exists (select 1 from ko_entries where word_id = (k->>'word_id')::uuid and guest_id = gu.id) then
    raise exception 'You have already locked in.';
  end if;
  v_me := private.ko_me(g.id, gu.id);
  if not coalesce((v_me->>'can_type')::boolean, false) then raise exception 'You are not spelling this one.'; end if;

  insert into ko_entries (word_id, guest_id, entry, submitted_at)
  values ((k->>'word_id')::uuid, gu.id, v_text, clock_timestamp());

  -- Close as soon as everyone who is still in has locked in.
  v_all := not exists (
    select 1 from ko_players p
     where p.round_id = g.round_id
       and case when k->>'mode' = 'typeoff' then (k->'finalists') ? p.guest_id::text else p.lives > 0 end
       and not exists (select 1 from ko_entries e where e.word_id = (k->>'word_id')::uuid and e.guest_id = p.guest_id));
  if v_all then perform private.ko_close(g.id); end if;

  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

-- questions.json: a knockout round looks like
--   { "title": "...", "type": "spelling_knockout", "config": { ... },
--     "words": [ { "tier": 1, "word": "...", "accept": ["..."], "pronunciation": "...",
--                  "definition": "...", "sentence": "..." }, ... ] }
-- The original importer validates and loads everything else; a knockout round
-- goes through it as a stand-in bee round and is then swapped for the real thing.
alter function public.host_import_questions(text, text, jsonb) set schema private;
alter function private.host_import_questions(text, text, jsonb) rename to host_import_questions_base;
create function public.host_import_questions(p_code text, p_secret text, p_data jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; v_round jsonb; v_word jsonb; v_rounds jsonb := '[]'::jsonb; v_out jsonb;
  v_ord int := 0; v_i int; v_rid uuid; v_ko_rounds int := 0; v_words int := 0; v_accept text[];
begin
  g := private.host_game(p_code, p_secret);
  if jsonb_typeof(p_data->'rounds') is distinct from 'array' then
    return private.host_import_questions_base(p_code, p_secret, p_data);
  end if;

  for v_round in select * from jsonb_array_elements(p_data->'rounds') loop
    v_ord := v_ord + 1;
    if v_round->>'type' = 'spelling_knockout' then
      if jsonb_typeof(v_round->'words') is distinct from 'array' or jsonb_array_length(v_round->'words') < 5 then
        raise exception 'Round %: a knockout bee needs a "words" list of at least five words.', v_ord;
      end if;
      v_i := 0;
      for v_word in select * from jsonb_array_elements(v_round->'words') loop
        v_i := v_i + 1;
        if coalesce(trim(v_word->>'word'), '') = '' then
          raise exception 'Round %, word %: missing its "word".', v_ord, v_i;
        end if;
        if jsonb_typeof(v_word->'tier') is distinct from 'number' or (v_word->>'tier')::numeric not in (1, 2, 3, 4, 5) then
          raise exception 'Round %, word % (%): "tier" must be a number from 1 (easy) to 5 (impossible).', v_ord, v_i, v_word->>'word';
        end if;
      end loop;
      v_rounds := v_rounds || jsonb_build_array(jsonb_build_object(
        'title', v_round->'title', 'type', 'spelling_bee', 'config', coalesce(v_round->'config', '{}'::jsonb),
        'words', jsonb_build_object('easy', jsonb_build_array(jsonb_build_object('word', 'stand-in')))));
    else
      v_rounds := v_rounds || jsonb_build_array(v_round);
    end if;
  end loop;

  v_out := private.host_import_questions_base(p_code, p_secret, jsonb_build_object('rounds', v_rounds));

  v_ord := 0;
  for v_round in select * from jsonb_array_elements(p_data->'rounds') loop
    v_ord := v_ord + 1;
    continue when v_round->>'type' is distinct from 'spelling_knockout';
    v_ko_rounds := v_ko_rounds + 1;
    select id into v_rid from rounds where game_id = g.id and ord = v_ord;
    update rounds set type = 'spelling_knockout', mode = 'solo' where id = v_rid;
    delete from spelling_words where round_id = v_rid;
    v_i := 0;
    for v_word in select * from jsonb_array_elements(v_round->'words') loop
      v_i := v_i + 1;
      v_accept := case when jsonb_typeof(v_word->'accept') = 'array'
                       then array(select jsonb_array_elements_text(v_word->'accept')) else '{}' end;
      insert into ko_words (round_id, tier, ord, word, accept, pronunciation, definition, sentence)
      values (v_rid, (v_word->>'tier')::int, v_i, trim(v_word->>'word'), v_accept,
              v_word->>'pronunciation', v_word->>'definition', v_word->>'sentence');
      v_words := v_words + 1;
    end loop;
  end loop;

  if v_ko_rounds = 0 then return v_out; end if;
  perform private.refresh_state(g.id);
  return private.host_state(g.id) || jsonb_build_object('imported', (v_out->'imported') || jsonb_build_object(
    'words', (v_out->'imported'->>'words')::int - v_ko_rounds + v_words));
end $$;

alter function public.host_reset_game(text, text) set schema private;
alter function private.host_reset_game(text, text) rename to host_reset_game_base;
create function public.host_reset_game(p_code text, p_secret text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  delete from ko_entries where word_id in
    (select w.id from ko_words w join rounds r on r.id = w.round_id where r.game_id = g.id);
  delete from ko_players where round_id in (select id from rounds where game_id = g.id);
  update ko_words set used = false where round_id in (select id from rounds where game_id = g.id);
  update games set ko = null where id = g.id;
  return private.host_reset_game_base(p_code, p_secret);
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;
revoke execute on function
  public.host_advance(text, text, integer, text),
  public.host_ko(text, text, integer, text, text),
  public.ko_submit(text, text, text),
  public.host_import_questions(text, text, jsonb),
  public.host_reset_game(text, text)
from public;
grant execute on function
  public.host_advance(text, text, integer, text),
  public.host_ko(text, text, integer, text, text),
  public.ko_submit(text, text, text),
  public.host_import_questions(text, text, jsonb),
  public.host_reset_game(text, text)
to anon, authenticated;;

-- migration 20261202213049 review_fixes_1_locks_host_actions
-- Fixes from the pre-party code review (part 1). See supabase/migrations/20261204000001_review_fixes.sql.

create or replace function public.claim_name(p_code text, p_guest uuid, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; n int;
begin
  if p_token is null or length(p_token) < 16 or length(p_token) > 100 then
    raise exception 'Bad device token.';
  end if;
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;

  select * into gu from guests where game_id = g.id and device_token = p_token;
  if found then
    if gu.id = p_guest then return public.get_state(p_code, p_token); end if;
    raise exception 'This phone is already playing as %. Ask the host to release it first.', gu.name;
  end if;

  -- Two phones racing for one name: the second update sees a non-null token
  -- once the first commits, and changes nothing.
  update guests set device_token = p_token, present = true, claimed_at = clock_timestamp()
   where id = p_guest and game_id = g.id and device_token is null;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'That name has just been taken. Pick yours, or ask the host.'; end if;

  if exists (select 1 from teams where game_id = g.id) then
    perform private.auto_assign(p_guest);
  end if;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

create or replace function public.release_my_claim(p_code text, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  if g.phase <> 'lobby' then raise exception 'The game has started. Ask the host to release your name.'; end if;
  update guests set device_token = null, present = false, claimed_at = null
   where game_id = g.id and device_token = p_token;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, null);
end $$;

create or replace function public.set_team_name(p_code text, p_token text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; v_name text := left(trim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), 24);
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found or gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  if g.phase <> 'teams' then raise exception 'Team names are locked once the quiz starts.'; end if;
  if length(v_name) < 2 then raise exception 'That name is too short.'; end if;
  update teams set name = v_name where id = gu.team_id;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

create or replace function public.host_rename_team(p_code text, p_secret text, p_team uuid, p_name text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v_name text := left(trim(coalesce(p_name, '')), 24);
begin
  g := private.host_game(p_code, p_secret);
  if length(v_name) < 1 then raise exception 'Name is empty.'; end if;
  update teams set name = v_name where id = p_team and game_id = g.id;
  if g.phase not in ('question_open', 'question_closed') then
    perform private.snapshot_leaderboard(g.id);
  end if;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;

create or replace function public.host_remove_guest(p_code text, p_secret text, p_guest uuid)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games;
begin
  g := private.host_game(p_code, p_secret);
  if exists (select 1 from answers where guest_id = p_guest)
     or exists (select 1 from score_events where guest_id = p_guest)
     or exists (select 1 from ko_players where guest_id = p_guest) then
    raise exception 'This guest has already played, so they cannot be removed. Release their name instead.';
  end if;
  if g.phase in ('bee', 'ko') then
    raise exception 'Guests cannot be removed during the spelling bee.';
  end if;
  delete from guests where id = p_guest and game_id = g.id;
  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;

create or replace function public.host_advance(p_code text, p_secret text, p_expected_step integer, p_action text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; r rounds;
begin
  g := private.host_game(p_code, p_secret);
  if g.round_id is not null then select * into r from rounds where id = g.round_id; end if;

  if p_action = 'skip' and g.phase = 'round_intro' and g.step = p_expected_step and g.round_id is not null then
    update teams set joker_used = false where id in (select team_id from jokers where round_id = g.round_id);
    delete from jokers where round_id = g.round_id;
  end if;

  if not (g.phase = 'ko'
          or (g.phase = 'round_intro' and r.type is not distinct from 'spelling_knockout' and p_action = 'next')) then
    return private.host_advance_base(p_code, p_secret, p_expected_step, p_action);
  end if;
  if g.step <> p_expected_step then
    return private.host_state(g.id) || jsonb_build_object('stale', true);
  end if;

  if g.phase = 'round_intro' then
    perform private.ko_start(g.id);
  elsif p_action = 'next' then
    perform private.ko_next(g.id);
  elsif p_action = 'close' then
    perform private.ko_close(g.id);
  elsif p_action = 'skip' then
    perform private.ko_finish(g.id);
  else
    raise exception 'Unknown action.';
  end if;

  perform private.refresh_state(g.id);
  return private.host_state(g.id);
end $$;

alter function public.host_ko(text, text, integer, text, text) set schema private;
alter function private.host_ko(text, text, integer, text, text) rename to host_ko_base;
revoke execute on function private.host_ko_base(text, text, integer, text, text) from public, anon, authenticated;

create function public.host_ko(p_code text, p_secret text, p_expected_step integer, p_action text, p_arg text default null)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; v jsonb;
begin
  g := private.host_game(p_code, p_secret);
  v := private.host_ko_base(p_code, p_secret, p_expected_step, p_action, p_arg);
  if g.step = p_expected_step and p_action in ('friend', 'origin', 'swap', 'life_up', 'life_down') then
    update games set step = step + 1 where id = g.id and step = g.step;
    perform private.refresh_state(g.id);
    return private.host_state(g.id);
  end if;
  return v;
end $$;

revoke execute on function public.host_ko(text, text, integer, text, text) from public;
grant execute on function public.host_ko(text, text, integer, text, text) to anon, authenticated;;

-- migration 20261202213053 review_fixes_2_knockout_close
-- Fixes from the pre-party code review (part 2). See supabase/migrations/20261204000001_review_fixes.sql.

create or replace function private.ko_close(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; k jsonb; cfg jsonb; w ko_words; v_ok text[]; v_n int; v_tier int;
  v_lost uuid[]; v_out uuid[]; v_back uuid; v_reinstated boolean := false; v_any_wrong boolean;
  v_points int; v_entries jsonb; v_fin uuid[]; v_champ uuid; v_second uuid;
begin
  select * into g from games where id = p_game;
  if g.phase <> 'ko' or g.ko->>'stage' is distinct from 'typing' then return; end if;
  k := g.ko; cfg := private.ko_cfg(g.round_id);
  select * into w from ko_words where id = (k->>'word_id')::uuid;
  v_ok := array(select private.ko_norm(x) from unnest(array[w.word] || w.accept) x);
  update ko_entries set correct = private.ko_norm(entry) = any(v_ok) where word_id = w.id;
  v_n := (k->>'n')::int;
  v_tier := (k->>'tier')::int;

  if k->>'mode' = 'typeoff' then
    -- Closest spelling wins; the earlier entry breaks a tie.
    v_fin := array(select jsonb_array_elements_text(k->'finalists')::uuid);
    with d as (
      select e.guest_id, e.submitted_at,
             (select min(private.ko_lev(private.ko_norm(e.entry), o)) from unnest(v_ok) o) as dist
        from ko_entries e where e.word_id = w.id and e.guest_id = any(v_fin)
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'guest_id', x.id, 'entry', e.entry, 'correct', coalesce(e.correct, false), 'dist', d.dist)
             order by d.dist nulls last, d.submitted_at nulls last, lower(x.name)), '[]'::jsonb)
      into v_entries
      from guests x
      left join ko_entries e on e.word_id = w.id and e.guest_id = x.id
      left join d on d.guest_id = x.id
     where x.id = any(v_fin);
    if v_entries->0->>'dist' is not null then
      v_champ := (v_entries->0->>'guest_id')::uuid;
      if v_entries->1->>'dist' is not null then
        v_second := (v_entries->1->>'guest_id')::uuid;
      end if;
    end if;
    update games
       set ko = k || jsonb_build_object('stage', 'result',
                  'result', jsonb_build_object('word', w.word, 'entries', v_entries, 'champion', v_champ),
                  'champion', v_champ, 'runner_up', v_second, 'how', 'typeoff'),
           step = step + 1
     where id = p_game;
    return;
  end if;

  v_any_wrong := exists (
    select 1 from ko_players p
     where p.round_id = g.round_id and p.lives > 0
       and not exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = p.guest_id and e.correct));

  with upd as (
    update ko_players p
       set lives = p.lives - 1, out_word = case when p.lives - 1 = 0 then v_n end
     where p.round_id = g.round_id and p.lives > 0
       and not exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = p.guest_id and e.correct)
    returning p.guest_id, p.lives
  )
  select coalesce(array_agg(guest_id), '{}'), coalesce(array_agg(guest_id) filter (where lives = 0), '{}')
    into v_lost, v_out from upd;

  -- If that word wiped out everybody left, they all come back in. This is
  -- settled before the steal, so a steal cannot leave one player alone.
  if not exists (select 1 from ko_players p where p.round_id = g.round_id and p.lives > 0) then
    update ko_players set lives = 1, out_word = null where round_id = g.round_id and out_word = v_n;
    v_reinstated := true;
    v_out := '{}';
  end if;

  -- The steal: the fastest knocked-out player to get it right, when someone still in did not.
  if v_any_wrong and v_tier <= (cfg->>'steal_until_tier')::int then
    select p.guest_id into v_back
      from ko_players p
      join ko_entries e on e.word_id = w.id and e.guest_id = p.guest_id and e.correct
     where p.round_id = g.round_id and p.lives = 0 and not p.redeemed and p.out_word < v_n
     order by e.submitted_at limit 1;
    if v_back is not null then
      update ko_players set lives = 1, out_word = null, redeemed = true
       where round_id = g.round_id and guest_id = v_back;
    end if;
  end if;

  v_points := coalesce((cfg->'points'->>(v_tier - 1))::int, 0);
  if v_points <> 0 then
    insert into score_events (game_id, guest_id, round_id, points, reason)
    select g.id, p.guest_id, g.round_id, v_points, 'spelling'
      from ko_players p
     where p.round_id = g.round_id and p.lives > 0 and p.guest_id is distinct from v_back
       and exists (select 1 from ko_entries e where e.word_id = w.id and e.guest_id = p.guest_id and e.correct);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'guest_id', p.guest_id, 'entry', e.entry, 'correct', coalesce(e.correct, false)) order by lower(x.name)), '[]'::jsonb)
    into v_entries
    from ko_players p
    join guests x on x.id = p.guest_id
    left join ko_entries e on e.word_id = w.id and e.guest_id = p.guest_id
   where p.round_id = g.round_id and (p.lives > 0 or p.guest_id = any(v_lost));

  update games
     set ko = k || jsonb_build_object('stage', 'result', 'result', jsonb_build_object(
                'word', w.word, 'lost', to_jsonb(v_lost), 'out', to_jsonb(v_out), 'back', v_back,
                'reinstated', v_reinstated, 'points', v_points, 'entries', v_entries)),
         step = step + 1
   where id = p_game;
end $$;;

-- migration 20261204235032 ideas_team_names_and_team_jokers
-- Ideas from the live test (IDEAS.md):
--   1. Jokers are for team rounds only.
--   2. A "team_names" round: teams name themselves, then everyone ranks the
--      other teams' names and the teams score by rank.

create or replace function public.play_joker(p_code text, p_token text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; r rounds; n int;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found or gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  if g.phase <> 'round_intro' then raise exception 'Jokers can only be played while a round is being introduced.'; end if;
  select * into r from rounds where id = g.round_id;
  if r.type = 'final_wager' then raise exception 'No jokers on the final wager.'; end if;
  if r.mode <> 'team' then raise exception 'Jokers can only be played on team rounds.'; end if;

  update teams set joker_used = true where id = gu.team_id and not joker_used;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Your team has already played its joker.'; end if;
  insert into jokers (team_id, round_id) values (gu.team_id, r.id);
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

create or replace function public.set_team_name(p_code text, p_token text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; gu guests; r rounds; v_name text := left(trim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), 24);
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found or gu.team_id is null then raise exception 'You are not on a team yet.'; end if;
  if g.round_id is not null then select * into r from rounds where id = g.round_id; end if;
  if not (g.phase = 'teams' or (g.phase = 'round_intro' and r.type is not distinct from 'team_names')) then
    raise exception 'Team names are locked once the quiz starts.';
  end if;
  if length(v_name) < 2 then raise exception 'That name is too short.'; end if;
  if exists (select 1 from teams where game_id = g.id and id <> gu.team_id and lower(name) = lower(v_name)) then
    raise exception 'Another team already has that name.';
  end if;
  update teams set name = v_name where id = gu.team_id;
  if g.phase = 'round_intro' then
    perform private.snapshot_leaderboard(g.id);
  end if;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

create or replace function private.score_team_names(p_game uuid, p_question uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; q questions; v_max numeric; v_standings jsonb;
begin
  select * into g from games where id = p_game;
  select * into q from questions where id = p_question;
  v_max := coalesce((g.config->'team_names'->>'max')::numeric, 1000);

  if not exists (select 1 from answers where question_id = q.id) then
    update questions set correct = '[]'::jsonb where id = q.id;
    return;
  end if;

  with ballots as (
    select e.value::uuid as team_id, e.pos, jsonb_array_length(a.payload->'order') as n
      from answers a
      cross join lateral jsonb_array_elements_text(a.payload->'order') with ordinality as e(value, pos)
     where a.question_id = q.id
  ), scored as (
    select t.id, t.sort,
           coalesce(avg(case when b.n > 1 then (b.n - b.pos)::numeric / (b.n - 1) else 1 end), 0) as s,
           count(b.team_id) filter (where b.pos = 1) as firsts,
           count(b.team_id) as votes
      from teams t left join ballots b on b.team_id = t.id
     where t.game_id = g.id
     group by t.id, t.sort
  ), ranked as (
    select scored.*, rank() over (order by round(s, 6) desc) as pos, count(*) over () as cnt from scored
  )
  select jsonb_agg(jsonb_build_object(
           'team_id', id, 'rank', pos, 'firsts', firsts, 'votes', votes,
           'points', case when cnt = 1 then v_max::int else round(v_max * (cnt - pos)::numeric / (cnt - 1))::int end)
         order by pos, sort)
    into v_standings from ranked;

  insert into score_events (game_id, team_id, question_id, round_id, points, reason)
  select g.id, (x->>'team_id')::uuid, q.id, q.round_id, (x->>'points')::int, 'question'
    from jsonb_array_elements(v_standings) x
   where (x->>'points')::int <> 0;

  update questions set correct = v_standings where id = q.id;
end $$;

alter function private.close_question(uuid) rename to close_question_base;
create function private.close_question(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; q questions; r rounds;
begin
  select * into g from games where id = p_game;
  if g.phase <> 'question_open' then return; end if;
  select * into q from questions where id = g.question_id;
  select * into r from rounds where id = q.round_id;
  perform private.close_question_base(p_game);
  if r.type = 'team_names' then
    perform private.score_team_names(p_game, q.id);
  end if;
end $$;

alter function public.submit_answer(text, text, uuid, jsonb) set schema private;
alter function private.submit_answer(text, text, uuid, jsonb) rename to submit_answer_base;
create function public.submit_answer(p_code text, p_token text, p_question uuid, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_now timestamptz := clock_timestamp();
  g games; gu guests; q questions; r rounds;
  v_order jsonb; v_want int; v_elapsed int; v_answered int; v_expected int;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  if g.question_id is not null then
    select * into q from questions where id = g.question_id;
    select * into r from rounds where id = q.round_id;
  end if;
  if r.type is distinct from 'team_names' then
    return private.submit_answer_base(p_code, p_token, p_question, p_payload);
  end if;

  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found then raise exception 'Pick your name first.'; end if;
  if g.phase <> 'question_open' or g.question_id is distinct from p_question
     or v_now > g.q_ends_at + interval '250 milliseconds' then
    return public.get_state(p_code, p_token);
  end if;
  if gu.claimed_at > g.q_started_at then
    raise exception 'You joined mid-question. You are in from the next one.';
  end if;
  if gu.team_id is null then raise exception 'You are not on a team yet.'; end if;

  v_order := p_payload->'order';
  if jsonb_typeof(v_order) is distinct from 'array' then raise exception 'Rank the team names first.'; end if;
  select count(*) into v_want from teams where game_id = g.id and id <> gu.team_id;
  if jsonb_array_length(v_order) <> v_want
     or (select count(distinct x) from jsonb_array_elements_text(v_order) x) <> v_want
     or exists (select 1 from jsonb_array_elements_text(v_order) x
                 where not exists (select 1 from teams t where t.game_id = g.id and t.id <> gu.team_id and t.id::text = x)) then
    raise exception 'Rank every other team once. Your own team is left out.';
  end if;

  v_elapsed := greatest(0, least(q.time_limit * 1000,
                 round(extract(epoch from (v_now - g.q_started_at)) * 1000)))::int;
  insert into answers (question_id, guest_id, team_id, is_team_lock, payload, submitted_at, elapsed_ms, correct, points)
  values (q.id, gu.id, gu.team_id, false, jsonb_build_object('order', v_order), v_now, v_elapsed, null, 0)
  on conflict do nothing;

  select count(*) into v_answered from answers where question_id = q.id;
  select count(*) into v_expected from guests x
   where x.game_id = g.id and x.present and x.claimed_at <= g.q_started_at;
  if v_expected > 0 and v_answered >= v_expected then
    perform private.close_question(g.id);
  end if;

  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

alter function public.host_import_questions(text, text, jsonb) set schema private;
alter function private.host_import_questions(text, text, jsonb) rename to host_import_questions_ko;
create function public.host_import_questions(p_code text, p_secret text, p_data jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  g games; v_round jsonb; v_rounds jsonb := '[]'::jsonb; v_out jsonb;
  v_ord int := 0; v_named int[] := '{}'; v_limit int;
begin
  g := private.host_game(p_code, p_secret);
  if jsonb_typeof(p_data->'rounds') is distinct from 'array' then
    return private.host_import_questions_ko(p_code, p_secret, p_data);
  end if;

  for v_round in select * from jsonb_array_elements(p_data->'rounds') loop
    v_ord := v_ord + 1;
    if v_round->>'type' = 'team_names' then
      if v_round ? 'mode' and v_round->>'mode' <> 'team' then
        raise exception 'Round %: the team names round is always a team round.', v_ord;
      end if;
      if v_round ? 'time_limit' and jsonb_typeof(v_round->'time_limit') is distinct from 'number' then
        raise exception 'Round %: "time_limit" must be a number of seconds.', v_ord;
      end if;
      v_limit := coalesce((v_round->>'time_limit')::int, 60);
      v_named := v_named || v_ord;
      v_rounds := v_rounds || jsonb_build_array(jsonb_build_object(
        'title', coalesce(v_round->'title', '"Team names"'::jsonb),
        'type', 'who_in_room', 'mode', 'solo',
        'config', coalesce(v_round->'config', '{}'::jsonb),
        'questions', jsonb_build_array(jsonb_build_object(
          'prompt', coalesce(nullif(trim(v_round->>'prompt'), ''), 'Rank the team names, best first.'),
          'time_limit', v_limit,
          'host_notes', v_round->'host_notes'))));
    else
      v_rounds := v_rounds || jsonb_build_array(v_round);
    end if;
  end loop;

  v_out := private.host_import_questions_ko(p_code, p_secret, p_data || jsonb_build_object('rounds', v_rounds));
  if cardinality(v_named) = 0 then return v_out; end if;

  update rounds set type = 'team_names', mode = 'solo' where game_id = g.id and ord = any(v_named);
  perform private.refresh_state(g.id);
  return private.host_state(g.id) || jsonb_build_object('imported', v_out->'imported');
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;
revoke execute on function
  public.play_joker(text, text),
  public.set_team_name(text, text, text),
  public.submit_answer(text, text, uuid, jsonb),
  public.host_import_questions(text, text, jsonb)
from public;
grant execute on function
  public.play_joker(text, text),
  public.set_team_name(text, text, text),
  public.submit_answer(text, text, uuid, jsonb),
  public.host_import_questions(text, text, jsonb)
to anon, authenticated;
;

