// submit-turn: the only write path for debate turns.
// 1. auth  2. turn rules + word limit  3. link check  4. moderation  5. insert via record_turn()
import { adminClient, anthropicClient, corsHeaders, json } from "../_shared/clients.ts";
import { countWords, ROUNDS } from "../_shared/rounds.ts";
import { detectPersonalInfo, moderate, type ModerationContext } from "./moderation.ts";

const supabase = adminClient();
const anthropic = anthropicClient();

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  // ── 1. Auth ──
  const token = req.headers.get("Authorization")?.replace(/^Bearer /, "");
  if (!token) return json({ error: "You're signed out. Log in and try again." }, 401);
  const { data: userData, error: authError } = await supabase.auth.getUser(token);
  if (authError || !userData.user) return json({ error: "You're signed out. Log in and try again." }, 401);
  const userId = userData.user.id;

  let body: { turn_id?: string; debate_id?: string; text?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "Invalid JSON" }, 400);
  }
  const { turn_id, debate_id, text } = body;
  if (!turn_id || !debate_id || typeof text !== "string") {
    return json({ error: "turn_id, debate_id and text are required" }, 400);
  }

  // ── 2. Turn rules (re-checked under a row lock in record_turn) ──
  const { data: debate } = await supabase
    .from("debates")
    .select("id, issue_id, user_a, user_b, status, current_round")
    .eq("id", debate_id)
    .maybeSingle();
  if (!debate || ![debate.user_a, debate.user_b].includes(userId)) {
    return json({ error: "Debate not found" }, 404);
  }
  if (debate.status !== "active") return json({ error: "This debate has already ended." }, 409);

  const round = ROUNDS[debate.current_round];
  const mySide = userId === debate.user_a ? "a" : "b";
  if (round.who !== "both" && round.who !== mySide) return json({ error: "It's your opponent's turn. Hang tight." }, 409);
  const words = countWords(text);
  if (words === 0) return json({ error: "Write something first." }, 400);
  if (words > round.wordLimit) {
    return json({ error: `Keep it to ${round.wordLimit} words. You're at ${words}.` }, 400);
  }

  // ── 3. Links must resolve, so the judge isn't credited for fake citations ──
  const deadLinks = await findDeadLinks(text);
  if (deadLinks.length > 0) {
    return json({ error: `This link didn't load: ${deadLinks.join(", ")}. Fix it or take it out.`, dead_links: deadLinks }, 400);
  }

  // ── 4. Moderation: blocked turns are never saved ──
  const piiReason = detectPersonalInfo(text);
  if (piiReason) return json({ error: piiReason, blocked: true }, 422);

  const verdict = await moderate(anthropic, text, await moderationContext(debate, userId), debate.current_round);
  if (!verdict.allowed) {
    return json({ error: `This can't be posted. ${verdict.reason} Edit it and try again.`, blocked: true }, 422);
  }

  // ── 5. Insert with the service role; advances the round when both have submitted ──
  const { data: result, error } = await supabase.rpc("record_turn", {
    p_turn_id: turn_id,
    p_debate_id: debate_id,
    p_user_id: userId,
    p_round: debate.current_round,
    p_body: text,
  });
  if (error) {
    console.error("record_turn failed", error);
    return json({ error: "Couldn't save your turn. Try again." }, 500);
  }
  if (!result.ok) return json({ error: result.error }, 409);

  // TODO(Phase 2): email the opponent if they're offline. Realtime covers online users.
  return json(result);
});

// ───────────────────────── Link check ─────────────────────────

async function findDeadLinks(text: string): Promise<string[]> {
  const urls = [...new Set(text.match(/https?:\/\/[^\s<>()"']+/g) ?? [])].slice(0, 5);
  const results = await Promise.all(urls.map(async (url) => ((await linkResolves(url)) ? null : url)));
  return results.filter((u): u is string => u !== null);
}

async function linkResolves(raw: string): Promise<boolean> {
  let url: URL;
  try {
    url = new URL(raw.replace(/[.,;:!?]+$/, ""));
  } catch {
    return false;
  }
  // Don't let users make this function fetch internal addresses.
  const host = url.hostname;
  if (
    !["http:", "https:"].includes(url.protocol) ||
    host === "localhost" || host.endsWith(".local") || host.endsWith(".internal") ||
    /^\d+\.\d+\.\d+\.\d+$/.test(host) || host.includes(":")
  ) {
    return false;
  }
  for (const method of ["HEAD", "GET"]) {
    try {
      const res = await fetch(url, { method, redirect: "follow", signal: AbortSignal.timeout(4000) });
      await res.body?.cancel();
      // Many sites reject HEAD or block bots (403); only a 404/410 or a failed fetch counts as dead.
      if (res.ok || res.status === 403 || res.status === 429) return true;
      if (res.status === 404 || res.status === 410) return false;
    } catch {
      // try GET next, or give up
    }
  }
  return false;
}

// ───────────────────────── Moderation context ─────────────────────────


// The topic and the turns already revealed to the author, so moderation can tell
// a question or rebuttal about a claim apart from making the claim.
async function moderationContext(
  debate: { id: string; issue_id: number; current_round: number },
  userId: string,
): Promise<ModerationContext> {
  const [{ data: issue }, { data: turns }] = await Promise.all([
    supabase.from("issues").select("statement").eq("id", debate.issue_id).single(),
    supabase
      .from("turns")
      .select("round, user_id, body")
      .eq("debate_id", debate.id)
      .lt("round", debate.current_round)
      .order("round"),
  ]);
  return {
    topic: issue?.statement ?? "",
    earlier: (turns ?? []).map((t: { round: number; user_id: string; body: string }) => ({
      round: t.round,
      speaker: t.user_id === userId ? "author" : "opponent",
      body: t.body,
    })),
  };
}
