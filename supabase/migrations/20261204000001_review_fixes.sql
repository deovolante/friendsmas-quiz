-- Fixes from the pre-party code review. Each block replaces one function with
-- a corrected copy; nothing here changes a table.

-- ---------------------------------------------------------------------------
-- 1. Player actions take the game row lock before reading it.
--
-- Without the lock, a player's call could read the game, wait while the host
-- moved on, then publish its older picture over the host's newer one. Every
-- screen would then show the old stage and the remote's taps would be ignored
-- as out of date.
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- 2. Renaming a team while a question is open or just closed no longer
--    publishes that question's points ahead of the reveal.
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- 3. A guest who is in a spelling bee cannot be removed from under it.
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- 4. Skipping a round at its intro hands back any joker played on it.
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- 5. Knockout bee: the small host controls count as a step.
--
-- Fixing a life, swapping the word, phoning a friend and showing an origin did
-- not move the step number, so a repeated tap was applied twice (two lives
-- gone, two words used up). The original function is kept as the worker and a
-- thin entry point moves the step after those actions.
-- ---------------------------------------------------------------------------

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
grant execute on function public.host_ko(text, text, integer, text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Knockout bee: closing a word.
--
-- a) "If a word beats everyone left, they all stay in" is now checked before
--    the steal. Before, a knocked-out player stealing a life on such a word
--    became the only one alive and was crowned on the spot.
-- b) In a type-off, the runner-up prize only goes to someone who typed.
-- ---------------------------------------------------------------------------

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
end $$;
