-- Schedules score-worker every minute. Run once in the SQL editor of your
-- hosted project (not a migration: it needs your project URL and a secret).
--
-- 1. Pick a random secret and give it to the function:
--      supabase secrets set CRON_SECRET=<random string> ANTHROPIC_API_KEY=<key>
-- 2. Store the same values in Vault, then schedule the job:

create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret('https://<project-ref>.supabase.co', 'project_url');
select vault.create_secret('<same random string as CRON_SECRET>', 'cron_secret');

select cron.schedule(
  'score-worker',
  '* * * * *',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url') || '/functions/v1/score-worker',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')
    ),
    body := '{}'::jsonb
  );
  $$
);
