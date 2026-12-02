-- Friendsmas Quiz: the knockout spelling bee (round type "spelling_knockout").
--
-- How the round plays:
--   Heats.  The host reads a word and everyone still in types it on their own
--           phone at the same time. A wrong or missing spelling costs a life.
--           Words get harder as the heats go on.
--   Steal.  Players who are out keep typing along. When someone still in gets
--           a word wrong, the fastest knocked-out player to spell it right
--           comes back with one life (once per player, and not on the hardest
--           tier).
--   Final.  When two players are left they spell aloud and the host judges.
--           It is sudden death: a miss only counts if the other finalist then
--           spells that same word. Each finalist may phone a friend once.
--   Type-off. If the final runs out of words (or the heats run long) the
--           remaining players all type one last word: closest spelling wins,
--           and the faster entry breaks a tie.
--
-- Everything here is additive. The existing entry points are wrapped rather
-- than rewritten: the originals are renamed *_base and still do all the work
-- for every other round type.

-- ---------------------------------------------------------------------------
-- Schema
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- Round flow
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- What each screen is told
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- Entry points
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------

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
to anon, authenticated;
