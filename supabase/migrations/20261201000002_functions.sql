-- Friendsmas Quiz: game logic.
-- Internal helpers live in the `private` schema (not reachable over the API).
-- Everything in `public` here is an RPC entry point: security definer, and
-- authenticated by either the host secret or a player's device token.

-- ---------------------------------------------------------------------------
-- Config and scoring
-- ---------------------------------------------------------------------------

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

-- Multiple choice: base for a correct answer plus a speed bonus that falls
-- linearly to zero across the time limit.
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

-- ---------------------------------------------------------------------------
-- Auth helpers
-- ---------------------------------------------------------------------------

create or replace function private.hash_secret(p_salt text, p_secret text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_salt || coalesce(p_secret, ''), 'UTF8')), 'hex')
$$;

-- Returns the game if the secret is right, taking the row lock so host
-- actions and answer submissions are serialised per game.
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

-- ---------------------------------------------------------------------------
-- Leaderboard snapshot. Stored on the game row and only refreshed at safe
-- moments (reveal, void, adjustment) so it never leaks an unrevealed result.
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- Public state. Rebuilt from scratch after every change, so every screen can
-- render purely from it and a refresh always lands in the right place.
-- ---------------------------------------------------------------------------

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

      -- Stage one of the reveal: how the answers were spread, no right answer yet.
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

      -- Stage two: the answer itself and what each team earned.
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

  -- Spelling bee: the word itself is only added once the host has judged it.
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

-- ---------------------------------------------------------------------------
-- Question lifecycle
-- ---------------------------------------------------------------------------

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

-- Closes the open question and writes its score events. Caller holds the game
-- row lock. Safe to call twice: it does nothing unless a question is open.
create or replace function private.close_question(p_game uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; q questions; r rounds; v_max numeric; v_mult numeric;
begin
  select * into g from games where id = p_game;
  if g.phase <> 'question_open' then return; end if;
  select * into q from questions where id = g.question_id;
  select * into r from rounds where id = q.round_id;

  -- Types that can only be scored once every answer is in.
  if r.type = 'who_in_room' then
    -- Everyone who voted for the most-voted guest scores; ties all count.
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
    -- Ranked by distance from the truth: closest gets max, furthest 0,
    -- linear by rank in between. Ties share the better rank.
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
    -- Right wins the stake, wrong or silent loses it. No speed points.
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
    -- Team mode: the locked-in answer's points go to the team.
    insert into score_events (game_id, team_id, question_id, round_id, points, reason)
    select g.id, a.team_id, q.id, r.id, a.points, 'question'
      from answers a
     where a.question_id = q.id and a.is_team_lock and a.team_id is not null and a.points <> 0;
  else
    -- Solo mode: each player scores individually...
    insert into score_events (game_id, guest_id, question_id, round_id, points, reason)
    select g.id, a.guest_id, q.id, r.id, a.points, 'question'
      from answers a
     where a.question_id = q.id and a.points <> 0;
    -- ...and each team gets the average over its present members, counting a
    -- non-answer as zero. Late joiners only count from the next question.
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

  -- Joker: top the team's points for this question up to the multiplier.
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
end $$;

-- Moves on from the current question (or round intro): next question in the
-- round, else the next round's intro, else the awards.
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

-- ---------------------------------------------------------------------------
-- Teams
-- ---------------------------------------------------------------------------

-- Puts one guest on the smallest team that holds none of their keep-apart
-- partners (falling back to the smallest team if every team has one).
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

-- Randomised greedy placement with restarts. Guests with the most keep-apart
-- pairs are placed first; each goes to the smallest team that has room and no
-- partner of theirs. Team sizes always differ by at most one. If no attempt
-- satisfies every pair, falls back to a balanced shuffle and reports the pairs
-- that ended up together.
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
        -- room? every team may reach v_base; only v_extra teams may go one over.
        continue when v_sizes[t] > v_base
                   or (v_sizes[t] = v_base and (v_extra = 0 or v_at_ceil >= v_extra));
        -- a keep-apart partner already here?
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
    -- Could not satisfy every pair: deal out round-robin so teams stay balanced.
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

-- ---------------------------------------------------------------------------
-- State readers
-- ---------------------------------------------------------------------------

-- Closes the question once its time is up. Called from the state readers, so
-- with twenty phones polling the timer needs no host action to end.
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

-- The player's own slice of the state: who they are, what they (or their
-- team) answered, and after the reveal how they did.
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

  -- Private to the host: the word being spelled and everything John may read out.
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

    -- What comes next, so John can see it before he taps.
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
end $$;

-- ---------------------------------------------------------------------------
-- Player actions
-- ---------------------------------------------------------------------------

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

-- "Not me" on the phone, before the game starts.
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
  v_now timestamptz := clock_timestamp();   -- taken before we queue for the lock
  g games; gu guests; q questions; r rounds;
  v_team boolean; v_choice int; v_correct boolean; v_elapsed int; v_points int := 0;
  v_payload jsonb; v_answered int; v_expected int;
begin
  select * into g from games where join_code = upper(trim(p_code)) for update;
  if not found then raise exception 'Game not found.'; end if;
  select * into gu from guests where game_id = g.id and device_token = p_token;
  if not found then raise exception 'Pick your name first.'; end if;

  -- Too late, or a stale tap for a previous question: just hand back the truth.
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
      when 'final_wager' then 0   -- settled against the stake when the question closes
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

  -- The unique indexes make this one attempt per player, and in team mode one
  -- lock-in per team; a losing racer simply inserts nothing.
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
    perform private.close_question(g.id);   -- everyone is in: no need to wait for the clock
  end if;

  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

-- ---------------------------------------------------------------------------
-- Host actions
-- ---------------------------------------------------------------------------

-- The one state-machine control. p_expected_step makes it idempotent: a double
-- tap or a retry carries the old step and is ignored.
--   next  : move forward one stage
--   close : end the open question now
--   skip  : during a question, drop it unscored; after one, jump past the
--           leaderboard; on a round intro or mid-bee, skip the rest of the round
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

-- Manual moves may break a keep-apart pair; host_state flags it as violated.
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

-- Adds any names not already on the list (case-insensitive). Never removes.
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

-- Frees a name for another phone. Score stays with the guest.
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

-- Removes a question's points from the leaderboards. Answers are kept.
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
end $$;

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

-- Replaces the whole question set from questions.json.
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

  delete from rounds where game_id = g.id;   -- cascades to questions, answers, words, jokers, wagers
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

-- Back to the lobby with scores wiped. Guests, claims, teams and questions stay.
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
  -- "who in this room" answers are worked out on the night, so clear them too.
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

-- Everything behind the scores, for auditing and for the simulation script.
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

-- Picture reveal: a correct answer is worth max at the start of the timer,
-- falling linearly to min at the end.
create or replace function private.score_picture(p_cfg jsonb, p_correct boolean, p_elapsed_ms integer, p_limit_s integer)
returns integer language sql immutable set search_path = '' as $$
  select case when not coalesce(p_correct, false) then 0 else
    round((p_cfg->'picture_reveal'->>'max')::numeric
          - ((p_cfg->'picture_reveal'->>'max')::numeric - (p_cfg->'picture_reveal'->>'min')::numeric)
            * least(1, p_elapsed_ms::numeric / (p_limit_s * 1000)))::int
  end
$$;

-- Round types answered by tapping one of a fixed set of options.
create or replace function private.is_mc(p_type text) returns boolean
language sql immutable set search_path = '' as $$
  select p_type in ('multiple_choice', 'music', 'picture_reveal', 'final_wager')
$$;

create or replace function private.team_score(p_team uuid) returns integer
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(sum(points), 0)::int from score_events where team_id = p_team
$$;

-- End-of-night awards, worked out from the answers.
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

-- Chooses the speller for the current turn: next team in rotation, a random
-- present member who has not spelled yet (anyone present if they all have).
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
end $$;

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

-- A random unused word from the pool; never repeated.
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

-- Host controls for a spelling turn:
--   reroll | pick <guest id> | difficulty <easy|medium|hard> | new_word | correct | incorrect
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
      -- Full points to the speller and to the team (every team has equal turns).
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

-- A team plays its one joker during a round intro: team points for that
-- round are doubled. Not valid on the final wager.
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

-- Final wager stake, 0 to max_stake_pct of the team's current score.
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

-- ---------------------------------------------------------------------------
-- Admin (service role only): create a game, or reset its host secret.
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- Grants. Nothing is callable by default; the RPCs below are the whole API.
-- ---------------------------------------------------------------------------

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

grant execute on function public.admin_create_game(text, text) to service_role;
