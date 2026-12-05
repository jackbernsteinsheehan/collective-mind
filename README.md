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

Nine steps (index = `debates.current_round`): both write an opening blind (250 words); then one at a time, FOR's rebuttal and AGAINST's rebuttal (200 each), FOR asks and AGAINST answers, AGAINST asks and FOR answers (100 each); then both write a fair summary of the other's view (100) and a closing (150), blind. RLS hides the opponent's turn for a step until that step advances. After the closing the debate goes to `awaiting_score`. `score-worker` submits it to the Claude Batches API, then on a later run writes `scores` and marks it `scored`.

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

## Moderation tests

`supabase/functions/submit-turn/moderation_cases.ts` lists example turns that should post or be blocked. After changing moderation (`moderation.ts`), run them through the real moderation code (about a tenth of a cent per run):

```bash
cd supabase/functions
deno run --env-file=.env --allow-env --allow-net --allow-read \
  --config submit-turn/deno.json submit-turn/moderation_eval.ts --runs 3
```

When moderation gets a turn wrong, add it as a case first, then fix the prompt until everything passes.

## Deploying

```bash
supabase link --project-ref <ref>
supabase db push
supabase secrets set ANTHROPIC_API_KEY=... CRON_SECRET=...
supabase functions deploy submit-turn
supabase functions deploy score-worker
```

Then run `supabase/cron.sql` in the SQL editor.

## Matching and scoring

- **Find a debate:** pick a statement and a side (saved as your stance), or "Match me on anything", which uses every statement you've taken a side on (add more under Your views). Stances are private.
- **Matching** (`request_match` / `run_matching` in the Phase 2 migration): opposite sides, not blocked, no queue rematch within `rematch_cooldown` (7 days), rating gap within 100 points plus 100 per minute waited. pg_cron re-runs it every minute.
- **Score out of 100, all from the AI judge:** 75 for argument quality (five criteria) + 25 for the fair summary. Results appear as soon as the judge is done. After the closing, each debater can rate the opponent's fair summary and good faith (1–5) for 24 hours; those ratings never change scores. Good faith feeds matching.
- **Rating:** Glicko-2, starting at 1500, updated when results are final.
- **Local testing with two accounts:** turn off the rematch cooldown with
  `docker exec -i supabase_db_collective-mind psql -U postgres -c "update public.settings set value='0' where key='rematch_cooldown';"`

## Models

- Judge: `claude-sonnet-5-5`, structured JSON output, system prompt cached, Message Batches (50% cheaper). `model` and `prompt_version` are stored on every score. Bump `PROMPT_VERSION` in `score-worker/prompt.ts` on any prompt change.
- Moderation: `claude-haiku-5-5` after a personal-info regex. Moderation fails closed.

## Not built yet (Phase 2+)

Forfeits on missed 24-hour deadlines, email notifications, report/block UI, strikes, label-swap gold set, AI practice opponent, rematch requests.
