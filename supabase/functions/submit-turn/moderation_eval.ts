// Runs every case in moderation_cases.ts through the real moderation code.
// Calls claude-haiku-5-5: about a tenth of a cent per run.
//
//   cd supabase/functions
//   deno run --env-file=.env --allow-env --allow-net --allow-read \
//     --config submit-turn/deno.json submit-turn/moderation_eval.ts [--runs 3]
//
// Exits non-zero if any case fails, so it can run in CI later.
import Anthropic from "@anthropic-ai/sdk";
import { CASES } from "./moderation_cases.ts";
import { detectPersonalInfo, moderate } from "./moderation.ts";

const runsFlag = Deno.args.indexOf("--runs");
const runs = runsFlag >= 0 ? Number(Deno.args[runsFlag + 1]) : 1;
const anthropic = new Anthropic();

async function verdict(c: (typeof CASES)[number]) {
  const pii = detectPersonalInfo(c.text);
  if (pii) return { allowed: false, reason: `(regex) ${pii}` };
  return moderate(anthropic, c.text, c.context, c.round);
}

let failures = 0;
const results = await Promise.all(
  CASES.map(async (c) => ({ c, outcomes: await Promise.all(Array.from({ length: runs }, () => verdict(c))) })),
);

for (const { c, outcomes } of results) {
  const wrong = outcomes.filter((o) => (o.allowed ? "post" : "block") !== c.expect);
  if (wrong.length) failures++;
  const mark = wrong.length ? `FAIL ${wrong.length}/${runs}` : "pass";
  console.log(`${mark.padEnd(9)} expect ${c.expect.padEnd(5)}  ${c.name}`);
  for (const o of wrong) console.log(`          got ${o.allowed ? "post" : "block"}${o.reason ? `: ${o.reason}` : ""}`);
}

console.log(`\n${CASES.length - failures}/${CASES.length} cases passed${runs > 1 ? ` on all ${runs} runs` : ""}.`);
if (failures) Deno.exit(1);
