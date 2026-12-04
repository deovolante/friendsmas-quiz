-- Ideas from the live test (IDEAS.md):
--   1. Jokers are for team rounds only.
--   2. A "team_names" round: teams name themselves, then everyone ranks the
--      other teams' names and the teams score by rank.
-- Nothing here changes a table. Existing functions are either replaced with a
-- corrected copy or kept as a "_base" worker behind a thin wrapper, as the
-- knockout migration does.

-- ---------------------------------------------------------------------------
-- 1. Jokers on team rounds only
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- 2. Team names round
--
-- Stored as a solo round with one question, so the usual open / close /
-- reveal / leaderboard flow carries it. Each player's answer is
-- {"order": [team ids, best first]} covering every team but their own.
-- Points go to teams only, by rank of their average placing.
-- ---------------------------------------------------------------------------

-- Teams may also rename themselves while this round is being introduced.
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
    perform private.snapshot_leaderboard(g.id);  -- nothing unrevealed at a round intro
  end if;
  perform private.refresh_state(g.id);
  return public.get_state(p_code, p_token);
end $$;

-- Scores a closed team names question and stores the standings as its answer.
create or replace function private.score_team_names(p_game uuid, p_question uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g games; q questions; v_max numeric; v_standings jsonb;
begin
  select * into g from games where id = p_game;
  select * into q from questions where id = p_question;
  v_max := coalesce((g.config->'team_names'->>'max')::numeric, 1000);

  -- No ballots: nobody scores and the standings are empty.
  if not exists (select 1 from answers where question_id = q.id) then
    update questions set correct = '[]'::jsonb where id = q.id;
    return;
  end if;

  -- Each ballot gives a team 1 for first down to 0 for last (1 if it is the
  -- only team on the ballot). A team's score is its average over the ballots
  -- it appears on, so team sizes do not matter.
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
  v_now timestamptz := clock_timestamp();   -- taken before we queue for the lock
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

  -- The ranking must list every other team exactly once.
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

-- Import: a {"type": "team_names"} round needs no questions. It is passed to
-- the existing importer as a one-question "who in this room" round and
-- relabelled afterwards. Optional on the round: "prompt" and "time_limit"
-- (default 60 seconds).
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

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------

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
