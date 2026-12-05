// Round definitions. The step index matches debates.current_round / turns.round.
export const ROUNDS = [
  { key: "opening", label: "Opening", wordLimit: 250 },
  { key: "rebuttal", label: "Rebuttal", wordLimit: 200 },
  { key: "question", label: "Cross-question: ask", wordLimit: 100 },
  { key: "answer", label: "Cross-question: answer", wordLimit: 100 },
  { key: "steelman", label: "Steelman", wordLimit: 100 },
  { key: "closing", label: "Closing", wordLimit: 150 },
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
