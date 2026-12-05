// Debate steps. Index = debates.current_round / turns.round.
// Keep in sync with step_actor() in the migration and app/lib/rounds.dart.
//   who: "both" = simultaneous and blind, "a" = FOR, "b" = AGAINST
//   tag: the round name the judge sees in the transcript
export const ROUNDS = [
  { key: "opening", tag: "opening", label: "Opening", wordLimit: 250, who: "both" },
  { key: "rebuttal_a", tag: "rebuttal", label: "Rebuttal (FOR)", wordLimit: 200, who: "a" },
  { key: "rebuttal_b", tag: "rebuttal", label: "Rebuttal (AGAINST)", wordLimit: 200, who: "b" },
  { key: "question_a", tag: "cross-question-ask", label: "Question (FOR asks)", wordLimit: 100, who: "a" },
  { key: "answer_b", tag: "cross-question-answer", label: "Answer (AGAINST answers)", wordLimit: 100, who: "b" },
  { key: "question_b", tag: "cross-question-ask", label: "Question (AGAINST asks)", wordLimit: 100, who: "b" },
  { key: "answer_a", tag: "cross-question-answer", label: "Answer (FOR answers)", wordLimit: 100, who: "a" },
  { key: "summary", tag: "opponent-summary", label: "Fair summary", wordLimit: 100, who: "both" },
  { key: "closing", tag: "closing", label: "Closing", wordLimit: 150, who: "both" },
] as const;

export function countWords(text: string): number {
  const trimmed = text.trim();
  return trimmed === "" ? 0 : trimmed.split(/\s+/).length;
}

// User text goes inside XML-style tags in prompts. Escape angle brackets so
// nobody can close a tag and inject fake turns or instructions.
export function escapeForPrompt(text: string): string {
  return text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");
}
