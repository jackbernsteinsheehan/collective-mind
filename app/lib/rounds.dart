// Mirrors supabase/functions/_shared/rounds.ts. Index = debates.current_round.
class RoundInfo {
  const RoundInfo(this.label, this.wordLimit, this.prompt);
  final String label;
  final int wordLimit;
  final String prompt;
}

const rounds = [
  RoundInfo('Opening', 250, 'Make your case. Your opponent can\'t see this until they submit theirs.'),
  RoundInfo('Rebuttal', 200, 'Respond to your opponent\'s opening.'),
  RoundInfo('Cross-question: ask', 100, 'Ask your opponent one question.'),
  RoundInfo('Cross-question: answer', 100, 'Answer the question your opponent asked you.'),
  RoundInfo('Steelman', 100, 'Summarize your opponent\'s position as fairly and strongly as you can.'),
  RoundInfo('Closing', 150, 'Make your closing argument.'),
];

int countWords(String text) {
  final t = text.trim();
  return t.isEmpty ? 0 : t.split(RegExp(r'\s+')).length;
}
