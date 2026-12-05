-- Phase 2: core loop.
--   * Stances (table already exists; the app writes it under RLS). Picking a side
--     when you find a debate saves your stance; "Your views" fills in more.
--   * Matching queue: request_match() pairs instantly when it can; pg_cron re-runs
--     matching every minute so the rating window widens for people who wait.
--   * Scores out of 100, all from the AI judge: 75 for argument quality + 25 for
--     the fair summary. Results appear as soon as the judge is done.
--   * Peer ratings: after the closing, each debater rates the opponent's fair
--     summary and good faith (1–5). They never change scores; good faith feeds
--     matching and the good-faith metric.
--   * Glicko-2 rating exchange when a debate is finalized.

create extension if not exists pg_cron with schema pg_catalog;

-- ───────────────────────── Settings ─────────────────────────
-- Server-only knobs. RLS on with no policies, so clients can't read or write it.

create table public.settings (
  key   text primary key,
  value text not null
);
alter table public.settings enable row level security;

insert into public.settings (key, value) values
  -- Two people matched by the queue aren't matched again within this window.
  -- For local testing with two accounts:  update public.settings set value = '0' where key = 'rematch_cooldown';
  ('rematch_cooldown', '7 days');

create function public.setting_interval(p_key text, p_default interval) returns interval
language sql stable security definer set search_path = '' as $$
  select coalesce((select value::interval from public.settings where key = p_key), p_default);
$$;
revoke execute on function public.setting_interval(text, interval) from public, anon, authenticated;

-- ───────────────────────── Table changes ─────────────────────────

alter table public.profiles add column rating_volatility numeric not null default 0.06;

alter table public.debates
  add column source text not null default 'challenge' check (source in ('challenge', 'match')),
  add column ratings_deadline timestamptz,
  add column finished_at timestamptz;

alter table public.debates drop constraint debates_status_check;
alter table public.debates add constraint debates_status_check check (status in (
  'active', 'awaiting_score', 'scoring', 'scored', 'forfeited', 'score_failed'
));

-- Scores now hold points, not raw 1–5 ratings (those live in peer_ratings).
alter table public.scores drop constraint scores_steelman_check;
alter table public.scores drop column good_faith;  -- good faith no longer counts toward points
alter table public.scores rename column steelman to fair_summary;
alter table public.scores
  alter column fair_summary type numeric,  -- out of 25, scored by the judge
  add column rating_before numeric,
  add column rating_after numeric;

alter table public.match_requests
  add column debate_id  uuid references public.debates (id) on delete set null,
  add column matched_at timestamptz;
create unique index match_requests_one_waiting on public.match_requests (user_id) where status = 'waiting';
create index match_requests_waiting_idx on public.match_requests (created_at) where status = 'waiting';

-- Raw peer ratings. Only the rater can read their own; the ratee sees the points in scores.
create table public.peer_ratings (
  debate_id    uuid not null references public.debates (id) on delete cascade,
  rater_id     uuid not null references public.profiles (id) on delete cascade,
  ratee_id     uuid not null references public.profiles (id) on delete cascade,
  fair_summary smallint not null check (fair_summary between 1 and 5),
  good_faith   smallint not null check (good_faith between 1 and 5),
  reason       text check (char_length(reason) <= 500),
  created_at   timestamptz not null default now(),
  primary key (debate_id, rater_id)
);
create index peer_ratings_ratee_idx on public.peer_ratings (ratee_id);
create index peer_ratings_rater_idx on public.peer_ratings (rater_id);
alter table public.peer_ratings enable row level security;
create policy "read own ratings given" on public.peer_ratings
  for select to authenticated using (rater_id = auth.uid());

-- Debates still waiting on the judge get a rating window from now.
update public.debates set ratings_deadline = now() + interval '24 hours'
where status in ('awaiting_score', 'scoring');

-- Open the rating window when the closing step completes.
create function public.open_ratings_window() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status = 'awaiting_score' and old.status = 'active' then
    new.ratings_deadline := now() + interval '24 hours';
  end if;
  return new;
end;
$$;
create trigger debates_open_ratings_window
  before update of status on public.debates
  for each row execute function public.open_ratings_window();

-- ───────────────────────── Glicko-2 ─────────────────────────
-- One debate = one rating period with a single opponent.
-- http://www.glicko.net/glicko/glicko2.pdf

create function public.glicko2(
  p_rating double precision, p_rd double precision, p_vol double precision,
  p_opp_rating double precision, p_opp_rd double precision, p_score double precision,
  out rating double precision, out rd double precision, out vol double precision
)
language plpgsql immutable set search_path = '' as $$
declare
  k_scale constant double precision := 173.7178;
  k_tau   constant double precision := 0.5;
  k_eps   constant double precision := 0.000001;
  mu    double precision := (p_rating - 1500) / k_scale;
  phi   double precision := p_rd / k_scale;
  mu_j  double precision := (p_opp_rating - 1500) / k_scale;
  phi_j double precision := p_opp_rd / k_scale;
  g double precision; e double precision; v double precision; delta double precision;
  a double precision; big_a double precision; big_b double precision; c double precision;
  f_a double precision; f_b double precision; f_c double precision;
  k int; phi_star double precision; phi_new double precision;
begin
  g := 1 / sqrt(1 + 3 * phi_j ^ 2 / pi() ^ 2);
  e := 1 / (1 + exp(-g * (mu - mu_j)));
  v := 1 / (g ^ 2 * e * (1 - e));
  delta := v * g * (p_score - e);

  -- New volatility (Illinois algorithm).
  a := ln(p_vol ^ 2);
  big_a := a;
  if delta ^ 2 > phi ^ 2 + v then
    big_b := ln(delta ^ 2 - phi ^ 2 - v);
  else
    k := 1;
    while (exp(a - k * k_tau) * (delta ^ 2 - phi ^ 2 - v - exp(a - k * k_tau))
           / (2 * (phi ^ 2 + v + exp(a - k * k_tau)) ^ 2) - (a - k * k_tau - a) / k_tau ^ 2) < 0 loop
      k := k + 1;
    end loop;
    big_b := a - k * k_tau;
  end if;
  f_a := exp(big_a) * (delta ^ 2 - phi ^ 2 - v - exp(big_a)) / (2 * (phi ^ 2 + v + exp(big_a)) ^ 2) - (big_a - a) / k_tau ^ 2;
  f_b := exp(big_b) * (delta ^ 2 - phi ^ 2 - v - exp(big_b)) / (2 * (phi ^ 2 + v + exp(big_b)) ^ 2) - (big_b - a) / k_tau ^ 2;
  while abs(big_b - big_a) > k_eps loop
    c := big_a + (big_a - big_b) * f_a / (f_b - f_a);
    f_c := exp(c) * (delta ^ 2 - phi ^ 2 - v - exp(c)) / (2 * (phi ^ 2 + v + exp(c)) ^ 2) - (c - a) / k_tau ^ 2;
    if f_c * f_b <= 0 then
      big_a := big_b; f_a := f_b;
    else
      f_a := f_a / 2;
    end if;
    big_b := c; f_b := f_c;
  end loop;
  vol := exp(big_a / 2);

  phi_star := sqrt(phi ^ 2 + vol ^ 2);
  phi_new := 1 / sqrt(1 / phi_star ^ 2 + 1 / v);
  rating := k_scale * (mu + phi_new ^ 2 * g * (p_score - e)) + 1500;
  rd := least(350, greatest(30, k_scale * phi_new));
end;
$$;

-- ───────────────────────── Finalizing a debate ─────────────────────────
-- score-worker calls this after writing both scores rows: exchanges ratings
-- (higher total wins) and marks the debate scored. Safe to call repeatedly.

create function public.finalize_debate(p_debate_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  d         public.debates;
  pa        public.profiles;
  pb        public.profiles;
  v_total_a numeric;
  v_total_b numeric;
  v_score_a double precision;
  new_a record; new_b record;
begin
  select * into d from public.debates where id = p_debate_id for update;
  if not found or d.status not in ('awaiting_score', 'scoring') then return d.status; end if;

  select total into v_total_a from public.scores where debate_id = p_debate_id and user_id = d.user_a;
  select total into v_total_b from public.scores where debate_id = p_debate_id and user_id = d.user_b;
  if v_total_a is null or v_total_b is null then return d.status; end if;

  select * into pa from public.profiles where id = d.user_a for update;
  select * into pb from public.profiles where id = d.user_b for update;
  v_score_a := case when v_total_a > v_total_b then 1 when v_total_a < v_total_b then 0 else 0.5 end;
  select * into new_a from public.glicko2(pa.rating, pa.rating_deviation, pa.rating_volatility, pb.rating, pb.rating_deviation, v_score_a);
  select * into new_b from public.glicko2(pb.rating, pb.rating_deviation, pb.rating_volatility, pa.rating, pa.rating_deviation, 1 - v_score_a);

  update public.scores set rating_before = round(pa.rating), rating_after = round(new_a.rating::numeric)
  where debate_id = p_debate_id and user_id = d.user_a;
  update public.scores set rating_before = round(pb.rating), rating_after = round(new_b.rating::numeric)
  where debate_id = p_debate_id and user_id = d.user_b;

  update public.profiles set rating = new_a.rating, rating_deviation = new_a.rd, rating_volatility = new_a.vol
  where id = d.user_a;
  update public.profiles set rating = new_b.rating, rating_deviation = new_b.rd, rating_volatility = new_b.vol
  where id = d.user_b;

  update public.debates set status = 'scored', finished_at = now() where id = p_debate_id;
  return 'scored';
end;
$$;

-- The app calls this after the closing, within 24 hours: rate the opponent's fair
-- summary and good faith. Feedback only; scores come from the judge.
create function public.submit_peer_rating(
  p_debate_id uuid, p_fair_summary int, p_good_faith int, p_reason text default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_me    uuid := auth.uid();
  v_ratee uuid;
  d       public.debates;
begin
  if v_me is null then raise exception 'You''re signed out. Log in and try again.'; end if;
  select * into d from public.debates where id = p_debate_id;
  if not found or v_me not in (d.user_a, d.user_b) then raise exception 'Debate not found.'; end if;
  if d.status not in ('awaiting_score', 'scoring', 'scored') or d.ratings_deadline is null or d.ratings_deadline < now() then
    raise exception 'Ratings for this debate are closed.';
  end if;
  if p_fair_summary not between 1 and 5 or p_good_faith not between 1 and 5 then
    raise exception 'Pick a rating from 1 to 5 for both.';
  end if;

  v_ratee := case when v_me = d.user_a then d.user_b else d.user_a end;
  insert into public.peer_ratings (debate_id, rater_id, ratee_id, fair_summary, good_faith, reason)
  values (p_debate_id, v_me, v_ratee, p_fair_summary, p_good_faith, nullif(btrim(p_reason), ''))
  on conflict (debate_id, rater_id) do nothing;
  if not found then raise exception 'You''ve already rated this debate.'; end if;

  update public.profiles
  set good_faith_avg = (select avg(good_faith) from public.peer_ratings where ratee_id = v_ratee)
  where id = v_ratee;
end;
$$;

-- ───────────────────────── Matching ─────────────────────────
-- Hard constraints: opposite stances on the issue (one ≤ −1, the other ≥ +1),
-- not blocked either way, not matched by the queue within the cooldown, rating
-- gap inside the window (100 points, +100 for every minute the longer waiter has
-- waited). Soft score (lower is better): rating gap, stance strength, how long
-- the candidate has waited, and similar good-faith history.
-- Single language for now, so there's no language check yet.

create function public.match_one(p_request_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  r        public.match_requests;
  me       public.profiles;
  best     record;
  v_debate uuid;
begin
  -- One matcher at a time, so two people can't both grab the same partner.
  perform pg_advisory_xact_lock(hashtext('match-queue'));

  select * into r from public.match_requests where id = p_request_id and status = 'waiting';
  if not found then return null; end if;
  select * into me from public.profiles where id = r.user_id;

  select c.id as request_id, c.user_id, iss.issue_id, iss.my_value
  into best
  from public.match_requests c
  join public.profiles pc on pc.id = c.user_id
  cross join lateral (
    select s1.issue_id, s1.value as my_value, abs(s1.value) + abs(s2.value) as strength
    from public.stances s1
    join public.stances s2 on s2.issue_id = s1.issue_id and s2.user_id = c.user_id
    where s1.user_id = r.user_id
      and (r.issue_id is null or s1.issue_id = r.issue_id)
      and (c.issue_id is null or s1.issue_id = c.issue_id)
      and ((s1.value >= 1 and s2.value <= -1) or (s1.value <= -1 and s2.value >= 1))
    order by abs(s1.value) + abs(s2.value) desc, random()
    limit 1
  ) iss
  where c.status = 'waiting'
    and c.user_id <> r.user_id
    and pc.strikes < 3
    and not exists (
      select 1 from public.blocks b
      where (b.blocker_id = r.user_id and b.blocked_id = c.user_id)
         or (b.blocker_id = c.user_id and b.blocked_id = r.user_id)
    )
    and not exists (
      select 1 from public.debates x
      where x.source = 'match'
        and x.created_at > now() - public.setting_interval('rematch_cooldown', interval '7 days')
        and ((x.user_a = r.user_id and x.user_b = c.user_id) or (x.user_a = c.user_id and x.user_b = r.user_id))
    )
    and abs(pc.rating - me.rating)
        <= 100 + 100 * extract(epoch from now() - least(r.created_at, c.created_at)) / 60
  order by
      abs(pc.rating - me.rating) / 100
    - (iss.strength - 2) * 0.5
    - extract(epoch from now() - c.created_at) / 600
    + abs(coalesce(pc.good_faith_avg, 3) - coalesce(me.good_faith_avg, 3)) * 0.5
  limit 1;

  if not found then return null; end if;

  -- user_a argues FOR.
  insert into public.debates (issue_id, user_a, user_b, source)
  values (
    best.issue_id,
    case when best.my_value > 0 then r.user_id else best.user_id end,
    case when best.my_value > 0 then best.user_id else r.user_id end,
    'match'
  )
  returning id into v_debate;

  update public.match_requests set status = 'matched', debate_id = v_debate, matched_at = now()
  where id in (r.id, best.request_id);
  return v_debate;
end;
$$;

-- Greedy pass, longest wait first. pg_cron runs it every minute.
create function public.run_matching() returns int
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_n  int := 0;
begin
  for v_id in select id from public.match_requests where status = 'waiting' order by created_at loop
    if public.match_one(v_id) is not null then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end;
$$;

-- The app calls this to join the queue. p_issue_id null = "match me on anything".
-- Returns the debate id if someone suitable was already waiting, else null.
create function public.request_match(p_issue_id int default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_me      uuid := auth.uid();
  v_request uuid;
  v_debate  uuid;
begin
  if v_me is null then raise exception 'You''re signed out. Log in and try again.'; end if;
  if (select strikes from public.profiles where id = v_me) >= 3 then
    raise exception 'Your account can''t join debates right now.';
  end if;
  if exists (select 1 from public.match_requests where user_id = v_me and status = 'waiting') then
    raise exception 'You''re already looking for an opponent. Cancel that first to pick something else.';
  end if;
  if p_issue_id is not null and not exists (
    select 1 from public.stances where user_id = v_me and issue_id = p_issue_id and abs(value) >= 1
  ) then
    raise exception 'Pick a side on this statement first.';
  end if;
  if p_issue_id is null and not exists (
    select 1 from public.stances where user_id = v_me and abs(value) >= 1
  ) then
    raise exception 'Take a side on at least one statement first.';
  end if;

  insert into public.match_requests (user_id, issue_id) values (v_me, p_issue_id) returning id into v_request;
  v_debate := public.match_one(v_request);
  return jsonb_build_object('request_id', v_request, 'debate_id', v_debate);
end;
$$;

create function public.cancel_match_request() returns void
language sql security definer set search_path = '' as $$
  update public.match_requests set status = 'cancelled' where user_id = auth.uid() and status = 'waiting';
$$;

-- ───────────────────────── Grants ─────────────────────────

revoke execute on function public.glicko2(double precision, double precision, double precision, double precision, double precision, double precision) from public, anon, authenticated;
revoke execute on function public.finalize_debate(uuid) from public, anon, authenticated;
revoke execute on function public.match_one(uuid) from public, anon, authenticated;
revoke execute on function public.run_matching() from public, anon, authenticated;
grant execute on function public.finalize_debate(uuid) to service_role;
grant execute on function public.run_matching() to service_role;

revoke execute on function public.submit_peer_rating(uuid, int, int, text) from public, anon;
revoke execute on function public.request_match(int) from public, anon;
revoke execute on function public.cancel_match_request() from public, anon;
grant execute on function public.submit_peer_rating(uuid, int, int, text) to authenticated;
grant execute on function public.request_match(int) to authenticated;
grant execute on function public.cancel_match_request() to authenticated;

-- ───────────────────────── Realtime + cron ─────────────────────────

alter publication supabase_realtime add table public.match_requests;

select cron.schedule('match-worker', '* * * * *', 'select public.run_matching()');
