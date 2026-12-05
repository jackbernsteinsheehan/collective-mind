// score-worker: called by pg_cron every minute.
//   1. Collect results from judge batches that have finished, write scores, then
//      finalize_debate (SQL) exchanges ratings and marks the debate scored.
//   2. Retry debates stuck in 'scoring' without a batch.
//   3. Claim debates awaiting a score and submit one batch for them.
// Each debate is judged twice (labels A/B, then swapped) to catch side bias.
import Anthropic from "@anthropic-ai/sdk";
import { adminClient, anthropicClient, json } from "../_shared/clients.ts";
import { escapeForPrompt, ROUNDS } from "../_shared/rounds.ts";
import { JUDGE_MODEL, JUDGE_SCHEMA, JUDGE_SYSTEM_PROMPT, PROMPT_VERSION } from "./prompt.ts";

// Argument criteria (75 of the 100 points) plus the fair summary (25), all scored by the judge.
const CRITERIA = ["evidence", "logic", "responsiveness", "clarity", "civility"] as const;
const ALL_CRITERIA = [...CRITERIA, "fair_summary"] as const;
type Criterion = (typeof ALL_CRITERIA)[number];
type CriterionResult = { reasoning: string; score: number };
type DebaterResult = Record<Criterion, CriterionResult> & { feedback: string };
type JudgeOutput = { debater_a: DebaterResult; debater_b: DebaterResult };

const CLAIM_LIMIT = 20;
const MAX_ATTEMPTS = 3;
const SWAP_TOLERANCE = 1; // flag for review if a criterion moves more than this between runs

const supabase = adminClient();
const anthropic = anthropicClient();

Deno.serve(async (req) => {
  const secret = Deno.env.get("CRON_SECRET");
  if (!secret || req.headers.get("x-cron-secret") !== secret) return json({ error: "Forbidden" }, 403);

  const collected = await collectFinishedBatches();
  const retried = await retryStuck();
  const submitted = await submitNewBatch();
  return json({ collected, retried, submitted });
});

// ───────────────────────── 1. Collect ─────────────────────────

async function collectFinishedBatches(): Promise<number> {
  const { data: pending } = await supabase
    .from("debates")
    .select("id, user_a, user_b, judge_batch_id, score_attempts")
    .eq("status", "scoring")
    .not("judge_batch_id", "is", null);
  if (!pending?.length) return 0;

  const byBatch = new Map<string, typeof pending>();
  for (const d of pending) byBatch.set(d.judge_batch_id, [...(byBatch.get(d.judge_batch_id) ?? []), d]);

  let scored = 0;
  for (const [batchId, debates] of byBatch) {
    const batch = await anthropic.messages.batches.retrieve(batchId);
    if (batch.processing_status !== "ended") continue;

    // Results arrive in any order; key them by custom_id.
    const outputs = new Map<string, JudgeOutput | null>();
    for await (const result of await anthropic.messages.batches.results(batchId)) {
      outputs.set(result.custom_id, parseResult(result));
    }

    for (const d of debates) {
      const orig = outputs.get(`${d.id}_orig`);
      const swap = outputs.get(`${d.id}_swap`);
      if (!orig || !swap) {
        await markFailed(d.id, d.score_attempts);
        continue;
      }
      await writeScores(d, orig, swap);
      scored++;
    }
  }
  return scored;
}

function parseResult(result: Anthropic.Messages.MessageBatchIndividualResponse): JudgeOutput | null {
  if (result.result.type !== "succeeded") {
    console.error(`[${result.custom_id}] batch result ${result.result.type}`);
    return null;
  }
  const message = result.result.message;
  if (message.stop_reason !== "end_turn") {
    // refusal or max_tokens: no usable verdict
    console.error(`[${result.custom_id}] stop_reason ${message.stop_reason}`);
    return null;
  }
  const block = message.content.find((b) => b.type === "text");
  if (!block || block.type !== "text") return null;
  try {
    return JSON.parse(block.text) as JudgeOutput;
  } catch (err) {
    console.error(`[${result.custom_id}] invalid JSON`, err);
    return null;
  }
}

async function writeScores(
  d: { id: string; user_a: string; user_b: string },
  orig: JudgeOutput,
  swap: JudgeOutput,
) {
  // Original run: A = user_a, B = user_b. Swapped run: A = user_b, B = user_a.
  const rows = [
    combine(d.id, d.user_a, orig.debater_a, swap.debater_b),
    combine(d.id, d.user_b, orig.debater_b, swap.debater_a),
  ];
  const { error } = await supabase.from("scores").upsert(rows);
  if (error) {
    console.error(`[${d.id}] writing scores failed`, error);
    return;
  }
  // finalize_debate exchanges ratings and marks the debate scored.
  await supabase.from("debates").update({ judge_batch_id: null }).eq("id", d.id);
  const { error: finalizeError } = await supabase.rpc("finalize_debate", { p_debate_id: d.id });
  if (finalizeError) console.error(`[${d.id}] finalize failed`, finalizeError);
}

function combine(debateId: string, userId: string, first: DebaterResult, second: DebaterResult) {
  const clamp = (n: number) => Math.min(10, Math.max(1, Math.round(n)));
  let flagged = false;
  const rubric: Record<string, unknown> = {};
  const avg: Partial<Record<Criterion, number>> = {};
  for (const c of ALL_CRITERIA) {
    const a = clamp(first[c].score);
    const b = clamp(second[c].score);
    if (Math.abs(a - b) > SWAP_TOLERANCE) flagged = true;
    avg[c] = (a + b) / 2;
    rubric[c] = { score: avg[c], runs: [a, b], reasoning: first[c].reasoning };
  }
  rubric.feedback = first.feedback;
  const round1 = (n: number) => Math.round(n * 10) / 10;
  const argumentSum = CRITERIA.reduce((s, c) => s + avg[c]!, 0);
  const argumentScore = round1((argumentSum / (CRITERIA.length * 10)) * 75);
  const fairSummary = round1((avg.fair_summary! / 10) * 25);
  return {
    debate_id: debateId,
    user_id: userId,
    rubric_json: rubric,
    argument_score: argumentScore,
    fair_summary: fairSummary,
    total: round1(argumentScore + fairSummary),
    flagged_for_review: flagged,
    model: JUDGE_MODEL,
    prompt_version: PROMPT_VERSION,
  };
}

async function markFailed(debateId: string, attempts: number) {
  const status = attempts >= MAX_ATTEMPTS ? "score_failed" : "awaiting_score";
  await supabase.from("debates").update({ status, judge_batch_id: null }).eq("id", debateId);
}

// ───────────────────────── 2. Retry stuck ─────────────────────────

// A debate claimed but never attached to a batch (worker crashed mid-run).
async function retryStuck(): Promise<number> {
  const cutoff = new Date(Date.now() - 10 * 60 * 1000).toISOString();
  const { data } = await supabase
    .from("debates")
    .update({ status: "awaiting_score" })
    .eq("status", "scoring")
    .is("judge_batch_id", null)
    .lt("scoring_started_at", cutoff)
    .select("id");
  return data?.length ?? 0;
}

// ───────────────────────── 3. Submit ─────────────────────────

async function submitNewBatch(): Promise<number> {
  const { data: claimed, error } = await supabase.rpc("claim_debates_for_scoring", { p_limit: CLAIM_LIMIT });
  if (error) throw error;
  if (!claimed?.length) return 0;

  const requests: Anthropic.Messages.BatchCreateParams.Request[] = [];
  const included: string[] = [];
  for (const d of claimed) {
    const transcriptParts = await loadTranscript(d);
    if (!transcriptParts) {
      await markFailed(d.id, d.score_attempts);
      continue;
    }
    requests.push(judgeRequest(`${d.id}_orig`, transcriptParts, false));
    requests.push(judgeRequest(`${d.id}_swap`, transcriptParts, true));
    included.push(d.id);
  }
  if (!requests.length) return 0;

  try {
    const batch = await anthropic.messages.batches.create({ requests });
    await supabase.from("debates").update({ judge_batch_id: batch.id }).in("id", included);
  } catch (err) {
    console.error("Batch submission failed", err);
    await supabase.from("debates").update({ status: "awaiting_score" }).in("id", included);
    return 0;
  }
  return included.length;
}

type Transcript = { statement: string; turns: { round: number; author: "user_a" | "user_b"; body: string }[] };

async function loadTranscript(d: { id: string; issue_id: number; user_a: string }): Promise<Transcript | null> {
  const [{ data: issue }, { data: turns }] = await Promise.all([
    supabase.from("issues").select("statement").eq("id", d.issue_id).single(),
    supabase.from("turns").select("round, user_id, body").eq("debate_id", d.id).order("round"),
  ]);
  if (!issue || !turns || turns.length !== 12) return null;
  return {
    statement: issue.statement,
    turns: turns.map((t) => ({
      round: t.round,
      author: t.user_id === d.user_a ? "user_a" : "user_b",
      body: t.body,
    })),
  };
}

// Labels and sides swap between runs; the text never changes.
function judgeRequest(customId: string, t: Transcript, swapped: boolean): Anthropic.Messages.BatchCreateParams.Request {
  const labelFor = (author: "user_a" | "user_b") => ((author === "user_a") !== swapped ? "A" : "B");
  const sides = swapped
    ? "Debater A argues AGAINST. Debater B argues FOR."
    : "Debater A argues FOR. Debater B argues AGAINST.";

  const turnLines = [...t.turns]
    .sort((x, y) => x.round - y.round || labelFor(x.author).localeCompare(labelFor(y.author)))
    .map((turn) =>
      `<turn round="${ROUNDS[turn.round].tag}" speaker="${labelFor(turn.author)}">${escapeForPrompt(turn.body)}</turn>`
    );

  const transcript = [
    "<debate>",
    `<topic>${escapeForPrompt(t.statement)}</topic>`,
    `<sides>${sides}</sides>`,
    "",
    ...turnLines,
    "</debate>",
    "",
    "Score Debater A and Debater B separately on each rubric criterion.",
    "Base scores only on the transcript above.",
  ].join("\n");

  return {
    custom_id: customId,
    params: {
      model: JUDGE_MODEL,
      max_tokens: 16000,
      // Identical on every call, so it's cached across requests.
      system: [{ type: "text", text: JUDGE_SYSTEM_PROMPT, cache_control: { type: "ephemeral" } }],
      output_config: { format: { type: "json_schema", schema: JUDGE_SCHEMA } },
      messages: [{ role: "user", content: transcript }],
    },
  };
}
