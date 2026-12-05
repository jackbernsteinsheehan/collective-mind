# Collective Mind

Pairs two people who disagree on a specific issue, runs a structured five-round text debate between them, and scores each person on how well they argued, never on which side was right.

This branch is **Phase 1 (prototype)** of the MVP plan: the 5-round async debate, the AI judge, and two test accounts.

## Layout

```
app/                     Flutter client (iOS, Android, web)
  lib/screens/           auth, debate list, new debate, debate + results
supabase/
  migrations/            schema, RLS, record_turn / create_debate / claim_debates_for_scoring
  seed.sql               draft issue list (local dev)
  functions/
    submit-turn/         the only write path for turns: auth, word limits, link check, moderation
    score-worker/        AI judge via Claude Message Batches (run twice, A/B labels swapped)
    _shared/             round definitions, prompt escaping, clients
  cron.sql               pg_cron job that calls score-worker every minute (hosted project)
```

## How a debate works

Rounds (index = `debates.current_round`): opening 250 words, rebuttal 200, cross-question ask 100, cross-question answer 100, steelman 100, closing 150. Every round is written blind: RLS hides the opponent's turn until both have submitted. After the closing round the debate goes to `awaiting_score`. `score-worker` submits it to the Claude Batches API, then on a later run writes `scores` and marks it `scored`.

Clients cannot insert into `turns`, `debates` or `scores`. Writes go through `submit-turn` (service role) or security-definer SQL functions.

## Local development

Requires Docker, the Supabase CLI and Flutter.

```bash
supabase start                      # applies migrations + seed (ports 544xx, see supabase/config.toml)
echo "ANTHROPIC_API_KEY=sk-ant-..." > supabase/functions/.env
echo "CRON_SECRET=dev-secret" >> supabase/functions/.env
supabase functions serve --env-file supabase/functions/.env

cd app
flutter run -d chrome \
  --dart-define=SUPABASE_URL=http://127.0.0.1:54421 \
  --dart-define=SUPABASE_PUBLISHABLE_KEY=<PUBLISHABLE_KEY from `supabase status`>
```

Sign up two accounts (use two browsers, or one browser plus a simulator), start a debate from one by entering the other's handle, and play all six rounds. To score without cron, call the worker yourself (twice: once to submit the batch, again after it finishes, usually within an hour):

```bash
curl -X POST http://127.0.0.1:54421/functions/v1/score-worker -H "x-cron-secret: dev-secret"
```

## Deploying

```bash
supabase link --project-ref <ref>
supabase db push
supabase secrets set ANTHROPIC_API_KEY=... CRON_SECRET=...
supabase functions deploy submit-turn
supabase functions deploy score-worker
```

Then run `supabase/cron.sql` in the SQL editor.

## Models

- Judge: `claude-sonnet-5-5`, structured JSON output, system prompt cached, Message Batches (50% cheaper). `model` and `prompt_version` are stored on every score. Bump `PROMPT_VERSION` in `score-worker/prompt.ts` on any prompt change.
- Moderation: `claude-haiku-5-5` after a personal-info regex. Moderation fails closed.

## Not built yet (Phase 2+)

Stance questionnaire, matching queue (`match_requests` table exists), Glicko-2 ratings, peer steelman and good-faith ratings (score columns exist, totals are currently out of 60), forfeits on missed 24-hour deadlines, email notifications, report/block UI, strikes, label-swap gold set.
